"""FINN build of the step-18 network (RM F): the Brevitas QONNX model
(sw/host/models/qonnx/, power-of-two scales, FLOOR) to a stitched dataflow
design, kept as plain Verilog for the reconfigurable partition.

Runs inside the FINN v0.10.1 Docker container (Vivado and Vitis HLS 2022.2);
use hw/xilinx/finn/run.sh, not this file directly.

What FINN builds, and what is left to the RP wrapper (nn_finn/nn_rp.sv):
  - The input Quant (Q2.14, 16 bit) is removed: the features enter as INT16
    codes, followed by Mul(2^-14), which streamlining absorbs.
  - The output Quant (Q2.14, 16 bit) is removed too: FINN would make it a
    MultiThreshold with 65,535 thresholds per channel. The dataflow design ends
    with the last MVAU's accumulator; the scale Mul and the bias Add that are
    left outside the dataflow partition, and the floor/saturation to Q2.14, are
    done by the wrapper (sw/host/nn_finn_export.py checks that nothing else is
    left and writes them into rm_f/nn_weights_pkg.sv).
  - FINN computes the thresholds of a Quant activation for rounding to nearest
    (ties up), whatever its rounding_mode; the model rounds with FLOOR, so every
    threshold is moved up by half a step (exact, the steps are powers of two).
  - Thresholds are standalone layers (RTL, binary search) instead of being inside
    the MVAUs: 255 thresholds per output in parallel comparators would cost tens
    of thousands of LUTs.

Outputs in build/out/ (bind-mounted, read on the host by nn_finn_export.py):
  parent.onnx, dataflow.onnx      the model around and inside the partition
  finn_design.v                   the stitched design as one Verilog file
  *.dat                           memory initialisation the design reads
  rtlsim_in.npy, rtlsim_out.npy   the stitched design simulated (pyverilator)
                                  on every golden vector
"""
import glob
import json
import os
import shutil
import sys

import numpy as np
from onnx import helper, TensorProto

import finn.builder.build_dataflow as build
import finn.builder.build_dataflow_config as build_cfg
from finn.builder.build_dataflow_steps import (step_create_stitched_ip, step_qonnx_to_finn,
                                               step_streamline, step_tidy_up)
from finn.transformation.qonnx import qonnx_activation_handlers as handlers
from qonnx.core.datatype import DataType
from qonnx.core.modelwrapper import ModelWrapper
from qonnx.custom_op.registry import getCustomOp

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", "..", ".."))
QONNX = os.path.join(ROOT, "sw", "host", "models", "qonnx", "daeparam_fhi_w8a8.qonnx")
GOLDEN = os.path.join(ROOT, "sw", "host", "models", "qonnx", "golden_w8a8.npz")
BUILD = os.path.join(HERE, "build")
OUT = os.path.join(BUILD, "out")
CLK_NS = float(os.environ.get("FINN_CLK_NS", "20"))


# ---------------------------------------------------------------- FLOOR thresholds

def _floor_thresholds(cls):
    orig = cls._calculate_thresholds

    def calc(self):
        th = orig(self)
        if self._q_node.op_type == "Quant" and \
                getCustomOp(self._q_node).get_nodeattr("rounding_mode").upper() == "FLOOR":
            step = np.abs(self._model.get_initializer(self._q_node.input[1]).flatten()[0])
            th = th + step / 2
        return th
    cls._calculate_thresholds = calc


_floor_thresholds(handlers.QuantReluHandler)
_floor_thresholds(handlers.QuantIdentityHandler)


# ---------------------------------------------------------------- custom steps

def step_strip_io_quant(model: ModelWrapper, cfg):
    """Remove the 16-bit Q2.14 Quant nodes at the input and the output."""
    g = model.graph
    inp, outp = g.input[0].name, g.output[0].name
    q_in = model.find_consumer(inp)
    q_out = model.find_producer(outp)
    assert q_in.op_type == "Quant" and q_out.op_type == "Quant"
    for q in (q_in, q_out):
        e = np.log2(float(model.get_initializer(q.input[1])))
        assert e == -14 and int(model.get_initializer(q.input[3])) == 16, "not a Q2.14 Quant"
    # input: INT16 codes, then Mul(2^-14) in place of the Quant
    scale = model.make_new_valueinfo_name()
    model.set_initializer(scale, np.asarray(2.0 ** -14, dtype=np.float32))
    mul = helper.make_node("Mul", [inp, scale], [q_in.output[0]], name="InQ214")
    g.node.insert(list(g.node).index(q_in), mul)
    g.node.remove(q_in)
    model.set_tensor_datatype(inp, DataType["INT16"])
    # output: the tensor before the Quant becomes the graph output
    pre = q_out.input[0]
    g.node.remove(q_out)
    for n in g.node:
        n.output[:] = [outp if o == pre else o for o in n.output]
        n.input[:] = [outp if i == pre else i for i in n.input]
    return model


def step_integer_thresholds(model: ModelWrapper, cfg):
    """The streamlined thresholds are integers already (power-of-two scales), but
    still typed FLOAT32, which the HW conversion refuses; v0.10.1's
    RoundAndClipThresholds sets the type only when it changes a value. Give
    them the input's integer type (minimize_bit_width narrows it later)."""
    from finn.transformation.streamline.round_thresholds import RoundAndClipThresholds
    from qonnx.transformation.infer_datatypes import InferDataTypes
    model = model.transform(RoundAndClipThresholds())
    for n in model.get_nodes_by_op_type("MultiThreshold"):
        t = model.get_initializer(n.input[1])
        assert np.array_equal(t, np.round(t)), "%s: thresholds not integer" % n.name
        idt = model.get_tensor_datatype(n.input[0])
        assert idt.is_integer() and idt.allowed(t.min()) and idt.allowed(t.max())
        model.set_tensor_datatype(n.input[1], idt)
    return model.transform(InferDataTypes())


def step_export_rtl(model: ModelWrapper, cfg):
    """One Verilog file with the stitched design, its .dat files, and the models"""
    from finn.util.pyverilator import prepare_stitched_ip_for_verilator, pyverilate_stitched_ip
    from finn.core.rtlsim_exec import rtlsim_exec

    os.makedirs(OUT, exist_ok=True)
    stitch = prepare_stitched_ip_for_verilator(model)
    top = os.path.basename(model.get_metadata_prop("wrapper_filename"))
    shutil.copy(os.path.join(stitch, top), os.path.join(OUT, "finn_design.v"))
    with open(os.path.join(stitch, "all_verilog_srcs.txt")) as f:
        srcs = f.read().split()
    dats = set()
    for s in srcs:
        for d in glob.glob(os.path.join(os.path.dirname(os.path.realpath(s)), "*.dat")):
            dats.add(d)
    for d in sorted(dats):
        shutil.copy(d, OUT)
    for d in glob.glob(os.path.join(stitch, "pyverilator_vh", "*.vh")):
        shutil.copy(d, OUT)
    model.save(os.path.join(OUT, "dataflow.onnx"))

    # every golden vector through the stitched design
    g = np.load(GOLDEN)
    x = np.concatenate([g["feats"], g["rfeats"]]).astype(np.float32)
    iname, oname = model.graph.input[0].name, model.graph.output[0].name
    ishape = model.get_tensor_shape(iname)
    outs = []
    for i in range(len(x)):
        ctx = {iname: x[i].reshape(ishape)}
        rtlsim_exec(model, ctx)
        outs.append(np.asarray(ctx[oname]).reshape(-1))
    np.save(os.path.join(OUT, "rtlsim_in.npy"), x.astype(np.int64))
    np.save(os.path.join(OUT, "rtlsim_out.npy"), np.stack(outs))
    return model


def main():
    for d in (os.path.join(BUILD, "finn"), OUT):     # build/tmp is FINN's own build dir
        if os.path.isdir(d):
            shutil.rmtree(d)
    os.makedirs(OUT)
    g = np.load(GOLDEN)
    # verification inputs: the first golden window (FINN's verify steps run one sample)
    np.save(os.path.join(BUILD, "input.npy"), g["feats"][:1].astype(np.float32))
    shutil.copy(QONNX, os.path.join(BUILD, "model.onnx"))

    steps = [
        step_strip_io_quant,
        step_qonnx_to_finn,
        step_tidy_up,
        step_streamline,
        step_integer_thresholds,
        "step_convert_to_hw",
        "step_create_dataflow_partition",
        "step_specialize_layers",
        "step_apply_folding_config",
        "step_minimize_bit_width",
        "step_generate_estimate_reports",
        "step_hw_codegen",
        "step_hw_ipgen",
        "step_set_fifo_depths",
        step_create_stitched_ip,
        step_export_rtl,
    ]
    until = os.environ.get("FINN_UNTIL")         # stop after this step (exploring the flow)
    if until:
        names = [st if isinstance(st, str) else st.__name__ for st in steps]
        steps = steps[: names.index(until) + 1]
    folding = os.path.join(HERE, "folding.json")
    special = os.path.join(HERE, "specialize.json")
    cfg = build_cfg.DataflowBuildConfig(
        output_dir=os.path.join(BUILD, "finn"),
        synth_clk_period_ns=CLK_NS,
        fpga_part="xc7a100tcsg324-1",
        steps=steps,
        folding_config_file=folding if os.path.exists(folding) else None,
        specialize_layers_config_file=special if os.path.exists(special) else None,
        standalone_thresholds=True,
        auto_fifo_depths=False,
        minimize_bit_width=True,
        generate_outputs=[build_cfg.DataflowOutputType.STITCHED_IP,
                          build_cfg.DataflowOutputType.ESTIMATE_REPORTS],
        save_intermediate_models=True,
        enable_build_pdb_debug=False,
        verbose=True,
    )
    build.build_dataflow_cfg(os.path.join(BUILD, "model.onnx"), cfg)
    parent = os.path.join(BUILD, "finn", "intermediate_models", "dataflow_parent.onnx")
    if os.path.exists(parent):
        shutil.copy(parent, os.path.join(OUT, "parent.onnx"))


if __name__ == "__main__":
    main()

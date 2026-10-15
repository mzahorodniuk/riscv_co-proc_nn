#!/usr/bin/env python3
"""Incremental transfer learning: adapt the base network to a drifted sensor.

Run with the Python reference's venv:

    ~/maintenance_prediction/.venv/bin/python sw/host/nn_transfer.py \
        --out sw/host/models/daeparam_tl_drift.pt

Scenario. The base model (RM A, daeparam_fhi.pt: FHI rides 1-7, 100 epochs) is
commissioned with an alarm threshold tau halfway between its highest healthy
and its lowest faulty ride mean. Later the accelerometer drifts: every axis
gets a gain error and an offset (--gain, --offset, in g), applied to the raw
samples before feature extraction, for healthy and faulty rides alike. The
drift raises every score, so healthy rides cross tau (false alarms).

Adaptation step, off the device, with little new data: the first layer
(21 -> 32) of the base model is frozen, the remaining layers are fine-tuned on
the drifted windows of --adapt-rides healthy FHI rides only (MSE, Adam 1e-3,
batch 64, --epochs). No faulty data and no new threshold are used. The result
has the shape 21-32-2-32-21 of the base model, so nn_rm_export.py turns it
into a network RM without any RTL change.

Evaluation, float model, drifted data, hop-104 windows: the ride means of the
held-out healthy rides (FHI rides not used for adaptation) and of all ten
FHI-BREAK rides, the margin (lowest faulty minus highest healthy, relative to
the highest healthy) and the decisions at the commissioned tau. For comparison
the base model without adaptation and a network of the same shape trained from
scratch with the same data and epochs.
"""
import argparse
import copy
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
WINDOW, STEP = 208, 104


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", required=True, help="state dict to write (relative to the repository root)")
    ap.add_argument("--base", default="models/daeparam_fhi.pt", help="base model, relative to --ref")
    ap.add_argument("--gain", default="1.05,0.95,1.03", help="per-axis gain x,y,z")
    ap.add_argument("--offset", default="0.03,-0.02,0.05", help="per-axis offset x,y,z in g")
    ap.add_argument("--adapt-rides", default="1,2", help="drifted healthy FHI rides used for adaptation")
    ap.add_argument("--epochs", type=int, default=20)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--ref", default=os.path.expanduser("~/maintenance_prediction"))
    args = ap.parse_args()
    out = os.path.join(ROOT, args.out)
    gain = np.array([float(v) for v in args.gain.split(",")])
    offset = np.array([float(v) for v in args.offset.split(",")])
    adapt = [int(v) for v in args.adapt_rides.split(",")]
    held = [n for n in range(1, 11) if n not in adapt]

    os.chdir(args.ref)
    sys.path.insert(0, args.ref)
    import torch  # noqa: E402
    from torch.utils.data import DataLoader  # noqa: E402
    from lib.utils import (get_indexed_sample_from_data, get_window_slices_from_sample,  # noqa: E402
                           get_slice_params, train, load_model, save_model)
    from lib.dataset import ElevatorSliceParams  # noqa: E402
    from lib.model import DAEParam  # noqa: E402

    def windows(name, rides, drifted):
        ws = []
        for n in rides:
            ride = get_indexed_sample_from_data("data/%s.npz" % name, n)
            if drifted:
                ride = ride * gain + offset
            ws.append(get_window_slices_from_sample(ride, WINDOW, STEP))
        return ws

    def ride_means(ae, name, rides, drifted):
        ae.eval()
        means = []
        for ws in windows(name, rides, drifted):
            x = torch.tensor(np.stack([get_slice_params(w) for w in ws]), dtype=torch.float32)
            with torch.no_grad():
                means.append(float((ae(x) - x).abs().sum(1).mean()))
        return means

    def report(tag, ae, drifted, tau):
        h = ride_means(ae, "FHI", held, drifted)
        f = ride_means(ae, "FHI-BREAK", range(1, 11), drifted)
        print("%-34s healthy max %.4f  faulty min %.4f  margin %+6.1f %%  "
              "false alarms %2d/%d  missed %2d/10"
              % (tag, max(h), min(f), 100 * (min(f) - max(h)) / max(h),
                 sum(v > tau for v in h), len(h), sum(v <= tau for v in f)))

    base = load_model(DAEParam(21), args.base)

    # Commissioning: tau from the base model on undrifted data, all 20 rides
    h0 = ride_means(base, "FHI", range(1, 11), False)
    f0 = ride_means(base, "FHI-BREAK", range(1, 11), False)
    tau = 0.5 * (max(h0) + min(f0))
    print("drift: gain %s, offset %s g; adaptation rides %s, held-out healthy rides %s"
          % (gain, offset, adapt, held))
    print("commissioned threshold tau = %.4f (base model, undrifted)" % tau)
    report("base model, undrifted", base, False, tau)
    report("base model, drifted", base, True, tau)

    adapt_ws = [w for ws in windows("FHI", adapt, True) for w in ws]

    # Transfer learning: freeze the first layer, fine-tune the rest
    torch.manual_seed(args.seed)
    np.random.seed(args.seed)
    tl = copy.deepcopy(base)
    for p in tl.encoder[0].parameters():
        p.requires_grad = False
    trainable = [p for p in tl.parameters() if p.requires_grad]
    loader = DataLoader(ElevatorSliceParams(adapt_ws), batch_size=64, shuffle=True)
    print("transfer learning: %d of %d parameters trainable, %d windows, %d epochs"
          % (sum(p.numel() for p in trainable), sum(p.numel() for p in tl.parameters()),
             len(adapt_ws), args.epochs))
    losses = train(tl, args.epochs, torch.nn.MSELoss(), torch.optim.Adam(trainable, lr=0.001), loader)
    print("loss: first %.6f, last %.6f" % (losses[0], losses[-1]))
    report("transfer-learned, drifted", tl, True, tau)

    # Same data and epochs, from scratch
    torch.manual_seed(args.seed)
    np.random.seed(args.seed)
    scratch = DAEParam(21)
    loader = DataLoader(ElevatorSliceParams(adapt_ws), batch_size=64, shuffle=True)
    train(scratch, args.epochs, torch.nn.MSELoss(), torch.optim.Adam(scratch.parameters(), lr=0.001), loader)
    report("from scratch, same data, drifted", scratch, True, tau)

    save_model(tl, out)


if __name__ == "__main__":
    main()

// Description: Unit testbench of one network RM behind the static shim, driven
//              through the APU handshake (no core). Checks every vector that
//              sw/host/nn_rm_export.py wrote for the RM: score, all 21 recon
//              values and, for dataset windows, the latent. Also covers
//              the NNMEM source/destination path, error answers and the run
//              length. Plusargs: +vectors=<file>.

module tb_rm;

  import nn_coproc_pkg::*;
  import nn_weights_pkg::*;

  localparam logic [31:0] NNMEM_BASE = 32'h0005_0000;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  always #5 clk = ~clk;

  logic        req = 1'b0, gnt, rvalid, decouple = 1'b0;
  logic [ 5:0] op_s = '0;
  logic [31:0] a_s = '0, b_s = '0, result;

  logic                 nm_en;
  logic [          3:0] nm_we;
  logic [NN_MEM_AW-1:0] nm_addr;
  logic [         31:0] nm_wdata, nm_rdata;

  nn_coproc_top dut (
      .clk_i       (clk),
      .rst_ni      (rst_n),
      .apu_req_i   (req),
      .apu_gnt_o   (gnt),
      .apu_op_i    (op_s),
      .apu_a_i     (a_s),
      .apu_b_i     (b_s),
      .apu_rvalid_o(rvalid),
      .apu_result_o(result),
      .decouple_i  (decouple),
      .mem_en_o    (nm_en),
      .mem_we_o    (nm_we),
      .mem_addr_o  (nm_addr),
      .mem_wdata_o (nm_wdata),
      .mem_rdata_i (nm_rdata),
      .spare_i     ('0),
      .irq_o       (),
      .decoupled_o ()
  );

  // NNMEM port B model: one-cycle synchronous BRAM
  logic [31:0] nnmem[2**NN_MEM_AW];
  always_ff @(posedge clk) begin
    if (nm_en) begin
      for (int i = 0; i < 4; i++) if (nm_we[i]) nnmem[nm_addr][8*i+:8] <= nm_wdata[8*i+:8];
      nm_rdata <= nnmem[nm_addr];
    end
  end

  int unsigned fails = 0;
  longint unsigned cyc = 0;
  always_ff @(posedge clk) cyc <= cyc + 1;

  task automatic nn(input logic [5:0] op, input logic [31:0] a, input logic [31:0] b,
                    output logic [31:0] r);
    @(negedge clk);
    while (!gnt) @(negedge clk);
    req  = 1'b1;
    op_s = op;
    a_s  = a;
    b_s  = b;
    @(negedge clk);
    req = 1'b0;
    while (!rvalid) @(negedge clk);
    r = result;
  endtask

  task automatic check(input string name, input logic [31:0] got, input logic [31:0] exp);
    if (got !== exp) begin
      fails++;
      if (fails <= 20) $display("FAIL %s: got 0x%08x expected 0x%08x", name, got, exp);
    end
  endtask

  initial begin
    string       vfile;
    int          fd, n, code;
    string       kind;
    int          feat[21], recon[21], score, lat[N_LAT], n_lat;
    logic [31:0] r;
    longint unsigned t0, t1, run_min, run_max;
    int          n_d, n_r;

    if (!$value$plusargs("vectors=%s", vfile)) $fatal(1, "no +vectors=<file>");
    repeat (5) @(posedge clk);
    rst_n = 1'b1;

    // Identification and error answers
    nn(NN_OP_INFO, NN_INFO_SHIM, 0, r);
    check("shim info", r, {NN_SHIM_MAGIC, NN_SHIM_VERSION, 8'b0000_0010});
    nn(NN_OP_INFO, NN_INFO_RM_ID, 0, r);
    check("rm id", r, RM_ID);
    nn(NN_OP_INFO, NN_INFO_CRC, 0, r);
    check("weight crc", r, WEIGHT_CRC);
    nn(NN_OP_INFO, NN_INFO_CAPS, 0, r);
    check("caps", r, {8'b0, 8'(N_MAC), 8'b0, 8'h01});
    nn(NN_OP_INFO, NN_INFO_SHAPE, 0, r);
    check("shape", r, {8'(N_LAYERS), 8'(LAT_LAYER), 8'(N_LAT), 8'(MAX_W)});
    for (int i = 0; i < N_LAYERS; i++) begin
      nn(NN_OP_INFO, NN_INFO_LAYER + i, 0, r);
      check($sformatf("layer %0d", i), r,
            {LAYER_RELU[i], 15'b0, 8'(LAYER_N_IN[i]), 8'(LAYER_N_OUT[i])});
    end
    nn(NN_OP_INFO, NN_INFO_LAYER + N_LAYERS, 0, r);
    check("info bad layer", r, NN_ERR_ARG);
    nn(NN_OP_INFO, 7, 0, r);
    check("info bad selector", r, NN_ERR_ARG);
    nn(NN_OP_WAIT, 0, 0, r);
    check("wait before any run", r, NN_ERR_ARG);
    nn(6'h20, 0, 0, r);
    check("unsupported op", r, NN_ERR_UNSUPPORTED);
    nn(NN_OP_WRF2, 11, 0, r);
    check("wrf2 bad index", r, NN_ERR_ARG);
    nn(NN_OP_RDO, 40, 0, r);
    check("rdo bad index", r, NN_ERR_ARG);
    nn(NN_OP_RDO, 32 + N_LAT, 0, r);
    check("rdo past the latent", r, NN_ERR_ARG);

    // Every vector through the feature registers
    fd = $fopen(vfile, "r");
    if (fd == 0) $fatal(1, "cannot open %s", vfile);
    code = $fscanf(fd, "%d %d\n", n, n_lat);
    if (n_lat != N_LAT) $fatal(1, "%s: latent width %0d, RM has %0d", vfile, n_lat, N_LAT);
    run_min = '1;
    run_max = 0;
    n_d = 0;
    n_r = 0;
    for (int v = 0; v < n; v++) begin
      code = $fscanf(fd, "%s", kind);
      for (int i = 0; i < 21; i++) code = $fscanf(fd, "%d", feat[i]);
      for (int i = 0; i < 21; i++) code = $fscanf(fd, "%d", recon[i]);
      code = $fscanf(fd, "%d", score);
      for (int i = 0; i < N_LAT; i++) code = $fscanf(fd, "%d", lat[i]);

      for (int k = 0; k < 11; k++) begin
        nn(NN_OP_WRF2, k, {(2 * k + 1 < 21) ? 16'(feat[2*k+1]) : 16'd0, 16'(feat[2*k])}, r);
        check("wrf2", r, 0);
      end
      t0 = cyc;
      nn(NN_OP_RUN, 0, 0, r);
      check("run", r, 0);
      nn(NN_OP_RUN, 0, 0, r);
      check("run while busy", r, NN_ERR_ARG);
      nn(NN_OP_WAIT, 0, 0, r);
      t1 = cyc;
      if (t1 - t0 < run_min) run_min = t1 - t0;
      if (t1 - t0 > run_max) run_max = t1 - t0;
      check($sformatf("%s%0d score", kind, v), r, 32'(score));
      for (int i = 0; i < 21; i++) begin
        nn(NN_OP_RDO, i, 0, r);
        check($sformatf("%s%0d recon[%0d]", kind, v, i), r, 32'(recon[i]));
      end
      nn(NN_OP_RDO, 63, 0, r);
      check("rdo score", r, 32'(score));
      if (kind == "D") begin
        for (int i = 0; i < N_LAT; i++) begin
          nn(NN_OP_RDO, 32 + i, 0, r);
          check($sformatf("D%0d latent%0d", v, i), r, 32'(lat[i]));
        end
        n_d++;
      end else n_r++;

      // The first 200 vectors again, from and to NNMEM
      if (v < 200) begin
        int unsigned src, dst;
        src = 64 + 16 * v;
        dst = 4096 + 16 * v;
        for (int k = 0; k < 11; k++)
          nnmem[src+k] = {(2 * k + 1 < 21) ? 16'(feat[2*k+1]) : 16'd0, 16'(feat[2*k])};
        nn(NN_OP_RUN, NNMEM_BASE + 4 * src, NNMEM_BASE + 4 * dst, r);
        check("run mem", r, 0);
        nn(NN_OP_WAIT, 0, 0, r);
        check($sformatf("%s%0d mem score", kind, v), r, 32'(score));
        for (int k = 0; k < 11; k++)
          check($sformatf("%s%0d mem recon word %0d", kind, v, k), nnmem[dst+k],
                {(2 * k + 1 < 21) ? 16'(recon[2*k+1]) : 16'd0, 16'(recon[2*k])});
        check($sformatf("%s%0d mem score word", kind, v), nnmem[dst+11], 32'(score));
      end
    end
    $fclose(fd);

    nn(NN_OP_STAT, 0, 0, r);
    check("stat done, idle", r[1:0], 2'b10);
    $display("run cycles (RUN request to WAIT answer): min %0d max %0d; STAT cycles of last run %0d",
             run_min, run_max, r[30:8]);
    $display("vectors: %0d dataset + %0d random, RM_ID 0x%08x", n_d, n_r, RM_ID);
    if (fails == 0) $display("RESULT: PASS");
    else $display("RESULT: FAIL (%0d)", fails);
    $finish;
  end

endmodule

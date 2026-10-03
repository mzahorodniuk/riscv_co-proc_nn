// Description: Shared definitions of the NN co-processor (static shim and every
//              Reconfigurable Module). The encoding is fixed across RMs.
//
// Instruction: custom-0 (0x0b), R-type, funct3 = 000, op = funct7[5:0], rd != x0.
//              From C: .insn r 0x0b, 0, OP, rd, rs1, rs2
// Results with bit 31 set are errors (NN_ERR_*); every valid result is below 2^31.

package nn_coproc_pkg;

  // Operations (funct7[5:0])
  localparam logic [5:0] NN_OP_INFO  = 6'h00;  // a = selector (0 is answered by the shim)
  localparam logic [5:0] NN_OP_WRF2  = 6'h01;  // a = pair index k, b = {f[2k+1], f[2k]}
  localparam logic [5:0] NN_OP_RUN   = 6'h02;  // a = source, b = destination
  localparam logic [5:0] NN_OP_STAT  = 6'h03;  // busy/done/error, cycles of the last run
  localparam logic [5:0] NN_OP_WAIT  = 6'h04;  // blocks until done; returns the score
  localparam logic [5:0] NN_OP_RDO   = 6'h05;  // a = output index (64 + i: feature i)
  // 0x10-0x1F: feature extraction
  localparam logic [5:0] NN_OP_FCLR  = 6'h10;  // clear the feature accumulators
  localparam logic [5:0] NN_OP_FWIN  = 6'h11;  // a = NNMEM address of int16[n][3], b = n
  localparam logic [5:0] NN_OP_FFIN  = 6'h12;  // a = 1: then run the network, b = destination
  // 0x20-0x3F: RM-specific

  // INFO selectors
  localparam logic [31:0] NN_INFO_SHIM  = 32'd0;  // shim: {NN_SHIM_MAGIC, version, 6'b0, rm_present, decoupled}
  localparam logic [31:0] NN_INFO_RM_ID = 32'd1;
  localparam logic [31:0] NN_INFO_CRC   = 32'd2;
  localparam logic [31:0] NN_INFO_CAPS  = 32'd3;
  localparam logic [31:0] NN_INFO_SHAPE = 32'd4;   // {N_LAYERS, LAT_LAYER, N_LAT, MAX_W}
  localparam logic [31:0] NN_INFO_LAYER = 32'd16;  // + i: layer i {RELU, 15'b0, n_in, n_out}

  localparam logic [15:0] NN_SHIM_MAGIC   = 16'h4E4E;  // "NN"
  localparam logic [ 7:0] NN_SHIM_VERSION = 8'h01;

  // Errors
  localparam logic [31:0] NN_ERR_TIMEOUT     = 32'h8000_0001;  // the RM did not answer in time
  localparam logic [31:0] NN_ERR_DECOUPLED   = 32'h8000_0002;  // the RP is decoupled (reconfiguration)
  localparam logic [31:0] NN_ERR_NO_RM       = 32'h8000_0003;  // no RM present (greybox)
  localparam logic [31:0] NN_ERR_UNSUPPORTED = 32'h8000_0004;  // the RM does not implement this op
  localparam logic [31:0] NN_ERR_ARG         = 32'h8000_0005;  // bad argument

  // RP interface widths (fixed: every RM has exactly these ports)
  localparam int unsigned NN_MEM_AW = 13;  // 32-bit words: 32 KiB
  // Read latency seen by the RP: data for mem_en_o/!mem_we_o driven in cycle c is on
  // mem_rdata_i in cycle c + NN_MEM_RD_LAT (shim request register, BRAM, shim data register)
  localparam int unsigned NN_MEM_RD_LAT = 3;
  localparam int unsigned NN_SPARE_W = 32;

  // spare_out bit an RM drives to 1; a greybox ties it to 0
  localparam int unsigned NN_SPARE_RM_PRESENT = 31;

endpackage

// Description: Multi-core integration testbench (step 18): one RISC-V core of
//              the SoC runs firmware against the NN co-processor (NNCTL, arbiter,
//              shim and one network RM) and NNMEM, as in simplyv.sv:
//                CORE_CV32E40P  cv32e40p_top with COPROC = 1: the APU (custom-0)
//                               on arbiter port 0, NNCTL on port 1
//                CORE_IBEX      hw/units/custom_ibex wrapper (RV32IMC), NNCTL only
//                CORE_PICORV32  hw/units/custom_picorv32 wrapper (RV32IM), NNCTL only
//
//              Data-port map (the SoC's addresses where they exist):
//                0x0000_0000  64 KiB RAM (program, stack), random grant stalls
//                0x0005_0000  NNMEM port A (32 KiB); port B is the RP's
//                0x0006_0000  NNCTL, through an OBI -> AXI4 single-beat bridge
//                0x2000_0000  testbench registers:
//                               +0x00 EXIT   write: end the simulation, 0 = pass
//                               +0x04 PUTC   write: print a character
//                               +0x20 CYCLES read: cycle counter
//              Responses are in order: no data grant while an NNCTL access is
//              outstanding.
//              Plusargs: +firmware=<hex> +stall=<0..100> (grant stall percentage).

module tb_soc;

  import nn_coproc_pkg::*;

  localparam int unsigned MEM_BYTES  = 64 * 1024;
  localparam logic [31:0] TB_BASE    = 32'h2000_0000;
  localparam logic [31:0] NNMEM_BASE = 32'h0005_0000;
  localparam logic [31:0] NNCTL_BASE = 32'h0006_0000;
  localparam longint unsigned MAX_CYCLES = 64'd40_000_000;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  always #5 clk = ~clk;

  longint unsigned cycles = 0;
  always_ff @(posedge clk) cycles <= cycles + 1;

  int unsigned stall_pct = 0;
  initial begin
    $dumpfile("wave.fst");
    $dumpvars(0, tb_soc);
    if (!$value$plusargs("stall=%d", stall_pct)) stall_pct = 0;
    repeat (5) @(posedge clk);
    rst_n = 1'b1;
  end

  //////////
  // Core //
  //////////

  logic        instr_req, instr_gnt, instr_rvalid;
  logic [31:0] instr_addr, instr_rdata;
  logic        data_req, data_gnt, data_rvalid, data_we;
  logic [ 3:0] data_be;
  logic [31:0] data_addr, data_wdata, data_rdata;

  logic        cp_req, cp_gnt, cp_rvalid;
  logic [31:0] cp_a, cp_b, cp_result;
  logic [ 5:0] cp_op;

`ifdef CORE_CV32E40P
  localparam string CORE_NAME = "CV32E40P";
  cv32e40p_top #(
      .COREV_PULP(0),
      .FPU       (0),
      .COPROC    (1)
  ) core_u (
      .clk_i              (clk),
      .rst_ni             (rst_n),
      .pulp_clock_en_i    (1'b0),
      .scan_cg_en_i       (1'b0),
      .boot_addr_i        (32'h0000_0000),
      .mtvec_addr_i       (32'h0000_0000),
      .dm_halt_addr_i     (32'h0000_F000),
      .hart_id_i          (32'h0),
      .dm_exception_addr_i(32'h0000_F100),
      .instr_req_o        (instr_req),
      .instr_gnt_i        (instr_gnt),
      .instr_rvalid_i     (instr_rvalid),
      .instr_addr_o       (instr_addr),
      .instr_rdata_i      (instr_rdata),
      .data_req_o         (data_req),
      .data_gnt_i         (data_gnt),
      .data_rvalid_i      (data_rvalid),
      .data_we_o          (data_we),
      .data_be_o          (data_be),
      .data_addr_o        (data_addr),
      .data_wdata_o       (data_wdata),
      .data_rdata_i       (data_rdata),
      .irq_i              ('0),
      .irq_ack_o          (),
      .irq_id_o           (),
      .debug_req_i        (1'b0),
      .debug_havereset_o  (),
      .debug_running_o    (),
      .debug_halted_o     (),
      .fetch_enable_i     (1'b1),
      .core_sleep_o       (),
      .coproc_req_o       (cp_req),
      .coproc_gnt_i       (cp_gnt),
      .coproc_operand_a_o (cp_a),
      .coproc_operand_b_o (cp_b),
      .coproc_op_o        (cp_op),
      .coproc_rvalid_i    (cp_rvalid),
      .coproc_result_i    (cp_result),
      .coproc_busy_o      ()
  );
  logic trap = 1'b0;
`else
  // Ibex and PicoRV32: the SoC's wrappers (same memory ports); no APU
  assign cp_req = 1'b0;
  assign cp_op  = '0;
  assign cp_a   = '0;
  assign cp_b   = '0;
  logic trap;
  logic instr_unused_we;
  logic [3:0] instr_unused_be;
  logic [31:0] instr_unused_wdata;
`ifdef CORE_IBEX
  localparam string CORE_NAME = "Ibex";
  assign trap = 1'b0;
  custom_top_wrapper core_u (
      .clk_i          (clk),
      .rst_ni         (rst_n),
      .hart_id_i      (32'h0),
      .boot_addr_i    (32'h0000_0000),   // first fetch at 0x80
      .irq_software_i (1'b0),
      .irq_timer_i    (1'b0),
      .irq_external_i (1'b0),
      .irq_fast_i     ('0),
      .irq_nm_i       (1'b0),
      .debug_req_i    (1'b0),
`else
  localparam string CORE_NAME = "PicoRV32";
  custom_top_wrapper core_u (
      .clk_i          (clk),
      .rst_ni         (rst_n),
      .trap_o         (trap),
      .irq_i          ('0),
      .trace_valid_o  (),
      .trace_data_o   (),
`endif
      .instr_mem_req  (instr_req),
      .instr_mem_gnt  (instr_gnt),
      .instr_mem_valid(instr_rvalid),
      .instr_mem_addr (instr_addr),
      .instr_mem_rdata(instr_rdata),
      .instr_mem_wdata(instr_unused_wdata),
      .instr_mem_we   (instr_unused_we),
      .instr_mem_be   (instr_unused_be),
      .instr_mem_error(1'b0),
      .data_mem_req   (data_req),
      .data_mem_gnt   (data_gnt),
      .data_mem_valid (data_rvalid),
      .data_mem_addr  (data_addr),
      .data_mem_rdata (data_rdata),
      .data_mem_wdata (data_wdata),
      .data_mem_we    (data_we),
      .data_mem_be    (data_be),
      .data_mem_error (1'b0)
  );
`endif

  //////////////////
  // Co-processor //
  //////////////////

  logic                 nm_en;
  logic [          3:0] nm_we;
  logic [NN_MEM_AW-1:0] nm_addr;
  logic [         31:0] nm_wdata, nm_rdata;

  logic        sh_req, sh_gnt, sh_rvalid;
  logic [ 5:0] sh_op;
  logic [31:0] sh_a, sh_b, sh_result;
  logic        nc_req, nc_gnt, nc_rvalid;
  logic [ 5:0] nc_op;
  logic [31:0] nc_a, nc_b;

  // AXI4 between the bridge and NNCTL
  logic [4:0]  bid, rid;
  logic [11:0] awaddr, araddr;
  logic [1:0]  bresp, rresp;
  logic        awvalid, awready, wvalid, wready, bvalid, bready;
  logic        arvalid, arready, rvalid_ax, rready, rlast;
  logic [31:0] wdata, rdata;
  logic [3:0]  wstrb;

  nn_coproc_axi #(
      .ID_W  (5),
      .ADDR_W(12)
  ) nnctl_u (
      .clk_i        (clk),
      .rst_ni       (rst_n),
      .cp_rst_ni    (rst_n),
      .s_axi_awid   ('0),
      .s_axi_awaddr (awaddr),
      .s_axi_awlen  ('0),
      .s_axi_awburst(2'b01),
      .s_axi_awvalid(awvalid),
      .s_axi_awready(awready),
      .s_axi_wdata  (wdata),
      .s_axi_wstrb  (wstrb),
      .s_axi_wvalid (wvalid),
      .s_axi_wready (wready),
      .s_axi_bid    (bid),
      .s_axi_bresp  (bresp),
      .s_axi_bvalid (bvalid),
      .s_axi_bready (bready),
      .s_axi_arid   ('0),
      .s_axi_araddr (araddr),
      .s_axi_arlen  ('0),
      .s_axi_arburst(2'b01),
      .s_axi_arvalid(arvalid),
      .s_axi_arready(arready),
      .s_axi_rid    (rid),
      .s_axi_rdata  (rdata),
      .s_axi_rresp  (rresp),
      .s_axi_rlast  (rlast),
      .s_axi_rvalid (rvalid_ax),
      .s_axi_rready (rready),
      .req_o        (nc_req),
      .gnt_i        (nc_gnt),
      .op_o         (nc_op),
      .a_o          (nc_a),
      .b_o          (nc_b),
      .rvalid_i     (nc_rvalid),
      .result_i     (sh_result)
  );

  nn_coproc_arb arb_u (
      .clk_i      (clk),
      .rst_ni     (rst_n),
      .p0_req_i   (cp_req),
      .p0_gnt_o   (cp_gnt),
      .p0_op_i    (cp_op),
      .p0_a_i     (cp_a),
      .p0_b_i     (cp_b),
      .p0_rvalid_o(cp_rvalid),
      .p1_req_i   (nc_req),
      .p1_gnt_o   (nc_gnt),
      .p1_op_i    (nc_op),
      .p1_a_i     (nc_a),
      .p1_b_i     (nc_b),
      .p1_rvalid_o(nc_rvalid),
      .result_o   (cp_result),
      .req_o      (sh_req),
      .gnt_i      (sh_gnt),
      .op_o       (sh_op),
      .a_o        (sh_a),
      .b_o        (sh_b),
      .rvalid_i   (sh_rvalid),
      .result_i   (sh_result)
  );

  nn_coproc_top #(
      .TIMEOUT_CYCLES(4096),
      .RESET_CYCLES  (16)
  ) coproc_u (
      .clk_i       (clk),
      .rst_ni      (rst_n),
      .apu_req_i   (sh_req),
      .apu_gnt_o   (sh_gnt),
      .apu_op_i    (sh_op),
      .apu_a_i     (sh_a),
      .apu_b_i     (sh_b),
      .apu_rvalid_o(sh_rvalid),
      .apu_result_o(sh_result),
      .decouple_i  (1'b0),
      .mem_en_o    (nm_en),
      .mem_we_o    (nm_we),
      .mem_addr_o  (nm_addr),
      .mem_wdata_o (nm_wdata),
      .mem_rdata_i (nm_rdata),
      .spare_i     ('0),
      .irq_o       (),
      .decoupled_o ()
  );

  // NNMEM: one-cycle synchronous dual-port BRAM; port B here, port A on the data port
  logic [31:0] nnmem[2**NN_MEM_AW];
  initial for (int i = 0; i < 2 ** NN_MEM_AW; i++) nnmem[i] = '0;
  always_ff @(posedge clk) begin
    if (nm_en) begin
      for (int i = 0; i < 4; i++) if (nm_we[i]) nnmem[nm_addr][8*i+:8] <= nm_wdata[8*i+:8];
      nm_rdata <= nnmem[nm_addr];
    end
  end

  ///////////////////////////////////
  // RAM, NNMEM port A, TB registers //
  ///////////////////////////////////

  logic [7:0] mem[MEM_BYTES];
  initial begin
    string hex;
    for (int i = 0; i < MEM_BYTES; i++) mem[i] = 8'h00;
    if (!$value$plusargs("firmware=%s", hex)) $fatal(1, "no +firmware=<file.hex>");
    $readmemh(hex, mem);
  end

  function automatic logic [31:0] rd32(logic [31:0] a);
    logic [31:0] w;
    for (int i = 0; i < 4; i++) w[8*i+:8] = mem[(a & ~32'h3) + i];
    return w;
  endfunction

  function automatic logic grant();
    return (stall_pct == 0) || (($urandom % 100) >= stall_pct);
  endfunction

  // Instruction port
  logic grant_i, grant_d;
  always_ff @(posedge clk) begin
    grant_i <= grant();
    grant_d <= grant();
  end
`ifdef CORE_PICORV32
  // PicoRV32's wrapper ignores the grant and holds the request until the
  // response: one access at a time, no grant while one is answered
  logic i_pend, d_pend;
  assign instr_gnt = instr_req & grant_i & !i_pend & !instr_rvalid;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) {i_pend, d_pend} <= '0;
    else begin
      if (instr_gnt) i_pend <= 1'b1;
      else if (instr_rvalid) i_pend <= 1'b0;
      if (data_gnt) d_pend <= 1'b1;
      else if (data_rvalid) d_pend <= 1'b0;
    end
  end
`else
  assign instr_gnt = instr_req & grant_i;
`endif

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      instr_rvalid <= 1'b0;
      instr_rdata  <= '0;
    end else begin
      instr_rvalid <= instr_req & instr_gnt;
      if (instr_req & instr_gnt) instr_rdata <= rd32(instr_addr);
    end
  end

  // Data port
  typedef enum logic [2:0] {B_IDLE, B_AW, B_W, B_B, B_AR, B_R} bridge_e;
  bridge_e br_q;
  logic    is_nnctl, is_nnmem;
  assign is_nnctl  = (data_addr & 32'hFFFF_F000) == NNCTL_BASE;
  assign is_nnmem  = (data_addr & 32'hFFFF_8000) == NNMEM_BASE;
`ifdef CORE_PICORV32
  assign data_gnt  = data_req & grant_d & (br_q == B_IDLE) & !d_pend & !data_rvalid;
`else
  assign data_gnt  = data_req & grant_d & (br_q == B_IDLE);
`endif

  // Bridge: OBI request -> one AXI4 beat; the OBI response when it completes
  assign awvalid = (br_q == B_AW);
  assign wvalid  = (br_q == B_W);
  assign bready  = (br_q == B_B);
  assign arvalid = (br_q == B_AR);
  assign rready  = (br_q == B_R);

  int unsigned n_nnctl = 0;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      data_rvalid <= 1'b0;
      data_rdata  <= '0;
      br_q        <= B_IDLE;
      awaddr      <= '0;
      araddr      <= '0;
      wdata       <= '0;
      wstrb       <= '0;
    end else begin
      data_rvalid <= 1'b0;

      unique case (br_q)
        B_AW: if (awready) br_q <= B_W;
        B_W:  if (wready) br_q <= B_B;
        B_B:  if (bvalid) begin
          data_rvalid <= 1'b1;
          data_rdata  <= '0;
          br_q        <= B_IDLE;
          if (bresp != 2'b00) begin
            $display("[tb] FAIL: NNCTL write error at 0x%03x", awaddr);
            $finish;
          end
        end
        B_AR: if (arready) br_q <= B_R;
        B_R:  if (rvalid_ax) begin
          data_rvalid <= 1'b1;
          data_rdata  <= rdata;
          br_q        <= B_IDLE;
        end
        default: ;
      endcase

      if (data_req & data_gnt) begin
        if (is_nnctl) begin
          n_nnctl <= n_nnctl + 1;
          if (data_we) begin
            awaddr <= data_addr[11:0];
            wdata  <= data_wdata;
            wstrb  <= data_be;
            br_q   <= B_AW;
          end else begin
            araddr <= data_addr[11:0];
            br_q   <= B_AR;
          end
        end else begin
          data_rvalid <= 1'b1;
          data_rdata  <= '0;
          if ((data_addr & 32'hFFFF_0000) == TB_BASE) begin
            if (data_we) begin
              unique case (data_addr[7:0])
                8'h00: begin
                  if (data_wdata == 0)
                    $display("[tb] %s: PASS after %0d cycles (%0d NNCTL accesses)", CORE_NAME, cycles, n_nnctl);
                  else $display("[tb] %s: FAIL code %0d after %0d cycles", CORE_NAME, data_wdata, cycles);
                  $finish;
                end
                8'h04: $write("%c", data_wdata[7:0]);
                default: ;
              endcase
            end else if (data_addr[7:0] == 8'h20) begin
              data_rdata <= 32'(cycles);
            end
          end else if (is_nnmem) begin
            if (data_we) begin
              for (int i = 0; i < 4; i++)
                if (data_be[i]) nnmem[data_addr[NN_MEM_AW+1:2]][8*i+:8] <= data_wdata[8*i+:8];
            end else data_rdata <= nnmem[data_addr[NN_MEM_AW+1:2]];
          end else if (data_addr < MEM_BYTES) begin
            if (data_we) begin
              for (int i = 0; i < 4; i++) if (data_be[i]) mem[(data_addr & ~32'h3) + i] <= data_wdata[8*i+:8];
            end else data_rdata <= rd32(data_addr);
          end else begin
            $display("[tb] %s: FAIL: access outside memory at 0x%08x", CORE_NAME, data_addr);
            $finish;
          end
        end
      end

      if (trap) begin
        $display("[tb] %s: FAIL: core trapped at cycle %0d, fetch 0x%08x", CORE_NAME, cycles, instr_addr);
        $finish;
      end
      if (cycles > MAX_CYCLES) begin
        $display("[tb] %s: FAIL: timeout after %0d cycles, fetch 0x%08x, bridge %0d, shim state %0d",
                 CORE_NAME, cycles, instr_addr, br_q, coproc_u.state_q);
        $finish;
      end
    end
  end

endmodule

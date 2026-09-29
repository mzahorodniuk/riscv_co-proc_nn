// Description: Integration testbench: CV32E40P (COPROC = 1) + nn_coproc_top with
//              the RM that the Makefile selects, on a 64 KiB single-cycle RAM.
//              Firmware talks to the testbench through registers at 0x2000_0000:
//                +0x00 EXIT      write: end the simulation, 0 = pass
//                +0x04 PUTC      write: print a character
//                +0x10 IRQ_SET   write n: raise irq_i[11] after n cycles (0 = now)
//                +0x14 IRQ_CLR   write: lower irq_i[11]
//                +0x18 DBG_SET   write n: request debug mode after n cycles
//                +0x1C DECOUPLE  write: decouple_i of the shim
//                +0x20 CYCLES    read: cycle counter
//              Plusargs: +stall=<0..100> random grant stall percentage on both ports.
//                        +axi=<0..100> background NNCTL traffic from an AXI master
//                        model (percentage of idle cycles that start an access),
//                        sharing the shim with the core through nn_coproc_arb.

module tb_top;

  import nn_coproc_pkg::*;

  localparam int unsigned MEM_BYTES = 64 * 1024;
  localparam logic [31:0] TB_BASE   = 32'h2000_0000;
  localparam logic [31:0] DM_HALT   = 32'h0000_F000;
  localparam logic [31:0] DM_EXCEPT = 32'h0000_F100;
  localparam longint unsigned MAX_CYCLES = 64'd20_000_000;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  always #5 clk = ~clk;

  longint unsigned cycles = 0;
  always_ff @(posedge clk) cycles <= cycles + 1;

  int unsigned stall_pct = 0;
  initial begin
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
  logic [31:0] irq;
  logic        debug_req, debug_halted;

  logic        cp_req, cp_gnt, cp_rvalid, cp_busy;
  logic [31:0] cp_a, cp_b, cp_result;
  logic [ 5:0] cp_op;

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
      .dm_halt_addr_i     (DM_HALT),
      .hart_id_i          (32'h0),
      .dm_exception_addr_i(DM_EXCEPT),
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
      .irq_i              (irq),
      .irq_ack_o          (),
      .irq_id_o           (),
      .debug_req_i        (debug_req),
      .debug_havereset_o  (),
      .debug_running_o    (),
      .debug_halted_o     (debug_halted),
      .fetch_enable_i     (1'b1),
      .core_sleep_o       (),
      .coproc_req_o       (cp_req),
      .coproc_gnt_i       (cp_gnt),
      .coproc_operand_a_o (cp_a),
      .coproc_operand_b_o (cp_b),
      .coproc_op_o        (cp_op),
      .coproc_rvalid_i    (cp_rvalid),
      .coproc_result_i    (cp_result),
      .coproc_busy_o      (cp_busy)
  );

  //////////////////
  // Co-processor //
  //////////////////

  logic                 decouple;
  logic                 nm_en;
  logic [          3:0] nm_we;
  logic [NN_MEM_AW-1:0] nm_addr;
  logic [         31:0] nm_wdata, nm_rdata;

  // Core APU (port 0) and NNCTL (port 1) share the shim, as in simplyv.sv
  logic        sh_req, sh_gnt, sh_rvalid;
  logic [ 5:0] sh_op;
  logic [31:0] sh_a, sh_b, sh_result;
  logic        nc_req, nc_gnt, nc_rvalid;
  logic [ 5:0] nc_op;
  logic [31:0] nc_a, nc_b;

  // AXI4 master model -> NNCTL
  logic [4:0]  awid = '0, arid = '0, bid, rid;
  logic [11:0] awaddr = '0, araddr = '0;
  logic [7:0]  awlen = '0, arlen = '0;
  logic [1:0]  awburst = 2'b01, arburst = 2'b01, bresp, rresp;
  logic        awvalid = 1'b0, awready, wvalid = 1'b0, wready, bvalid, bready = 1'b0;
  logic        arvalid = 1'b0, arready, rvalid_ax, rready = 1'b0, rlast;
  logic [31:0] wdata = '0, rdata;
  logic [3:0]  wstrb = 4'hF;

  nn_coproc_axi #(
      .ID_W  (5),
      .ADDR_W(12)
  ) nnctl_u (
      .clk_i        (clk),
      .rst_ni       (rst_n),
      .cp_rst_ni    (rst_n),
      .s_axi_awid   (awid),
      .s_axi_awaddr (awaddr),
      .s_axi_awlen  (awlen),
      .s_axi_awburst(awburst),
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
      .s_axi_arid   (arid),
      .s_axi_araddr (araddr),
      .s_axi_arlen  (arlen),
      .s_axi_arburst(arburst),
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

  /////////////////////////////////
  // Main memory and TB registers //
  /////////////////////////////////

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

  // Random grant stalls
  function automatic logic grant();
    return (stall_pct == 0) || (($urandom % 100) >= stall_pct);
  endfunction

  // Instruction port
  logic grant_i, grant_d;
  assign instr_gnt = instr_req & grant_i;
  always_ff @(posedge clk) begin
    grant_i <= grant();
    grant_d <= grant();
  end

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
  assign data_gnt = data_req & grant_d;

  longint unsigned irq_at = '1, dbg_at = '1;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      data_rvalid <= 1'b0;
      data_rdata  <= '0;
      irq         <= '0;
      debug_req   <= 1'b0;
      decouple    <= 1'b0;
    end else begin
      data_rvalid <= data_req & data_gnt;

      if (cycles == irq_at) irq[11] <= 1'b1;
      if (cycles == dbg_at) debug_req <= 1'b1;
      if (debug_req && debug_halted) debug_req <= 1'b0;

      if (data_req & data_gnt) begin
        if ((data_addr & 32'hFFFF_0000) == TB_BASE) begin
          data_rdata <= '0;
          if (data_we) begin
            unique case (data_addr[7:0])
              8'h00: begin
                if (data_wdata == 0) $display("[tb] PASS after %0d cycles", cycles);
                else $display("[tb] FAIL code %0d after %0d cycles", data_wdata, cycles);
                $finish;
              end
              8'h04: $write("%c", data_wdata[7:0]);
              8'h10: irq_at <= cycles + 64'(data_wdata);
              8'h14: begin
                irq[11] <= 1'b0;
                irq_at  <= '1;
              end
              8'h18: dbg_at <= cycles + 64'(data_wdata);
              8'h1C: decouple <= data_wdata[0];
              default: ;
            endcase
          end else if (data_addr[7:0] == 8'h20) begin
            data_rdata <= 32'(cycles);
          end
        end else if (data_addr < MEM_BYTES) begin
          if (data_we) begin
            for (int i = 0; i < 4; i++) if (data_be[i]) mem[(data_addr & ~32'h3) + i] <= data_wdata[8*i+:8];
          end else begin
            data_rdata <= rd32(data_addr);
          end
        end else begin
          $display("[tb] FAIL: access outside memory at 0x%08x", data_addr);
          $finish;
        end
      end

      if (cycles > MAX_CYCLES) begin
        $display("[tb] FAIL: timeout after %0d cycles, fetch 0x%08x, apu busy %0d, shim state %0d, debug_req %0d halted %0d irq 0x%08x",
                 cycles, instr_addr, cp_busy, coproc_u.state_q, debug_req, debug_halted, irq);
        $finish;
      end
    end
  end

  ////////////////////////////
  // NNCTL background master //
  ////////////////////////////

  int unsigned axi_pct = 0;
  int unsigned ax_ok = 0, ax_err = 0, ax_bad = 0, ax_regs = 0;

  task automatic ax_write(input logic [11:0] addr, input logic [31:0] d);
    @(negedge clk);
    awaddr = addr; awlen = 0; awid = 5'(addr); awvalid = 1'b1;
    while (!awready) @(negedge clk);
    @(negedge clk);
    awvalid = 1'b0;
    wdata = d; wvalid = 1'b1;
    while (!wready) @(negedge clk);
    @(negedge clk);
    wvalid = 1'b0;
    bready = 1'b1;
    while (!bvalid) @(negedge clk);
    if (bid !== 5'(addr)) begin ax_bad++; $display("[tb] NNCTL: bid %0d", bid); end
    @(negedge clk);
    bready = 1'b0;
  endtask

  task automatic ax_read(input logic [11:0] addr, input logic [7:0] len, output logic [31:0] d[4]);
    @(negedge clk);
    araddr = addr; arlen = len; arid = 5'(addr >> 2); arvalid = 1'b1;
    while (!arready) @(negedge clk);
    @(negedge clk);
    arvalid = 1'b0;
    for (int i = 0; i <= int'(len); i++) begin
      rready = 1'b1;
      while (!rvalid_ax) @(negedge clk);
      d[i] = rdata;
      if (rlast !== (i == int'(len))) begin ax_bad++; $display("[tb] NNCTL: rlast"); end
      @(negedge clk);
      rready = 1'b0;
    end
  endtask

  // An echo-RM result is right, or an error the shim may give at that moment
  task automatic ax_check(input string what, input logic [31:0] got, input logic [31:0] exp);
    if (got === exp) ax_ok++;
    else if (got === NN_ERR_DECOUPLED || got === NN_ERR_TIMEOUT) ax_err++;
    else begin
      ax_bad++;
      if (ax_bad <= 10) $display("[tb] NNCTL FAIL %s: got 0x%08x expected 0x%08x", what, got, exp);
    end
  endtask

  initial begin
    logic [31:0] d[4], a, b;
    int unsigned kind;
    if (!$value$plusargs("axi=%d", axi_pct)) axi_pct = 0;
    @(posedge rst_n);
    if (axi_pct != 0) forever begin
      @(negedge clk);
      if (($urandom % 100) < axi_pct) begin
        a = $urandom;
        b = $urandom;
        kind = $urandom % 5;
        unique case (kind)
          0: begin  // read-issued ECHO
            ax_write(12'h000, a);
            ax_write(12'h004, b);
            ax_read(12'h100 + 4 * 12'h3F, 0, d);
            ax_check("rop echo", d[0], a + b);
          end
          1: begin  // write-issued ECHO, result from RESULT
            ax_write(12'h000, a);
            ax_write(12'h200 + 4 * 12'h3F, b);
            ax_read(12'h008, 0, d);
            ax_check("wop echo", d[0], a + b);
          end
          2: begin  // read-issued DELAY (holds the shim for up to 200 cycles)
            ax_write(12'h000, a);
            ax_write(12'h004, 32'($urandom % 200));
            ax_read(12'h100 + 4 * 12'h3E, 0, d);
            ax_check("rop delay", d[0], a);
          end
          3: begin  // INFO 0 (shim)
            ax_write(12'h000, 0);
            ax_read(12'h100, 0, d);
            if (d[0][31:16] === NN_SHIM_MAGIC) ax_ok++;
            else begin ax_bad++; $display("[tb] NNCTL FAIL shim info 0x%08x", d[0]); end
          end
          default: begin  // registers only: burst write A, B then burst read A, B, RESULT, STATUS
            @(negedge clk);
            awaddr = 12'h000; awlen = 1; awid = 5'd1; awvalid = 1'b1;
            while (!awready) @(negedge clk);
            @(negedge clk);
            awvalid = 1'b0;
            for (int i = 0; i < 2; i++) begin
              wdata = i ? b : a; wvalid = 1'b1;
              while (!wready) @(negedge clk);
              @(negedge clk);
              wvalid = 1'b0;
            end
            bready = 1'b1;
            while (!bvalid) @(negedge clk);
            @(negedge clk);
            bready = 1'b0;
            ax_read(12'h000, 3, d);
            if (d[0] === a && d[1] === b && d[3][31:16] === 16'h4E43) ax_regs++;
            else begin ax_bad++; $display("[tb] NNCTL FAIL burst regs %08x %08x %08x", d[0], d[1], d[3]); end
          end
        endcase
      end
    end
  end

  final begin
    if (axi_pct != 0) begin
      $display("[tb] NNCTL: %0d ops right, %0d error answers, %0d register bursts, %0d wrong",
               ax_ok, ax_err, ax_regs, ax_bad);
      $display("[tb] NNCTL: %s", (ax_bad == 0 && ax_ok > 0) ? "PASS" : "FAIL");
    end
  end

  // +trace: print the first memory accesses
  int unsigned trace_n = 0;
  bit trace = 0;
  longint unsigned trace_start = 0;
  initial begin
    trace = $test$plusargs("trace");
    if (!$value$plusargs("trace_start=%d", trace_start)) trace_start = 0;
  end
  always_ff @(posedge clk) begin
    if (trace && cycles >= trace_start && (trace_n < 400 || $test$plusargs("apu_only"))) begin
      if (instr_req && instr_gnt && !$test$plusargs("apu_only")) begin
        $display("[%0d] I 0x%08x", cycles, instr_addr);
        trace_n <= trace_n + 1;
      end
      if (data_req && data_gnt && !$test$plusargs("apu_only")) begin
        $display("[%0d] D %s 0x%08x wdata 0x%08x", cycles, data_we ? "W" : "R", data_addr, data_wdata);
        trace_n <= trace_n + 1;
      end
      if ($test$plusargs("rf") && core_u.core_i.id_stage_i.register_file_i.we_a_i)
        $display("[%0d] RF A x%0d <= %08x", cycles, core_u.core_i.id_stage_i.register_file_i.waddr_a_i, core_u.core_i.id_stage_i.register_file_i.wdata_a_i);
      if ($test$plusargs("rf") && core_u.core_i.id_stage_i.register_file_i.we_b_i)
        $display("[%0d] RF B x%0d <= %08x", cycles, core_u.core_i.id_stage_i.register_file_i.waddr_b_i, core_u.core_i.id_stage_i.register_file_i.wdata_b_i);
      if (cp_req) $display("[%0d] APU req op %0h a %08x b %08x gnt %0d", cycles, cp_op, cp_a, cp_b, cp_gnt);
      if (cp_rvalid) $display("[%0d] APU rvalid %08x", cycles, cp_result);
    end
  end

endmodule

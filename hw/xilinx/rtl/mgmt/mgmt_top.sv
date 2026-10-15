// Description: Management controller: the board's Ethernet side (step 16).
//              A PicoRV32 with its own RAM runs the firmware of sw/mgmt, which
//              drives a WIZnet W5500 on Pmod JA. Through it the host reaches
//              the SoC's UART, MBUS (load a program, read results, talk to
//              NNCTL), the core reset, the RP decouple and the ICAP (load a
//              partial bitstream), all without the USB-JTAG cable.
//              It runs on its own clock and reset, so SoC resets and RP swaps
//              leave it (and the network connection) alone.
//
//              CPU address map:
//                0x0000_0000  RAM (RAM_KB), code and data, from FW_HEX
//                0x1000_0000  system registers (below)
//                0x1000_0100  SPI to the W5500 (mgmt_spi.sv)
//                0x1000_0200  UART tap (mgmt_uart.sv)
//                0x1000_0300  ICAP (below)
//                0x8000_0000  MBUS window: 0x8000_0000 + a is MBUS address a
//
//              System registers (word offsets):
//                0 ID      R   "MGMT" (0x4d474d54)
//                1 CTRL    RW  [0] core hold (core quiesced, then in reset),
//                              [1] RP decouple, [2] SoC reset (everything but
//                              this controller; also resets the MBUS master),
//                              [15:8] LEDs, [31:16] aux_o (bring-up pin probe)
//                2 STATUS  R   [7:0] status_i, [8] MBUS error (sticky, a write
//                              of 1 to bit 8 clears it)
//                3 SCRATCH RW
//                4 CYCLE   R   free-running clock cycle counter
//                5 BUILD   R   BUILD_ID
//              ICAP registers (word offsets):
//                0 WR      W   one 32-bit word to the ICAP (bit order of the
//                              .bit file; the per-byte bit swap is done here)
//                1 CTRL    RW  [0] RDWRB, [1] CSIB while no word is written
//                              (reset: write, deselected)
//                2 RD      R   ICAP output, bits swapped back
//                3 COUNT   RW  words written (CPU and SPI route); write clears
//                8-15 REC  R   the first 8 ICAP outputs (bits swapped back),
//                              one per cycle, after CSIB goes low with RDWRB
//                              high: the word read appears a few cycles in
//                              and does not stay

module mgmt_top #(
    parameter string FW_HEX    = "",
    parameter int    RAM_KB    = 32,
    parameter int    ID_WIDTH  = 5,
    parameter logic [31:0] BUILD_ID = 32'h0,
    parameter int    UART_DIV  = 5208       // clk cycles per UART bit
) (
    input  logic        clk,
    input  logic        rst_n,

    // W5500
    output logic        spi_sclk_o,
    output logic        spi_mosi_o,
    output logic        spi_cs_n_o,
    input  logic        spi_miso_i,

    // UART tap: the SoC's TX in, a TX towards the SoC's RX out
    input  logic        uart_tap_i,
    output logic        uart_inj_o,

    // Control and status (this clock domain)
    output logic        core_hold_o,
    output logic        soc_reset_o,
    output logic        decouple_o,
    output logic [7:0]  led_o,
    output logic [15:0] aux_o,
    input  logic [7:0]  status_i,

    // AXI4 master onto MBUS (this clock domain)
    output logic [ID_WIDTH-1:0] m_axi_awid,
    output logic [31:0]         m_axi_awaddr,
    output logic [7:0]          m_axi_awlen,
    output logic [2:0]          m_axi_awsize,
    output logic [1:0]          m_axi_awburst,
    output logic                m_axi_awlock,
    output logic [3:0]          m_axi_awcache,
    output logic [2:0]          m_axi_awprot,
    output logic [3:0]          m_axi_awqos,
    output logic [3:0]          m_axi_awregion,
    output logic                m_axi_awvalid,
    input  logic                m_axi_awready,
    output logic [31:0]         m_axi_wdata,
    output logic [3:0]          m_axi_wstrb,
    output logic                m_axi_wlast,
    output logic                m_axi_wvalid,
    input  logic                m_axi_wready,
    input  logic [ID_WIDTH-1:0] m_axi_bid,
    input  logic [1:0]          m_axi_bresp,
    input  logic                m_axi_bvalid,
    output logic                m_axi_bready,
    output logic [ID_WIDTH-1:0] m_axi_arid,
    output logic [31:0]         m_axi_araddr,
    output logic [7:0]          m_axi_arlen,
    output logic [2:0]          m_axi_arsize,
    output logic [1:0]          m_axi_arburst,
    output logic                m_axi_arlock,
    output logic [3:0]          m_axi_arcache,
    output logic [2:0]          m_axi_arprot,
    output logic [3:0]          m_axi_arqos,
    output logic [3:0]          m_axi_arregion,
    output logic                m_axi_arvalid,
    input  logic                m_axi_arready,
    input  logic [ID_WIDTH-1:0] m_axi_rid,
    input  logic [31:0]         m_axi_rdata,
    input  logic [1:0]          m_axi_rresp,
    input  logic                m_axi_rlast,
    input  logic                m_axi_rvalid,
    output logic                m_axi_rready
);

    localparam int RAM_WORDS = RAM_KB * 256;
    localparam int RAM_AW    = $clog2(RAM_WORDS);

    //////////
    // CPU  //
    //////////

    logic        mem_valid, mem_instr, mem_ready;
    logic [31:0] mem_addr, mem_wdata, mem_rdata;
    logic [3:0]  mem_wstrb;

    picorv32 #(
        .ENABLE_COUNTERS      ( 1'b1                 ),
        .ENABLE_COUNTERS64    ( 1'b0                 ),
        .ENABLE_REGS_DUALPORT ( 1'b1                 ),
        .BARREL_SHIFTER       ( 1'b1                 ),
        .COMPRESSED_ISA       ( 1'b0                 ),
        .CATCH_MISALIGN       ( 1'b1                 ),
        .CATCH_ILLINSN        ( 1'b1                 ),
        .ENABLE_MUL           ( 1'b0                 ),
        .ENABLE_DIV           ( 1'b0                 ),
        .ENABLE_IRQ           ( 1'b0                 ),
        .PROGADDR_RESET       ( 32'h0                ),
        .STACKADDR            ( 32'(RAM_WORDS * 4)   )
    ) cpu_u (
        .clk          ( clk        ),
        .resetn       ( rst_n      ),
        .trap         (            ),
        .mem_valid    ( mem_valid  ),
        .mem_instr    ( mem_instr  ),
        .mem_ready    ( mem_ready  ),
        .mem_addr     ( mem_addr   ),
        .mem_wdata    ( mem_wdata  ),
        .mem_wstrb    ( mem_wstrb  ),
        .mem_rdata    ( mem_rdata  ),
        .mem_la_read  (            ),
        .mem_la_write (            ),
        .mem_la_addr  (            ),
        .mem_la_wdata (            ),
        .mem_la_wstrb (            ),
        .pcpi_valid   (            ),
        .pcpi_insn    (            ),
        .pcpi_rs1     (            ),
        .pcpi_rs2     (            ),
        .pcpi_wr      ( 1'b0       ),
        .pcpi_rd      ( 32'h0      ),
        .pcpi_wait    ( 1'b0       ),
        .pcpi_ready   ( 1'b0       ),
        .irq          ( 32'h0      ),
        .eoi          (            ),
        .trace_valid  (            ),
        .trace_data   (            )
    );

    // Decode
    logic sel_ram, sel_io, sel_mbus;
    logic sel_sys, sel_spi, sel_uart, sel_icap;
    assign sel_ram  = mem_addr[31:28] == 4'h0;
    assign sel_io   = mem_addr[31:28] == 4'h1;
    assign sel_mbus = mem_addr[31:28] == 4'h8;
    assign sel_sys  = sel_io && mem_addr[11:8] == 4'h0;
    assign sel_spi  = sel_io && mem_addr[11:8] == 4'h1;
    assign sel_uart = sel_io && mem_addr[11:8] == 4'h2;
    assign sel_icap = sel_io && mem_addr[11:8] == 4'h3;

    logic we;
    assign we = mem_wstrb != 4'b0;

    //////////
    // RAM  //
    //////////

    logic [31:0] ram [RAM_WORDS];
    logic [31:0] ram_rdata_q;
    logic        ram_ready_q;

    initial begin
        if (FW_HEX != "") $readmemh(FW_HEX, ram);
    end

    always_ff @(posedge clk) begin
        if (mem_valid && sel_ram && !ram_ready_q) begin
            for (int i = 0; i < 4; i++)
                if (mem_wstrb[i]) ram[mem_addr[RAM_AW+1:2]][8*i +: 8] <= mem_wdata[8*i +: 8];
            ram_rdata_q <= ram[mem_addr[RAM_AW+1:2]];
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) ram_ready_q <= 1'b0;
        else        ram_ready_q <= mem_valid && sel_ram && !ram_ready_q;
    end

    //////////////////////
    // System registers //
    //////////////////////

    logic [31:0] ctrl_q, scratch_q, cycle_q;
    logic        mbus_err_q;
    logic [31:0] sys_rdata;

    always_comb begin
        unique case (mem_addr[4:2])
            3'd0:    sys_rdata = 32'h4d47_4d54;
            3'd1:    sys_rdata = ctrl_q;
            3'd2:    sys_rdata = {23'h0, mbus_err_q, status_i};
            3'd3:    sys_rdata = scratch_q;
            3'd4:    sys_rdata = cycle_q;
            3'd5:    sys_rdata = BUILD_ID;
            default: sys_rdata = 32'h0;
        endcase
    end

    assign core_hold_o = ctrl_q[0];
    assign soc_reset_o = ctrl_q[2];
    assign decouple_o  = ctrl_q[1];
    assign led_o       = ctrl_q[15:8];
    assign aux_o       = ctrl_q[31:16];

    //////////
    // SPI  //
    //////////

    logic        spi_ack;
    logic [31:0] spi_rdata;
    logic        spi_icap_we;
    logic [31:0] spi_icap_data;

    mgmt_spi spi_u (
        .clk         ( clk                     ),
        .rst_n       ( rst_n                   ),
        .req         ( mem_valid && sel_spi    ),
        .addr        ( mem_addr[5:2]           ),
        .we          ( we                      ),
        .wdata       ( mem_wdata               ),
        .ack         ( spi_ack                 ),
        .rdata       ( spi_rdata               ),
        .icap_we_o   ( spi_icap_we             ),
        .icap_data_o ( spi_icap_data           ),
        .sclk_o      ( spi_sclk_o              ),
        .mosi_o      ( spi_mosi_o              ),
        .cs_n_o      ( spi_cs_n_o              ),
        .miso_i      ( spi_miso_i              )
    );

    //////////
    // UART //
    //////////

    logic        uart_ack;
    logic [31:0] uart_rdata;

    mgmt_uart #(
        .DIV_RESET ( UART_DIV )
    ) uart_u (
        .clk   ( clk                     ),
        .rst_n ( rst_n                   ),
        .req   ( mem_valid && sel_uart   ),
        .addr  ( mem_addr[3:2]           ),
        .we    ( we                      ),
        .wdata ( mem_wdata               ),
        .ack   ( uart_ack                ),
        .rdata ( uart_rdata              ),
        .rx_i  ( uart_tap_i              ),
        .tx_o  ( uart_inj_o              )
    );

    //////////
    // ICAP //
    //////////

    // The .bit file's bytes reach a 32-bit ICAP with each byte's bits reversed
    function automatic logic [31:0] bitswap(input logic [31:0] w);
        for (int b = 0; b < 4; b++)
            for (int i = 0; i < 8; i++)
                bitswap[8*b + i] = w[8*b + 7 - i];
    endfunction

    logic        icap_csib_q, icap_rdwrb_q;
    logic [31:0] icap_i_q, icap_o;
    logic [1:0]  icap_ctrl_q;
    logic [31:0] icap_count_q;
    logic        icap_cpu_we;
    logic [31:0] icap_rdata;
    logic [31:0] icap_rec_q [8];
    logic [3:0]  icap_rec_n_q;

    assign icap_cpu_we = mem_valid && sel_icap && we && mem_addr[3:2] == 2'd0;

    always_comb begin
        if (mem_addr[5]) icap_rdata = icap_rec_q[mem_addr[4:2]];
        else unique case (mem_addr[3:2])
            2'd1:    icap_rdata = {30'h0, icap_ctrl_q};
            2'd2:    icap_rdata = bitswap(icap_o);
            2'd3:    icap_rdata = icap_count_q;
            default: icap_rdata = 32'h0;
        endcase
    end

    // Read recorder
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            icap_rec_n_q <= '0;
        end else if (icap_csib_q || !icap_rdwrb_q) begin
            icap_rec_n_q <= '0;
        end else if (!icap_rec_n_q[3]) begin
            icap_rec_q[icap_rec_n_q[2:0]] <= bitswap(icap_o);
            icap_rec_n_q <= icap_rec_n_q + 4'd1;
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            icap_csib_q  <= 1'b1;
            icap_rdwrb_q <= 1'b0;
            icap_i_q     <= '0;
            icap_ctrl_q  <= 2'b10;
            icap_count_q <= '0;
        end else begin
            if (mem_valid && sel_icap && we && mem_addr[3:2] == 2'd1) icap_ctrl_q <= mem_wdata[1:0];
            if (spi_icap_we || icap_cpu_we) begin
                icap_csib_q  <= 1'b0;
                icap_rdwrb_q <= 1'b0;
                icap_i_q     <= bitswap(spi_icap_we ? spi_icap_data : mem_wdata);
                icap_count_q <= icap_count_q + 32'd1;
            end else begin
                icap_csib_q  <= icap_ctrl_q[1];
                icap_rdwrb_q <= icap_ctrl_q[0];
            end
            if (mem_valid && sel_icap && we && mem_addr[3:2] == 2'd3) icap_count_q <= '0;
        end
    end

    ICAPE2 #(
        .ICAP_WIDTH ( "X32" )
    ) icap_u (
        .CLK   ( clk          ),
        .CSIB  ( icap_csib_q  ),
        .RDWRB ( icap_rdwrb_q ),
        .I     ( icap_i_q     ),
        .O     ( icap_o       )
    );

    //////////
    // MBUS //
    //////////

    logic        axi_ack, axi_err;
    logic [31:0] axi_rdata;

    mgmt_axi #(
        .ID_WIDTH ( ID_WIDTH )
    ) axi_u (
        .clk            ( clk                         ),
        .rst_n          ( rst_n & ~ctrl_q[2]          ),
        .req            ( mem_valid && sel_mbus       ),
        .addr           ( {4'h0, mem_addr[27:0]}      ),
        .we             ( we                          ),
        .wstrb          ( mem_wstrb                   ),
        .wdata          ( mem_wdata                   ),
        .ack            ( axi_ack                     ),
        .rdata          ( axi_rdata                   ),
        .err_o          ( axi_err                     ),
        .m_axi_awid     ( m_axi_awid     ),
        .m_axi_awaddr   ( m_axi_awaddr   ),
        .m_axi_awlen    ( m_axi_awlen    ),
        .m_axi_awsize   ( m_axi_awsize   ),
        .m_axi_awburst  ( m_axi_awburst  ),
        .m_axi_awlock   ( m_axi_awlock   ),
        .m_axi_awcache  ( m_axi_awcache  ),
        .m_axi_awprot   ( m_axi_awprot   ),
        .m_axi_awqos    ( m_axi_awqos    ),
        .m_axi_awregion ( m_axi_awregion ),
        .m_axi_awvalid  ( m_axi_awvalid  ),
        .m_axi_awready  ( m_axi_awready  ),
        .m_axi_wdata    ( m_axi_wdata    ),
        .m_axi_wstrb    ( m_axi_wstrb    ),
        .m_axi_wlast    ( m_axi_wlast    ),
        .m_axi_wvalid   ( m_axi_wvalid   ),
        .m_axi_wready   ( m_axi_wready   ),
        .m_axi_bid      ( m_axi_bid      ),
        .m_axi_bresp    ( m_axi_bresp    ),
        .m_axi_bvalid   ( m_axi_bvalid   ),
        .m_axi_bready   ( m_axi_bready   ),
        .m_axi_arid     ( m_axi_arid     ),
        .m_axi_araddr   ( m_axi_araddr   ),
        .m_axi_arlen    ( m_axi_arlen    ),
        .m_axi_arsize   ( m_axi_arsize   ),
        .m_axi_arburst  ( m_axi_arburst  ),
        .m_axi_arlock   ( m_axi_arlock   ),
        .m_axi_arcache  ( m_axi_arcache  ),
        .m_axi_arprot   ( m_axi_arprot   ),
        .m_axi_arqos    ( m_axi_arqos    ),
        .m_axi_arregion ( m_axi_arregion ),
        .m_axi_arvalid  ( m_axi_arvalid  ),
        .m_axi_arready  ( m_axi_arready  ),
        .m_axi_rid      ( m_axi_rid      ),
        .m_axi_rdata    ( m_axi_rdata    ),
        .m_axi_rresp    ( m_axi_rresp    ),
        .m_axi_rlast    ( m_axi_rlast    ),
        .m_axi_rvalid   ( m_axi_rvalid   ),
        .m_axi_rready   ( m_axi_rready   )
    );

    ///////////////////
    // Bus response  //
    ///////////////////

    logic io_ack;
    always_comb begin
        io_ack = 1'b0;
        if (mem_valid && sel_io) begin
            if      (sel_spi)  io_ack = spi_ack;
            else if (sel_uart) io_ack = uart_ack;
            else               io_ack = 1'b1;     // sys, icap and unmapped IO
        end
    end

    // Unmapped regions answer at once with 0
    logic unmapped;
    assign unmapped = mem_valid && !sel_ram && !sel_io && !sel_mbus;

    assign mem_ready = ram_ready_q || io_ack || (mem_valid && sel_mbus && axi_ack) || unmapped;

    always_comb begin
        if (sel_ram)       mem_rdata = ram_rdata_q;
        else if (sel_mbus) mem_rdata = axi_rdata;
        else if (sel_spi)  mem_rdata = spi_rdata;
        else if (sel_uart) mem_rdata = uart_rdata;
        else if (sel_sys)  mem_rdata = sys_rdata;
        else if (sel_icap) mem_rdata = icap_rdata;
        else               mem_rdata = 32'h0;
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ctrl_q     <= '0;
            scratch_q  <= '0;
            cycle_q    <= '0;
            mbus_err_q <= 1'b0;
        end else begin
            cycle_q <= cycle_q + 32'd1;
            if (mem_valid && sel_sys && we) begin
                if (mem_addr[4:2] == 3'd1) ctrl_q    <= mem_wdata;
                if (mem_addr[4:2] == 3'd3) scratch_q <= mem_wdata;
                if (mem_addr[4:2] == 3'd2 && mem_wdata[8]) mbus_err_q <= 1'b0;
            end
            if (mem_valid && sel_mbus && axi_ack && axi_err) mbus_err_q <= 1'b1;
        end
    end

endmodule

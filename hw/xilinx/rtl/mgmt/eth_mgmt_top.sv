// Description: Management over the on-board Ethernet port (MGMT_LITEETH), in
//              place of mgmt_top (PicoRV32 + firmware + W5500 on Pmod JA). The
//              generated LiteEth core (hw/xilinx/liteeth/gen/liteeth_core.v:
//              MAC, ARP, IP, ICMP, UDP, Etherbone) gives the host direct bus
//              access over UDP: no CPU, no firmware. The bus behind it is
//              mgmt_top's, with mgmt_top's peripherals (system registers,
//              mgmt_uart, the ICAP, mgmt_axi), so the control ports are the
//              same and simplyv.sv wires both alike.
//
//              192.168.50.20, Etherbone on UDP 1234 (liteeth_core.yml).
//              Host: sw/host/board_eb.py.
//
//              Etherbone address map (byte addresses; mgmt_top's CPU map):
//                0x1000_0000  system registers (below)
//                0x1000_0200  UART tap (mgmt_uart.sv)
//                0x1000_0300  ICAP registers (as mgmt_top)
//                0x1000_1000  ICAP write window, to 0x1000_1FFF: every write
//                             is one word to the ICAP (Etherbone write records
//                             use incrementing addresses)
//                0x1000_2000  SINK window, to 0x1000_2FFF: every write is
//                             counted and summed (rate tests)
//                0x8000_0000  MBUS window: 0x8000_0000 + a is MBUS address a
//
//              System registers (word offsets):
//                0 ID      R   "MGEB" (0x4d474542)
//                1 CTRL    RW  [0] core hold, [1] RP decouple, [2] SoC reset,
//                              [15:8] LEDs (as mgmt_top)
//                2 STATUS  R   [7:0] status_i, [8] MBUS error (sticky, a write
//                              of 1 to bit 8 clears it)
//                3 SCRATCH RW
//                4 CYCLE   R   free-running clock cycle counter
//                5 BUILD   R   BUILD_ID
//                6 SINK_N  RW  words written into the SINK window; a write
//                              clears it and SINK_SUM
//                7 SINK_SUM R  sum (mod 2^32) of those words
//
//              The PHY is held in reset ~1.3 ms after rst_n or the RMII MMCM's
//              lock (LAN8720A: >= 100 us). Its straps give autonegotiation:
//              MDIO is not used.

module eth_mgmt_top #(
    parameter int    ID_WIDTH = 5,
    parameter logic [31:0] BUILD_ID = 32'h0,
    parameter int    UART_DIV = 5208       // clk cycles per UART bit
) (
    input  logic        clk,            // 50 MHz: the core's sys domain and this bus
    input  logic        rst_n,

    // LAN8720A RMII (eth_rmii_clk.sv makes clk_eth and drives REF_CLK)
    input  logic        clk_eth,
    input  logic        clk_eth_locked,
    output logic        eth_rstn_o,
    output logic        eth_mdc_o,
    inout  wire         eth_mdio_io,
    input  logic        eth_crsdv_i,
    input  logic [1:0]  eth_rxd_i,
    output logic        eth_txen_o,
    output logic [1:0]  eth_txd_o,

    // UART tap: the SoC's TX in, a TX towards the SoC's RX out
    input  logic        uart_tap_i,
    output logic        uart_inj_o,

    // Control and status (this clock domain)
    output logic        core_hold_o,
    output logic        soc_reset_o,
    output logic        decouple_o,
    output logic [7:0]  led_o,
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

    ////////////////////////
    // Reset and the PHY  //
    ////////////////////////

    // clk_eth_locked is asynchronous to clk
    (* ASYNC_REG = "TRUE" *) logic [1:0] locked_sync_q;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) locked_sync_q <= 2'b00;
        else        locked_sync_q <= {locked_sync_q[0], clk_eth_locked};
    end

    logic [16:0] phy_rst_cnt_q;
    logic        eth_rst;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n)                  phy_rst_cnt_q <= '0;
        else if (!locked_sync_q[1])  phy_rst_cnt_q <= '0;
        else if (!phy_rst_cnt_q[16]) phy_rst_cnt_q <= phy_rst_cnt_q + 17'd1;
    end
    assign eth_rst = !phy_rst_cnt_q[16];

    ///////////////////////////////
    // LiteEth: Etherbone master //
    ///////////////////////////////

    logic [31:0] eb_awaddr, eb_wdata, eb_araddr, eb_rdata;
    logic [3:0]  eb_wstrb;
    logic        eb_awvalid, eb_awready, eb_wvalid, eb_wready, eb_bvalid, eb_bready;
    logic        eb_arvalid, eb_arready, eb_rvalid, eb_rready;
    logic        core_rst_n;

    liteeth_core core_u (
        .sys_clock           ( clk          ),
        .sys_reset           ( eth_rst      ),
        .rmii_clocks_ref_clk ( clk_eth      ),
        .rmii_rst_n          ( core_rst_n   ),
        .rmii_mdc            ( eth_mdc_o    ),
        .rmii_mdio           ( eth_mdio_io  ),
        .rmii_crs_dv         ( eth_crsdv_i  ),
        .rmii_rx_data        ( eth_rxd_i    ),
        .rmii_tx_en          ( eth_txen_o   ),
        .rmii_tx_data        ( eth_txd_o    ),
        .mmap_awaddr  ( eb_awaddr  ), .mmap_awprot (), .mmap_awvalid ( eb_awvalid ), .mmap_awready ( eb_awready ),
        .mmap_wdata   ( eb_wdata   ), .mmap_wstrb ( eb_wstrb ), .mmap_wvalid ( eb_wvalid ), .mmap_wready ( eb_wready ),
        .mmap_bresp   ( 2'b00      ), .mmap_bvalid ( eb_bvalid ), .mmap_bready ( eb_bready ),
        .mmap_araddr  ( eb_araddr  ), .mmap_arprot (), .mmap_arvalid ( eb_arvalid ), .mmap_arready ( eb_arready ),
        .mmap_rdata   ( eb_rdata   ), .mmap_rresp ( 2'b00 ), .mmap_rvalid ( eb_rvalid ), .mmap_rready ( eb_rready )
    );

    assign eth_rstn_o = core_rst_n && !eth_rst;

    // AXI-Lite (one access at a time from Etherbone) to a request held until
    // ack, as the PicoRV32's bus in mgmt_top: the peripherals below are the
    // same. Etherbone has no error path: an MBUS error sets STATUS[8].
    logic        mem_valid, mem_ready;
    logic [31:0] mem_addr, mem_wdata, mem_rdata;
    logic [3:0]  mem_wstrb;
    logic        aw_q, w_q;

    assign eb_awready = !aw_q && !mem_valid;
    assign eb_wready  = !w_q  && !mem_valid;
    // The core's Wishbone2AXILite issues one access at a time, never a read
    // next to a write (and ready may not depend on the other channel's valid:
    // its valids are combinational in its FSM)
    assign eb_arready = !mem_valid && !aw_q && !w_q && !eb_bvalid && !eb_rvalid;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            aw_q <= 1'b0; w_q <= 1'b0; mem_valid <= 1'b0;
            eb_bvalid <= 1'b0; eb_rvalid <= 1'b0;
            mem_addr <= '0; mem_wdata <= '0; mem_wstrb <= '0; eb_rdata <= '0;
        end else begin
            if (eb_awvalid && eb_awready) begin aw_q <= 1'b1; mem_addr <= eb_awaddr; end
            if (eb_wvalid && eb_wready)   begin w_q <= 1'b1; mem_wdata <= eb_wdata; mem_wstrb <= eb_wstrb; end
            if (aw_q && w_q && !mem_valid && !eb_bvalid) begin
                aw_q <= 1'b0; w_q <= 1'b0; mem_valid <= 1'b1;
            end
            if (eb_arvalid && eb_arready) begin
                mem_addr <= eb_araddr; mem_wstrb <= 4'b0; mem_valid <= 1'b1;
            end
            if (mem_valid && mem_ready) begin
                mem_valid <= 1'b0;
                if (mem_wstrb != 4'b0) eb_bvalid <= 1'b1;
                else begin eb_rvalid <= 1'b1; eb_rdata <= mem_rdata; end
            end
            if (eb_bvalid && eb_bready) eb_bvalid <= 1'b0;
            if (eb_rvalid && eb_rready) eb_rvalid <= 1'b0;
        end
    end

    // Decode
    logic sel_io, sel_mbus;
    logic sel_sys, sel_uart, sel_icap, sel_icapwin, sel_sink;
    assign sel_io      = mem_addr[31:28] == 4'h1;
    assign sel_mbus    = mem_addr[31:28] == 4'h8;
    assign sel_sys     = sel_io && mem_addr[15:8] == 8'h00;
    assign sel_uart    = sel_io && mem_addr[15:8] == 8'h02;
    assign sel_icap    = sel_io && mem_addr[15:8] == 8'h03;
    assign sel_icapwin = sel_io && mem_addr[15:12] == 4'h1;
    assign sel_sink    = sel_io && mem_addr[15:12] == 4'h2;

    logic we;
    assign we = mem_wstrb != 4'b0;

    //////////////////////
    // System registers //
    //////////////////////

    logic [31:0] ctrl_q, scratch_q, cycle_q, sink_n_q, sink_sum_q;
    logic        mbus_err_q;
    logic [31:0] sys_rdata;

    always_comb begin
        unique case (mem_addr[4:2])
            3'd0:    sys_rdata = 32'h4d47_4542;
            3'd1:    sys_rdata = ctrl_q;
            3'd2:    sys_rdata = {23'h0, mbus_err_q, status_i};
            3'd3:    sys_rdata = scratch_q;
            3'd4:    sys_rdata = cycle_q;
            3'd5:    sys_rdata = BUILD_ID;
            3'd6:    sys_rdata = sink_n_q;
            default: sys_rdata = sink_sum_q;
        endcase
    end

    assign core_hold_o = ctrl_q[0];
    assign soc_reset_o = ctrl_q[2];
    assign decouple_o  = ctrl_q[1];
    assign led_o       = ctrl_q[15:8];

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
    logic        icap_we;
    logic [31:0] icap_rdata;
    logic [31:0] icap_rec_q [8];
    logic [3:0]  icap_rec_n_q;

    assign icap_we = mem_valid && we && (sel_icapwin || (sel_icap && mem_addr[5:2] == 4'd0));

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
            if (mem_valid && sel_icap && we && mem_addr[5:2] == 4'd1) icap_ctrl_q <= mem_wdata[1:0];
            if (icap_we) begin
                icap_csib_q  <= 1'b0;
                icap_rdwrb_q <= 1'b0;
                icap_i_q     <= bitswap(mem_wdata);
                icap_count_q <= icap_count_q + 32'd1;
            end else begin
                icap_csib_q  <= icap_ctrl_q[1];
                icap_rdwrb_q <= icap_ctrl_q[0];
            end
            if (mem_valid && sel_icap && we && mem_addr[5:2] == 4'd3) icap_count_q <= '0;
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

    // sys, ICAP, the windows and unmapped addresses answer at once (reads of
    // the windows and of unmapped addresses give 0)
    assign mem_ready = mem_valid && (sel_uart ? uart_ack : sel_mbus ? axi_ack : 1'b1);

    always_comb begin
        if (sel_mbus)                    mem_rdata = axi_rdata;
        else if (sel_uart)               mem_rdata = uart_rdata;
        else if (sel_sys)                mem_rdata = sys_rdata;
        else if (sel_icap)               mem_rdata = icap_rdata;
        else                             mem_rdata = 32'h0;
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ctrl_q     <= '0;
            scratch_q  <= '0;
            cycle_q    <= '0;
            mbus_err_q <= 1'b0;
            sink_n_q   <= '0;
            sink_sum_q <= '0;
        end else begin
            cycle_q <= cycle_q + 32'd1;
            if (mem_valid && sel_sys && we) begin
                if (mem_addr[4:2] == 3'd1) ctrl_q    <= mem_wdata;
                if (mem_addr[4:2] == 3'd3) scratch_q <= mem_wdata;
                if (mem_addr[4:2] == 3'd2 && mem_wdata[8]) mbus_err_q <= 1'b0;
                if (mem_addr[4:2] == 3'd6) begin sink_n_q <= '0; sink_sum_q <= '0; end
            end
            if (mem_valid && sel_sink && we) begin
                sink_n_q   <= sink_n_q + 32'd1;
                sink_sum_q <= sink_sum_q + mem_wdata;
            end
            if (mem_valid && sel_mbus && axi_ack && axi_err) mbus_err_q <= 1'b1;
        end
    end

endmodule

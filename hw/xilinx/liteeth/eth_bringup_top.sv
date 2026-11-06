// Description: LiteEth Etherbone bring-up on the Nexys A7's own Ethernet port
//              (LAN8720 RMII PHY), without the SoC: the generated LiteEth core
//              (gen/liteeth_core.v: MAC, ARP, IP, ICMP, UDP, Etherbone) and its
//              AXI-Lite master on a small register block (eth_bringup_regs.sv).
//              No CPU, no firmware. 192.168.50.20, Etherbone on UDP 1234.
//
//              Clocks: one MMCM, 100 MHz -> VCO 1 GHz -> three 50 MHz outputs:
//                clk_sys   the core's sys domain and the registers
//                clk_ref   forwarded to ETH_REFCLK through an ODDR (the FPGA
//                          drives the PHY's 50 MHz reference)
//                clk_eth   the core's RMII domain (rmii_clocks_ref_clk), shifted
//                          by ETH_PHASE degrees so the RMII I/O meets the PHY's
//                          timing against the forwarded clock (eth_bringup.xdc)
//
//              The PHY sits in reset for ~1.3 ms after lock or CPU_RESETN (the
//              LAN8720 wants >= 100 us; the core's own pulse is 5 us). Its
//              straps give autonegotiation, so MDIO is not used: MDC idles low
//              and MDIO is released by the core.
//
//              LEDs: LD7-LD0 the LED register, LD13 receive activity (CRS_DV),
//              LD14 bus activity (Etherbone accesses), LD15 heartbeat.

module eth_bringup_top #(
    parameter real ETH_PHASE = 54.0
) (
    input  logic        clk100_i,       // E3
    input  logic        cpu_resetn_i,   // C12
    output logic [15:0] led_o,

    output logic        eth_refclk_o,   // D5
    output logic        eth_rstn_o,     // B3
    output logic        eth_mdc_o,      // C9
    inout  wire         eth_mdio_io,    // A9
    input  logic        eth_crsdv_i,    // D9
    input  logic [1:0]  eth_rxd_i,      // C11 D10
    output logic        eth_txen_o,     // B9
    output logic [1:0]  eth_txd_o       // A10 A8
);

    // Clocks
    logic clk_fb, clk_sys_mmcm, clk_ref_mmcm, clk_eth_mmcm, locked;
    logic clk_sys, clk_ref, clk_eth;

    MMCME2_BASE #(
        .CLKIN1_PERIOD    ( 10.0      ),
        .CLKFBOUT_MULT_F  ( 10.0      ),
        .DIVCLK_DIVIDE    ( 1         ),
        .CLKOUT0_DIVIDE_F ( 20.0      ),
        .CLKOUT1_DIVIDE   ( 20        ),
        .CLKOUT2_DIVIDE   ( 20        ),
        .CLKOUT2_PHASE    ( ETH_PHASE )
    ) mmcm_u (
        .CLKIN1   ( clk100_i     ),
        .CLKFBIN  ( clk_fb       ),
        .CLKFBOUT ( clk_fb       ),
        .CLKOUT0  ( clk_sys_mmcm ),
        .CLKOUT1  ( clk_ref_mmcm ),
        .CLKOUT2  ( clk_eth_mmcm ),
        .LOCKED   ( locked       ),
        .PWRDWN   ( 1'b0         ),
        .RST      ( 1'b0         ),
        .CLKFBOUTB(), .CLKOUT0B(), .CLKOUT1B(), .CLKOUT2B(),
        .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6()
    );

    BUFG bufg_sys_u (.I (clk_sys_mmcm), .O (clk_sys));
    BUFG bufg_ref_u (.I (clk_ref_mmcm), .O (clk_ref));
    BUFG bufg_eth_u (.I (clk_eth_mmcm), .O (clk_eth));

    ODDR #(
        .DDR_CLK_EDGE ( "SAME_EDGE" ),
        .SRTYPE       ( "SYNC"      )
    ) oddr_refclk_u (
        .C  ( clk_ref      ),
        .CE ( 1'b1         ),
        .D1 ( 1'b1         ),
        .D2 ( 1'b0         ),
        .R  ( 1'b0         ),
        .S  ( 1'b0         ),
        .Q  ( eth_refclk_o )
    );

    // Reset: MMCM lock and CPU_RESETN, synchronised to clk_sys, then the PHY
    // reset counter; the core leaves reset with the PHY
    logic        rst_n;
    (* ASYNC_REG = "TRUE" *) logic [1:0] rst_sync_q;
    always_ff @(posedge clk_sys or negedge rst_n) begin
        if (!rst_n) rst_sync_q <= 2'b00;
        else        rst_sync_q <= {rst_sync_q[0], 1'b1};
    end
    assign rst_n = locked && cpu_resetn_i;

    logic [16:0] phy_rst_cnt_q;
    logic        rst;
    always_ff @(posedge clk_sys) begin
        if (!rst_sync_q[1])        phy_rst_cnt_q <= '0;
        else if (!phy_rst_cnt_q[16]) phy_rst_cnt_q <= phy_rst_cnt_q + 1;
    end
    assign rst = !phy_rst_cnt_q[16];

    // LiteEth core
    logic [31:0] awaddr, wdata, araddr, rdata;
    logic [3:0]  wstrb;
    logic [1:0]  bresp, rresp;
    logic        awvalid, awready, wvalid, wready, bvalid, bready;
    logic        arvalid, arready, rvalid, rready;
    logic        core_rst_n;

    liteeth_core core_u (
        .sys_clock           ( clk_sys      ),
        .sys_reset           ( rst          ),
        .rmii_clocks_ref_clk ( clk_eth      ),
        .rmii_rst_n          ( core_rst_n   ),
        .rmii_mdc            ( eth_mdc_o    ),
        .rmii_mdio           ( eth_mdio_io  ),
        .rmii_crs_dv         ( eth_crsdv_i  ),
        .rmii_rx_data        ( eth_rxd_i    ),
        .rmii_tx_en          ( eth_txen_o   ),
        .rmii_tx_data        ( eth_txd_o    ),
        .mmap_awaddr  ( awaddr  ), .mmap_awprot (), .mmap_awvalid ( awvalid ), .mmap_awready ( awready ),
        .mmap_wdata   ( wdata   ), .mmap_wstrb  ( wstrb ), .mmap_wvalid ( wvalid ), .mmap_wready ( wready ),
        .mmap_bresp   ( bresp   ), .mmap_bvalid ( bvalid ), .mmap_bready ( bready ),
        .mmap_araddr  ( araddr  ), .mmap_arprot (), .mmap_arvalid ( arvalid ), .mmap_arready ( arready ),
        .mmap_rdata   ( rdata   ), .mmap_rresp  ( rresp ), .mmap_rvalid ( rvalid ), .mmap_rready ( rready )
    );

    assign eth_rstn_o = core_rst_n && !rst;

    // Registers
    logic [7:0] led_reg;
    logic       access;

    eth_bringup_regs regs_u (
        .clk     ( clk_sys ),
        .rst     ( rst     ),
        .awaddr, .awvalid, .awready, .wdata, .wstrb, .wvalid, .wready,
        .bresp, .bvalid, .bready, .araddr, .arvalid, .arready,
        .rdata, .rresp, .rvalid, .rready,
        .led_o    ( led_reg ),
        .access_o ( access  )
    );

    // LEDs: activity stretched to ~40 ms, heartbeat ~1.5 Hz
    (* ASYNC_REG = "TRUE" *) logic [1:0] crsdv_sync_q;
    logic [20:0] rx_led_q, bus_led_q;
    logic [24:0] beat_q;
    always_ff @(posedge clk_sys) begin
        crsdv_sync_q <= {crsdv_sync_q[0], eth_crsdv_i};
        beat_q       <= beat_q + 1;
        rx_led_q     <= crsdv_sync_q[1] ? '1 : rx_led_q  - (rx_led_q  != 0);
        bus_led_q    <= access          ? '1 : bus_led_q - (bus_led_q != 0);
    end

    assign led_o = {beat_q[24], bus_led_q != 0, rx_led_q != 0, 5'b0, led_reg};

endmodule

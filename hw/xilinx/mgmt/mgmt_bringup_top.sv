// Description: Bring-up design for the management controller (step 16),
//              without the SoC: the controller with the console firmware
//              (its log on the USB-UART at 115200), the W5500 on Pmod JA, the
//              ICAP, and a 1 KB scratch memory in place of MBUS. It builds in
//              minutes, for the link and SPI-timing work before the full DFX
//              build.
//
//              Pin probe: all eight JA pins are tri-state I/Os. CTRL[31:16]
//              (aux) picks which pin is SCLK, MOSI, CS and MISO when aux[12]
//              is set (pins 0-7 = JA1-4, JA7-10; [2:0] SCLK, [5:3] MOSI,
//              [8:6] CS, [11:9] MISO); otherwise the wiring the probe found
//              (JA1 SCLK, JA2 CS, JA3 MOSI, JA4 MISO). aux[13] releases
//              every pin.
//              STATUS[7:0] reads the eight pins.

module mgmt_bringup_top #(
    parameter string FW_HEX = ""
) (
    input  logic clk100_i,      // E3
    input  logic uart_rx_i,     // C4, from the host
    output logic uart_tx_o,     // D4, to the host
    inout  wire  [7:0] ja_io,   // JA1-4 (C17 D18 E18 G17), JA7-10 (D17 E17 F18 G18)
    output logic [7:0] led_o
);

    // 100 MHz -> VCO 1 GHz -> 50 MHz
    logic clk_fb, clk50_mmcm, clk50, locked;

    MMCME2_BASE #(
        .CLKIN1_PERIOD    ( 10.0 ),
        .CLKFBOUT_MULT_F  ( 10.0 ),
        .DIVCLK_DIVIDE    ( 1    ),
        .CLKOUT0_DIVIDE_F ( 20.0 )
    ) mmcm_u (
        .CLKIN1   ( clk100_i   ),
        .CLKFBIN  ( clk_fb     ),
        .CLKFBOUT ( clk_fb     ),
        .CLKOUT0  ( clk50_mmcm ),
        .LOCKED   ( locked     ),
        .PWRDWN   ( 1'b0       ),
        .RST      ( 1'b0       ),
        .CLKFBOUTB(), .CLKOUT0B(), .CLKOUT1(), .CLKOUT1B(), .CLKOUT2(), .CLKOUT2B(),
        .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6()
    );

    BUFG bufg_u (.I (clk50_mmcm), .O (clk50));

    (* ASYNC_REG = "TRUE" *) logic [1:0] rst_sync_q;
    always_ff @(posedge clk50 or negedge locked) begin
        if (!locked) rst_sync_q <= 2'b00;
        else         rst_sync_q <= {rst_sync_q[0], 1'b1};
    end

    // AXI between the controller and the scratch memory
    logic [4:0]  awid, arid;
    logic [31:0] awaddr, wdata, araddr;
    logic [3:0]  wstrb;
    logic        awvalid, wvalid, bready, arvalid, rready;
    logic        awready, wready, bvalid, arready, rvalid;
    logic [1:0]  bresp, rresp;
    logic [31:0] rdata;

    logic [7:0]  ctrl_led;
    logic [15:0] aux;
    logic        core_hold, decouple;
    logic        sclk, mosi, cs_n, miso;

    // Pin probe
    logic [2:0] sel_sclk, sel_mosi, sel_cs, sel_miso;
    assign sel_sclk = aux[12] ? aux[2:0]  : 3'd0;
    assign sel_mosi = aux[12] ? aux[5:3]  : 3'd2;
    assign sel_cs   = aux[12] ? aux[8:6]  : 3'd1;
    assign sel_miso = aux[12] ? aux[11:9] : 3'd3;

    // The muxed pins are registered (in the IOBs), so SCLK cannot glitch when
    // MOSI or CS change in the same cycle; this delays them one cycle together
    for (genvar i = 0; i < 8; i++) begin : gen_ja
        (* IOB = "TRUE" *) logic drive_q, val_q;
        always_ff @(posedge clk50) begin
            drive_q <= !aux[13] && (i == sel_sclk || i == sel_mosi || i == sel_cs);
            val_q   <= i == sel_sclk ? sclk : i == sel_mosi ? mosi : cs_n;
        end
        assign ja_io[i] = drive_q ? val_q : 1'bz;
    end
    (* IOB = "TRUE" *) logic [7:0] ja_in_q;
    always_ff @(posedge clk50) ja_in_q <= ja_io;
    assign miso = ja_in_q[sel_miso];

    mgmt_top #(
        .FW_HEX   ( FW_HEX ),
        .UART_DIV ( 434    ),     // 115200
        .BUILD_ID ( 32'hB0_0001 )
    ) mgmt_u (
        .clk         ( clk50          ),
        .rst_n       ( rst_sync_q[1]  ),
        .spi_sclk_o  ( sclk           ),
        .spi_mosi_o  ( mosi           ),
        .spi_cs_n_o  ( cs_n           ),
        .spi_miso_i  ( miso           ),
        .uart_tap_i  ( uart_rx_i      ),
        .uart_inj_o  ( uart_tx_o      ),
        .core_hold_o ( core_hold      ),
        .soc_reset_o (                ),
        .decouple_o  ( decouple       ),
        .led_o       ( ctrl_led       ),
        .aux_o       ( aux            ),
        .status_i    ( ja_in_q        ),
        .m_axi_awid (awid), .m_axi_awaddr (awaddr), .m_axi_awlen (), .m_axi_awsize (),
        .m_axi_awburst (), .m_axi_awlock (), .m_axi_awcache (), .m_axi_awprot (),
        .m_axi_awqos (), .m_axi_awregion (), .m_axi_awvalid (awvalid), .m_axi_awready (awready),
        .m_axi_wdata (wdata), .m_axi_wstrb (wstrb), .m_axi_wlast (), .m_axi_wvalid (wvalid),
        .m_axi_wready (wready), .m_axi_bid (5'd0), .m_axi_bresp (bresp), .m_axi_bvalid (bvalid),
        .m_axi_bready (bready), .m_axi_arid (arid), .m_axi_araddr (araddr), .m_axi_arlen (),
        .m_axi_arsize (), .m_axi_arburst (), .m_axi_arlock (), .m_axi_arcache (), .m_axi_arprot (),
        .m_axi_arqos (), .m_axi_arregion (), .m_axi_arvalid (arvalid), .m_axi_arready (arready),
        .m_axi_rid (5'd0), .m_axi_rdata (rdata), .m_axi_rresp (rresp), .m_axi_rlast (1'b1),
        .m_axi_rvalid (rvalid), .m_axi_rready (rready)
    );

    // Scratch memory: 256 words at MBUS 0x0; anything above answers SLVERR
    logic [31:0] scratch [256];
    logic        aw_q, w_q;
    logic [31:0] awaddr_q, wdata_q;
    logic [3:0]  wstrb_q;

    assign awready = !aw_q;
    assign wready  = !w_q;
    assign arready = !rvalid;

    always_ff @(posedge clk50) begin
        if (!rst_sync_q[1]) begin
            aw_q <= 1'b0; w_q <= 1'b0; bvalid <= 1'b0; rvalid <= 1'b0;
        end else begin
            if (awvalid && awready) begin aw_q <= 1'b1; awaddr_q <= awaddr; end
            if (wvalid && wready)   begin w_q <= 1'b1; wdata_q <= wdata; wstrb_q <= wstrb; end
            if (aw_q && w_q && !bvalid) begin
                if (awaddr_q < 32'h400)
                    for (int i = 0; i < 4; i++)
                        if (wstrb_q[i]) scratch[awaddr_q[9:2]][8*i +: 8] <= wdata_q[8*i +: 8];
                bresp  <= awaddr_q < 32'h400 ? 2'b00 : 2'b10;
                bvalid <= 1'b1;
                aw_q   <= 1'b0;
                w_q    <= 1'b0;
            end
            if (bvalid && bready) bvalid <= 1'b0;
            if (arvalid && arready) begin
                rdata  <= scratch[araddr[9:2]];
                rresp  <= araddr < 32'h400 ? 2'b00 : 2'b10;
                rvalid <= 1'b1;
            end
            if (rvalid && rready) rvalid <= 1'b0;
        end
    end

    // LEDs: firmware-controlled bits, decouple and core hold on the top two
    assign led_o = {decouple, core_hold, ctrl_led[5:0]};

endmodule

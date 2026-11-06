// Description: Clocks of the on-board LAN8720A RMII PHY (MGMT_LITEETH): an
//              MMCM from the SoC's 50 MHz makes
//                clk_ref  forwarded to ETH_REFCLK through an ODDR (the FPGA
//                         drives the PHY's 50 MHz reference)
//                clk_eth  the LiteEth core's RMII domain, ETH_PHASE degrees
//                         behind clk_ref, so the RMII I/O meets the PHY's
//                         timing against the forwarded clock
//              Values from the bring-up design (hw/xilinx/liteeth): 54 deg is
//              the middle of the window, input hold and output hold ~0.9 ns.

module eth_rmii_clk #(
    parameter real ETH_PHASE = 54.0
) (
    input  logic clk50_i,       // BUFG'd 50 MHz
    output logic clk_eth_o,
    output logic locked_o,
    output logic eth_refclk_o   // pin D5
);

    logic clk_fb, clk_ref_mmcm, clk_eth_mmcm, clk_ref;

    MMCME2_BASE #(
        .CLKIN1_PERIOD    ( 20.0      ),
        .CLKFBOUT_MULT_F  ( 20.0      ),    // VCO 1 GHz
        .DIVCLK_DIVIDE    ( 1         ),
        .CLKOUT0_DIVIDE_F ( 20.0      ),
        .CLKOUT1_DIVIDE   ( 20        ),
        .CLKOUT1_PHASE    ( ETH_PHASE )
    ) mmcm_u (
        .CLKIN1   ( clk50_i      ),
        .CLKFBIN  ( clk_fb       ),
        .CLKFBOUT ( clk_fb       ),
        .CLKOUT0  ( clk_ref_mmcm ),
        .CLKOUT1  ( clk_eth_mmcm ),
        .LOCKED   ( locked_o     ),
        .PWRDWN   ( 1'b0         ),
        .RST      ( 1'b0         ),
        .CLKFBOUTB(), .CLKOUT0B(), .CLKOUT1B(), .CLKOUT2(), .CLKOUT2B(),
        .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6()
    );

    BUFG bufg_ref_u (.I (clk_ref_mmcm), .O (clk_ref));
    BUFG bufg_eth_u (.I (clk_eth_mmcm), .O (clk_eth_o));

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

endmodule

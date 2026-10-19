// Author: Vincenzo Maisto <vincenzo.maisto2@unina.it>
// Author: Stefano Mercogliano <stefano.mercogliano@unina.it>
// Author: Manuel Maddaluno <manuel.maddaluno@unina.it>
// Author: Zaira Abdel Majid <z.abdelmajid@studenti.unina.it>
// Author: Valerio Di Domenico <valer.didomenico@studenti.unina.it>
// Description: FPGA-ready top-level soft-SoC module for both hpc and embedded profiles.

// System architecture:
//
//                                                     __________                     __________
//                                                    |          |                   |          |
//                                                    |          |------------------>|  BRAM_0  |
//                                                    |          |                   |__________|
//                                                    |          |                    __________
//                                                    |          |                   |          |
//                                                    |          |------------------>|  BRAM_1  |
//                                                    |          |                   |__________|
//                                                    |          |                    ____________
//                                                    |          |                   |            |
//                                                    |          |------------------>|  DDR4CH_1  |
//                                                    |   Main   |                   |____________|
//                                                    |   Bus    |                    __________________
//                                                    |  (MBUS)  |                   |                  |
//                                                    |          |------------------>| High-performance |
//                                                    |          |                   |       bus        |<------\
//                                                    |          |<------------------|     (HBUS)       |       |
//                                                    |          |                   |__________________|       |
//                                                    |          |                    ______________            |
//                                                    |          |                   |              |-----------/
//                                                    |          |------------------>|  HLS CONV2D  |
//   ____________                                     |          |                   |______________|-----------\
//  |            |                                    |          |                    ____________              |
//  | sys_master |----------------------------------->|          |------------------>|            |             |
//  |____________|                                    |          |                   |    CDMA    |             v
//                         _____________              |          |<------------------|____________|-------------\
//                        |             | instr       |          |                    ________________          |
//                        |             |------------>|          |                   |                |         v
//                        |             | data        |          |------------------>| Peripheral bus |---------\
//                        |  rv_socket  |------------>|          |                   |     (PBUS)     |         |
//                        |             | dbg_master  |          |                   |________________|         | peripheral
//   _________            |             |------------>|          |                    ________________          | interrupts
//  |         |           |             | dbg_slave   |          |                   |                |<--------/
//  |   vio   |---------->|             |<------------|          |------------------>|      PLIC      |
//  |_________|           |_____________|             |          |                   |________________|--------\
//                             ^      ^               |          |                    ________________         |
//                             |      |               |          |                   |                |        |
//                             |      |               |          |------------------>|      CLINT     |----\   |
//                             |      |               |          |                   |________________|    |   |
//                             |      |               |__________|                                         |   |
//                             |      \____________________________________________________________________/   |
//                             |                      Timer/IPI interrupt                                      |
//                             \_______________________________________________________________________________/
//                                                 Ext (platform) interrupt

/////////////////////
// Import packages //
/////////////////////

import simplyv_pkg::*;

////////////////////
// Import headers //
////////////////////

`include "simplyv_axi.svh"

`ifdef HPC
    `include "simplyv_pcie.svh"
    `include "simplyv_ddr4.svh"
`endif

///////////////////////
// Module definition //
///////////////////////

module simplyv (

    `ifdef EMBEDDED
        // Clock and reset
        input logic sys_clock_i,
        input logic sys_reset_i,

        // UART interface
        input  logic                        uart_rx_i,
        output logic                        uart_tx_o,

        // GPIOs
        input  logic [GPIO_IN_WIDTH  -1 : 0]  gpio_in_i,
        output logic [GPIO_OUT_WIDTH -1 : 0]  gpio_out_o
        `ifdef MGMT_ETH
        ,
        // W5500 on Pmod JA (management controller, step 16)
        input  logic                        ja_miso_i,
        output logic                        ja_mosi_o,
        output logic                        ja_cs_n_o,
        output logic                        ja_sclk_o
        `endif
        `ifdef SENS_JB
        ,
        // Sensor on Pmod JB (the core's Quad SPI, step 19; or the sensor DMA, step 17)
        output logic                        jb_cs_n_o,
        output logic                        jb_mosi_o,
        input  logic                        jb_miso_i,
        output logic                        jb_sclk_o,
        input  logic                        jb_drdy_i
        `endif
    `elsif HPC
        // DDR4 Channel 0 differential clock
        input logic clk_300mhz_0_p_i,
        input logic clk_300mhz_0_n_i,
        // DDR4 Channel 0 interface
        `DEFINE_DDR4_PORTS(0),

        // DDR4 Channel 1 differential clock
        input logic clk_300mhz_1_p_i,
        input logic clk_300mhz_1_n_i,
        // DDR4 Channel 1 interface
        `DEFINE_DDR4_PORTS(1),

        // // DDR4 Channel 2 differential clock
        // input logic clk_300mhz_2_p_i,
        // input logic clk_300mhz_2_n_i,
        // // DDR4 Channel 2 interface
        // `DEFINE_DDR4_PORTS(2),

        // PCIe clock and reset
        input logic pcie_refclk_p_i,
        input logic pcie_refclk_n_i,
        input logic pcie_resetn_i,

        // PCIe interface
        `DEFINE_PCIE_PORTS
    `endif

);

    /////////////////////
    // Local variables //
    /////////////////////
    localparam logic [MBUS_DATA_WIDTH-1 : 0] RV_SOCKET_BOOT_ADDRESS = 0;
    localparam int unsigned                  RV_SOCKET_NUM_CPU = 1;

    ///////////////////
    // Local Signals //
    ///////////////////

    // CLOCKS
    // MBUS_clk is the main clock
    logic MBUS_clk;
    logic clk_MBUS_10MHz;
    logic clk_MBUS_20MHz;
    logic clk_MBUS_50MHz;
    logic clk_MBUS_100MHz;
    logic clk_MBUS_250MHz;      // HPC ONLY
    // DDR4CH_x
    logic clk_DDR4CH_0_300MHz, clk_DDR4CH_1_300MHz;
    // Clint real-time clock
    logic clint_rtc;

    // RESETS
    logic MBUS_rstn;
    logic rstn_MBUS_10MHz;
    logic rstn_MBUS_20MHz;
    logic rstn_MBUS_50MHz;
    logic rstn_MBUS_100MHz;
    logic rstn_MBUS_250MHz;     // HPC ONLY
    // DDR4CH_x
    logic rstn_DDR4CH_0_300MHz, rstn_DDR4CH_1_300MHz;

    // VIO Signals
    logic vio_resetn;
    logic nn_decouple;    // decouples the NN co-processor's RP (make coproc_decouple)

    // Core (and co-processor) reset: the VIO's, or the management controller
    // holding the core while it loads a program. RP decouple: the VIO's, or
    // the management controller's around an ICAP load. (MBUS clock domain)
    logic mgmt_core_hold;
    logic mgmt_decouple;
    logic mgmt_soc_reset;     // whole SoC but the controller (50 MHz domain)
    logic core_resetn;
    logic nn_decouple_any;
    logic nn_decoupled;
    // The hold first quiesces the core (rv_socket), then resets it
    logic core_quiesced;
    assign core_resetn     = vio_resetn & ~(mgmt_core_hold & core_quiesced);
    assign nn_decouple_any = nn_decouple | mgmt_decouple;
    logic mgmt_uart_inj;  // the controller's TX towards the SoC's UART RX (idle 1)

    // NN co-processor (APU of the core)
    logic        coproc_req;
    logic        coproc_gnt;
    logic [31:0] coproc_operand_a;
    logic [31:0] coproc_operand_b;
    logic [ 5:0] coproc_op;
    logic        coproc_rvalid;
    logic [31:0] coproc_result;
    logic        coproc_busy;

    // NNMEM port B (NN co-processor side)
    logic        nnmem_b_en;
    logic [ 3:0] nnmem_b_we;
    logic [12:0] nnmem_b_addr;
    logic [31:0] nnmem_b_wdata;
    logic [31:0] nnmem_b_rdata;

    // Socket interrupts
    logic [31:0] rv_socket_interrupt_line;

    // Peripheral bus interrupts
    logic [PBUS_NUM_INTERRUPTS-1:0] pbus_int_line;

    // Platform-Level Interrupt Controller (PLIC)
    logic [31:0] plic_int_lines;
    logic plic_int_irq_o;
    logic irq_hls_to_plic;
    logic irq_cdma_to_plic;
    logic irq_sdma;           // sensor DMA: a window is ready (embedded)
    // Core Local Interrutpt Controller
    logic [RV_SOCKET_NUM_CPU -1 : 0] clint_ipi;
    logic [RV_SOCKET_NUM_CPU -1 : 0] clint_timer_irq;

    /////////////////////////////////////////
    // Buses declaration and concatenation //
    /////////////////////////////////////////
    `include "generated/interconnects/mbus_interconnect.svinc"

    ///////////////////////
    // Clock assignments //
    ///////////////////////
    `include "generated/clk_assignments/mbus_clk_assignments.svinc"

    ///////////////////////
    // Local assignments //
    ///////////////////////

    /////////////
    // Modules //
    /////////////

    // Virtual I/O
    xlnx_vio vio_inst (
      .clk        ( MBUS_clk        ),
      .probe_out0 ( vio_resetn      ),
      .probe_out1 ( nn_decouple     ),
      .probe_in0  (                 )
    );

    // MBUS Axi Crossbar
    xlnx_mbus_crossbar mbus_xbar_u (
        .aclk           ( MBUS_clk                  ), // input
        .aresetn        ( MBUS_rstn                 ), // input
        .s_axi_awid     ( MBUS_masters_axi_awid     ), // input
        .s_axi_awaddr   ( MBUS_masters_axi_awaddr   ), // input
        .s_axi_awlen    ( MBUS_masters_axi_awlen    ), // input
        .s_axi_awsize   ( MBUS_masters_axi_awsize   ), // input
        .s_axi_awburst  ( MBUS_masters_axi_awburst  ), // input
        .s_axi_awlock   ( MBUS_masters_axi_awlock   ), // input
        .s_axi_awcache  ( MBUS_masters_axi_awcache  ), // input
        .s_axi_awprot   ( MBUS_masters_axi_awprot   ), // input
        .s_axi_awqos    ( MBUS_masters_axi_awqos    ), // input
        .s_axi_awvalid  ( MBUS_masters_axi_awvalid  ), // input
        .s_axi_awready  ( MBUS_masters_axi_awready  ), // output
        .s_axi_wdata    ( MBUS_masters_axi_wdata    ), // input
        .s_axi_wstrb    ( MBUS_masters_axi_wstrb    ), // input
        .s_axi_wlast    ( MBUS_masters_axi_wlast    ), // input
        .s_axi_wvalid   ( MBUS_masters_axi_wvalid   ), // input
        .s_axi_wready   ( MBUS_masters_axi_wready   ), // output
        .s_axi_bid      ( MBUS_masters_axi_bid      ), // output
        .s_axi_bresp    ( MBUS_masters_axi_bresp    ), // output
        .s_axi_bvalid   ( MBUS_masters_axi_bvalid   ), // output
        .s_axi_bready   ( MBUS_masters_axi_bready   ), // input
        .s_axi_arid     ( MBUS_masters_axi_arid     ), // output
        .s_axi_araddr   ( MBUS_masters_axi_araddr   ), // input
        .s_axi_arlen    ( MBUS_masters_axi_arlen    ), // input
        .s_axi_arsize   ( MBUS_masters_axi_arsize   ), // input
        .s_axi_arburst  ( MBUS_masters_axi_arburst  ), // input
        .s_axi_arlock   ( MBUS_masters_axi_arlock   ), // input
        .s_axi_arcache  ( MBUS_masters_axi_arcache  ), // input
        .s_axi_arprot   ( MBUS_masters_axi_arprot   ), // input
        .s_axi_arqos    ( MBUS_masters_axi_arqos    ), // input
        .s_axi_arvalid  ( MBUS_masters_axi_arvalid  ), // input
        .s_axi_arready  ( MBUS_masters_axi_arready  ), // output
        .s_axi_rid      ( MBUS_masters_axi_rid      ), // output
        .s_axi_rdata    ( MBUS_masters_axi_rdata    ), // output
        .s_axi_rresp    ( MBUS_masters_axi_rresp    ), // output
        .s_axi_rlast    ( MBUS_masters_axi_rlast    ), // output
        .s_axi_rvalid   ( MBUS_masters_axi_rvalid   ), // output
        .s_axi_rready   ( MBUS_masters_axi_rready   ), // input
        .m_axi_awid     ( MBUS_slaves_axi_awid      ), // output
        .m_axi_awaddr   ( MBUS_slaves_axi_awaddr    ), // output
        .m_axi_awlen    ( MBUS_slaves_axi_awlen     ), // output
        .m_axi_awsize   ( MBUS_slaves_axi_awsize    ), // output
        .m_axi_awburst  ( MBUS_slaves_axi_awburst   ), // output
        .m_axi_awlock   ( MBUS_slaves_axi_awlock    ), // output
        .m_axi_awcache  ( MBUS_slaves_axi_awcache   ), // output
        .m_axi_awprot   ( MBUS_slaves_axi_awprot    ), // output
        .m_axi_awregion ( MBUS_slaves_axi_awregion  ), // output
        .m_axi_awqos    ( MBUS_slaves_axi_awqos     ), // output
        .m_axi_awvalid  ( MBUS_slaves_axi_awvalid   ), // output
        .m_axi_awready  ( MBUS_slaves_axi_awready   ), // input
        .m_axi_wdata    ( MBUS_slaves_axi_wdata     ), // output
        .m_axi_wstrb    ( MBUS_slaves_axi_wstrb     ), // output
        .m_axi_wlast    ( MBUS_slaves_axi_wlast     ), // output
        .m_axi_wvalid   ( MBUS_slaves_axi_wvalid    ), // output
        .m_axi_wready   ( MBUS_slaves_axi_wready    ), // input
        .m_axi_bid      ( MBUS_slaves_axi_bid       ), // input
        .m_axi_bresp    ( MBUS_slaves_axi_bresp     ), // input
        .m_axi_bvalid   ( MBUS_slaves_axi_bvalid    ), // input
        .m_axi_bready   ( MBUS_slaves_axi_bready    ), // output
        .m_axi_arid     ( MBUS_slaves_axi_arid      ), // output
        .m_axi_araddr   ( MBUS_slaves_axi_araddr    ), // output
        .m_axi_arlen    ( MBUS_slaves_axi_arlen     ), // output
        .m_axi_arsize   ( MBUS_slaves_axi_arsize    ), // output
        .m_axi_arburst  ( MBUS_slaves_axi_arburst   ), // output
        .m_axi_arlock   ( MBUS_slaves_axi_arlock    ), // output
        .m_axi_arcache  ( MBUS_slaves_axi_arcache   ), // output
        .m_axi_arprot   ( MBUS_slaves_axi_arprot    ), // output
        .m_axi_arregion ( MBUS_slaves_axi_arregion  ), // output
        .m_axi_arqos    ( MBUS_slaves_axi_arqos     ), // output
        .m_axi_arvalid  ( MBUS_slaves_axi_arvalid   ), // output
        .m_axi_arready  ( MBUS_slaves_axi_arready   ), // input
        .m_axi_rid      ( MBUS_slaves_axi_rid       ), // input
        .m_axi_rdata    ( MBUS_slaves_axi_rdata     ), // input
        .m_axi_rresp    ( MBUS_slaves_axi_rresp     ), // input
        .m_axi_rlast    ( MBUS_slaves_axi_rlast     ), // input
        .m_axi_rvalid   ( MBUS_slaves_axi_rvalid    ), // input
        .m_axi_rready   ( MBUS_slaves_axi_rready    )  // output
    );

    // Sys Master
    sys_master # (
        .LOCAL_DATA_WIDTH   ( MBUS_DATA_WIDTH ),
        .LOCAL_ADDR_WIDTH   ( MBUS_ADDR_WIDTH ),
        .LOCAL_ID_WIDTH     ( MBUS_ID_WIDTH   )
    ) sys_master_u (
        // EMBEDDED ONLY
        .sys_clock_i(sys_clock_i),
        .sys_reset_i(sys_reset_i),
        .soc_resetn_i(~mgmt_soc_reset),
        // HPC ONLY
        .pcie_refclk_p_i(pcie_refclk_p_i),
        .pcie_refclk_n_i(pcie_refclk_n_i),
        .pcie_resetn_i(pcie_resetn_i),
        // PCI interface
        .pci_exp_rxn_i(pci_exp_rxn_i),
        .pci_exp_rxp_i(pci_exp_rxp_i),
        .pci_exp_txn_o(pci_exp_txn_o),
        .pci_exp_txp_o(pci_exp_txp_o),
        // Output clocks
        .clk_10MHz_o(clk_MBUS_10MHz),
        .clk_20MHz_o(clk_MBUS_20MHz),
        .clk_50MHz_o(clk_MBUS_50MHz),
        .clk_100MHz_o(clk_MBUS_100MHz),
        .clk_250MHz_o(clk_MBUS_250MHz),      // HPC ONLY

        // Output resets
        .rstn_10MHz_o(rstn_MBUS_10MHz),
        .rstn_20MHz_o(rstn_MBUS_20MHz),
        .rstn_50MHz_o(rstn_MBUS_50MHz),
        .rstn_100MHz_o(rstn_MBUS_100MHz),
        .rstn_250MHz_o(rstn_MBUS_250MHz),      // HPC ONLY
        // AXI Master
        .m_axi_awid     ( SYS_MASTER_to_MBUS_axi_awid     ),
        .m_axi_awaddr   ( SYS_MASTER_to_MBUS_axi_awaddr   ),
        .m_axi_awlen    ( SYS_MASTER_to_MBUS_axi_awlen    ),
        .m_axi_awsize   ( SYS_MASTER_to_MBUS_axi_awsize   ),
        .m_axi_awburst  ( SYS_MASTER_to_MBUS_axi_awburst  ),
        .m_axi_awlock   ( SYS_MASTER_to_MBUS_axi_awlock   ),
        .m_axi_awcache  ( SYS_MASTER_to_MBUS_axi_awcache  ),
        .m_axi_awprot   ( SYS_MASTER_to_MBUS_axi_awprot   ),
        .m_axi_awqos    ( SYS_MASTER_to_MBUS_axi_awqos    ),
        .m_axi_awvalid  ( SYS_MASTER_to_MBUS_axi_awvalid  ),
        .m_axi_awready  ( SYS_MASTER_to_MBUS_axi_awready  ),
        .m_axi_awregion ( SYS_MASTER_to_MBUS_axi_awregion ),
        .m_axi_wdata    ( SYS_MASTER_to_MBUS_axi_wdata    ),
        .m_axi_wstrb    ( SYS_MASTER_to_MBUS_axi_wstrb    ),
        .m_axi_wlast    ( SYS_MASTER_to_MBUS_axi_wlast    ),
        .m_axi_wvalid   ( SYS_MASTER_to_MBUS_axi_wvalid   ),
        .m_axi_wready   ( SYS_MASTER_to_MBUS_axi_wready   ),
        .m_axi_bid      ( SYS_MASTER_to_MBUS_axi_bid      ),
        .m_axi_bresp    ( SYS_MASTER_to_MBUS_axi_bresp    ),
        .m_axi_bvalid   ( SYS_MASTER_to_MBUS_axi_bvalid   ),
        .m_axi_bready   ( SYS_MASTER_to_MBUS_axi_bready   ),
        .m_axi_arid     ( SYS_MASTER_to_MBUS_axi_arid     ),
        .m_axi_araddr   ( SYS_MASTER_to_MBUS_axi_araddr   ),
        .m_axi_arlen    ( SYS_MASTER_to_MBUS_axi_arlen    ),
        .m_axi_arsize   ( SYS_MASTER_to_MBUS_axi_arsize   ),
        .m_axi_arburst  ( SYS_MASTER_to_MBUS_axi_arburst  ),
        .m_axi_arlock   ( SYS_MASTER_to_MBUS_axi_arlock   ),
        .m_axi_arcache  ( SYS_MASTER_to_MBUS_axi_arcache  ),
        .m_axi_arprot   ( SYS_MASTER_to_MBUS_axi_arprot   ),
        .m_axi_arqos    ( SYS_MASTER_to_MBUS_axi_arqos    ),
        .m_axi_arvalid  ( SYS_MASTER_to_MBUS_axi_arvalid  ),
        .m_axi_arready  ( SYS_MASTER_to_MBUS_axi_arready  ),
        .m_axi_arregion ( SYS_MASTER_to_MBUS_axi_arregion ),
        .m_axi_rid      ( SYS_MASTER_to_MBUS_axi_rid      ),
        .m_axi_rdata    ( SYS_MASTER_to_MBUS_axi_rdata    ),
        .m_axi_rresp    ( SYS_MASTER_to_MBUS_axi_rresp    ),
        .m_axi_rlast    ( SYS_MASTER_to_MBUS_axi_rlast    ),
        .m_axi_rvalid   ( SYS_MASTER_to_MBUS_axi_rvalid   ),
        .m_axi_rready   ( SYS_MASTER_to_MBUS_axi_rready   )
    );

    // RV Socket
    rv_socket # (
        .LOCAL_DATA_WIDTH   ( MBUS_DATA_WIDTH    ),
        .LOCAL_ADDR_WIDTH   ( MBUS_ADDR_WIDTH    ),
        .LOCAL_ID_WIDTH     ( MBUS_ID_WIDTH      ),
        .CORE_SELECTOR      ( CORE_SELECTOR      )
    ) rv_socket_u (
        .clk_i          ( MBUS_clk   ),
        .rst_ni         ( MBUS_rstn  ),
        .core_resetn_i  ( core_resetn ),
        .core_quiesce_i ( mgmt_core_hold ),
        .core_quiesced_o( core_quiesced  ),
        .bootaddr_i     ( RV_SOCKET_BOOT_ADDRESS   ),
        .irq_i          ( rv_socket_interrupt_line ),
        // Instruction AXI Port
        .rv_socket_instr_axi_awid      ( RV_SOCKET_INSTR_to_MBUS_axi_awid     ),
        .rv_socket_instr_axi_awaddr    ( RV_SOCKET_INSTR_to_MBUS_axi_awaddr   ),
        .rv_socket_instr_axi_awlen     ( RV_SOCKET_INSTR_to_MBUS_axi_awlen    ),
        .rv_socket_instr_axi_awsize    ( RV_SOCKET_INSTR_to_MBUS_axi_awsize   ),
        .rv_socket_instr_axi_awburst   ( RV_SOCKET_INSTR_to_MBUS_axi_awburst  ),
        .rv_socket_instr_axi_awlock    ( RV_SOCKET_INSTR_to_MBUS_axi_awlock   ),
        .rv_socket_instr_axi_awcache   ( RV_SOCKET_INSTR_to_MBUS_axi_awcache  ),
        .rv_socket_instr_axi_awprot    ( RV_SOCKET_INSTR_to_MBUS_axi_awprot   ),
        .rv_socket_instr_axi_awqos     ( RV_SOCKET_INSTR_to_MBUS_axi_awqos    ),
        .rv_socket_instr_axi_awvalid   ( RV_SOCKET_INSTR_to_MBUS_axi_awvalid  ),
        .rv_socket_instr_axi_awready   ( RV_SOCKET_INSTR_to_MBUS_axi_awready  ),
        .rv_socket_instr_axi_awregion  ( RV_SOCKET_INSTR_to_MBUS_axi_awregion ),
        .rv_socket_instr_axi_wdata     ( RV_SOCKET_INSTR_to_MBUS_axi_wdata    ),
        .rv_socket_instr_axi_wstrb     ( RV_SOCKET_INSTR_to_MBUS_axi_wstrb    ),
        .rv_socket_instr_axi_wlast     ( RV_SOCKET_INSTR_to_MBUS_axi_wlast    ),
        .rv_socket_instr_axi_wvalid    ( RV_SOCKET_INSTR_to_MBUS_axi_wvalid   ),
        .rv_socket_instr_axi_wready    ( RV_SOCKET_INSTR_to_MBUS_axi_wready   ),
        .rv_socket_instr_axi_bid       ( RV_SOCKET_INSTR_to_MBUS_axi_bid      ),
        .rv_socket_instr_axi_bresp     ( RV_SOCKET_INSTR_to_MBUS_axi_bresp    ),
        .rv_socket_instr_axi_bvalid    ( RV_SOCKET_INSTR_to_MBUS_axi_bvalid   ),
        .rv_socket_instr_axi_bready    ( RV_SOCKET_INSTR_to_MBUS_axi_bready   ),
        .rv_socket_instr_axi_arid      ( RV_SOCKET_INSTR_to_MBUS_axi_arid     ),
        .rv_socket_instr_axi_araddr    ( RV_SOCKET_INSTR_to_MBUS_axi_araddr   ),
        .rv_socket_instr_axi_arlen     ( RV_SOCKET_INSTR_to_MBUS_axi_arlen    ),
        .rv_socket_instr_axi_arsize    ( RV_SOCKET_INSTR_to_MBUS_axi_arsize   ),
        .rv_socket_instr_axi_arburst   ( RV_SOCKET_INSTR_to_MBUS_axi_arburst  ),
        .rv_socket_instr_axi_arlock    ( RV_SOCKET_INSTR_to_MBUS_axi_arlock   ),
        .rv_socket_instr_axi_arcache   ( RV_SOCKET_INSTR_to_MBUS_axi_arcache  ),
        .rv_socket_instr_axi_arprot    ( RV_SOCKET_INSTR_to_MBUS_axi_arprot   ),
        .rv_socket_instr_axi_arqos     ( RV_SOCKET_INSTR_to_MBUS_axi_arqos    ),
        .rv_socket_instr_axi_arvalid   ( RV_SOCKET_INSTR_to_MBUS_axi_arvalid  ),
        .rv_socket_instr_axi_arready   ( RV_SOCKET_INSTR_to_MBUS_axi_arready  ),
        .rv_socket_instr_axi_arregion  ( RV_SOCKET_INSTR_to_MBUS_axi_arregion ),
        .rv_socket_instr_axi_rid       ( RV_SOCKET_INSTR_to_MBUS_axi_rid      ),
        .rv_socket_instr_axi_rdata     ( RV_SOCKET_INSTR_to_MBUS_axi_rdata    ),
        .rv_socket_instr_axi_rresp     ( RV_SOCKET_INSTR_to_MBUS_axi_rresp    ),
        .rv_socket_instr_axi_rlast     ( RV_SOCKET_INSTR_to_MBUS_axi_rlast    ),
        .rv_socket_instr_axi_rvalid    ( RV_SOCKET_INSTR_to_MBUS_axi_rvalid   ),
        .rv_socket_instr_axi_rready    ( RV_SOCKET_INSTR_to_MBUS_axi_rready   ),

        // Instruction AXI Port - CORE 1
        .rv_socket_instr1_axi_awid      ( RV_SOCKET_INSTR1_to_MBUS_axi_awid     ),
        .rv_socket_instr1_axi_awaddr    ( RV_SOCKET_INSTR1_to_MBUS_axi_awaddr   ),
        .rv_socket_instr1_axi_awlen     ( RV_SOCKET_INSTR1_to_MBUS_axi_awlen    ),
        .rv_socket_instr1_axi_awsize    ( RV_SOCKET_INSTR1_to_MBUS_axi_awsize   ),
        .rv_socket_instr1_axi_awburst   ( RV_SOCKET_INSTR1_to_MBUS_axi_awburst  ),
        .rv_socket_instr1_axi_awlock    ( RV_SOCKET_INSTR1_to_MBUS_axi_awlock   ),
        .rv_socket_instr1_axi_awcache   ( RV_SOCKET_INSTR1_to_MBUS_axi_awcache  ),
        .rv_socket_instr1_axi_awprot    ( RV_SOCKET_INSTR1_to_MBUS_axi_awprot   ),
        .rv_socket_instr1_axi_awqos     ( RV_SOCKET_INSTR1_to_MBUS_axi_awqos    ),
        .rv_socket_instr1_axi_awvalid   ( RV_SOCKET_INSTR1_to_MBUS_axi_awvalid  ),
        .rv_socket_instr1_axi_awready   ( RV_SOCKET_INSTR1_to_MBUS_axi_awready  ),
        .rv_socket_instr1_axi_awregion  ( RV_SOCKET_INSTR1_to_MBUS_axi_awregion ),
        .rv_socket_instr1_axi_wdata     ( RV_SOCKET_INSTR1_to_MBUS_axi_wdata    ),
        .rv_socket_instr1_axi_wstrb     ( RV_SOCKET_INSTR1_to_MBUS_axi_wstrb    ),
        .rv_socket_instr1_axi_wlast     ( RV_SOCKET_INSTR1_to_MBUS_axi_wlast    ),
        .rv_socket_instr1_axi_wvalid    ( RV_SOCKET_INSTR1_to_MBUS_axi_wvalid   ),
        .rv_socket_instr1_axi_wready    ( RV_SOCKET_INSTR1_to_MBUS_axi_wready   ),
        .rv_socket_instr1_axi_bid       ( RV_SOCKET_INSTR1_to_MBUS_axi_bid      ),
        .rv_socket_instr1_axi_bresp     ( RV_SOCKET_INSTR1_to_MBUS_axi_bresp    ),
        .rv_socket_instr1_axi_bvalid    ( RV_SOCKET_INSTR1_to_MBUS_axi_bvalid   ),
        .rv_socket_instr1_axi_bready    ( RV_SOCKET_INSTR1_to_MBUS_axi_bready   ),
        .rv_socket_instr1_axi_arid      ( RV_SOCKET_INSTR1_to_MBUS_axi_arid     ),
        .rv_socket_instr1_axi_araddr    ( RV_SOCKET_INSTR1_to_MBUS_axi_araddr   ),
        .rv_socket_instr1_axi_arlen     ( RV_SOCKET_INSTR1_to_MBUS_axi_arlen    ),
        .rv_socket_instr1_axi_arsize    ( RV_SOCKET_INSTR1_to_MBUS_axi_arsize   ),
        .rv_socket_instr1_axi_arburst   ( RV_SOCKET_INSTR1_to_MBUS_axi_arburst  ),
        .rv_socket_instr1_axi_arlock    ( RV_SOCKET_INSTR1_to_MBUS_axi_arlock   ),
        .rv_socket_instr1_axi_arcache   ( RV_SOCKET_INSTR1_to_MBUS_axi_arcache  ),
        .rv_socket_instr1_axi_arprot    ( RV_SOCKET_INSTR1_to_MBUS_axi_arprot   ),
        .rv_socket_instr1_axi_arqos     ( RV_SOCKET_INSTR1_to_MBUS_axi_arqos    ),
        .rv_socket_instr1_axi_arvalid   ( RV_SOCKET_INSTR1_to_MBUS_axi_arvalid  ),
        .rv_socket_instr1_axi_arready   ( RV_SOCKET_INSTR1_to_MBUS_axi_arready  ),
        .rv_socket_instr1_axi_arregion  ( RV_SOCKET_INSTR1_to_MBUS_axi_arregion ),
        .rv_socket_instr1_axi_rid       ( RV_SOCKET_INSTR1_to_MBUS_axi_rid      ),
        .rv_socket_instr1_axi_rdata     ( RV_SOCKET_INSTR1_to_MBUS_axi_rdata    ),
        .rv_socket_instr1_axi_rresp     ( RV_SOCKET_INSTR1_to_MBUS_axi_rresp    ),
        .rv_socket_instr1_axi_rlast     ( RV_SOCKET_INSTR1_to_MBUS_axi_rlast    ),
        .rv_socket_instr1_axi_rvalid    ( RV_SOCKET_INSTR1_to_MBUS_axi_rvalid   ),
        .rv_socket_instr1_axi_rready    ( RV_SOCKET_INSTR1_to_MBUS_axi_rready   ),

        // Data AXI Port
        .rv_socket_data_axi_awid      ( RV_SOCKET_DATA_to_MBUS_axi_awid     ),
        .rv_socket_data_axi_awaddr    ( RV_SOCKET_DATA_to_MBUS_axi_awaddr   ),
        .rv_socket_data_axi_awlen     ( RV_SOCKET_DATA_to_MBUS_axi_awlen    ),
        .rv_socket_data_axi_awsize    ( RV_SOCKET_DATA_to_MBUS_axi_awsize   ),
        .rv_socket_data_axi_awburst   ( RV_SOCKET_DATA_to_MBUS_axi_awburst  ),
        .rv_socket_data_axi_awlock    ( RV_SOCKET_DATA_to_MBUS_axi_awlock   ),
        .rv_socket_data_axi_awcache   ( RV_SOCKET_DATA_to_MBUS_axi_awcache  ),
        .rv_socket_data_axi_awprot    ( RV_SOCKET_DATA_to_MBUS_axi_awprot   ),
        .rv_socket_data_axi_awqos     ( RV_SOCKET_DATA_to_MBUS_axi_awqos    ),
        .rv_socket_data_axi_awvalid   ( RV_SOCKET_DATA_to_MBUS_axi_awvalid  ),
        .rv_socket_data_axi_awready   ( RV_SOCKET_DATA_to_MBUS_axi_awready  ),
        .rv_socket_data_axi_awregion  ( RV_SOCKET_DATA_to_MBUS_axi_awregion ),
        .rv_socket_data_axi_wdata     ( RV_SOCKET_DATA_to_MBUS_axi_wdata    ),
        .rv_socket_data_axi_wstrb     ( RV_SOCKET_DATA_to_MBUS_axi_wstrb    ),
        .rv_socket_data_axi_wlast     ( RV_SOCKET_DATA_to_MBUS_axi_wlast    ),
        .rv_socket_data_axi_wvalid    ( RV_SOCKET_DATA_to_MBUS_axi_wvalid   ),
        .rv_socket_data_axi_wready    ( RV_SOCKET_DATA_to_MBUS_axi_wready   ),
        .rv_socket_data_axi_bid       ( RV_SOCKET_DATA_to_MBUS_axi_bid      ),
        .rv_socket_data_axi_bresp     ( RV_SOCKET_DATA_to_MBUS_axi_bresp    ),
        .rv_socket_data_axi_bvalid    ( RV_SOCKET_DATA_to_MBUS_axi_bvalid   ),
        .rv_socket_data_axi_bready    ( RV_SOCKET_DATA_to_MBUS_axi_bready   ),
        .rv_socket_data_axi_arid      ( RV_SOCKET_DATA_to_MBUS_axi_arid     ),
        .rv_socket_data_axi_araddr    ( RV_SOCKET_DATA_to_MBUS_axi_araddr   ),
        .rv_socket_data_axi_arlen     ( RV_SOCKET_DATA_to_MBUS_axi_arlen    ),
        .rv_socket_data_axi_arsize    ( RV_SOCKET_DATA_to_MBUS_axi_arsize   ),
        .rv_socket_data_axi_arburst   ( RV_SOCKET_DATA_to_MBUS_axi_arburst  ),
        .rv_socket_data_axi_arlock    ( RV_SOCKET_DATA_to_MBUS_axi_arlock   ),
        .rv_socket_data_axi_arcache   ( RV_SOCKET_DATA_to_MBUS_axi_arcache  ),
        .rv_socket_data_axi_arprot    ( RV_SOCKET_DATA_to_MBUS_axi_arprot   ),
        .rv_socket_data_axi_arqos     ( RV_SOCKET_DATA_to_MBUS_axi_arqos    ),
        .rv_socket_data_axi_arvalid   ( RV_SOCKET_DATA_to_MBUS_axi_arvalid  ),
        .rv_socket_data_axi_arready   ( RV_SOCKET_DATA_to_MBUS_axi_arready  ),
        .rv_socket_data_axi_arregion  ( RV_SOCKET_DATA_to_MBUS_axi_arregion ),
        .rv_socket_data_axi_rid       ( RV_SOCKET_DATA_to_MBUS_axi_rid      ),
        .rv_socket_data_axi_rdata     ( RV_SOCKET_DATA_to_MBUS_axi_rdata    ),
        .rv_socket_data_axi_rresp     ( RV_SOCKET_DATA_to_MBUS_axi_rresp    ),
        .rv_socket_data_axi_rlast     ( RV_SOCKET_DATA_to_MBUS_axi_rlast    ),
        .rv_socket_data_axi_rvalid    ( RV_SOCKET_DATA_to_MBUS_axi_rvalid   ),
        .rv_socket_data_axi_rready    ( RV_SOCKET_DATA_to_MBUS_axi_rready   ),

        // Data AXI Port - CORE 1
        .rv_socket_data1_axi_awid      ( RV_SOCKET_DATA1_to_MBUS_axi_awid     ),
        .rv_socket_data1_axi_awaddr    ( RV_SOCKET_DATA1_to_MBUS_axi_awaddr   ),
        .rv_socket_data1_axi_awlen     ( RV_SOCKET_DATA1_to_MBUS_axi_awlen    ),
        .rv_socket_data1_axi_awsize    ( RV_SOCKET_DATA1_to_MBUS_axi_awsize   ),
        .rv_socket_data1_axi_awburst   ( RV_SOCKET_DATA1_to_MBUS_axi_awburst  ),
        .rv_socket_data1_axi_awlock    ( RV_SOCKET_DATA1_to_MBUS_axi_awlock   ),
        .rv_socket_data1_axi_awcache   ( RV_SOCKET_DATA1_to_MBUS_axi_awcache  ),
        .rv_socket_data1_axi_awprot    ( RV_SOCKET_DATA1_to_MBUS_axi_awprot   ),
        .rv_socket_data1_axi_awqos     ( RV_SOCKET_DATA1_to_MBUS_axi_awqos    ),
        .rv_socket_data1_axi_awvalid   ( RV_SOCKET_DATA1_to_MBUS_axi_awvalid  ),
        .rv_socket_data1_axi_awready   ( RV_SOCKET_DATA1_to_MBUS_axi_awready  ),
        .rv_socket_data1_axi_awregion  ( RV_SOCKET_DATA1_to_MBUS_axi_awregion ),
        .rv_socket_data1_axi_wdata     ( RV_SOCKET_DATA1_to_MBUS_axi_wdata    ),
        .rv_socket_data1_axi_wstrb     ( RV_SOCKET_DATA1_to_MBUS_axi_wstrb    ),
        .rv_socket_data1_axi_wlast     ( RV_SOCKET_DATA1_to_MBUS_axi_wlast    ),
        .rv_socket_data1_axi_wvalid    ( RV_SOCKET_DATA1_to_MBUS_axi_wvalid   ),
        .rv_socket_data1_axi_wready    ( RV_SOCKET_DATA1_to_MBUS_axi_wready   ),
        .rv_socket_data1_axi_bid       ( RV_SOCKET_DATA1_to_MBUS_axi_bid      ),
        .rv_socket_data1_axi_bresp     ( RV_SOCKET_DATA1_to_MBUS_axi_bresp    ),
        .rv_socket_data1_axi_bvalid    ( RV_SOCKET_DATA1_to_MBUS_axi_bvalid   ),
        .rv_socket_data1_axi_bready    ( RV_SOCKET_DATA1_to_MBUS_axi_bready   ),
        .rv_socket_data1_axi_arid      ( RV_SOCKET_DATA1_to_MBUS_axi_arid     ),
        .rv_socket_data1_axi_araddr    ( RV_SOCKET_DATA1_to_MBUS_axi_araddr   ),
        .rv_socket_data1_axi_arlen     ( RV_SOCKET_DATA1_to_MBUS_axi_arlen    ),
        .rv_socket_data1_axi_arsize    ( RV_SOCKET_DATA1_to_MBUS_axi_arsize   ),
        .rv_socket_data1_axi_arburst   ( RV_SOCKET_DATA1_to_MBUS_axi_arburst  ),
        .rv_socket_data1_axi_arlock    ( RV_SOCKET_DATA1_to_MBUS_axi_arlock   ),
        .rv_socket_data1_axi_arcache   ( RV_SOCKET_DATA1_to_MBUS_axi_arcache  ),
        .rv_socket_data1_axi_arprot    ( RV_SOCKET_DATA1_to_MBUS_axi_arprot   ),
        .rv_socket_data1_axi_arqos     ( RV_SOCKET_DATA1_to_MBUS_axi_arqos    ),
        .rv_socket_data1_axi_arvalid   ( RV_SOCKET_DATA1_to_MBUS_axi_arvalid  ),
        .rv_socket_data1_axi_arready   ( RV_SOCKET_DATA1_to_MBUS_axi_arready  ),
        .rv_socket_data1_axi_arregion  ( RV_SOCKET_DATA1_to_MBUS_axi_arregion ),
        .rv_socket_data1_axi_rid       ( RV_SOCKET_DATA1_to_MBUS_axi_rid      ),
        .rv_socket_data1_axi_rdata     ( RV_SOCKET_DATA1_to_MBUS_axi_rdata    ),
        .rv_socket_data1_axi_rresp     ( RV_SOCKET_DATA1_to_MBUS_axi_rresp    ),
        .rv_socket_data1_axi_rlast     ( RV_SOCKET_DATA1_to_MBUS_axi_rlast    ),
        .rv_socket_data1_axi_rvalid    ( RV_SOCKET_DATA1_to_MBUS_axi_rvalid   ),
        .rv_socket_data1_axi_rready    ( RV_SOCKET_DATA1_to_MBUS_axi_rready   ),


        // Debug AXI master
        .rv_socket_dbg_master_axi_awid       ( DBG_MASTER_to_MBUS_axi_awid     ),
        .rv_socket_dbg_master_axi_awaddr     ( DBG_MASTER_to_MBUS_axi_awaddr   ),
        .rv_socket_dbg_master_axi_awlen      ( DBG_MASTER_to_MBUS_axi_awlen    ),
        .rv_socket_dbg_master_axi_awsize     ( DBG_MASTER_to_MBUS_axi_awsize   ),
        .rv_socket_dbg_master_axi_awburst    ( DBG_MASTER_to_MBUS_axi_awburst  ),
        .rv_socket_dbg_master_axi_awlock     ( DBG_MASTER_to_MBUS_axi_awlock   ),
        .rv_socket_dbg_master_axi_awcache    ( DBG_MASTER_to_MBUS_axi_awcache  ),
        .rv_socket_dbg_master_axi_awprot     ( DBG_MASTER_to_MBUS_axi_awprot   ),
        .rv_socket_dbg_master_axi_awqos      ( DBG_MASTER_to_MBUS_axi_awqos    ),
        .rv_socket_dbg_master_axi_awvalid    ( DBG_MASTER_to_MBUS_axi_awvalid  ),
        .rv_socket_dbg_master_axi_awready    ( DBG_MASTER_to_MBUS_axi_awready  ),
        .rv_socket_dbg_master_axi_awregion   ( DBG_MASTER_to_MBUS_axi_awregion ),
        .rv_socket_dbg_master_axi_wdata      ( DBG_MASTER_to_MBUS_axi_wdata    ),
        .rv_socket_dbg_master_axi_wstrb      ( DBG_MASTER_to_MBUS_axi_wstrb    ),
        .rv_socket_dbg_master_axi_wlast      ( DBG_MASTER_to_MBUS_axi_wlast    ),
        .rv_socket_dbg_master_axi_wvalid     ( DBG_MASTER_to_MBUS_axi_wvalid   ),
        .rv_socket_dbg_master_axi_wready     ( DBG_MASTER_to_MBUS_axi_wready   ),
        .rv_socket_dbg_master_axi_bid        ( DBG_MASTER_to_MBUS_axi_bid      ),
        .rv_socket_dbg_master_axi_bresp      ( DBG_MASTER_to_MBUS_axi_bresp    ),
        .rv_socket_dbg_master_axi_bvalid     ( DBG_MASTER_to_MBUS_axi_bvalid   ),
        .rv_socket_dbg_master_axi_bready     ( DBG_MASTER_to_MBUS_axi_bready   ),
        .rv_socket_dbg_master_axi_arid       ( DBG_MASTER_to_MBUS_axi_arid     ),
        .rv_socket_dbg_master_axi_araddr     ( DBG_MASTER_to_MBUS_axi_araddr   ),
        .rv_socket_dbg_master_axi_arlen      ( DBG_MASTER_to_MBUS_axi_arlen    ),
        .rv_socket_dbg_master_axi_arsize     ( DBG_MASTER_to_MBUS_axi_arsize   ),
        .rv_socket_dbg_master_axi_arburst    ( DBG_MASTER_to_MBUS_axi_arburst  ),
        .rv_socket_dbg_master_axi_arlock     ( DBG_MASTER_to_MBUS_axi_arlock   ),
        .rv_socket_dbg_master_axi_arcache    ( DBG_MASTER_to_MBUS_axi_arcache  ),
        .rv_socket_dbg_master_axi_arprot     ( DBG_MASTER_to_MBUS_axi_arprot   ),
        .rv_socket_dbg_master_axi_arqos      ( DBG_MASTER_to_MBUS_axi_arqos    ),
        .rv_socket_dbg_master_axi_arvalid    ( DBG_MASTER_to_MBUS_axi_arvalid  ),
        .rv_socket_dbg_master_axi_arready    ( DBG_MASTER_to_MBUS_axi_arready  ),
        .rv_socket_dbg_master_axi_arregion   ( DBG_MASTER_to_MBUS_axi_arregion ),
        .rv_socket_dbg_master_axi_rid        ( DBG_MASTER_to_MBUS_axi_rid      ),
        .rv_socket_dbg_master_axi_rdata      ( DBG_MASTER_to_MBUS_axi_rdata    ),
        .rv_socket_dbg_master_axi_rresp      ( DBG_MASTER_to_MBUS_axi_rresp    ),
        .rv_socket_dbg_master_axi_rlast      ( DBG_MASTER_to_MBUS_axi_rlast    ),
        .rv_socket_dbg_master_axi_rvalid     ( DBG_MASTER_to_MBUS_axi_rvalid   ),
        .rv_socket_dbg_master_axi_rready     ( DBG_MASTER_to_MBUS_axi_rready   ),

        // Debug AXI slave
        .rv_socket_dbg_slave_axi_awid        ( MBUS_to_DMmem_axi_awid     ),
        .rv_socket_dbg_slave_axi_awaddr      ( MBUS_to_DMmem_axi_awaddr   ),
        .rv_socket_dbg_slave_axi_awlen       ( MBUS_to_DMmem_axi_awlen    ),
        .rv_socket_dbg_slave_axi_awsize      ( MBUS_to_DMmem_axi_awsize   ),
        .rv_socket_dbg_slave_axi_awburst     ( MBUS_to_DMmem_axi_awburst  ),
        .rv_socket_dbg_slave_axi_awlock      ( MBUS_to_DMmem_axi_awlock   ),
        .rv_socket_dbg_slave_axi_awcache     ( MBUS_to_DMmem_axi_awcache  ),
        .rv_socket_dbg_slave_axi_awprot      ( MBUS_to_DMmem_axi_awprot   ),
        .rv_socket_dbg_slave_axi_awqos       ( MBUS_to_DMmem_axi_awqos    ),
        .rv_socket_dbg_slave_axi_awvalid     ( MBUS_to_DMmem_axi_awvalid  ),
        .rv_socket_dbg_slave_axi_awready     ( MBUS_to_DMmem_axi_awready  ),
        .rv_socket_dbg_slave_axi_awregion    ( MBUS_to_DMmem_axi_awregion ),
        .rv_socket_dbg_slave_axi_wdata       ( MBUS_to_DMmem_axi_wdata    ),
        .rv_socket_dbg_slave_axi_wstrb       ( MBUS_to_DMmem_axi_wstrb    ),
        .rv_socket_dbg_slave_axi_wlast       ( MBUS_to_DMmem_axi_wlast    ),
        .rv_socket_dbg_slave_axi_wvalid      ( MBUS_to_DMmem_axi_wvalid   ),
        .rv_socket_dbg_slave_axi_wready      ( MBUS_to_DMmem_axi_wready   ),
        .rv_socket_dbg_slave_axi_bid         ( MBUS_to_DMmem_axi_bid      ),
        .rv_socket_dbg_slave_axi_bresp       ( MBUS_to_DMmem_axi_bresp    ),
        .rv_socket_dbg_slave_axi_bvalid      ( MBUS_to_DMmem_axi_bvalid   ),
        .rv_socket_dbg_slave_axi_bready      ( MBUS_to_DMmem_axi_bready   ),
        .rv_socket_dbg_slave_axi_arid        ( MBUS_to_DMmem_axi_arid     ),
        .rv_socket_dbg_slave_axi_araddr      ( MBUS_to_DMmem_axi_araddr   ),
        .rv_socket_dbg_slave_axi_arlen       ( MBUS_to_DMmem_axi_arlen    ),
        .rv_socket_dbg_slave_axi_arsize      ( MBUS_to_DMmem_axi_arsize   ),
        .rv_socket_dbg_slave_axi_arburst     ( MBUS_to_DMmem_axi_arburst  ),
        .rv_socket_dbg_slave_axi_arlock      ( MBUS_to_DMmem_axi_arlock   ),
        .rv_socket_dbg_slave_axi_arcache     ( MBUS_to_DMmem_axi_arcache  ),
        .rv_socket_dbg_slave_axi_arprot      ( MBUS_to_DMmem_axi_arprot   ),
        .rv_socket_dbg_slave_axi_arqos       ( MBUS_to_DMmem_axi_arqos    ),
        .rv_socket_dbg_slave_axi_arvalid     ( MBUS_to_DMmem_axi_arvalid  ),
        .rv_socket_dbg_slave_axi_arready     ( MBUS_to_DMmem_axi_arready  ),
        .rv_socket_dbg_slave_axi_arregion    ( MBUS_to_DMmem_axi_arregion ),
        .rv_socket_dbg_slave_axi_rid         ( MBUS_to_DMmem_axi_rid      ),
        .rv_socket_dbg_slave_axi_rdata       ( MBUS_to_DMmem_axi_rdata    ),
        .rv_socket_dbg_slave_axi_rresp       ( MBUS_to_DMmem_axi_rresp    ),
        .rv_socket_dbg_slave_axi_rlast       ( MBUS_to_DMmem_axi_rlast    ),
        .rv_socket_dbg_slave_axi_rvalid      ( MBUS_to_DMmem_axi_rvalid   ),
        .rv_socket_dbg_slave_axi_rready      ( MBUS_to_DMmem_axi_rready   ),
        // NN co-processor
        .coproc_req_o       ( coproc_req       ),
        .coproc_gnt_i       ( coproc_gnt       ),
        .coproc_operand_a_o ( coproc_operand_a ),
        .coproc_operand_b_o ( coproc_operand_b ),
        .coproc_op_o        ( coproc_op        ),
        .coproc_rvalid_i    ( coproc_rvalid    ),
        .coproc_result_i    ( coproc_result    ),
        .coproc_busy_o      ( coproc_busy      )
    );

    // NN co-processor: static shim + Reconfigurable Partition (nn_rp).
    // It shares the core's clock and reset; its memory port is NNMEM port B;
    // the host decouples it through the VIO while reconfiguring. Two ways in:
    // the core's APU port (CV32E40P only) and, on embedded, NNCTL, an AXI
    // slave on MBUS that any core (or the JTAG-to-AXI master) can use; an
    // arbiter lets them share the shim.
    logic        shim_req;
    logic        shim_gnt;
    logic [ 5:0] shim_op;
    logic [31:0] shim_a;
    logic [31:0] shim_b;
    logic        shim_rvalid;
    logic [31:0] shim_result;

`ifdef EMBEDDED
    logic        nnctl_req;
    logic        nnctl_gnt;
    logic [ 5:0] nnctl_op;
    logic [31:0] nnctl_a;
    logic [31:0] nnctl_b;
    logic        nnctl_rvalid;

    nn_coproc_axi #(
        .ID_W   ( MBUS_ID_WIDTH ),
        .ADDR_W ( 12            )
    ) nnctl_u (
        .clk_i          ( NNCTL_0_clk                       ),
        .rst_ni         ( NNCTL_0_rstn                      ),
        .cp_rst_ni      ( MBUS_rstn & core_resetn           ),
        .s_axi_awid     ( MBUS_to_NNCTL_0_axi_awid          ),
        .s_axi_awaddr   ( MBUS_to_NNCTL_0_axi_awaddr[11:0]  ),
        .s_axi_awlen    ( MBUS_to_NNCTL_0_axi_awlen         ),
        .s_axi_awburst  ( MBUS_to_NNCTL_0_axi_awburst       ),
        .s_axi_awvalid  ( MBUS_to_NNCTL_0_axi_awvalid       ),
        .s_axi_awready  ( MBUS_to_NNCTL_0_axi_awready       ),
        .s_axi_wdata    ( MBUS_to_NNCTL_0_axi_wdata         ),
        .s_axi_wstrb    ( MBUS_to_NNCTL_0_axi_wstrb         ),
        .s_axi_wvalid   ( MBUS_to_NNCTL_0_axi_wvalid        ),
        .s_axi_wready   ( MBUS_to_NNCTL_0_axi_wready        ),
        .s_axi_bid      ( MBUS_to_NNCTL_0_axi_bid           ),
        .s_axi_bresp    ( MBUS_to_NNCTL_0_axi_bresp         ),
        .s_axi_bvalid   ( MBUS_to_NNCTL_0_axi_bvalid        ),
        .s_axi_bready   ( MBUS_to_NNCTL_0_axi_bready        ),
        .s_axi_arid     ( MBUS_to_NNCTL_0_axi_arid          ),
        .s_axi_araddr   ( MBUS_to_NNCTL_0_axi_araddr[11:0]  ),
        .s_axi_arlen    ( MBUS_to_NNCTL_0_axi_arlen         ),
        .s_axi_arburst  ( MBUS_to_NNCTL_0_axi_arburst       ),
        .s_axi_arvalid  ( MBUS_to_NNCTL_0_axi_arvalid       ),
        .s_axi_arready  ( MBUS_to_NNCTL_0_axi_arready       ),
        .s_axi_rid      ( MBUS_to_NNCTL_0_axi_rid           ),
        .s_axi_rdata    ( MBUS_to_NNCTL_0_axi_rdata         ),
        .s_axi_rresp    ( MBUS_to_NNCTL_0_axi_rresp         ),
        .s_axi_rlast    ( MBUS_to_NNCTL_0_axi_rlast         ),
        .s_axi_rvalid   ( MBUS_to_NNCTL_0_axi_rvalid        ),
        .s_axi_rready   ( MBUS_to_NNCTL_0_axi_rready        ),
        .req_o          ( nnctl_req                         ),
        .gnt_i          ( nnctl_gnt                         ),
        .op_o           ( nnctl_op                          ),
        .a_o            ( nnctl_a                           ),
        .b_o            ( nnctl_b                           ),
        .rvalid_i       ( nnctl_rvalid                      ),
        .result_i       ( shim_result                       )
    );

    nn_coproc_arb nn_arb_u (
        .clk_i       ( MBUS_clk               ),
        .rst_ni      ( MBUS_rstn & core_resetn ),
        .p0_req_i    ( coproc_req             ),
        .p0_gnt_o    ( coproc_gnt             ),
        .p0_op_i     ( coproc_op              ),
        .p0_a_i      ( coproc_operand_a       ),
        .p0_b_i      ( coproc_operand_b       ),
        .p0_rvalid_o ( coproc_rvalid          ),
        .p1_req_i    ( nnctl_req              ),
        .p1_gnt_o    ( nnctl_gnt              ),
        .p1_op_i     ( nnctl_op               ),
        .p1_a_i      ( nnctl_a                ),
        .p1_b_i      ( nnctl_b                ),
        .p1_rvalid_o ( nnctl_rvalid           ),
        .result_o    ( coproc_result          ),
        .req_o       ( shim_req               ),
        .gnt_i       ( shim_gnt               ),
        .op_o        ( shim_op                ),
        .a_o         ( shim_a                 ),
        .b_o         ( shim_b                 ),
        .rvalid_i    ( shim_rvalid            ),
        .result_i    ( shim_result            )
    );
`else
    assign shim_req      = coproc_req;
    assign coproc_gnt    = shim_gnt;
    assign shim_op       = coproc_op;
    assign shim_a        = coproc_operand_a;
    assign shim_b        = coproc_operand_b;
    assign coproc_rvalid = shim_rvalid;
    assign coproc_result = shim_result;
`endif

    nn_coproc_top nn_coproc_u (
        .clk_i        ( MBUS_clk               ),
        .rst_ni       ( MBUS_rstn & core_resetn ),
        .apu_req_i    ( shim_req               ),
        .apu_gnt_o    ( shim_gnt               ),
        .apu_op_i     ( shim_op                ),
        .apu_a_i      ( shim_a                 ),
        .apu_b_i      ( shim_b                 ),
        .apu_rvalid_o ( shim_rvalid            ),
        .apu_result_o ( shim_result            ),
        .decouple_i   ( nn_decouple_any        ),
        .mem_en_o     ( nnmem_b_en             ),
        .mem_we_o     ( nnmem_b_we             ),
        .mem_addr_o   ( nnmem_b_addr           ),
        .mem_wdata_o  ( nnmem_b_wdata          ),
        .mem_rdata_i  ( nnmem_b_rdata          ),
        .spare_i      ( '0                     ),
        .irq_o        (                        ),
        .decoupled_o  ( nn_decoupled           )
    );

    ///////////////////////////////////////////////////////////////////////
    // Management controller (step 16): the W5500 on Pmod JA gives the   //
    // host the UART, MBUS, the core reset, the RP decouple and the ICAP  //
    // over Ethernet. Own clock (50 MHz) and reset (MMCM lock only), so   //
    // SoC resets and RP swaps leave it alone.                            //
    ///////////////////////////////////////////////////////////////////////
`ifdef MGMT_ETH
    `DECLARE_AXI_BUS(mgmt_50, MBUS_DATA_WIDTH, MBUS_ADDR_WIDTH, MBUS_ID_WIDTH)
    logic       mgmt_core_hold_50;
    logic       mgmt_decouple_50;
    logic [7:0] mgmt_status;
    logic [7:0] mgmt_status_50;

    // Status for the controller: RP decoupled, VIO core reset, VIO decouple,
    // core held (quiesced and in reset)
    assign mgmt_status = {4'b0, mgmt_core_hold & core_quiesced, nn_decouple, ~vio_resetn, nn_decoupled};

    mgmt_top #(
        .FW_HEX   ( "mgmt_fw.mem"   ),
        .ID_WIDTH ( MBUS_ID_WIDTH   ),
        .UART_DIV ( 50_000_000 / 9600 )
    ) mgmt_u (
        .clk         ( clk_MBUS_50MHz    ),
        .rst_n       ( rstn_MBUS_50MHz   ),
        .spi_sclk_o  ( ja_sclk_o         ),
        .spi_mosi_o  ( ja_mosi_o         ),
        .spi_cs_n_o  ( ja_cs_n_o         ),
        .spi_miso_i  ( ja_miso_i         ),
        .uart_tap_i  ( uart_tx_o         ),
        .uart_inj_o  ( mgmt_uart_inj     ),
        .core_hold_o ( mgmt_core_hold_50 ),
        .soc_reset_o ( mgmt_soc_reset    ),
        .decouple_o  ( mgmt_decouple_50  ),
        .led_o       (                   ),
        .aux_o       (                   ),
        .status_i    ( mgmt_status_50    ),
        .m_axi_awid      ( mgmt_50_axi_awid      ),
        .m_axi_awaddr    ( mgmt_50_axi_awaddr    ),
        .m_axi_awlen     ( mgmt_50_axi_awlen     ),
        .m_axi_awsize    ( mgmt_50_axi_awsize    ),
        .m_axi_awburst   ( mgmt_50_axi_awburst   ),
        .m_axi_awlock    ( mgmt_50_axi_awlock    ),
        .m_axi_awcache   ( mgmt_50_axi_awcache   ),
        .m_axi_awprot    ( mgmt_50_axi_awprot    ),
        .m_axi_awqos     ( mgmt_50_axi_awqos     ),
        .m_axi_awregion  ( mgmt_50_axi_awregion  ),
        .m_axi_awvalid   ( mgmt_50_axi_awvalid   ),
        .m_axi_awready   ( mgmt_50_axi_awready   ),
        .m_axi_wdata     ( mgmt_50_axi_wdata     ),
        .m_axi_wstrb     ( mgmt_50_axi_wstrb     ),
        .m_axi_wlast     ( mgmt_50_axi_wlast     ),
        .m_axi_wvalid    ( mgmt_50_axi_wvalid    ),
        .m_axi_wready    ( mgmt_50_axi_wready    ),
        .m_axi_bid       ( mgmt_50_axi_bid       ),
        .m_axi_bresp     ( mgmt_50_axi_bresp     ),
        .m_axi_bvalid    ( mgmt_50_axi_bvalid    ),
        .m_axi_bready    ( mgmt_50_axi_bready    ),
        .m_axi_arid      ( mgmt_50_axi_arid      ),
        .m_axi_araddr    ( mgmt_50_axi_araddr    ),
        .m_axi_arlen     ( mgmt_50_axi_arlen     ),
        .m_axi_arsize    ( mgmt_50_axi_arsize    ),
        .m_axi_arburst   ( mgmt_50_axi_arburst   ),
        .m_axi_arlock    ( mgmt_50_axi_arlock    ),
        .m_axi_arcache   ( mgmt_50_axi_arcache   ),
        .m_axi_arprot    ( mgmt_50_axi_arprot    ),
        .m_axi_arqos     ( mgmt_50_axi_arqos     ),
        .m_axi_arregion  ( mgmt_50_axi_arregion  ),
        .m_axi_arvalid   ( mgmt_50_axi_arvalid   ),
        .m_axi_arready   ( mgmt_50_axi_arready   ),
        .m_axi_rid       ( mgmt_50_axi_rid       ),
        .m_axi_rdata     ( mgmt_50_axi_rdata     ),
        .m_axi_rresp     ( mgmt_50_axi_rresp     ),
        .m_axi_rlast     ( mgmt_50_axi_rlast     ),
        .m_axi_rvalid    ( mgmt_50_axi_rvalid    ),
        .m_axi_rready    ( mgmt_50_axi_rready    )
    );

    // To MBUS
    axi_clock_converter_wrapper # (
        .LOCAL_DATA_WIDTH   ( MBUS_DATA_WIDTH ),
        .LOCAL_ADDR_WIDTH   ( MBUS_ADDR_WIDTH ),
        .LOCAL_ID_WIDTH     ( MBUS_ID_WIDTH   )
    ) mgmt_clk_conv_u (
        .s_axi_aclk     ( clk_MBUS_50MHz  ),
        .s_axi_aresetn  ( rstn_MBUS_50MHz & ~mgmt_soc_reset ),
        .s_axi_awid      ( mgmt_50_axi_awid      ),
        .s_axi_awaddr    ( mgmt_50_axi_awaddr    ),
        .s_axi_awlen     ( mgmt_50_axi_awlen     ),
        .s_axi_awsize    ( mgmt_50_axi_awsize    ),
        .s_axi_awburst   ( mgmt_50_axi_awburst   ),
        .s_axi_awlock    ( mgmt_50_axi_awlock    ),
        .s_axi_awcache   ( mgmt_50_axi_awcache   ),
        .s_axi_awprot    ( mgmt_50_axi_awprot    ),
        .s_axi_awqos     ( mgmt_50_axi_awqos     ),
        .s_axi_awregion  ( mgmt_50_axi_awregion  ),
        .s_axi_awvalid   ( mgmt_50_axi_awvalid   ),
        .s_axi_awready   ( mgmt_50_axi_awready   ),
        .s_axi_wdata     ( mgmt_50_axi_wdata     ),
        .s_axi_wstrb     ( mgmt_50_axi_wstrb     ),
        .s_axi_wlast     ( mgmt_50_axi_wlast     ),
        .s_axi_wvalid    ( mgmt_50_axi_wvalid    ),
        .s_axi_wready    ( mgmt_50_axi_wready    ),
        .s_axi_bid       ( mgmt_50_axi_bid       ),
        .s_axi_bresp     ( mgmt_50_axi_bresp     ),
        .s_axi_bvalid    ( mgmt_50_axi_bvalid    ),
        .s_axi_bready    ( mgmt_50_axi_bready    ),
        .s_axi_arid      ( mgmt_50_axi_arid      ),
        .s_axi_araddr    ( mgmt_50_axi_araddr    ),
        .s_axi_arlen     ( mgmt_50_axi_arlen     ),
        .s_axi_arsize    ( mgmt_50_axi_arsize    ),
        .s_axi_arburst   ( mgmt_50_axi_arburst   ),
        .s_axi_arlock    ( mgmt_50_axi_arlock    ),
        .s_axi_arcache   ( mgmt_50_axi_arcache   ),
        .s_axi_arprot    ( mgmt_50_axi_arprot    ),
        .s_axi_arqos     ( mgmt_50_axi_arqos     ),
        .s_axi_arregion  ( mgmt_50_axi_arregion  ),
        .s_axi_arvalid   ( mgmt_50_axi_arvalid   ),
        .s_axi_arready   ( mgmt_50_axi_arready   ),
        .s_axi_rid       ( mgmt_50_axi_rid       ),
        .s_axi_rdata     ( mgmt_50_axi_rdata     ),
        .s_axi_rresp     ( mgmt_50_axi_rresp     ),
        .s_axi_rlast     ( mgmt_50_axi_rlast     ),
        .s_axi_rvalid    ( mgmt_50_axi_rvalid    ),
        .s_axi_rready    ( mgmt_50_axi_rready    ),
        .m_axi_aclk     ( MBUS_clk        ),
        .m_axi_aresetn  ( MBUS_rstn       ),
        .m_axi_awid      ( MGMT_MASTER_to_MBUS_axi_awid      ),
        .m_axi_awaddr    ( MGMT_MASTER_to_MBUS_axi_awaddr    ),
        .m_axi_awlen     ( MGMT_MASTER_to_MBUS_axi_awlen     ),
        .m_axi_awsize    ( MGMT_MASTER_to_MBUS_axi_awsize    ),
        .m_axi_awburst   ( MGMT_MASTER_to_MBUS_axi_awburst   ),
        .m_axi_awlock    ( MGMT_MASTER_to_MBUS_axi_awlock    ),
        .m_axi_awcache   ( MGMT_MASTER_to_MBUS_axi_awcache   ),
        .m_axi_awprot    ( MGMT_MASTER_to_MBUS_axi_awprot    ),
        .m_axi_awqos     ( MGMT_MASTER_to_MBUS_axi_awqos     ),
        .m_axi_awregion  ( MGMT_MASTER_to_MBUS_axi_awregion  ),
        .m_axi_awvalid   ( MGMT_MASTER_to_MBUS_axi_awvalid   ),
        .m_axi_awready   ( MGMT_MASTER_to_MBUS_axi_awready   ),
        .m_axi_wdata     ( MGMT_MASTER_to_MBUS_axi_wdata     ),
        .m_axi_wstrb     ( MGMT_MASTER_to_MBUS_axi_wstrb     ),
        .m_axi_wlast     ( MGMT_MASTER_to_MBUS_axi_wlast     ),
        .m_axi_wvalid    ( MGMT_MASTER_to_MBUS_axi_wvalid    ),
        .m_axi_wready    ( MGMT_MASTER_to_MBUS_axi_wready    ),
        .m_axi_bid       ( MGMT_MASTER_to_MBUS_axi_bid       ),
        .m_axi_bresp     ( MGMT_MASTER_to_MBUS_axi_bresp     ),
        .m_axi_bvalid    ( MGMT_MASTER_to_MBUS_axi_bvalid    ),
        .m_axi_bready    ( MGMT_MASTER_to_MBUS_axi_bready    ),
        .m_axi_arid      ( MGMT_MASTER_to_MBUS_axi_arid      ),
        .m_axi_araddr    ( MGMT_MASTER_to_MBUS_axi_araddr    ),
        .m_axi_arlen     ( MGMT_MASTER_to_MBUS_axi_arlen     ),
        .m_axi_arsize    ( MGMT_MASTER_to_MBUS_axi_arsize    ),
        .m_axi_arburst   ( MGMT_MASTER_to_MBUS_axi_arburst   ),
        .m_axi_arlock    ( MGMT_MASTER_to_MBUS_axi_arlock    ),
        .m_axi_arcache   ( MGMT_MASTER_to_MBUS_axi_arcache   ),
        .m_axi_arprot    ( MGMT_MASTER_to_MBUS_axi_arprot    ),
        .m_axi_arqos     ( MGMT_MASTER_to_MBUS_axi_arqos     ),
        .m_axi_arregion  ( MGMT_MASTER_to_MBUS_axi_arregion  ),
        .m_axi_arvalid   ( MGMT_MASTER_to_MBUS_axi_arvalid   ),
        .m_axi_arready   ( MGMT_MASTER_to_MBUS_axi_arready   ),
        .m_axi_rid       ( MGMT_MASTER_to_MBUS_axi_rid       ),
        .m_axi_rdata     ( MGMT_MASTER_to_MBUS_axi_rdata     ),
        .m_axi_rresp     ( MGMT_MASTER_to_MBUS_axi_rresp     ),
        .m_axi_rlast     ( MGMT_MASTER_to_MBUS_axi_rlast     ),
        .m_axi_rvalid    ( MGMT_MASTER_to_MBUS_axi_rvalid    ),
        .m_axi_rready    ( MGMT_MASTER_to_MBUS_axi_rready    )
    );

    xpm_cdc_single #( .DEST_SYNC_FF ( 3 ), .SRC_INPUT_REG ( 0 ) ) mgmt_hold_sync_u (
        .src_clk ( clk_MBUS_50MHz ), .src_in ( mgmt_core_hold_50 ),
        .dest_clk ( MBUS_clk ), .dest_out ( mgmt_core_hold )
    );
    xpm_cdc_single #( .DEST_SYNC_FF ( 3 ), .SRC_INPUT_REG ( 0 ) ) mgmt_decouple_sync_u (
        .src_clk ( clk_MBUS_50MHz ), .src_in ( mgmt_decouple_50 ),
        .dest_clk ( MBUS_clk ), .dest_out ( mgmt_decouple )
    );
    xpm_cdc_array_single #( .DEST_SYNC_FF ( 3 ), .SRC_INPUT_REG ( 0 ), .WIDTH ( 8 ) ) mgmt_status_sync_u (
        .src_clk ( MBUS_clk ), .src_in ( mgmt_status ),
        .dest_clk ( clk_MBUS_50MHz ), .dest_out ( mgmt_status_50 )
    );
`else
    assign mgmt_core_hold = 1'b0;
    assign mgmt_decouple  = 1'b0;
    assign mgmt_soc_reset = 1'b0;
    assign mgmt_uart_inj  = 1'b1;
  `ifdef EMBEDDED
    // MBUS has the MGMT_MASTER slot either way: an idle master
    assign MGMT_MASTER_to_MBUS_axi_awid      = '0;
    assign MGMT_MASTER_to_MBUS_axi_awaddr    = '0;
    assign MGMT_MASTER_to_MBUS_axi_awlen     = '0;
    assign MGMT_MASTER_to_MBUS_axi_awsize    = '0;
    assign MGMT_MASTER_to_MBUS_axi_awburst   = '0;
    assign MGMT_MASTER_to_MBUS_axi_awlock    = '0;
    assign MGMT_MASTER_to_MBUS_axi_awcache   = '0;
    assign MGMT_MASTER_to_MBUS_axi_awprot    = '0;
    assign MGMT_MASTER_to_MBUS_axi_awqos     = '0;
    assign MGMT_MASTER_to_MBUS_axi_awregion  = '0;
    assign MGMT_MASTER_to_MBUS_axi_awvalid   = '0;
    assign MGMT_MASTER_to_MBUS_axi_wdata     = '0;
    assign MGMT_MASTER_to_MBUS_axi_wstrb     = '0;
    assign MGMT_MASTER_to_MBUS_axi_wlast     = '0;
    assign MGMT_MASTER_to_MBUS_axi_wvalid    = '0;
    assign MGMT_MASTER_to_MBUS_axi_bready    = '0;
    assign MGMT_MASTER_to_MBUS_axi_arid      = '0;
    assign MGMT_MASTER_to_MBUS_axi_araddr    = '0;
    assign MGMT_MASTER_to_MBUS_axi_arlen     = '0;
    assign MGMT_MASTER_to_MBUS_axi_arsize    = '0;
    assign MGMT_MASTER_to_MBUS_axi_arburst   = '0;
    assign MGMT_MASTER_to_MBUS_axi_arlock    = '0;
    assign MGMT_MASTER_to_MBUS_axi_arcache   = '0;
    assign MGMT_MASTER_to_MBUS_axi_arprot    = '0;
    assign MGMT_MASTER_to_MBUS_axi_arqos     = '0;
    assign MGMT_MASTER_to_MBUS_axi_arregion  = '0;
    assign MGMT_MASTER_to_MBUS_axi_arvalid   = '0;
    assign MGMT_MASTER_to_MBUS_axi_rready    = '0;
  `endif
`endif

    ///////////////////////////////////////////////////////////////////////
    // The sensor (embedded). Default (step 19): the core reads it        //
    // through the AXI Quad SPI on PBUS on a DRDY interrupt (PLIC line 7, //
    // level: DRDY stays high until the sample is read); the emulator     //
    // (SENS_EMU) is a test-only slave on SDMA_0 and takes the Quad SPI   //
    // and DRDY from the JB pins while its CTRL.EMU is set.               //
    // SDMA (step 17): the sensor DMA instead, one sample per DRDY (or    //
    // timer) from SPI into a ring in NNMEM through its own MBUS master;  //
    // an IRQ on line 7 names the latest window. The Quad SPI is idle.    //
    ///////////////////////////////////////////////////////////////////////
`ifdef EMBEDDED
    logic spi_sclk, spi_mosi, spi_cs_n, spi_miso;   // the core's Quad SPI (PBUS)

  `ifdef SDMA
    logic sdma_cs_n, sdma_sclk, sdma_mosi, sdma_miso, sdma_drdy;

    sdma_top #(
        .ID_W   ( MBUS_ID_WIDTH ),
        .ADDR_W ( 12            ),
    `ifdef SENS_EMU
        .EMU    ( 1'b1          )
    `else
        .EMU    ( 1'b0          )
    `endif
    ) sdma_u (
        .clk_i          ( SDMA_0_clk                       ),
        .rst_ni         ( SDMA_0_rstn                      ),
        .s_axi_awid     ( MBUS_to_SDMA_0_axi_awid          ),
        .s_axi_awaddr   ( MBUS_to_SDMA_0_axi_awaddr[11:0]  ),
        .s_axi_awlen    ( MBUS_to_SDMA_0_axi_awlen         ),
        .s_axi_awburst  ( MBUS_to_SDMA_0_axi_awburst       ),
        .s_axi_awvalid  ( MBUS_to_SDMA_0_axi_awvalid       ),
        .s_axi_awready  ( MBUS_to_SDMA_0_axi_awready       ),
        .s_axi_wdata    ( MBUS_to_SDMA_0_axi_wdata         ),
        .s_axi_wstrb    ( MBUS_to_SDMA_0_axi_wstrb         ),
        .s_axi_wvalid   ( MBUS_to_SDMA_0_axi_wvalid        ),
        .s_axi_wready   ( MBUS_to_SDMA_0_axi_wready        ),
        .s_axi_bid      ( MBUS_to_SDMA_0_axi_bid           ),
        .s_axi_bresp    ( MBUS_to_SDMA_0_axi_bresp         ),
        .s_axi_bvalid   ( MBUS_to_SDMA_0_axi_bvalid        ),
        .s_axi_bready   ( MBUS_to_SDMA_0_axi_bready        ),
        .s_axi_arid     ( MBUS_to_SDMA_0_axi_arid          ),
        .s_axi_araddr   ( MBUS_to_SDMA_0_axi_araddr[11:0]  ),
        .s_axi_arlen    ( MBUS_to_SDMA_0_axi_arlen         ),
        .s_axi_arburst  ( MBUS_to_SDMA_0_axi_arburst       ),
        .s_axi_arvalid  ( MBUS_to_SDMA_0_axi_arvalid       ),
        .s_axi_arready  ( MBUS_to_SDMA_0_axi_arready       ),
        .s_axi_rid      ( MBUS_to_SDMA_0_axi_rid           ),
        .s_axi_rdata    ( MBUS_to_SDMA_0_axi_rdata         ),
        .s_axi_rresp    ( MBUS_to_SDMA_0_axi_rresp         ),
        .s_axi_rlast    ( MBUS_to_SDMA_0_axi_rlast         ),
        .s_axi_rvalid   ( MBUS_to_SDMA_0_axi_rvalid        ),
        .s_axi_rready   ( MBUS_to_SDMA_0_axi_rready        ),
        .m_axi_awid     ( SDMA_MASTER_to_MBUS_axi_awid     ),
        .m_axi_awaddr   ( SDMA_MASTER_to_MBUS_axi_awaddr   ),
        .m_axi_awlen    ( SDMA_MASTER_to_MBUS_axi_awlen    ),
        .m_axi_awsize   ( SDMA_MASTER_to_MBUS_axi_awsize   ),
        .m_axi_awburst  ( SDMA_MASTER_to_MBUS_axi_awburst  ),
        .m_axi_awlock   ( SDMA_MASTER_to_MBUS_axi_awlock   ),
        .m_axi_awcache  ( SDMA_MASTER_to_MBUS_axi_awcache  ),
        .m_axi_awprot   ( SDMA_MASTER_to_MBUS_axi_awprot   ),
        .m_axi_awqos    ( SDMA_MASTER_to_MBUS_axi_awqos    ),
        .m_axi_awregion ( SDMA_MASTER_to_MBUS_axi_awregion ),
        .m_axi_awvalid  ( SDMA_MASTER_to_MBUS_axi_awvalid  ),
        .m_axi_awready  ( SDMA_MASTER_to_MBUS_axi_awready  ),
        .m_axi_wdata    ( SDMA_MASTER_to_MBUS_axi_wdata    ),
        .m_axi_wstrb    ( SDMA_MASTER_to_MBUS_axi_wstrb    ),
        .m_axi_wlast    ( SDMA_MASTER_to_MBUS_axi_wlast    ),
        .m_axi_wvalid   ( SDMA_MASTER_to_MBUS_axi_wvalid   ),
        .m_axi_wready   ( SDMA_MASTER_to_MBUS_axi_wready   ),
        .m_axi_bid      ( SDMA_MASTER_to_MBUS_axi_bid      ),
        .m_axi_bresp    ( SDMA_MASTER_to_MBUS_axi_bresp    ),
        .m_axi_bvalid   ( SDMA_MASTER_to_MBUS_axi_bvalid   ),
        .m_axi_bready   ( SDMA_MASTER_to_MBUS_axi_bready   ),
        .m_axi_arid     ( SDMA_MASTER_to_MBUS_axi_arid     ),
        .m_axi_araddr   ( SDMA_MASTER_to_MBUS_axi_araddr   ),
        .m_axi_arlen    ( SDMA_MASTER_to_MBUS_axi_arlen    ),
        .m_axi_arsize   ( SDMA_MASTER_to_MBUS_axi_arsize   ),
        .m_axi_arburst  ( SDMA_MASTER_to_MBUS_axi_arburst  ),
        .m_axi_arlock   ( SDMA_MASTER_to_MBUS_axi_arlock   ),
        .m_axi_arcache  ( SDMA_MASTER_to_MBUS_axi_arcache  ),
        .m_axi_arprot   ( SDMA_MASTER_to_MBUS_axi_arprot   ),
        .m_axi_arqos    ( SDMA_MASTER_to_MBUS_axi_arqos    ),
        .m_axi_arregion ( SDMA_MASTER_to_MBUS_axi_arregion ),
        .m_axi_arvalid  ( SDMA_MASTER_to_MBUS_axi_arvalid  ),
        .m_axi_arready  ( SDMA_MASTER_to_MBUS_axi_arready  ),
        .m_axi_rid      ( SDMA_MASTER_to_MBUS_axi_rid      ),
        .m_axi_rdata    ( SDMA_MASTER_to_MBUS_axi_rdata    ),
        .m_axi_rresp    ( SDMA_MASTER_to_MBUS_axi_rresp    ),
        .m_axi_rlast    ( SDMA_MASTER_to_MBUS_axi_rlast    ),
        .m_axi_rvalid   ( SDMA_MASTER_to_MBUS_axi_rvalid   ),
        .m_axi_rready   ( SDMA_MASTER_to_MBUS_axi_rready   ),
        .sens_cs_n_o    ( sdma_cs_n                        ),
        .sens_sclk_o    ( sdma_sclk                        ),
        .sens_mosi_o    ( sdma_mosi                        ),
        .sens_miso_i    ( sdma_miso                        ),
        .sens_drdy_i    ( sdma_drdy                        ),
        .irq_o          ( irq_sdma                         )
    );

    `ifdef SENS_JB
    assign jb_cs_n_o = sdma_cs_n;
    assign jb_sclk_o = sdma_sclk;
    assign jb_mosi_o = sdma_mosi;
    assign sdma_miso = jb_miso_i;
    assign sdma_drdy = jb_drdy_i;
    `else
    assign sdma_miso = 1'b0;
    assign sdma_drdy = 1'b0;
    `endif
    assign spi_miso = 1'b0;

  `else
    logic emu_sel, emu_miso, emu_drdy, sens_drdy;

    sens_emu_regs #(
        .ID_W   ( MBUS_ID_WIDTH ),
        .ADDR_W ( 12            ),
    `ifdef SENS_EMU
        .EMU    ( 1'b1          )
    `else
        .EMU    ( 1'b0          )
    `endif
    ) sens_emu_u (
        .clk_i          ( SDMA_0_clk                       ),
        .rst_ni         ( SDMA_0_rstn                      ),
        .s_axi_awid     ( MBUS_to_SDMA_0_axi_awid          ),
        .s_axi_awaddr   ( MBUS_to_SDMA_0_axi_awaddr[11:0]  ),
        .s_axi_awlen    ( MBUS_to_SDMA_0_axi_awlen         ),
        .s_axi_awburst  ( MBUS_to_SDMA_0_axi_awburst       ),
        .s_axi_awvalid  ( MBUS_to_SDMA_0_axi_awvalid       ),
        .s_axi_awready  ( MBUS_to_SDMA_0_axi_awready       ),
        .s_axi_wdata    ( MBUS_to_SDMA_0_axi_wdata         ),
        .s_axi_wstrb    ( MBUS_to_SDMA_0_axi_wstrb         ),
        .s_axi_wvalid   ( MBUS_to_SDMA_0_axi_wvalid        ),
        .s_axi_wready   ( MBUS_to_SDMA_0_axi_wready        ),
        .s_axi_bid      ( MBUS_to_SDMA_0_axi_bid           ),
        .s_axi_bresp    ( MBUS_to_SDMA_0_axi_bresp         ),
        .s_axi_bvalid   ( MBUS_to_SDMA_0_axi_bvalid        ),
        .s_axi_bready   ( MBUS_to_SDMA_0_axi_bready        ),
        .s_axi_arid     ( MBUS_to_SDMA_0_axi_arid          ),
        .s_axi_araddr   ( MBUS_to_SDMA_0_axi_araddr[11:0]  ),
        .s_axi_arlen    ( MBUS_to_SDMA_0_axi_arlen         ),
        .s_axi_arburst  ( MBUS_to_SDMA_0_axi_arburst       ),
        .s_axi_arvalid  ( MBUS_to_SDMA_0_axi_arvalid       ),
        .s_axi_arready  ( MBUS_to_SDMA_0_axi_arready       ),
        .s_axi_rid      ( MBUS_to_SDMA_0_axi_rid           ),
        .s_axi_rdata    ( MBUS_to_SDMA_0_axi_rdata         ),
        .s_axi_rresp    ( MBUS_to_SDMA_0_axi_rresp         ),
        .s_axi_rlast    ( MBUS_to_SDMA_0_axi_rlast         ),
        .s_axi_rvalid   ( MBUS_to_SDMA_0_axi_rvalid        ),
        .s_axi_rready   ( MBUS_to_SDMA_0_axi_rready        ),
        .emu_sel_o      ( emu_sel                          ),
        .sclk_i         ( spi_sclk                         ),
        .mosi_i         ( spi_mosi                         ),
        .cs_n_i         ( spi_cs_n                         ),
        .miso_o         ( emu_miso                         ),
        .drdy_o         ( emu_drdy                         )
    );

    // Quad SPI and DRDY: the emulator or the JB pins
    `ifdef SENS_JB
    assign jb_cs_n_o = emu_sel ? 1'b1 : spi_cs_n;
    assign jb_sclk_o = emu_sel ? 1'b0 : spi_sclk;
    assign jb_mosi_o = emu_sel ? 1'b0 : spi_mosi;
    assign spi_miso  = emu_sel ? emu_miso : jb_miso_i;
    assign sens_drdy = emu_sel ? emu_drdy : jb_drdy_i;
    `else
    assign spi_miso  = emu_miso;
    assign sens_drdy = emu_sel && emu_drdy;
    `endif

    // DRDY into the PLIC's clock: the interrupt
    (* ASYNC_REG = "TRUE" *) logic [1:0] sens_drdy_q;
    always_ff @(posedge PLIC_clk or negedge PLIC_rstn) begin
        if (!PLIC_rstn) sens_drdy_q <= '0;
        else            sens_drdy_q <= {sens_drdy_q[0], sens_drdy};
    end
    assign irq_sdma = sens_drdy_q[1];

    // MBUS has the SDMA_MASTER slot either way: an idle master
    assign SDMA_MASTER_to_MBUS_axi_awid      = '0;
    assign SDMA_MASTER_to_MBUS_axi_awaddr    = '0;
    assign SDMA_MASTER_to_MBUS_axi_awlen     = '0;
    assign SDMA_MASTER_to_MBUS_axi_awsize    = '0;
    assign SDMA_MASTER_to_MBUS_axi_awburst   = '0;
    assign SDMA_MASTER_to_MBUS_axi_awlock    = '0;
    assign SDMA_MASTER_to_MBUS_axi_awcache   = '0;
    assign SDMA_MASTER_to_MBUS_axi_awprot    = '0;
    assign SDMA_MASTER_to_MBUS_axi_awqos     = '0;
    assign SDMA_MASTER_to_MBUS_axi_awregion  = '0;
    assign SDMA_MASTER_to_MBUS_axi_awvalid   = '0;
    assign SDMA_MASTER_to_MBUS_axi_wdata     = '0;
    assign SDMA_MASTER_to_MBUS_axi_wstrb     = '0;
    assign SDMA_MASTER_to_MBUS_axi_wlast     = '0;
    assign SDMA_MASTER_to_MBUS_axi_wvalid    = '0;
    assign SDMA_MASTER_to_MBUS_axi_bready    = '0;
    assign SDMA_MASTER_to_MBUS_axi_arid      = '0;
    assign SDMA_MASTER_to_MBUS_axi_araddr    = '0;
    assign SDMA_MASTER_to_MBUS_axi_arlen     = '0;
    assign SDMA_MASTER_to_MBUS_axi_arsize    = '0;
    assign SDMA_MASTER_to_MBUS_axi_arburst   = '0;
    assign SDMA_MASTER_to_MBUS_axi_arlock    = '0;
    assign SDMA_MASTER_to_MBUS_axi_arcache   = '0;
    assign SDMA_MASTER_to_MBUS_axi_arprot    = '0;
    assign SDMA_MASTER_to_MBUS_axi_arqos     = '0;
    assign SDMA_MASTER_to_MBUS_axi_arregion  = '0;
    assign SDMA_MASTER_to_MBUS_axi_arvalid   = '0;
    assign SDMA_MASTER_to_MBUS_axi_rready    = '0;
  `endif
`else
    assign irq_sdma = 1'b0;
`endif

    // BlockRAM
    xlnx_bram_0 bram_u_0 (
        .rsta_busy      ( /* open */                ), // output wire rsta_busy
        .rstb_busy      ( /* open */                ), // output wire rstb_busy
        .s_aclk         ( BRAM_0_clk                  ), // input wire s_aclk
        .s_aresetn      ( BRAM_0_rstn                 ), // input wire s_aresetn
        .s_axi_awid     ( MBUS_to_BRAM_0_axi_awid     ), // input wire [3 : 0] s_axi_awid
        .s_axi_awaddr   ( MBUS_to_BRAM_0_axi_awaddr   ), // input wire [31 : 0] s_axi_awaddr
        .s_axi_awlen    ( MBUS_to_BRAM_0_axi_awlen    ), // input wire [7 : 0] s_axi_awlen
        .s_axi_awsize   ( MBUS_to_BRAM_0_axi_awsize   ), // input wire [2 : 0] s_axi_awsize
        .s_axi_awburst  ( MBUS_to_BRAM_0_axi_awburst  ), // input wire [1 : 0] s_axi_awburst
        .s_axi_awvalid  ( MBUS_to_BRAM_0_axi_awvalid  ), // input wire s_axi_awvalid
        .s_axi_awready  ( MBUS_to_BRAM_0_axi_awready  ), // output wire s_axi_awready
        .s_axi_wdata    ( MBUS_to_BRAM_0_axi_wdata    ), // input wire [31 : 0] s_axi_wdata
        .s_axi_wstrb    ( MBUS_to_BRAM_0_axi_wstrb    ), // input wire [3 : 0] s_axi_wstrb
        .s_axi_wlast    ( MBUS_to_BRAM_0_axi_wlast    ), // input wire s_axi_wlast
        .s_axi_wvalid   ( MBUS_to_BRAM_0_axi_wvalid   ), // input wire s_axi_wvalid
        .s_axi_wready   ( MBUS_to_BRAM_0_axi_wready   ), // output wire s_axi_wready
        .s_axi_bid      ( MBUS_to_BRAM_0_axi_bid      ), // output wire [3 : 0] s_axi_bid
        .s_axi_bresp    ( MBUS_to_BRAM_0_axi_bresp    ), // output wire [1 : 0] s_axi_bresp
        .s_axi_bvalid   ( MBUS_to_BRAM_0_axi_bvalid   ), // output wire s_axi_bvalid
        .s_axi_bready   ( MBUS_to_BRAM_0_axi_bready   ), // input wire s_axi_bready
        .s_axi_arid     ( MBUS_to_BRAM_0_axi_arid     ), // input wire [3 : 0] s_axi_arid
        .s_axi_araddr   ( MBUS_to_BRAM_0_axi_araddr   ), // input wire [31 : 0] s_axi_araddr
        .s_axi_arlen    ( MBUS_to_BRAM_0_axi_arlen    ), // input wire [7 : 0] s_axi_arlen
        .s_axi_arsize   ( MBUS_to_BRAM_0_axi_arsize   ), // input wire [2 : 0] s_axi_arsize
        .s_axi_arburst  ( MBUS_to_BRAM_0_axi_arburst  ), // input wire [1 : 0] s_axi_arburst
        .s_axi_arvalid  ( MBUS_to_BRAM_0_axi_arvalid  ), // input wire s_axi_arvalid
        .s_axi_arready  ( MBUS_to_BRAM_0_axi_arready  ), // output wire s_axi_arready
        .s_axi_rid      ( MBUS_to_BRAM_0_axi_rid      ), // output wire [3 : 0] s_axi_rid
        .s_axi_rdata    ( MBUS_to_BRAM_0_axi_rdata    ), // output wire [31 : 0] s_axi_rdata
        .s_axi_rresp    ( MBUS_to_BRAM_0_axi_rresp    ), // output wire [1 : 0] s_axi_rresp
        .s_axi_rlast    ( MBUS_to_BRAM_0_axi_rlast    ), // output wire s_axi_rlast
        .s_axi_rvalid   ( MBUS_to_BRAM_0_axi_rvalid   ), // output wire s_axi_rvalid
        .s_axi_rready   ( MBUS_to_BRAM_0_axi_rready   )  // input wire s_axi_rready
    );

`ifdef EMBEDDED
    // NNMEM: memory shared by the CPU (port A, AXI BRAM controller on MBUS) and
    // the NN co-processor (port B, from nn_coproc_u)
    logic        nnmem_a_en;
    logic [ 3:0] nnmem_a_we;
    logic [14:0] nnmem_a_addr;
    logic [31:0] nnmem_a_wdata;
    logic [31:0] nnmem_a_rdata;

    xlnx_nnmem_0 nnmem_ctrl_u (
        .s_axi_aclk     ( NNMEM_0_clk                  ),
        .s_axi_aresetn  ( NNMEM_0_rstn                 ),
        .s_axi_awid     ( MBUS_to_NNMEM_0_axi_awid     ),
        .s_axi_awaddr   ( MBUS_to_NNMEM_0_axi_awaddr[14:0] ),
        .s_axi_awlen    ( MBUS_to_NNMEM_0_axi_awlen    ),
        .s_axi_awsize   ( MBUS_to_NNMEM_0_axi_awsize   ),
        .s_axi_awburst  ( MBUS_to_NNMEM_0_axi_awburst  ),
        .s_axi_awlock   ( MBUS_to_NNMEM_0_axi_awlock   ),
        .s_axi_awcache  ( MBUS_to_NNMEM_0_axi_awcache  ),
        .s_axi_awprot   ( MBUS_to_NNMEM_0_axi_awprot   ),
        .s_axi_awvalid  ( MBUS_to_NNMEM_0_axi_awvalid  ),
        .s_axi_awready  ( MBUS_to_NNMEM_0_axi_awready  ),
        .s_axi_wdata    ( MBUS_to_NNMEM_0_axi_wdata    ),
        .s_axi_wstrb    ( MBUS_to_NNMEM_0_axi_wstrb    ),
        .s_axi_wlast    ( MBUS_to_NNMEM_0_axi_wlast    ),
        .s_axi_wvalid   ( MBUS_to_NNMEM_0_axi_wvalid   ),
        .s_axi_wready   ( MBUS_to_NNMEM_0_axi_wready   ),
        .s_axi_bid      ( MBUS_to_NNMEM_0_axi_bid      ),
        .s_axi_bresp    ( MBUS_to_NNMEM_0_axi_bresp    ),
        .s_axi_bvalid   ( MBUS_to_NNMEM_0_axi_bvalid   ),
        .s_axi_bready   ( MBUS_to_NNMEM_0_axi_bready   ),
        .s_axi_arid     ( MBUS_to_NNMEM_0_axi_arid     ),
        .s_axi_araddr   ( MBUS_to_NNMEM_0_axi_araddr[14:0] ),
        .s_axi_arlen    ( MBUS_to_NNMEM_0_axi_arlen    ),
        .s_axi_arsize   ( MBUS_to_NNMEM_0_axi_arsize   ),
        .s_axi_arburst  ( MBUS_to_NNMEM_0_axi_arburst  ),
        .s_axi_arlock   ( MBUS_to_NNMEM_0_axi_arlock   ),
        .s_axi_arcache  ( MBUS_to_NNMEM_0_axi_arcache  ),
        .s_axi_arprot   ( MBUS_to_NNMEM_0_axi_arprot   ),
        .s_axi_arvalid  ( MBUS_to_NNMEM_0_axi_arvalid  ),
        .s_axi_arready  ( MBUS_to_NNMEM_0_axi_arready  ),
        .s_axi_rid      ( MBUS_to_NNMEM_0_axi_rid      ),
        .s_axi_rdata    ( MBUS_to_NNMEM_0_axi_rdata    ),
        .s_axi_rresp    ( MBUS_to_NNMEM_0_axi_rresp    ),
        .s_axi_rlast    ( MBUS_to_NNMEM_0_axi_rlast    ),
        .s_axi_rvalid   ( MBUS_to_NNMEM_0_axi_rvalid   ),
        .s_axi_rready   ( MBUS_to_NNMEM_0_axi_rready   ),
        .bram_rst_a     (                              ),
        .bram_clk_a     (                              ),
        .bram_en_a      ( nnmem_a_en                   ),
        .bram_we_a      ( nnmem_a_we                   ),
        .bram_addr_a    ( nnmem_a_addr                 ),
        .bram_wrdata_a  ( nnmem_a_wdata                ),
        .bram_rddata_a  ( nnmem_a_rdata                )
    );

    nn_mem_tdp #(
        .DEPTH ( 8192 )
    ) nnmem_u (
        .clk_i     ( NNMEM_0_clk        ),
        .a_en_i    ( nnmem_a_en         ),
        .a_we_i    ( nnmem_a_we         ),
        .a_addr_i  ( nnmem_a_addr[14:2] ),
        .a_wdata_i ( nnmem_a_wdata      ),
        .a_rdata_o ( nnmem_a_rdata      ),
        .b_en_i    ( nnmem_b_en         ),
        .b_we_i    ( nnmem_b_we         ),
        .b_addr_i  ( nnmem_b_addr       ),
        .b_wdata_i ( nnmem_b_wdata      ),
        .b_rdata_o ( nnmem_b_rdata      )
    );
`else
    assign nnmem_b_rdata = '0;
`endif

	// Main memory
    xlnx_bram_1 bram_u_1 (
        .rsta_busy      ( /* open */                ), // output wire rsta_busy
        .rstb_busy      ( /* open */                ), // output wire rstb_busy
        .s_aclk         ( BRAM_1_clk                  ), // input wire s_aclk
        .s_aresetn      ( BRAM_1_rstn                 ), // input wire s_aresetn
        .s_axi_awid     ( MBUS_to_BRAM_1_axi_awid     ), // input wire [3 : 0] s_axi_awid
        .s_axi_awaddr   ( MBUS_to_BRAM_1_axi_awaddr   ), // input wire [31 : 0] s_axi_awaddr
        .s_axi_awlen    ( MBUS_to_BRAM_1_axi_awlen    ), // input wire [7 : 0] s_axi_awlen
        .s_axi_awsize   ( MBUS_to_BRAM_1_axi_awsize   ), // input wire [2 : 0] s_axi_awsize
        .s_axi_awburst  ( MBUS_to_BRAM_1_axi_awburst  ), // input wire [1 : 0] s_axi_awburst
        .s_axi_awvalid  ( MBUS_to_BRAM_1_axi_awvalid  ), // input wire s_axi_awvalid
        .s_axi_awready  ( MBUS_to_BRAM_1_axi_awready  ), // output wire s_axi_awready
        .s_axi_wdata    ( MBUS_to_BRAM_1_axi_wdata    ), // input wire [31 : 0] s_axi_wdata
        .s_axi_wstrb    ( MBUS_to_BRAM_1_axi_wstrb    ), // input wire [3 : 0] s_axi_wstrb
        .s_axi_wlast    ( MBUS_to_BRAM_1_axi_wlast    ), // input wire s_axi_wlast
        .s_axi_wvalid   ( MBUS_to_BRAM_1_axi_wvalid   ), // input wire s_axi_wvalid
        .s_axi_wready   ( MBUS_to_BRAM_1_axi_wready   ), // output wire s_axi_wready
        .s_axi_bid      ( MBUS_to_BRAM_1_axi_bid      ), // output wire [3 : 0] s_axi_bid
        .s_axi_bresp    ( MBUS_to_BRAM_1_axi_bresp    ), // output wire [1 : 0] s_axi_bresp
        .s_axi_bvalid   ( MBUS_to_BRAM_1_axi_bvalid   ), // output wire s_axi_bvalid
        .s_axi_bready   ( MBUS_to_BRAM_1_axi_bready   ), // input wire s_axi_bready
        .s_axi_arid     ( MBUS_to_BRAM_1_axi_arid     ), // input wire [3 : 0] s_axi_arid
        .s_axi_araddr   ( MBUS_to_BRAM_1_axi_araddr   ), // input wire [31 : 0] s_axi_araddr
        .s_axi_arlen    ( MBUS_to_BRAM_1_axi_arlen    ), // input wire [7 : 0] s_axi_arlen
        .s_axi_arsize   ( MBUS_to_BRAM_1_axi_arsize   ), // input wire [2 : 0] s_axi_arsize
        .s_axi_arburst  ( MBUS_to_BRAM_1_axi_arburst  ), // input wire [1 : 0] s_axi_arburst
        .s_axi_arvalid  ( MBUS_to_BRAM_1_axi_arvalid  ), // input wire s_axi_arvalid
        .s_axi_arready  ( MBUS_to_BRAM_1_axi_arready  ), // output wire s_axi_arready
        .s_axi_rid      ( MBUS_to_BRAM_1_axi_rid      ), // output wire [3 : 0] s_axi_rid
        .s_axi_rdata    ( MBUS_to_BRAM_1_axi_rdata    ), // output wire [31 : 0] s_axi_rdata
        .s_axi_rresp    ( MBUS_to_BRAM_1_axi_rresp    ), // output wire [1 : 0] s_axi_rresp
        .s_axi_rlast    ( MBUS_to_BRAM_1_axi_rlast    ), // output wire s_axi_rlast
        .s_axi_rvalid   ( MBUS_to_BRAM_1_axi_rvalid   ), // output wire s_axi_rvalid
        .s_axi_rready   ( MBUS_to_BRAM_1_axi_rready   )  // input wire s_axi_rready
    );


    // Interrupt mappings
    always_comb begin : system_interrupts

        // Default non-assigned lines
        plic_int_lines = '0;
        rv_socket_interrupt_line = '0;

        // Mapping PLIC input interrupts (only from pbus at the moment)
        // Mapping is static (refer to simplyv_pkg.sv)
        // TODO154: generate by config
        plic_int_lines[PLIC_RESERVED_INTERRUPT ] = 1'b0;
        plic_int_lines[PLIC_GPIOIN_INTERRUPT   ] = pbus_int_line[PBUS_GPIOIN_INTERRUPT];
        plic_int_lines[PLIC_TIM_0_INTERRUPT    ] = pbus_int_line[PBUS_TIM_0_INTERRUPT];
        plic_int_lines[PLIC_TIM_1_INTERRUPT    ] = pbus_int_line[PBUS_TIM_1_INTERRUPT];
        plic_int_lines[PLIC_UART_INTERRUPT     ] = pbus_int_line[PBUS_UART_INTERRUPT];
        plic_int_lines[PLIC_HLS_INTERRUPT      ] = irq_hls_to_plic;
        plic_int_lines[PLIC_CDMA_INTERRUPT     ] = irq_cdma_to_plic;
        plic_int_lines[PLIC_SDMA_INTERRUPT     ] = irq_sdma;

        // Map platform interrupt pin to socket ext interrupts
        rv_socket_interrupt_line[RVSOCKET_EXT_INTERRUPT] = plic_int_irq_o;
        // Map CLINT interrupts to socket
        rv_socket_interrupt_line[RVSOCKET_SW_INTERRUPT ] = clint_ipi;
        rv_socket_interrupt_line[RVSOCKET_TIM_INTERRUPT] = clint_timer_irq;

    end : system_interrupts

    // PLIC
    plic_wrapper #(
        .LOCAL_DATA_WIDTH   ( MBUS_DATA_WIDTH ),
        .LOCAL_ADDR_WIDTH   ( MBUS_ADDR_WIDTH ),
        .LOCAL_ID_WIDTH     ( MBUS_ID_WIDTH   )
    ) plic_wrapper_u (
        .clk_i          ( PLIC_clk                      ), // input wire s_axi_aclk
        .rst_ni         ( PLIC_rstn                     ), // input wire s_axi_aresetn
        // AXI4 slave port (from xbar)
        .intr_src_i     ( plic_int_lines                ), // Input interrupt lines (Sources)
        .irq_o          ( plic_int_irq_o                ), // Output Interrupts (Targets -> Socket)
        .s_axi_awid     ( MBUS_to_PLIC_axi_awid         ), // input wire [1 : 0] s_axi_awid
        .s_axi_awaddr   ( MBUS_to_PLIC_axi_awaddr       ), // input wire [25 : 0] s_axi_awaddr
        .s_axi_awlen    ( MBUS_to_PLIC_axi_awlen        ), // input wire [7 : 0] s_axi_awlen
        .s_axi_awsize   ( MBUS_to_PLIC_axi_awsize       ), // input wire [2 : 0] s_axi_awsize
        .s_axi_awburst  ( MBUS_to_PLIC_axi_awburst      ), // input wire [1 : 0] s_axi_awburst
        .s_axi_awlock   ( MBUS_to_PLIC_axi_awlock       ), // input wire [0 : 0] s_axi_awlock
        .s_axi_awcache  ( MBUS_to_PLIC_axi_awcache      ), // input wire [3 : 0] s_axi_awcache
        .s_axi_awprot   ( MBUS_to_PLIC_axi_awprot       ), // input wire [2 : 0] s_axi_awprot
        .s_axi_awregion ( MBUS_to_PLIC_axi_awregion     ), // input wire [3 : 0] s_axi_awregion
        .s_axi_awqos    ( MBUS_to_PLIC_axi_awqos        ), // input wire [3 : 0] s_axi_awqos
        .s_axi_awvalid  ( MBUS_to_PLIC_axi_awvalid      ), // input wire s_axi_awvalid
        .s_axi_awready  ( MBUS_to_PLIC_axi_awready      ), // output wire s_axi_awready
        .s_axi_wdata    ( MBUS_to_PLIC_axi_wdata        ), // input wire [31 : 0] s_axi_wdata
        .s_axi_wstrb    ( MBUS_to_PLIC_axi_wstrb        ), // input wire [3 : 0] s_axi_wstrb
        .s_axi_wlast    ( MBUS_to_PLIC_axi_wlast        ), // input wire s_axi_wlast
        .s_axi_wvalid   ( MBUS_to_PLIC_axi_wvalid       ), // input wire s_axi_wvalid
        .s_axi_wready   ( MBUS_to_PLIC_axi_wready       ), // output wire s_axi_wready
        .s_axi_bid      ( MBUS_to_PLIC_axi_bid          ), // output wire [1 : 0] s_axi_bid
        .s_axi_bresp    ( MBUS_to_PLIC_axi_bresp        ), // output wire [1 : 0] s_axi_bresp
        .s_axi_bvalid   ( MBUS_to_PLIC_axi_bvalid       ), // output wire s_axi_bvalid
        .s_axi_bready   ( MBUS_to_PLIC_axi_bready       ), // input wire s_axi_bready
        .s_axi_arid     ( MBUS_to_PLIC_axi_arid         ), // input wire [1 : 0] s_axi_arid
        .s_axi_araddr   ( MBUS_to_PLIC_axi_araddr       ), // input wire [25 : 0] s_axi_araddr
        .s_axi_arlen    ( MBUS_to_PLIC_axi_arlen        ), // input wire [7 : 0] s_axi_arlen
        .s_axi_arsize   ( MBUS_to_PLIC_axi_arsize       ), // input wire [2 : 0] s_axi_arsize
        .s_axi_arburst  ( MBUS_to_PLIC_axi_arburst      ), // input wire [1 : 0] s_axi_arburst
        .s_axi_arlock   ( MBUS_to_PLIC_axi_arlock       ), // input wire [0 : 0] s_axi_arlock
        .s_axi_arcache  ( MBUS_to_PLIC_axi_arcache      ), // input wire [3 : 0] s_axi_arcache
        .s_axi_arprot   ( MBUS_to_PLIC_axi_arprot       ), // input wire [2 : 0] s_axi_arprot
        .s_axi_arregion ( MBUS_to_PLIC_axi_arregion     ), // input wire [3 : 0] s_axi_arregion
        .s_axi_arqos    ( MBUS_to_PLIC_axi_arqos        ), // input wire [3 : 0] s_axi_arqos
        .s_axi_arvalid  ( MBUS_to_PLIC_axi_arvalid      ), // input wire s_axi_arvalid
        .s_axi_arready  ( MBUS_to_PLIC_axi_arready      ), // output wire s_axi_arready
        .s_axi_rid      ( MBUS_to_PLIC_axi_rid          ), // output wire [1 : 0] s_axi_rid
        .s_axi_rdata    ( MBUS_to_PLIC_axi_rdata        ), // output wire [31 : 0] s_axi_rdata
        .s_axi_rresp    ( MBUS_to_PLIC_axi_rresp        ), // output wire [1 : 0] s_axi_rresp
        .s_axi_rlast    ( MBUS_to_PLIC_axi_rlast        ), // output wire s_axi_rlast
        .s_axi_rvalid   ( MBUS_to_PLIC_axi_rvalid       ), // output wire s_axi_rvalid
        .s_axi_rready   ( MBUS_to_PLIC_axi_rready       )
    );

    // CLINT
    clint_wrapper #(
        .LOCAL_DATA_WIDTH   ( MBUS_DATA_WIDTH   ),
        .LOCAL_ADDR_WIDTH   ( MBUS_ADDR_WIDTH   ),
        .LOCAL_ID_WIDTH     ( MBUS_ID_WIDTH     ),
        .CLINTCORES         ( RV_SOCKET_NUM_CPU )
    ) clint_wrapper_u (
        // Clocks and resets
        .clk_i          ( CLINT_clk  ),
        .rst_ni         ( CLINT_rstn ),
        .rtc_o          (  ), // Unused
        // Interupt outputs
        .timer_irq_o    ( clint_timer_irq ), // Timer interrupts
        .ipi_o          ( clint_ipi       ), // software interrupt (a.k.a inter-process-interrupt)
        // AXI Slave Interface
        .s_axi_awid     ( MBUS_to_CLINT_axi_awid     ),
        .s_axi_awaddr   ( MBUS_to_CLINT_axi_awaddr   ),
        .s_axi_awlen    ( MBUS_to_CLINT_axi_awlen    ),
        .s_axi_awsize   ( MBUS_to_CLINT_axi_awsize   ),
        .s_axi_awburst  ( MBUS_to_CLINT_axi_awburst  ),
        .s_axi_awlock   ( MBUS_to_CLINT_axi_awlock   ),
        .s_axi_awcache  ( MBUS_to_CLINT_axi_awcache  ),
        .s_axi_awprot   ( MBUS_to_CLINT_axi_awprot   ),
        .s_axi_awregion ( MBUS_to_CLINT_axi_awregion ),
        .s_axi_awqos    ( MBUS_to_CLINT_axi_awqos    ),
        .s_axi_awvalid  ( MBUS_to_CLINT_axi_awvalid  ),
        .s_axi_awready  ( MBUS_to_CLINT_axi_awready  ),
        .s_axi_wdata    ( MBUS_to_CLINT_axi_wdata    ),
        .s_axi_wstrb    ( MBUS_to_CLINT_axi_wstrb    ),
        .s_axi_wlast    ( MBUS_to_CLINT_axi_wlast    ),
        .s_axi_wvalid   ( MBUS_to_CLINT_axi_wvalid   ),
        .s_axi_wready   ( MBUS_to_CLINT_axi_wready   ),
        .s_axi_bid      ( MBUS_to_CLINT_axi_bid      ),
        .s_axi_bresp    ( MBUS_to_CLINT_axi_bresp    ),
        .s_axi_bvalid   ( MBUS_to_CLINT_axi_bvalid   ),
        .s_axi_bready   ( MBUS_to_CLINT_axi_bready   ),
        .s_axi_arid     ( MBUS_to_CLINT_axi_arid     ),
        .s_axi_araddr   ( MBUS_to_CLINT_axi_araddr   ),
        .s_axi_arlen    ( MBUS_to_CLINT_axi_arlen    ),
        .s_axi_arsize   ( MBUS_to_CLINT_axi_arsize   ),
        .s_axi_arburst  ( MBUS_to_CLINT_axi_arburst  ),
        .s_axi_arlock   ( MBUS_to_CLINT_axi_arlock   ),
        .s_axi_arcache  ( MBUS_to_CLINT_axi_arcache  ),
        .s_axi_arprot   ( MBUS_to_CLINT_axi_arprot   ),
        .s_axi_arregion ( MBUS_to_CLINT_axi_arregion ),
        .s_axi_arqos    ( MBUS_to_CLINT_axi_arqos    ),
        .s_axi_arvalid  ( MBUS_to_CLINT_axi_arvalid  ),
        .s_axi_arready  ( MBUS_to_CLINT_axi_arready  ),
        .s_axi_rid      ( MBUS_to_CLINT_axi_rid      ),
        .s_axi_rdata    ( MBUS_to_CLINT_axi_rdata    ),
        .s_axi_rresp    ( MBUS_to_CLINT_axi_rresp    ),
        .s_axi_rlast    ( MBUS_to_CLINT_axi_rlast    ),
        .s_axi_rvalid   ( MBUS_to_CLINT_axi_rvalid   ),
        .s_axi_rready   ( MBUS_to_CLINT_axi_rready   )
    );

    // Peripheral bus (PBUS)
    peripheral_bus # (
        .LOCAL_DATA_WIDTH   ( PBUS_DATA_WIDTH ),
        .LOCAL_ADDR_WIDTH   ( PBUS_ADDR_WIDTH ),
        .LOCAL_ID_WIDTH     ( PBUS_ID_WIDTH   )
    ) peripheral_bus_u (
        // Clocks and resets
        .main_clock_i   ( MBUS_clk    ),
        .main_reset_ni  ( MBUS_rstn   ),
        .PBUS_clock_i   ( PBUS_clk    ),
        .PBUS_reset_ni  ( PBUS_rstn   ),
        // EMBEDDED ONLY
        .uart_rx_i      ( uart_rx_i & mgmt_uart_inj ),
        .uart_tx_o      ( uart_tx_o      ),
        .gpio_out_o     ( gpio_out_o     ),
        .gpio_in_i      ( gpio_in_i      ),
    `ifdef EMBEDDED
        .spi_sclk_o     ( spi_sclk       ),
        .spi_mosi_o     ( spi_mosi       ),
        .spi_cs_n_o     ( spi_cs_n       ),
        .spi_miso_i     ( spi_miso       ),
    `else
        .spi_sclk_o     (                ),
        .spi_mosi_o     (                ),
        .spi_cs_n_o     (                ),
        .spi_miso_i     ( 1'b0           ),
    `endif
        // Interrupts
        .int_o          ( pbus_int_line  ),
        // AXI slave
        .s_axi_awid     ( MBUS_to_PBUS_axi_awid     ),
        .s_axi_awaddr   ( MBUS_to_PBUS_axi_awaddr   ),
        .s_axi_awlen    ( MBUS_to_PBUS_axi_awlen    ),
        .s_axi_awsize   ( MBUS_to_PBUS_axi_awsize   ),
        .s_axi_awburst  ( MBUS_to_PBUS_axi_awburst  ),
        .s_axi_awlock   ( MBUS_to_PBUS_axi_awlock   ),
        .s_axi_awcache  ( MBUS_to_PBUS_axi_awcache  ),
        .s_axi_awprot   ( MBUS_to_PBUS_axi_awprot   ),
        .s_axi_awregion ( MBUS_to_PBUS_axi_awregion ),
        .s_axi_awqos    ( MBUS_to_PBUS_axi_awqos    ),
        .s_axi_awvalid  ( MBUS_to_PBUS_axi_awvalid  ),
        .s_axi_awready  ( MBUS_to_PBUS_axi_awready  ),
        .s_axi_wdata    ( MBUS_to_PBUS_axi_wdata    ),
        .s_axi_wstrb    ( MBUS_to_PBUS_axi_wstrb    ),
        .s_axi_wlast    ( MBUS_to_PBUS_axi_wlast    ),
        .s_axi_wvalid   ( MBUS_to_PBUS_axi_wvalid   ),
        .s_axi_wready   ( MBUS_to_PBUS_axi_wready   ),
        .s_axi_bid      ( MBUS_to_PBUS_axi_bid      ),
        .s_axi_bresp    ( MBUS_to_PBUS_axi_bresp    ),
        .s_axi_bvalid   ( MBUS_to_PBUS_axi_bvalid   ),
        .s_axi_bready   ( MBUS_to_PBUS_axi_bready   ),
        .s_axi_arid     ( MBUS_to_PBUS_axi_arid     ),
        .s_axi_araddr   ( MBUS_to_PBUS_axi_araddr   ),
        .s_axi_arlen    ( MBUS_to_PBUS_axi_arlen    ),
        .s_axi_arsize   ( MBUS_to_PBUS_axi_arsize   ),
        .s_axi_arburst  ( MBUS_to_PBUS_axi_arburst  ),
        .s_axi_arlock   ( MBUS_to_PBUS_axi_arlock   ),
        .s_axi_arcache  ( MBUS_to_PBUS_axi_arcache  ),
        .s_axi_arprot   ( MBUS_to_PBUS_axi_arprot   ),
        .s_axi_arregion ( MBUS_to_PBUS_axi_arregion ),
        .s_axi_arqos    ( MBUS_to_PBUS_axi_arqos    ),
        .s_axi_arvalid  ( MBUS_to_PBUS_axi_arvalid  ),
        .s_axi_arready  ( MBUS_to_PBUS_axi_arready  ),
        .s_axi_rid      ( MBUS_to_PBUS_axi_rid      ),
        .s_axi_rdata    ( MBUS_to_PBUS_axi_rdata    ),
        .s_axi_rresp    ( MBUS_to_PBUS_axi_rresp    ),
        .s_axi_rlast    ( MBUS_to_PBUS_axi_rlast    ),
        .s_axi_rvalid   ( MBUS_to_PBUS_axi_rvalid   ),
        .s_axi_rready   ( MBUS_to_PBUS_axi_rready   )
    );

`ifdef HPC
    /////////////////////
    // AXI Central DMA //
    /////////////////////

    // AXI-Lite bus from adapter to CDMA control interface
    `DECLARE_AXILITE_BUS(AXILITE_to_CDMA, 32, 32)

    // AXI-lite converter
    xlnx_axi4_to_axilite_d32_converter axi4_to_axilite_cdma_u (
        .aclk           ( CDMA_clk    ),
        .aresetn        ( CDMA_rstn   ),
        // AXI4 slave (from MBUS)
        .s_axi_awid     ( MBUS_to_CDMA_axi_awid           ),
        .s_axi_awaddr   ( MBUS_to_CDMA_axi_awaddr         ),
        .s_axi_awlen    ( MBUS_to_CDMA_axi_awlen          ),
        .s_axi_awsize   ( MBUS_to_CDMA_axi_awsize         ),
        .s_axi_awburst  ( MBUS_to_CDMA_axi_awburst        ),
        .s_axi_awlock   ( MBUS_to_CDMA_axi_awlock         ),
        .s_axi_awcache  ( MBUS_to_CDMA_axi_awcache        ),
        .s_axi_awprot   ( MBUS_to_CDMA_axi_awprot         ),
        .s_axi_awregion ( MBUS_to_CDMA_axi_awregion       ),
        .s_axi_awqos    ( MBUS_to_CDMA_axi_awqos          ),
        .s_axi_awvalid  ( MBUS_to_CDMA_axi_awvalid        ),
        .s_axi_awready  ( MBUS_to_CDMA_axi_awready        ),
        .s_axi_wdata    ( MBUS_to_CDMA_axi_wdata          ),
        .s_axi_wstrb    ( MBUS_to_CDMA_axi_wstrb          ),
        .s_axi_wlast    ( MBUS_to_CDMA_axi_wlast          ),
        .s_axi_wvalid   ( MBUS_to_CDMA_axi_wvalid         ),
        .s_axi_wready   ( MBUS_to_CDMA_axi_wready         ),
        .s_axi_bid      ( MBUS_to_CDMA_axi_bid            ),
        .s_axi_bresp    ( MBUS_to_CDMA_axi_bresp          ),
        .s_axi_bvalid   ( MBUS_to_CDMA_axi_bvalid         ),
        .s_axi_bready   ( MBUS_to_CDMA_axi_bready         ),
        .s_axi_arid     ( MBUS_to_CDMA_axi_arid           ),
        .s_axi_araddr   ( MBUS_to_CDMA_axi_araddr         ),
        .s_axi_arlen    ( MBUS_to_CDMA_axi_arlen          ),
        .s_axi_arsize   ( MBUS_to_CDMA_axi_arsize         ),
        .s_axi_arburst  ( MBUS_to_CDMA_axi_arburst        ),
        .s_axi_arlock   ( MBUS_to_CDMA_axi_arlock         ),
        .s_axi_arcache  ( MBUS_to_CDMA_axi_arcache        ),
        .s_axi_arprot   ( MBUS_to_CDMA_axi_arprot         ),
        .s_axi_arregion ( MBUS_to_CDMA_axi_arregion       ),
        .s_axi_arqos    ( MBUS_to_CDMA_axi_arqos          ),
        .s_axi_arvalid  ( MBUS_to_CDMA_axi_arvalid        ),
        .s_axi_arready  ( MBUS_to_CDMA_axi_arready        ),
        .s_axi_rid      ( MBUS_to_CDMA_axi_rid            ),
        .s_axi_rdata    ( MBUS_to_CDMA_axi_rdata          ),
        .s_axi_rresp    ( MBUS_to_CDMA_axi_rresp          ),
        .s_axi_rlast    ( MBUS_to_CDMA_axi_rlast          ),
        .s_axi_rvalid   ( MBUS_to_CDMA_axi_rvalid         ),
        .s_axi_rready   ( MBUS_to_CDMA_axi_rready         ),
        // AXI4-Lite master (to CDMA control interface)
        .m_axi_awaddr   ( AXILITE_to_CDMA_axilite_awaddr  ),
        .m_axi_awprot   ( AXILITE_to_CDMA_axilite_awprot  ),
        .m_axi_awvalid  ( AXILITE_to_CDMA_axilite_awvalid ),
        .m_axi_awready  ( AXILITE_to_CDMA_axilite_awready ),
        .m_axi_wdata    ( AXILITE_to_CDMA_axilite_wdata   ),
        .m_axi_wstrb    ( AXILITE_to_CDMA_axilite_wstrb   ),
        .m_axi_wvalid   ( AXILITE_to_CDMA_axilite_wvalid  ),
        .m_axi_wready   ( AXILITE_to_CDMA_axilite_wready  ),
        .m_axi_bresp    ( AXILITE_to_CDMA_axilite_bresp   ),
        .m_axi_bvalid   ( AXILITE_to_CDMA_axilite_bvalid  ),
        .m_axi_bready   ( AXILITE_to_CDMA_axilite_bready  ),
        .m_axi_araddr   ( AXILITE_to_CDMA_axilite_araddr  ),
        .m_axi_arprot   ( AXILITE_to_CDMA_axilite_arprot  ),
        .m_axi_arvalid  ( AXILITE_to_CDMA_axilite_arvalid ),
        .m_axi_arready  ( AXILITE_to_CDMA_axilite_arready ),
        .m_axi_rdata    ( AXILITE_to_CDMA_axilite_rdata   ),
        .m_axi_rresp    ( AXILITE_to_CDMA_axilite_rresp   ),
        .m_axi_rvalid   ( AXILITE_to_CDMA_axilite_rvalid  ),
        .m_axi_rready   ( AXILITE_to_CDMA_axilite_rready  )
    );

    // Tie-off unused signals
    assign CDMA_to_MBUS_axi_awid   = '0;
    assign CDMA_to_MBUS_axi_awlock = '0;
    assign CDMA_to_MBUS_axi_awqos  = '0;
    assign CDMA_to_MBUS_axi_arid   = '0;
    assign CDMA_to_MBUS_axi_arlock = '0;
    assign CDMA_to_MBUS_axi_arqos  = '0;
    assign CDMA_to_MBUS_axi_awregion   = '0;
    assign CDMA_to_MBUS_axi_arregion   = '0;

    // AXI CDMA
    xlnx_axi_cdma cdma_u (
        // Clocks & Reset
        .s_axi_lite_aclk    ( CDMA_clk  ),
        .s_axi_lite_aresetn ( CDMA_rstn ),
        // Assume master on MBUS domain
        // TODO: config for HBUS as well
        .m_axi_aclk         ( MBUS_clk  ),
        // Interrupt
        .cdma_introut       ( irq_cdma_to_plic                    ),
        // AXI-Lite Control Interface (from converter)
        .s_axi_lite_awvalid ( AXILITE_to_CDMA_axilite_awvalid     ),
        .s_axi_lite_awready ( AXILITE_to_CDMA_axilite_awready     ),
        .s_axi_lite_awaddr  ( AXILITE_to_CDMA_axilite_awaddr      ),
        .s_axi_lite_wvalid  ( AXILITE_to_CDMA_axilite_wvalid      ),
        .s_axi_lite_wready  ( AXILITE_to_CDMA_axilite_wready      ),
        .s_axi_lite_wdata   ( AXILITE_to_CDMA_axilite_wdata       ),
        // .s_axi_lite_wstrb   (  ), // not present
        .s_axi_lite_bvalid  ( AXILITE_to_CDMA_axilite_bvalid      ),
        .s_axi_lite_bready  ( AXILITE_to_CDMA_axilite_bready      ),
        .s_axi_lite_bresp   ( AXILITE_to_CDMA_axilite_bresp       ),
        .s_axi_lite_arvalid ( AXILITE_to_CDMA_axilite_arvalid     ),
        .s_axi_lite_arready ( AXILITE_to_CDMA_axilite_arready     ),
        .s_axi_lite_araddr  ( AXILITE_to_CDMA_axilite_araddr      ),
        .s_axi_lite_rvalid  ( AXILITE_to_CDMA_axilite_rvalid      ),
        .s_axi_lite_rready  ( AXILITE_to_CDMA_axilite_rready      ),
        .s_axi_lite_rdata   ( AXILITE_to_CDMA_axilite_rdata       ),
        .s_axi_lite_rresp   ( AXILITE_to_CDMA_axilite_rresp       ),
        // AXI4 Master
        .m_axi_awaddr       ( CDMA_to_MBUS_axi_awaddr             ),
        .m_axi_awlen        ( CDMA_to_MBUS_axi_awlen              ),
        .m_axi_awsize       ( CDMA_to_MBUS_axi_awsize             ),
        .m_axi_awburst      ( CDMA_to_MBUS_axi_awburst            ),
        .m_axi_awprot       ( CDMA_to_MBUS_axi_awprot             ),
        .m_axi_awcache      ( CDMA_to_MBUS_axi_awcache            ),
        .m_axi_awvalid      ( CDMA_to_MBUS_axi_awvalid            ),
        .m_axi_awready      ( CDMA_to_MBUS_axi_awready            ),
        .m_axi_wdata        ( CDMA_to_MBUS_axi_wdata              ),
        .m_axi_wstrb        ( CDMA_to_MBUS_axi_wstrb              ),
        .m_axi_wlast        ( CDMA_to_MBUS_axi_wlast              ),
        .m_axi_wvalid       ( CDMA_to_MBUS_axi_wvalid             ),
        .m_axi_wready       ( CDMA_to_MBUS_axi_wready             ),
        .m_axi_bvalid       ( CDMA_to_MBUS_axi_bvalid             ),
        .m_axi_bready       ( CDMA_to_MBUS_axi_bready             ),
        .m_axi_bresp        ( CDMA_to_MBUS_axi_bresp              ),
        .m_axi_araddr       ( CDMA_to_MBUS_axi_araddr             ),
        .m_axi_arlen        ( CDMA_to_MBUS_axi_arlen              ),
        .m_axi_arsize       ( CDMA_to_MBUS_axi_arsize             ),
        .m_axi_arburst      ( CDMA_to_MBUS_axi_arburst            ),
        .m_axi_arprot       ( CDMA_to_MBUS_axi_arprot             ),
        .m_axi_arcache      ( CDMA_to_MBUS_axi_arcache            ),
        .m_axi_arvalid      ( CDMA_to_MBUS_axi_arvalid            ),
        .m_axi_arready      ( CDMA_to_MBUS_axi_arready            ),
        .m_axi_rdata        ( CDMA_to_MBUS_axi_rdata              ),
        .m_axi_rresp        ( CDMA_to_MBUS_axi_rresp              ),
        .m_axi_rlast        ( CDMA_to_MBUS_axi_rlast              ),
        .m_axi_rvalid       ( CDMA_to_MBUS_axi_rvalid             ),
        .m_axi_rready       ( CDMA_to_MBUS_axi_rready             ),
        // Scatter-Gather interface not used
        .cdma_tvect_out ()
    );
`else // HPC not defined
    // CDMA is only on the HPC MBUS: the embedded profile drops it to free
    // LUTs for the DDR3 system cache. Tie off its interrupt line.
    assign irq_cdma_to_plic = 1'b0;
`endif // HPC not defined

// In HPC profile
`ifdef HPC

    ////////////////////
    // DDR4 Channel 1 //
    ////////////////////

    logic ddr4ch1_ddr_rst;
    assign rstn_DDR4CH_1_300MHz = ~ddr4ch1_ddr_rst;

    // DDR channel 1 on MBUS
    ddr4_channel_wrapper # (
        .ENABLE_CACHE       ( 1               ), // Always enabled for DDR4CH_1
        .LOCAL_DATA_WIDTH   ( MBUS_DATA_WIDTH ),
        .LOCAL_ADDR_WIDTH   ( MBUS_ADDR_WIDTH ),
        .LOCAL_ID_WIDTH     ( MBUS_ID_WIDTH   )
    ) ddr4_channel_1_wrapper_u (
        .clock_i              ( MBUS_clk          ),
        .reset_ni             ( MBUS_rstn         ),
        // DDR4 differential clock
        .clk_300mhz_x_p_i     ( clk_300mhz_1_p_i  ),
        .clk_300mhz_x_n_i     ( clk_300mhz_1_n_i  ),
        // Output clock and reset
        .ddr_clk_o            ( clk_DDR4CH_1_300MHz  ),
        .ddr_rst_o            ( ddr4ch1_ddr_rst      ),
        // Connect DDR4 channel 1
        .cx_ddr4_adr          ( c1_ddr4_adr       ),
        .cx_ddr4_ba           ( c1_ddr4_ba        ),
        .cx_ddr4_cke          ( c1_ddr4_cke       ),
        .cx_ddr4_cs_n         ( c1_ddr4_cs_n      ),
        .cx_ddr4_dq           ( c1_ddr4_dq        ),
        .cx_ddr4_dqs_t        ( c1_ddr4_dqs_t     ),
        .cx_ddr4_dqs_c        ( c1_ddr4_dqs_c     ),
        .cx_ddr4_odt          ( c1_ddr4_odt       ),
        .cx_ddr4_parity       ( c1_ddr4_parity    ),
        .cx_ddr4_bg           ( c1_ddr4_bg        ),
        .cx_ddr4_act_n        ( c1_ddr4_act_n     ),
        .cx_ddr4_reset_n      ( c1_ddr4_reset_n   ),
        .cx_ddr4_ck_t         ( c1_ddr4_ck_t      ),
        .cx_ddr4_ck_c         ( c1_ddr4_ck_c      ),
        // AXILITE interface - for ECC status and control - not connected
        .s_ctrl_axilite_awvalid  ( 1'b0  ),
        .s_ctrl_axilite_awready  (       ),
        .s_ctrl_axilite_awaddr   ( 32'd0 ),
        .s_ctrl_axilite_wvalid   ( 1'b0  ),
        .s_ctrl_axilite_wready   (       ),
        .s_ctrl_axilite_wdata    ( 32'd0 ),
        .s_ctrl_axilite_bvalid   (       ),
        .s_ctrl_axilite_bready   ( 1'b1  ),
        .s_ctrl_axilite_bresp    (       ),
        .s_ctrl_axilite_arvalid  ( 1'b0  ),
        .s_ctrl_axilite_arready  (       ),
        .s_ctrl_axilite_araddr   ( 31'd0 ),
        .s_ctrl_axilite_rvalid   (       ),
        .s_ctrl_axilite_rready   ( 1'b1  ),
        .s_ctrl_axilite_rdata    (       ),
        .s_ctrl_axilite_rresp    (       ),
        // Slave interface
        .s_axi_awid           ( MBUS_to_DDR4CH_1_axi_awid     ),
        .s_axi_awaddr         ( MBUS_to_DDR4CH_1_axi_awaddr   ),
        .s_axi_awlen          ( MBUS_to_DDR4CH_1_axi_awlen    ),
        .s_axi_awsize         ( MBUS_to_DDR4CH_1_axi_awsize   ),
        .s_axi_awburst        ( MBUS_to_DDR4CH_1_axi_awburst  ),
        .s_axi_awlock         ( MBUS_to_DDR4CH_1_axi_awlock   ),
        .s_axi_awcache        ( MBUS_to_DDR4CH_1_axi_awcache  ),
        .s_axi_awprot         ( MBUS_to_DDR4CH_1_axi_awprot   ),
        .s_axi_awregion       ( MBUS_to_DDR4CH_1_axi_awregion ),
        .s_axi_awqos          ( MBUS_to_DDR4CH_1_axi_awqos    ),
        .s_axi_awvalid        ( MBUS_to_DDR4CH_1_axi_awvalid  ),
        .s_axi_awready        ( MBUS_to_DDR4CH_1_axi_awready  ),
        .s_axi_wdata          ( MBUS_to_DDR4CH_1_axi_wdata    ),
        .s_axi_wstrb          ( MBUS_to_DDR4CH_1_axi_wstrb    ),
        .s_axi_wlast          ( MBUS_to_DDR4CH_1_axi_wlast    ),
        .s_axi_wvalid         ( MBUS_to_DDR4CH_1_axi_wvalid   ),
        .s_axi_wready         ( MBUS_to_DDR4CH_1_axi_wready   ),
        .s_axi_bid            ( MBUS_to_DDR4CH_1_axi_bid      ),
        .s_axi_bresp          ( MBUS_to_DDR4CH_1_axi_bresp    ),
        .s_axi_bvalid         ( MBUS_to_DDR4CH_1_axi_bvalid   ),
        .s_axi_bready         ( MBUS_to_DDR4CH_1_axi_bready   ),
        .s_axi_arid           ( MBUS_to_DDR4CH_1_axi_arid     ),
        .s_axi_araddr         ( MBUS_to_DDR4CH_1_axi_araddr   ),
        .s_axi_arlen          ( MBUS_to_DDR4CH_1_axi_arlen    ),
        .s_axi_arsize         ( MBUS_to_DDR4CH_1_axi_arsize   ),
        .s_axi_arburst        ( MBUS_to_DDR4CH_1_axi_arburst  ),
        .s_axi_arlock         ( MBUS_to_DDR4CH_1_axi_arlock   ),
        .s_axi_arcache        ( MBUS_to_DDR4CH_1_axi_arcache  ),
        .s_axi_arprot         ( MBUS_to_DDR4CH_1_axi_arprot   ),
        .s_axi_arregion       ( MBUS_to_DDR4CH_1_axi_arregion ),
        .s_axi_arqos          ( MBUS_to_DDR4CH_1_axi_arqos    ),
        .s_axi_arvalid        ( MBUS_to_DDR4CH_1_axi_arvalid  ),
        .s_axi_arready        ( MBUS_to_DDR4CH_1_axi_arready  ),
        .s_axi_rid            ( MBUS_to_DDR4CH_1_axi_rid      ),
        .s_axi_rdata          ( MBUS_to_DDR4CH_1_axi_rdata    ),
        .s_axi_rresp          ( MBUS_to_DDR4CH_1_axi_rresp    ),
        .s_axi_rlast          ( MBUS_to_DDR4CH_1_axi_rlast    ),
        .s_axi_rvalid         ( MBUS_to_DDR4CH_1_axi_rvalid   ),
        .s_axi_rready         ( MBUS_to_DDR4CH_1_axi_rready   )
    );

    ///////////////////
    // HLS CONV2D IP //
    ///////////////////

    // HLS CONV2D -> HBUS
    `DECLARE_AXI_BUS(HLS_gmem0_d512, HBUS_DATA_WIDTH, HBUS_ADDR_WIDTH, HBUS_ID_WIDTH)
    // TODO: Only one HBUS accelerator for now
    `DECLARE_AXI_BUS(s_acc_HBUS, HBUS_DATA_WIDTH, HBUS_ADDR_WIDTH, HBUS_ID_WIDTH)
    // Just pass through the interface
    `ASSIGN_AXI_BUS(s_acc_HBUS, HLS_gmem0_d512)

    hls_conv2d_wrapper # (
        // MBUS parameters
        .MBUS_ADDR_WIDTH ( MBUS_ADDR_WIDTH ),
        .MBUS_DATA_WIDTH ( MBUS_DATA_WIDTH ),
        .MBUS_ID_WIDTH   ( MBUS_ID_WIDTH   ),
        // HBUS parameters
        .HBUS_DATA_WIDTH ( HBUS_DATA_WIDTH ),
        .HBUS_ADDR_WIDTH ( HBUS_ADDR_WIDTH ),
        .HBUS_ID_WIDTH   ( HBUS_ID_WIDTH   )
    ) hls_conv2d_wrapper_u (
        // MBUS clock and reset
        .MBUS_clk_i                 ( MBUS_clk  ),
        .MBUS_rstn_i                ( MBUS_rstn ),
        // HLS IP clock and reset (from HBUS)
        .HLSCONTROL_clk_i          ( HLSCONTROL_clk  ),
        .HLSCONTROL_rstn_i         ( HLSCONTROL_rstn ),
        // Slave for control
        .s_HLSCONTROL_axi_awid     ( MBUS_to_HLSCONTROL_axi_awid     ),
        .s_HLSCONTROL_axi_awaddr   ( MBUS_to_HLSCONTROL_axi_awaddr   ),
        .s_HLSCONTROL_axi_awlen    ( MBUS_to_HLSCONTROL_axi_awlen    ),
        .s_HLSCONTROL_axi_awsize   ( MBUS_to_HLSCONTROL_axi_awsize   ),
        .s_HLSCONTROL_axi_awburst  ( MBUS_to_HLSCONTROL_axi_awburst  ),
        .s_HLSCONTROL_axi_awlock   ( MBUS_to_HLSCONTROL_axi_awlock   ),
        .s_HLSCONTROL_axi_awcache  ( MBUS_to_HLSCONTROL_axi_awcache  ),
        .s_HLSCONTROL_axi_awprot   ( MBUS_to_HLSCONTROL_axi_awprot   ),
        .s_HLSCONTROL_axi_awregion ( MBUS_to_HLSCONTROL_axi_awregion ),
        .s_HLSCONTROL_axi_awqos    ( MBUS_to_HLSCONTROL_axi_awqos    ),
        .s_HLSCONTROL_axi_awvalid  ( MBUS_to_HLSCONTROL_axi_awvalid  ),
        .s_HLSCONTROL_axi_awready  ( MBUS_to_HLSCONTROL_axi_awready  ),
        .s_HLSCONTROL_axi_wdata    ( MBUS_to_HLSCONTROL_axi_wdata    ),
        .s_HLSCONTROL_axi_wstrb    ( MBUS_to_HLSCONTROL_axi_wstrb    ),
        .s_HLSCONTROL_axi_wlast    ( MBUS_to_HLSCONTROL_axi_wlast    ),
        .s_HLSCONTROL_axi_wvalid   ( MBUS_to_HLSCONTROL_axi_wvalid   ),
        .s_HLSCONTROL_axi_wready   ( MBUS_to_HLSCONTROL_axi_wready   ),
        .s_HLSCONTROL_axi_bid      ( MBUS_to_HLSCONTROL_axi_bid      ),
        .s_HLSCONTROL_axi_bresp    ( MBUS_to_HLSCONTROL_axi_bresp    ),
        .s_HLSCONTROL_axi_bvalid   ( MBUS_to_HLSCONTROL_axi_bvalid   ),
        .s_HLSCONTROL_axi_bready   ( MBUS_to_HLSCONTROL_axi_bready   ),
        .s_HLSCONTROL_axi_arid     ( MBUS_to_HLSCONTROL_axi_arid     ),
        .s_HLSCONTROL_axi_araddr   ( MBUS_to_HLSCONTROL_axi_araddr   ),
        .s_HLSCONTROL_axi_arlen    ( MBUS_to_HLSCONTROL_axi_arlen    ),
        .s_HLSCONTROL_axi_arsize   ( MBUS_to_HLSCONTROL_axi_arsize   ),
        .s_HLSCONTROL_axi_arburst  ( MBUS_to_HLSCONTROL_axi_arburst  ),
        .s_HLSCONTROL_axi_arlock   ( MBUS_to_HLSCONTROL_axi_arlock   ),
        .s_HLSCONTROL_axi_arcache  ( MBUS_to_HLSCONTROL_axi_arcache  ),
        .s_HLSCONTROL_axi_arprot   ( MBUS_to_HLSCONTROL_axi_arprot   ),
        .s_HLSCONTROL_axi_arregion ( MBUS_to_HLSCONTROL_axi_arregion ),
        .s_HLSCONTROL_axi_arqos    ( MBUS_to_HLSCONTROL_axi_arqos    ),
        .s_HLSCONTROL_axi_arvalid  ( MBUS_to_HLSCONTROL_axi_arvalid  ),
        .s_HLSCONTROL_axi_arready  ( MBUS_to_HLSCONTROL_axi_arready  ),
        .s_HLSCONTROL_axi_rid      ( MBUS_to_HLSCONTROL_axi_rid      ),
        .s_HLSCONTROL_axi_rdata    ( MBUS_to_HLSCONTROL_axi_rdata    ),
        .s_HLSCONTROL_axi_rresp    ( MBUS_to_HLSCONTROL_axi_rresp    ),
        .s_HLSCONTROL_axi_rlast    ( MBUS_to_HLSCONTROL_axi_rlast    ),
        .s_HLSCONTROL_axi_rvalid   ( MBUS_to_HLSCONTROL_axi_rvalid   ),
        .s_HLSCONTROL_axi_rready   ( MBUS_to_HLSCONTROL_axi_rready   ),
        // Master to HBUS
        .m_HLS_gmem0_d512_axi_awid      ( HLS_gmem0_d512_axi_awid     ),
        .m_HLS_gmem0_d512_axi_awaddr    ( HLS_gmem0_d512_axi_awaddr   ),
        .m_HLS_gmem0_d512_axi_awlen     ( HLS_gmem0_d512_axi_awlen    ),
        .m_HLS_gmem0_d512_axi_awsize    ( HLS_gmem0_d512_axi_awsize   ),
        .m_HLS_gmem0_d512_axi_awburst   ( HLS_gmem0_d512_axi_awburst  ),
        .m_HLS_gmem0_d512_axi_awlock    ( HLS_gmem0_d512_axi_awlock   ),
        .m_HLS_gmem0_d512_axi_awcache   ( HLS_gmem0_d512_axi_awcache  ),
        .m_HLS_gmem0_d512_axi_awprot    ( HLS_gmem0_d512_axi_awprot   ),
        .m_HLS_gmem0_d512_axi_awqos     ( HLS_gmem0_d512_axi_awqos    ),
        .m_HLS_gmem0_d512_axi_awvalid   ( HLS_gmem0_d512_axi_awvalid  ),
        .m_HLS_gmem0_d512_axi_awready   ( HLS_gmem0_d512_axi_awready  ),
        .m_HLS_gmem0_d512_axi_awregion  ( HLS_gmem0_d512_axi_awregion ),
        .m_HLS_gmem0_d512_axi_wdata     ( HLS_gmem0_d512_axi_wdata    ),
        .m_HLS_gmem0_d512_axi_wstrb     ( HLS_gmem0_d512_axi_wstrb    ),
        .m_HLS_gmem0_d512_axi_wlast     ( HLS_gmem0_d512_axi_wlast    ),
        .m_HLS_gmem0_d512_axi_wvalid    ( HLS_gmem0_d512_axi_wvalid   ),
        .m_HLS_gmem0_d512_axi_wready    ( HLS_gmem0_d512_axi_wready   ),
        .m_HLS_gmem0_d512_axi_bid       ( HLS_gmem0_d512_axi_bid      ),
        .m_HLS_gmem0_d512_axi_bresp     ( HLS_gmem0_d512_axi_bresp    ),
        .m_HLS_gmem0_d512_axi_bvalid    ( HLS_gmem0_d512_axi_bvalid   ),
        .m_HLS_gmem0_d512_axi_bready    ( HLS_gmem0_d512_axi_bready   ),
        .m_HLS_gmem0_d512_axi_arid      ( HLS_gmem0_d512_axi_arid     ),
        .m_HLS_gmem0_d512_axi_araddr    ( HLS_gmem0_d512_axi_araddr   ),
        .m_HLS_gmem0_d512_axi_arlen     ( HLS_gmem0_d512_axi_arlen    ),
        .m_HLS_gmem0_d512_axi_arsize    ( HLS_gmem0_d512_axi_arsize   ),
        .m_HLS_gmem0_d512_axi_arburst   ( HLS_gmem0_d512_axi_arburst  ),
        .m_HLS_gmem0_d512_axi_arlock    ( HLS_gmem0_d512_axi_arlock   ),
        .m_HLS_gmem0_d512_axi_arcache   ( HLS_gmem0_d512_axi_arcache  ),
        .m_HLS_gmem0_d512_axi_arprot    ( HLS_gmem0_d512_axi_arprot   ),
        .m_HLS_gmem0_d512_axi_arqos     ( HLS_gmem0_d512_axi_arqos    ),
        .m_HLS_gmem0_d512_axi_arvalid   ( HLS_gmem0_d512_axi_arvalid  ),
        .m_HLS_gmem0_d512_axi_arready   ( HLS_gmem0_d512_axi_arready  ),
        .m_HLS_gmem0_d512_axi_arregion  ( HLS_gmem0_d512_axi_arregion ),
        .m_HLS_gmem0_d512_axi_rid       ( HLS_gmem0_d512_axi_rid      ),
        .m_HLS_gmem0_d512_axi_rdata     ( HLS_gmem0_d512_axi_rdata    ),
        .m_HLS_gmem0_d512_axi_rresp     ( HLS_gmem0_d512_axi_rresp    ),
        .m_HLS_gmem0_d512_axi_rlast     ( HLS_gmem0_d512_axi_rlast    ),
        .m_HLS_gmem0_d512_axi_rvalid    ( HLS_gmem0_d512_axi_rvalid   ),
        .m_HLS_gmem0_d512_axi_rready    ( HLS_gmem0_d512_axi_rready   ),
        // Interrupt
        .hls_interrupt_o                ( irq_hls_to_plic             )
    );

    //////////
    // HBUS //
    //////////

    highperformance_bus # (
        .HBUS_DATA_WIDTH  ( HBUS_DATA_WIDTH ),
        .HBUS_ADDR_WIDTH  ( HBUS_ADDR_WIDTH ),
        .HBUS_ID_WIDTH    ( HBUS_ID_WIDTH   ),
        .MBUS_DATA_WIDTH  ( MBUS_DATA_WIDTH ),
        .MBUS_ADDR_WIDTH  ( MBUS_ADDR_WIDTH ),
        .MBUS_ID_WIDTH    ( MBUS_ID_WIDTH   ),
        // TODO: these are fixed for now
        .NUM_ACC_MASTERS  ( 1 ),
        .NUM_DDR_CHANNELS ( 1 ),
        .NUM_HBM_CHANNELS ( 0 )
    ) highperformance_bus_u (
        // MBUS domain clock and reset
        .MBUS_clk_i          ( MBUS_clk  ),
        .MBUS_rstn_i         ( MBUS_rstn ),
        // From MBUS
        .s_MBUS_axi_awid     ( MBUS_to_HBUS_axi_awid     ),
        .s_MBUS_axi_awaddr   ( MBUS_to_HBUS_axi_awaddr   ),
        .s_MBUS_axi_awlen    ( MBUS_to_HBUS_axi_awlen    ),
        .s_MBUS_axi_awsize   ( MBUS_to_HBUS_axi_awsize   ),
        .s_MBUS_axi_awburst  ( MBUS_to_HBUS_axi_awburst  ),
        .s_MBUS_axi_awlock   ( MBUS_to_HBUS_axi_awlock   ),
        .s_MBUS_axi_awcache  ( MBUS_to_HBUS_axi_awcache  ),
        .s_MBUS_axi_awprot   ( MBUS_to_HBUS_axi_awprot   ),
        .s_MBUS_axi_awregion ( MBUS_to_HBUS_axi_awregion ),
        .s_MBUS_axi_awqos    ( MBUS_to_HBUS_axi_awqos    ),
        .s_MBUS_axi_awvalid  ( MBUS_to_HBUS_axi_awvalid  ),
        .s_MBUS_axi_awready  ( MBUS_to_HBUS_axi_awready  ),
        .s_MBUS_axi_wdata    ( MBUS_to_HBUS_axi_wdata    ),
        .s_MBUS_axi_wstrb    ( MBUS_to_HBUS_axi_wstrb    ),
        .s_MBUS_axi_wlast    ( MBUS_to_HBUS_axi_wlast    ),
        .s_MBUS_axi_wvalid   ( MBUS_to_HBUS_axi_wvalid   ),
        .s_MBUS_axi_wready   ( MBUS_to_HBUS_axi_wready   ),
        .s_MBUS_axi_bid      ( MBUS_to_HBUS_axi_bid      ),
        .s_MBUS_axi_bresp    ( MBUS_to_HBUS_axi_bresp    ),
        .s_MBUS_axi_bvalid   ( MBUS_to_HBUS_axi_bvalid   ),
        .s_MBUS_axi_bready   ( MBUS_to_HBUS_axi_bready   ),
        .s_MBUS_axi_arid     ( MBUS_to_HBUS_axi_arid     ),
        .s_MBUS_axi_araddr   ( MBUS_to_HBUS_axi_araddr   ),
        .s_MBUS_axi_arlen    ( MBUS_to_HBUS_axi_arlen    ),
        .s_MBUS_axi_arsize   ( MBUS_to_HBUS_axi_arsize   ),
        .s_MBUS_axi_arburst  ( MBUS_to_HBUS_axi_arburst  ),
        .s_MBUS_axi_arlock   ( MBUS_to_HBUS_axi_arlock   ),
        .s_MBUS_axi_arcache  ( MBUS_to_HBUS_axi_arcache  ),
        .s_MBUS_axi_arprot   ( MBUS_to_HBUS_axi_arprot   ),
        .s_MBUS_axi_arregion ( MBUS_to_HBUS_axi_arregion ),
        .s_MBUS_axi_arqos    ( MBUS_to_HBUS_axi_arqos    ),
        .s_MBUS_axi_arvalid  ( MBUS_to_HBUS_axi_arvalid  ),
        .s_MBUS_axi_arready  ( MBUS_to_HBUS_axi_arready  ),
        .s_MBUS_axi_rid      ( MBUS_to_HBUS_axi_rid      ),
        .s_MBUS_axi_rdata    ( MBUS_to_HBUS_axi_rdata    ),
        .s_MBUS_axi_rresp    ( MBUS_to_HBUS_axi_rresp    ),
        .s_MBUS_axi_rlast    ( MBUS_to_HBUS_axi_rlast    ),
        .s_MBUS_axi_rvalid   ( MBUS_to_HBUS_axi_rvalid   ),
        .s_MBUS_axi_rready   ( MBUS_to_HBUS_axi_rready   ),
        // To MBUS
        .m_MBUS_axi_awid     ( HBUS_to_MBUS_axi_awid     ),
        .m_MBUS_axi_awaddr   ( HBUS_to_MBUS_axi_awaddr   ),
        .m_MBUS_axi_awlen    ( HBUS_to_MBUS_axi_awlen    ),
        .m_MBUS_axi_awsize   ( HBUS_to_MBUS_axi_awsize   ),
        .m_MBUS_axi_awburst  ( HBUS_to_MBUS_axi_awburst  ),
        .m_MBUS_axi_awlock   ( HBUS_to_MBUS_axi_awlock   ),
        .m_MBUS_axi_awcache  ( HBUS_to_MBUS_axi_awcache  ),
        .m_MBUS_axi_awprot   ( HBUS_to_MBUS_axi_awprot   ),
        .m_MBUS_axi_awregion ( HBUS_to_MBUS_axi_awregion ),
        .m_MBUS_axi_awqos    ( HBUS_to_MBUS_axi_awqos    ),
        .m_MBUS_axi_awvalid  ( HBUS_to_MBUS_axi_awvalid  ),
        .m_MBUS_axi_awready  ( HBUS_to_MBUS_axi_awready  ),
        .m_MBUS_axi_wdata    ( HBUS_to_MBUS_axi_wdata    ),
        .m_MBUS_axi_wstrb    ( HBUS_to_MBUS_axi_wstrb    ),
        .m_MBUS_axi_wlast    ( HBUS_to_MBUS_axi_wlast    ),
        .m_MBUS_axi_wvalid   ( HBUS_to_MBUS_axi_wvalid   ),
        .m_MBUS_axi_wready   ( HBUS_to_MBUS_axi_wready   ),
        .m_MBUS_axi_bid      ( HBUS_to_MBUS_axi_bid      ),
        .m_MBUS_axi_bresp    ( HBUS_to_MBUS_axi_bresp    ),
        .m_MBUS_axi_bvalid   ( HBUS_to_MBUS_axi_bvalid   ),
        .m_MBUS_axi_bready   ( HBUS_to_MBUS_axi_bready   ),
        .m_MBUS_axi_arid     ( HBUS_to_MBUS_axi_arid     ),
        .m_MBUS_axi_araddr   ( HBUS_to_MBUS_axi_araddr   ),
        .m_MBUS_axi_arlen    ( HBUS_to_MBUS_axi_arlen    ),
        .m_MBUS_axi_arsize   ( HBUS_to_MBUS_axi_arsize   ),
        .m_MBUS_axi_arburst  ( HBUS_to_MBUS_axi_arburst  ),
        .m_MBUS_axi_arlock   ( HBUS_to_MBUS_axi_arlock   ),
        .m_MBUS_axi_arcache  ( HBUS_to_MBUS_axi_arcache  ),
        .m_MBUS_axi_arprot   ( HBUS_to_MBUS_axi_arprot   ),
        .m_MBUS_axi_arregion ( HBUS_to_MBUS_axi_arregion ),
        .m_MBUS_axi_arqos    ( HBUS_to_MBUS_axi_arqos    ),
        .m_MBUS_axi_arvalid  ( HBUS_to_MBUS_axi_arvalid  ),
        .m_MBUS_axi_arready  ( HBUS_to_MBUS_axi_arready  ),
        .m_MBUS_axi_rid      ( HBUS_to_MBUS_axi_rid      ),
        .m_MBUS_axi_rdata    ( HBUS_to_MBUS_axi_rdata    ),
        .m_MBUS_axi_rresp    ( HBUS_to_MBUS_axi_rresp    ),
        .m_MBUS_axi_rlast    ( HBUS_to_MBUS_axi_rlast    ),
        .m_MBUS_axi_rvalid   ( HBUS_to_MBUS_axi_rvalid   ),
        .m_MBUS_axi_rready   ( HBUS_to_MBUS_axi_rready   ),
        // From Accelerator(s)
        // NOTE: just one for now
        // TODO: add a CONCAT to support multiple ports
        .s_acc_axi_awid     ( s_acc_HBUS_axi_awid     ),
        .s_acc_axi_awaddr   ( s_acc_HBUS_axi_awaddr   ),
        .s_acc_axi_awlen    ( s_acc_HBUS_axi_awlen    ),
        .s_acc_axi_awsize   ( s_acc_HBUS_axi_awsize   ),
        .s_acc_axi_awburst  ( s_acc_HBUS_axi_awburst  ),
        .s_acc_axi_awlock   ( s_acc_HBUS_axi_awlock   ),
        .s_acc_axi_awcache  ( s_acc_HBUS_axi_awcache  ),
        .s_acc_axi_awprot   ( s_acc_HBUS_axi_awprot   ),
        .s_acc_axi_awregion ( s_acc_HBUS_axi_awregion ),
        .s_acc_axi_awqos    ( s_acc_HBUS_axi_awqos    ),
        .s_acc_axi_awvalid  ( s_acc_HBUS_axi_awvalid  ),
        .s_acc_axi_awready  ( s_acc_HBUS_axi_awready  ),
        .s_acc_axi_wdata    ( s_acc_HBUS_axi_wdata    ),
        .s_acc_axi_wstrb    ( s_acc_HBUS_axi_wstrb    ),
        .s_acc_axi_wlast    ( s_acc_HBUS_axi_wlast    ),
        .s_acc_axi_wvalid   ( s_acc_HBUS_axi_wvalid   ),
        .s_acc_axi_wready   ( s_acc_HBUS_axi_wready   ),
        .s_acc_axi_bid      ( s_acc_HBUS_axi_bid      ),
        .s_acc_axi_bresp    ( s_acc_HBUS_axi_bresp    ),
        .s_acc_axi_bvalid   ( s_acc_HBUS_axi_bvalid   ),
        .s_acc_axi_bready   ( s_acc_HBUS_axi_bready   ),
        .s_acc_axi_arid     ( s_acc_HBUS_axi_arid     ),
        .s_acc_axi_araddr   ( s_acc_HBUS_axi_araddr   ),
        .s_acc_axi_arlen    ( s_acc_HBUS_axi_arlen    ),
        .s_acc_axi_arsize   ( s_acc_HBUS_axi_arsize   ),
        .s_acc_axi_arburst  ( s_acc_HBUS_axi_arburst  ),
        .s_acc_axi_arlock   ( s_acc_HBUS_axi_arlock   ),
        .s_acc_axi_arcache  ( s_acc_HBUS_axi_arcache  ),
        .s_acc_axi_arprot   ( s_acc_HBUS_axi_arprot   ),
        .s_acc_axi_arregion ( s_acc_HBUS_axi_arregion ),
        .s_acc_axi_arqos    ( s_acc_HBUS_axi_arqos    ),
        .s_acc_axi_arvalid  ( s_acc_HBUS_axi_arvalid  ),
        .s_acc_axi_arready  ( s_acc_HBUS_axi_arready  ),
        .s_acc_axi_rid      ( s_acc_HBUS_axi_rid      ),
        .s_acc_axi_rdata    ( s_acc_HBUS_axi_rdata    ),
        .s_acc_axi_rresp    ( s_acc_HBUS_axi_rresp    ),
        .s_acc_axi_rlast    ( s_acc_HBUS_axi_rlast    ),
        .s_acc_axi_rvalid   ( s_acc_HBUS_axi_rvalid   ),
        .s_acc_axi_rready   ( s_acc_HBUS_axi_rready   ),
        // DDR channel 0 on MBUS
        // DDR4 differential clock
        .clk_300mhz_x_p_i     ( clk_300mhz_0_p_i  ),
        .clk_300mhz_x_n_i     ( clk_300mhz_0_n_i  ),
        // DDR4 user clock and reset
        .clk_300MHz_o         ( clk_DDR4CH_0_300MHz  ),
        .rstn_300MHz_o        ( rstn_DDR4CH_0_300MHz ),
        // Connect DDR4 channel 0
        .cx_ddr4_adr          ( c0_ddr4_adr       ),
        .cx_ddr4_ba           ( c0_ddr4_ba        ),
        .cx_ddr4_cke          ( c0_ddr4_cke       ),
        .cx_ddr4_cs_n         ( c0_ddr4_cs_n      ),
        .cx_ddr4_dq           ( c0_ddr4_dq        ),
        .cx_ddr4_dqs_t        ( c0_ddr4_dqs_t     ),
        .cx_ddr4_dqs_c        ( c0_ddr4_dqs_c     ),
        .cx_ddr4_odt          ( c0_ddr4_odt       ),
        .cx_ddr4_parity       ( c0_ddr4_parity    ),
        .cx_ddr4_bg           ( c0_ddr4_bg        ),
        .cx_ddr4_act_n        ( c0_ddr4_act_n     ),
        .cx_ddr4_reset_n      ( c0_ddr4_reset_n   ),
        .cx_ddr4_ck_t         ( c0_ddr4_ck_t      ),
        .cx_ddr4_ck_c         ( c0_ddr4_ck_c      ),
        // AXILITE interface - for ECC status and control - not connected
        .s_ctrl_axilite_awvalid  ( 1'b0  ),
        .s_ctrl_axilite_awready  (       ),
        .s_ctrl_axilite_awaddr   ( '0    ),
        .s_ctrl_axilite_wvalid   ( 1'b0  ),
        .s_ctrl_axilite_wready   (       ),
        .s_ctrl_axilite_wdata    ( '0    ),
        .s_ctrl_axilite_bvalid   (       ),
        .s_ctrl_axilite_bready   ( 1'b1  ),
        .s_ctrl_axilite_bresp    (       ),
        .s_ctrl_axilite_arvalid  ( 1'b0  ),
        .s_ctrl_axilite_arready  (       ),
        .s_ctrl_axilite_araddr   ( '0    ),
        .s_ctrl_axilite_rvalid   (       ),
        .s_ctrl_axilite_rready   ( 1'b1  ),
        .s_ctrl_axilite_rdata    (       ),
        .s_ctrl_axilite_rresp    (       ),
        .s_ctrl_axilite_arprot   ( '0    ),
        .s_ctrl_axilite_wstrb    ( '0    ),
        .s_ctrl_axilite_awprot   ( '0    )
    );
`else // HPC not defined
    // Tie-off HLS interrupt line
    assign irq_hls_to_plic = '0;
`endif // HPC not defined


endmodule : simplyv

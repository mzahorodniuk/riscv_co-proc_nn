// Description: Sensor DMA (step 17): reads one 3-axis sample from an SPI
//              sensor per trigger and writes it into a ring buffer in NNMEM
//              through its own MBUS master, so the CPU never copies a window.
//              Every HOP samples (once WIN are in) it latches where the
//              latest window starts and raises irq_o.
//
//              Per trigger (DRDY rising edge, or every PERIOD cycles):
//                CS low, CMD (0xA8: read from 0x28, auto-increment), 6 bytes
//                X_L X_H Y_L Y_H Z_L Z_H, CS high (mgmt_spi, mode 0);
//                sample i of the ring (i = 0 .. RING_LEN-1) goes to byte 6i
//                of RING_BASE as two strobed word writes (mgmt_axi):
//                  i even: {y, x} to word 3k, z to the low half of word 3k+1
//                  i odd:  x to the high half of word 3k+1, {z, y} to 3k+2
//                with MIRROR also to RING_ODD_BASE at (i - 1) mod RING_LEN, so
//                a window that starts at an odd sample is 4-byte aligned there
//                (FWIN needs that). RING_LEN must be even.
//              An MBUS error stops the DMA (STATUS.err) until EN is set again.
//
//              Registers (word offsets in the 4 KiB range; write whole words):
//                0x00 CTRL          RW [0] EN, [1] SRC (0 DRDY, 1 PERIOD timer),
//                                      [2] MIRROR, [3] EMU (emulator, not the
//                                      pins), [4] IRQ_EN. EN 0 -> 1 restarts
//                                      the stream: ring index, counters, pend,
//                                      err, ovr cleared
//                0x04 STATUS        R  [0] busy, [1] pend, [2] err, [3] ovr (a
//                                      trigger lost while busy), [8] emulator
//                                      built in, [31:16] 0x5344 ("SD")
//                0x08 SPI_CFG       RW [3:0] div, [21:16] samp (as mgmt_spi)
//                0x0C CMD           RW [7:0] sample read command
//                0x10 PERIOD        RW timer trigger period, cycles
//                0x14 RING_BASE     RW even ring base address
//                0x18 RING_ODD_BASE RW mirror ring base address
//                0x1C RING_LEN      RW ring length, samples (even)
//                0x20 WIN           RW window length, samples (<= RING_LEN)
//                0x24 HOP           RW hop, samples
//                0x28 SAMPLE_CNT    R  samples written since EN
//                0x2C WIN_START     R  absolute index of the latest window's start
//                0x30 WIN_IDX       R  ring index of the latest window's start
//                0x34 WIN_CNT       R  windows produced
//                0x38 MISSED        R  windows produced while pend was set
//                0x3C IRQ           RW [0] pend; write 1 to clear
//                0x40..0x64         mgmt_spi's registers, only while EN = 0 (to
//                                   set up a real sensor); else read 0
//                0x80 EMU_PUSH_XY   W  emulator: next sample's {y, x}
//                0x84 EMU_PUSH_Z    W  emulator: [15:0] z, pushes the sample
//                0x88 EMU_LEVEL     RW [9:0] FIFO level, [31] a push was dropped
//                                      (FIFO full); write [0] = 1 to flush
//                0x8C EMU_PERIOD    RW emulator DRDY period, cycles
//                0x800..0xFFF       EMU_PUSH_XY at even words, EMU_PUSH_Z at
//                                   odd ones, so one burst pushes many samples
//              Other offsets read 0. Bursts are split into single words as in
//              nn_coproc_axi. With EMU set (and EN), the emulator runs and the
//              JB pins idle; else the emulator idles.

module sdma_top #(
    parameter int unsigned ID_W   = 5,
    parameter int unsigned ADDR_W = 12,
    parameter bit          EMU    = 1'b1   // build the sensor emulator
) (
    input  logic clk_i,
    input  logic rst_ni,

    // AXI4 slave: registers (MBUS_to_SDMA_0)
    input  logic [  ID_W-1:0] s_axi_awid,
    input  logic [ADDR_W-1:0] s_axi_awaddr,
    input  logic [       7:0] s_axi_awlen,
    input  logic [       1:0] s_axi_awburst,
    input  logic              s_axi_awvalid,
    output logic              s_axi_awready,
    input  logic [      31:0] s_axi_wdata,
    input  logic [       3:0] s_axi_wstrb,
    input  logic              s_axi_wvalid,
    output logic              s_axi_wready,
    output logic [  ID_W-1:0] s_axi_bid,
    output logic [       1:0] s_axi_bresp,
    output logic              s_axi_bvalid,
    input  logic              s_axi_bready,
    input  logic [  ID_W-1:0] s_axi_arid,
    input  logic [ADDR_W-1:0] s_axi_araddr,
    input  logic [       7:0] s_axi_arlen,
    input  logic [       1:0] s_axi_arburst,
    input  logic              s_axi_arvalid,
    output logic              s_axi_arready,
    output logic [  ID_W-1:0] s_axi_rid,
    output logic [      31:0] s_axi_rdata,
    output logic [       1:0] s_axi_rresp,
    output logic              s_axi_rlast,
    output logic              s_axi_rvalid,
    input  logic              s_axi_rready,

    // AXI4 master: the ring writes (SDMA_MASTER)
    output logic [ID_W-1:0] m_axi_awid,
    output logic [    31:0] m_axi_awaddr,
    output logic [     7:0] m_axi_awlen,
    output logic [     2:0] m_axi_awsize,
    output logic [     1:0] m_axi_awburst,
    output logic            m_axi_awlock,
    output logic [     3:0] m_axi_awcache,
    output logic [     2:0] m_axi_awprot,
    output logic [     3:0] m_axi_awqos,
    output logic [     3:0] m_axi_awregion,
    output logic            m_axi_awvalid,
    input  logic            m_axi_awready,
    output logic [    31:0] m_axi_wdata,
    output logic [     3:0] m_axi_wstrb,
    output logic            m_axi_wlast,
    output logic            m_axi_wvalid,
    input  logic            m_axi_wready,
    input  logic [ID_W-1:0] m_axi_bid,
    input  logic [     1:0] m_axi_bresp,
    input  logic            m_axi_bvalid,
    output logic            m_axi_bready,
    output logic [ID_W-1:0] m_axi_arid,
    output logic [    31:0] m_axi_araddr,
    output logic [     7:0] m_axi_arlen,
    output logic [     2:0] m_axi_arsize,
    output logic [     1:0] m_axi_arburst,
    output logic            m_axi_arlock,
    output logic [     3:0] m_axi_arcache,
    output logic [     2:0] m_axi_arprot,
    output logic [     3:0] m_axi_arqos,
    output logic [     3:0] m_axi_arregion,
    output logic            m_axi_arvalid,
    input  logic            m_axi_arready,
    input  logic [ID_W-1:0] m_axi_rid,
    input  logic [    31:0] m_axi_rdata,
    input  logic [     1:0] m_axi_rresp,
    input  logic            m_axi_rlast,
    input  logic            m_axi_rvalid,
    output logic            m_axi_rready,

    // Sensor on Pmod JB
    output logic sens_cs_n_o,
    output logic sens_sclk_o,
    output logic sens_mosi_o,
    input  logic sens_miso_i,
    input  logic sens_drdy_i,

    output logic irq_o
);

    localparam logic [15:0] SDMA_MAGIC = 16'h5344;  // "SD"

    ///////////////
    // Registers //
    ///////////////

    logic        en_q, src_q, mirror_q, emu_q, irq_en_q;
    logic [ 3:0] div_q;
    logic [ 5:0] samp_q;
    logic [ 7:0] cmd_q;
    logic [31:0] period_q, ring_base_q, ring_odd_q, emu_period_q;
    logic [15:0] ring_len_q, win_q, hop_q;
    logic [31:0] sample_cnt_q, win_start_q, win_cnt_q, missed_q;
    logic [15:0] win_idx_q;
    logic        pend_q, err_q, ovr_q;

    ////////////////////////////
    // SPI master and its bus //
    ////////////////////////////

    logic        spi_req, spi_we, spi_ack;
    logic [ 3:0] spi_addr;
    logic [31:0] spi_wdata, spi_rdata;
    logic        m_sclk, m_mosi, m_cs_n, m_miso;

    mgmt_spi spi_u (
        .clk         ( clk_i     ),
        .rst_n       ( rst_ni    ),
        .req         ( spi_req   ),
        .addr        ( spi_addr  ),
        .we          ( spi_we    ),
        .wdata       ( spi_wdata ),
        .ack         ( spi_ack   ),
        .rdata       ( spi_rdata ),
        .icap_we_o   (           ),
        .icap_data_o (           ),
        .sclk_o      ( m_sclk    ),
        .mosi_o      ( m_mosi    ),
        .cs_n_o      ( m_cs_n    ),
        .miso_i      ( m_miso    )
    );

    // Pins or emulator
    logic emu_miso, emu_drdy;
    logic emu_sel;
    assign emu_sel     = EMU && emu_q;
    assign sens_cs_n_o = emu_sel ? 1'b1 : m_cs_n;
    assign sens_sclk_o = emu_sel ? 1'b0 : m_sclk;
    assign sens_mosi_o = emu_sel ? 1'b0 : m_mosi;
    assign m_miso      = emu_sel ? emu_miso : sens_miso_i;

    ///////////////////
    // MBUS master   //
    ///////////////////

    logic        axi_req, axi_ack, axi_err;
    logic [31:0] axi_addr, axi_wdata;
    logic [ 3:0] axi_wstrb;

    mgmt_axi #(
        .ID_WIDTH ( ID_W )
    ) axi_u (
        .clk            ( clk_i          ),
        .rst_n          ( rst_ni         ),
        .req            ( axi_req        ),
        .addr           ( axi_addr       ),
        .we             ( 1'b1           ),
        .wstrb          ( axi_wstrb      ),
        .wdata          ( axi_wdata      ),
        .ack            ( axi_ack        ),
        .rdata          (                ),
        .err_o          ( axi_err        ),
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

    //////////////
    // Triggers //
    //////////////

    logic [2:0]  drdy_s;      // [1:0] synchroniser, [2] previous
    logic        drdy_rise, tmr_tick, trig, trig_pend_q;
    logic [31:0] tmr_q;
    logic        run;         // stream on and not stopped by an error

    assign run       = en_q && !err_q;
    assign drdy_rise = drdy_s[1] && !drdy_s[2];
    assign tmr_tick  = tmr_q >= period_q - 32'd1;
    assign trig      = run && (src_q ? tmr_tick : drdy_rise);

    ///////////////
    // DMA FSM   //
    ///////////////

    typedef enum logic [3:0] {
        D_IDLE,
        D_STAT,   // read mgmt_spi STATUS: stale RX bytes left by the pass-through?
        D_POP,    // drop one
        D_CS,     // CFG: CS low
        D_CMD,    // TX8 command
        D_TX,     // TX8C dummy
        D_RX,     // RX: one sample byte
        D_UNCS,   // CFG: CS high (waits until the engine is idle)
        D_WR,     // ring writes
        D_DONE    // counters, window
    } dstate_e;

    dstate_e     dst_q;
    logic        start;       // a sample read begins
    assign start = dst_q == D_IDLE && trig_pend_q && run;
    logic [2:0]  byte_q;      // sample byte, 0 .. 5
    logic [47:0] smp_q;       // X_L X_H Y_L Y_H Z_L Z_H, X_L in [7:0]
    logic [1:0]  wr_q;        // ring write, 0 .. 3
    logic [15:0] idx_q;       // ring index of the next sample
    logic [15:0] hop_cnt_q;   // samples to the next window, minus 1

    // The ring writes of this sample: [0..1] even ring, [2..3] mirror
    logic [15:0] odd_idx;
    logic [31:0] w_addr [4];
    logic [31:0] w_data [4];
    logic [ 3:0] w_strb [4];

    function automatic void ring_words(input logic [31:0] base, input logic [15:0] i,
                                       input logic [47:0] s,
                                       output logic [31:0] a0, output logic [31:0] d0,
                                       output logic [3:0] s0, output logic [31:0] a1,
                                       output logic [31:0] d1, output logic [3:0] s1);
        logic [31:0] off;
        off = base + 32'(i) * 32'd6;           // byte 6i
        if (!i[0]) begin
            a0 = off;           d0 = s[31:0];                    s0 = 4'b1111;
            a1 = off + 32'd4;   d1 = {16'h0, s[47:32]};          s1 = 4'b0011;
        end else begin
            a0 = off - 32'd2;   d0 = {s[15:0], 16'h0};           s0 = 4'b1100;
            a1 = off + 32'd2;   d1 = s[47:16];                   s1 = 4'b1111;
        end
    endfunction

    assign odd_idx = idx_q == 16'd0 ? ring_len_q - 16'd1 : idx_q - 16'd1;

    always_comb begin
        ring_words(ring_base_q, idx_q,   smp_q, w_addr[0], w_data[0], w_strb[0],
                   w_addr[1], w_data[1], w_strb[1]);
        ring_words(ring_odd_q,  odd_idx, smp_q, w_addr[2], w_data[2], w_strb[2],
                   w_addr[3], w_data[3], w_strb[3]);
    end

    assign axi_req   = dst_q == D_WR;
    assign axi_addr  = w_addr[wr_q];
    assign axi_wdata = w_data[wr_q];
    assign axi_wstrb = w_strb[wr_q];

    // After this sample: next ring index, and the window that ends with it
    logic [15:0] idx_n;
    logic [31:0] cnt_n;
    logic [15:0] start_idx;
    logic        fire;
    assign idx_n     = idx_q == ring_len_q - 16'd1 ? 16'd0 : idx_q + 16'd1;
    assign cnt_n     = sample_cnt_q + 32'd1;
    assign start_idx = idx_n >= win_q ? idx_n - win_q : idx_n + ring_len_q - win_q;
    assign fire      = dst_q == D_DONE && cnt_n >= 32'(win_q) && hop_cnt_q == 16'd0;

    ////////////////////////
    // Register slave     //
    ////////////////////////

    typedef enum logic [2:0] {
        S_IDLE,
        S_RACC,   // decode one read beat
        S_RSPI,   // read from mgmt_spi (pass-through)
        S_RRESP,
        S_WDATA,  // wait for one write beat
        S_WSPI,   // write to mgmt_spi (pass-through)
        S_BRESP
    } sstate_e;

    sstate_e           s_q;
    logic [  ID_W-1:0] id_q;
    logic [ADDR_W-1:0] addr_q;
    logic [       7:0] len_q, beat_q;
    logic [       1:0] burst_q;
    logic [      31:0] rdata_q, wdata_q;

    logic [ADDR_W-1:0] next_addr;
    assign next_addr = (burst_q == 2'b00) ? addr_q : addr_q + ADDR_W'(4);

    logic is_spi, is_push_win, spi_free;
    assign is_spi      = addr_q[ADDR_W-1:6] == (ADDR_W-6)'(1) && addr_q[5:2] <= 4'd9;   // 0x40 .. 0x64
    assign is_push_win = addr_q[ADDR_W-1];                                      // 0x800 .. 0xFFF
    assign spi_free    = dst_q == D_IDLE;

    // Emulator controls
    logic        emu_push_xy, emu_push_z, emu_flush, emu_dropped;
    logic [ 9:0] emu_level;
    logic        wbeat;
    assign wbeat       = s_q == S_WDATA && s_axi_wvalid;
    assign emu_push_xy = wbeat && ((is_push_win && !addr_q[2]) || addr_q == ADDR_W'('h80));
    assign emu_push_z  = wbeat && ((is_push_win &&  addr_q[2]) || addr_q == ADDR_W'('h84));
    assign emu_flush   = wbeat && addr_q == ADDR_W'('h88) && s_axi_wdata[0];

    assign s_axi_arready = s_q == S_IDLE;
    assign s_axi_awready = s_q == S_IDLE && !s_axi_arvalid;
    assign s_axi_wready  = s_q == S_WDATA;
    assign s_axi_rid     = id_q;
    assign s_axi_rdata   = rdata_q;
    assign s_axi_rresp   = 2'b00;
    assign s_axi_rlast   = beat_q == len_q;
    assign s_axi_rvalid  = s_q == S_RRESP;
    assign s_axi_bid     = id_q;
    assign s_axi_bresp   = 2'b00;
    assign s_axi_bvalid  = s_q == S_BRESP;

    // mgmt_spi bus: the DMA while it runs, else the pass-through
    logic irq_clr;
    always_comb begin
        spi_req   = 1'b0;
        spi_we    = 1'b0;
        spi_addr  = 4'd0;
        spi_wdata = 32'h0;
        unique case (dst_q)
            D_STAT: begin spi_req = 1'b1; spi_addr = 4'd1; end
            D_POP:  begin spi_req = 1'b1; spi_addr = 4'd7; end
            D_CS:   begin spi_req = 1'b1; spi_we = 1'b1; spi_addr = 4'd0;
                          spi_wdata = {7'b0, 1'b1, 2'b0, samp_q, 12'b0, div_q}; end
            D_CMD:  begin spi_req = 1'b1; spi_we = 1'b1; spi_addr = 4'd2; spi_wdata = {24'h0, cmd_q}; end
            D_TX:   begin spi_req = 1'b1; spi_we = 1'b1; spi_addr = 4'd3; end
            D_RX:   begin spi_req = 1'b1; spi_addr = 4'd7; end
            D_UNCS: begin spi_req = 1'b1; spi_we = 1'b1; spi_addr = 4'd0;
                          spi_wdata = {7'b0, 1'b0, 2'b0, samp_q, 12'b0, div_q}; end
            default: begin
                spi_req   = (s_q == S_RSPI || s_q == S_WSPI) && spi_free;
                spi_we    = s_q == S_WSPI;
                spi_addr  = addr_q[5:2];
                spi_wdata = wdata_q;
            end
        endcase
    end

    assign irq_clr = wbeat && addr_q == ADDR_W'('h3C) && s_axi_wdata[0];

    ////////////
    // State  //
    ////////////

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            en_q         <= 1'b0;
            src_q        <= 1'b0;
            mirror_q     <= 1'b0;
            emu_q        <= 1'b0;
            irq_en_q     <= 1'b0;
            div_q        <= 4'd3;
            samp_q       <= 6'd4;
            cmd_q        <= 8'hA8;
            period_q     <= 32'd48077;       // 416 Hz at 20 MHz
            ring_base_q  <= 32'h0005_0000;
            ring_odd_q   <= 32'h0005_3000;
            ring_len_q   <= 16'd2048;
            win_q        <= 16'd208;
            hop_q        <= 16'd104;
            emu_period_q <= 32'd48077;
            sample_cnt_q <= '0;
            win_start_q  <= '0;
            win_idx_q    <= '0;
            win_cnt_q    <= '0;
            missed_q     <= '0;
            pend_q       <= 1'b0;
            err_q        <= 1'b0;
            ovr_q        <= 1'b0;
            drdy_s       <= '0;
            tmr_q        <= '0;
            trig_pend_q  <= 1'b0;
            dst_q        <= D_IDLE;
            byte_q       <= '0;
            smp_q        <= '0;
            wr_q         <= '0;
            idx_q        <= '0;
            hop_cnt_q    <= '0;
            s_q          <= S_IDLE;
            id_q         <= '0;
            addr_q       <= '0;
            len_q        <= '0;
            beat_q       <= '0;
            burst_q      <= 2'b01;
            rdata_q      <= '0;
            wdata_q      <= '0;
        end else begin
            //////////////
            // Triggers //
            //////////////
            drdy_s <= {drdy_s[1:0], emu_sel ? emu_drdy : sens_drdy_i};
            tmr_q  <= (!run || !src_q || tmr_tick) ? '0 : tmr_q + 32'd1;
            if (trig) begin
                if (trig_pend_q && !start) ovr_q <= 1'b1;
                trig_pend_q <= 1'b1;
            end

            /////////
            // DMA //
            /////////
            unique case (dst_q)
                D_IDLE: if (start) begin
                    trig_pend_q <= trig;    // one arriving now waits for the next round
                    dst_q       <= D_STAT;
                end
                D_STAT: if (spi_ack) dst_q <= spi_rdata[6:4] != 3'd0 ? D_POP : D_CS;
                D_POP:  if (spi_ack) dst_q <= D_STAT;
                D_CS:   if (spi_ack) dst_q <= D_CMD;
                D_CMD:  if (spi_ack) begin byte_q <= '0; dst_q <= D_TX; end
                D_TX:   if (spi_ack) dst_q <= D_RX;
                D_RX:   if (spi_ack) begin
                    smp_q  <= {spi_rdata[7:0], smp_q[47:8]};
                    byte_q <= byte_q + 3'd1;
                    dst_q  <= byte_q == 3'd5 ? D_UNCS : D_TX;
                end
                D_UNCS: if (spi_ack) begin wr_q <= '0; dst_q <= D_WR; end
                D_WR: if (axi_ack) begin
                    if (axi_err) begin
                        err_q <= 1'b1;
                        dst_q <= D_IDLE;
                    end else if (wr_q == (mirror_q ? 2'd3 : 2'd1)) begin
                        dst_q <= D_DONE;
                    end else begin
                        wr_q <= wr_q + 2'd1;
                    end
                end
                D_DONE: begin
                    sample_cnt_q <= cnt_n;
                    idx_q        <= idx_n;
                    if (cnt_n >= 32'(win_q))
                        hop_cnt_q <= hop_cnt_q == 16'd0 ? (hop_q == 16'd0 ? 16'd0 : hop_q - 16'd1)
                                                        : hop_cnt_q - 16'd1;
                    if (fire) begin
                        win_start_q <= cnt_n - 32'(win_q);
                        win_idx_q   <= start_idx;
                        win_cnt_q   <= win_cnt_q + 32'd1;
                        if (pend_q && !irq_clr) missed_q <= missed_q + 32'd1;
                    end
                    dst_q <= D_IDLE;
                end
                default: dst_q <= D_IDLE;
            endcase

            if (fire)         pend_q <= 1'b1;
            else if (irq_clr) pend_q <= 1'b0;

            ////////////////////
            // Register slave //
            ////////////////////
            unique case (s_q)
                S_IDLE: begin
                    beat_q <= '0;
                    if (s_axi_arvalid) begin
                        id_q    <= s_axi_arid;
                        addr_q  <= {s_axi_araddr[ADDR_W-1:2], 2'b00};
                        len_q   <= s_axi_arlen;
                        burst_q <= s_axi_arburst;
                        s_q     <= S_RACC;
                    end else if (s_axi_awvalid) begin
                        id_q    <= s_axi_awid;
                        addr_q  <= {s_axi_awaddr[ADDR_W-1:2], 2'b00};
                        len_q   <= s_axi_awlen;
                        burst_q <= s_axi_awburst;
                        s_q     <= S_WDATA;
                    end
                end

                S_RACC: begin
                    s_q <= S_RRESP;
                    if (is_spi && !en_q) s_q <= S_RSPI;
                    unique case (addr_q)
                        'h00: rdata_q <= {27'b0, irq_en_q, emu_q, mirror_q, src_q, en_q};
                        'h04: rdata_q <= {SDMA_MAGIC, 7'b0, EMU, 4'b0, ovr_q, err_q, pend_q, dst_q != D_IDLE};
                        'h08: rdata_q <= {10'b0, samp_q, 12'b0, div_q};
                        'h0C: rdata_q <= {24'b0, cmd_q};
                        'h10: rdata_q <= period_q;
                        'h14: rdata_q <= ring_base_q;
                        'h18: rdata_q <= ring_odd_q;
                        'h1C: rdata_q <= {16'b0, ring_len_q};
                        'h20: rdata_q <= {16'b0, win_q};
                        'h24: rdata_q <= {16'b0, hop_q};
                        'h28: rdata_q <= sample_cnt_q;
                        'h2C: rdata_q <= win_start_q;
                        'h30: rdata_q <= {16'b0, win_idx_q};
                        'h34: rdata_q <= win_cnt_q;
                        'h38: rdata_q <= missed_q;
                        'h3C: rdata_q <= {31'b0, pend_q};
                        'h88: rdata_q <= EMU ? {emu_dropped, 21'b0, emu_level} : 32'h0;
                        'h8C: rdata_q <= EMU ? emu_period_q : 32'h0;
                        default: rdata_q <= 32'h0;
                    endcase
                end

                S_RSPI: if (spi_ack && spi_free) begin
                    rdata_q <= spi_rdata;
                    s_q     <= S_RRESP;
                end

                S_RRESP: if (s_axi_rready) begin
                    if (beat_q == len_q) s_q <= S_IDLE;
                    else begin
                        beat_q <= beat_q + 1'b1;
                        addr_q <= next_addr;
                        s_q    <= S_RACC;
                    end
                end

                S_WDATA: if (s_axi_wvalid) begin
                    wdata_q <= s_axi_wdata;
                    if (is_spi && !en_q) s_q <= S_WSPI;
                    else begin
                        unique case (addr_q)
                            'h00: begin
                                en_q     <= s_axi_wdata[0];
                                src_q    <= s_axi_wdata[1];
                                mirror_q <= s_axi_wdata[2];
                                emu_q    <= s_axi_wdata[3];
                                irq_en_q <= s_axi_wdata[4];
                                if (s_axi_wdata[0] && !en_q) begin
                                    // Restart the stream
                                    sample_cnt_q <= '0;
                                    win_start_q  <= '0;
                                    win_idx_q    <= '0;
                                    win_cnt_q    <= '0;
                                    missed_q     <= '0;
                                    pend_q       <= 1'b0;
                                    err_q        <= 1'b0;
                                    ovr_q        <= 1'b0;
                                    trig_pend_q  <= 1'b0;
                                    idx_q        <= '0;
                                    hop_cnt_q    <= '0;
                                end
                            end
                            'h08: begin div_q <= s_axi_wdata[3:0]; samp_q <= s_axi_wdata[21:16]; end
                            'h0C: cmd_q        <= s_axi_wdata[7:0];
                            'h10: period_q     <= s_axi_wdata;
                            'h14: ring_base_q  <= s_axi_wdata;
                            'h18: ring_odd_q   <= s_axi_wdata;
                            'h1C: ring_len_q   <= s_axi_wdata[15:0];
                            'h20: win_q        <= s_axi_wdata[15:0];
                            'h24: hop_q        <= s_axi_wdata[15:0];
                            'h8C: emu_period_q <= s_axi_wdata;
                            default: ;
                        endcase
                        if (beat_q == len_q) s_q <= S_BRESP;
                        else begin
                            beat_q <= beat_q + 1'b1;
                            addr_q <= next_addr;
                        end
                    end
                end

                S_WSPI: if (spi_ack && spi_free) begin
                    if (beat_q == len_q) s_q <= S_BRESP;
                    else begin
                        beat_q <= beat_q + 1'b1;
                        addr_q <= next_addr;
                        s_q    <= S_WDATA;
                    end
                end

                S_BRESP: if (s_axi_bready) s_q <= S_IDLE;

                default: s_q <= S_IDLE;
            endcase
        end
    end

    assign irq_o = pend_q && irq_en_q;

    //////////////
    // Emulator //
    //////////////

    if (EMU) begin : gen_emu
        sens_emu emu_u (
            .clk         ( clk_i        ),
            .rst_n       ( rst_ni       ),
            .active_i    ( emu_sel && run ),
            .period_i    ( emu_period_q ),
            .push_xy_i   ( emu_push_xy  ),
            .push_z_i    ( emu_push_z   ),
            .push_data_i ( s_axi_wdata  ),
            .flush_i     ( emu_flush    ),
            .level_o     ( emu_level    ),
            .dropped_o   ( emu_dropped  ),
            .sclk_i      ( emu_sel ? m_sclk : 1'b0 ),
            .mosi_i      ( emu_sel ? m_mosi : 1'b0 ),
            .cs_n_i      ( emu_sel ? m_cs_n : 1'b1 ),
            .miso_o      ( emu_miso     ),
            .drdy_o      ( emu_drdy     ),
            .sample_o    (              ),
            .ovr_o       (              )
        );
    end else begin : gen_no_emu
        assign emu_level   = '0;
        assign emu_dropped = 1'b0;
        assign emu_miso    = 1'b0;
        assign emu_drdy    = 1'b0;
    end

endmodule

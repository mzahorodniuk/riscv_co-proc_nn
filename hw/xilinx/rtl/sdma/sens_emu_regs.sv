// Description: Registers of the sensor emulator when the core reads the sensor
//              itself (step 19, no sensor DMA): an AXI4 slave on MBUS (SDMA_0)
//              around sens_emu, with sdma_top's offsets for what the emulator
//              has, so sw/host/sdma_feed.py feeds it unchanged. Test only: the
//              core's AXI Quad SPI on PBUS reaches the emulator or Pmod JB
//              (simplyv.sv), and DRDY is its interrupt (PLIC line 7).
//
//              Registers (word offsets in the 4 KiB range; write whole words):
//                0x00 CTRL        RW [0] EN (the emulator releases samples),
//                                    [3] EMU (the Quad SPI and DRDY on the
//                                    emulator, not the JB pins). EN 0 -> 1
//                                    clears SAMPLE_CNT and EMU_OVR
//                0x04 STATUS      R  [1] DRDY, [8] emulator built in,
//                                    [31:16] 0x5345 ("SE")
//                0x28 SAMPLE_CNT  R  samples released since EN
//                0x80 EMU_PUSH_XY W  next sample's {y, x}
//                0x84 EMU_PUSH_Z  W  [15:0] z, pushes the sample
//                0x88 EMU_LEVEL   RW [9:0] FIFO level, [31] a push was dropped
//                                    (FIFO full); write [0] = 1 to flush
//                0x8C EMU_PERIOD  RW sample period, cycles
//                0x90 EMU_OVR     R  samples released over one that was never
//                                    read, since EN (the core was too late)
//                0x800..0xFFF     EMU_PUSH_XY at even words, EMU_PUSH_Z at odd
//                                 ones, so one burst pushes many samples
//              Other offsets read 0. Bursts are split into single words as in
//              sdma_top. Without the emulator (EMU = 0) only CTRL and STATUS
//              remain, and EMU is 0.

module sens_emu_regs #(
    parameter int unsigned ID_W   = 5,
    parameter int unsigned ADDR_W = 12,
    parameter bit          EMU    = 1'b1   // build the sensor emulator
) (
    input  logic clk_i,
    input  logic rst_ni,

    // AXI4 slave (MBUS_to_SDMA_0)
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

    // SPI slave and data-ready (from / to the Quad SPI, through simplyv's mux)
    output logic emu_sel_o,   // CTRL.EMU: the emulator, not the JB pins
    input  logic sclk_i,
    input  logic mosi_i,
    input  logic cs_n_i,
    output logic miso_o,
    output logic drdy_o
);

    localparam logic [15:0] EMU_MAGIC = 16'h5345;  // "SE"

    logic        en_q, emu_q;
    logic [31:0] emu_period_q, sample_cnt_q, ovr_cnt_q;

    assign emu_sel_o = EMU && emu_q;

    ////////////////////
    // Register slave //
    ////////////////////

    typedef enum logic [2:0] {
        S_IDLE,
        S_RACC,   // decode one read beat
        S_RRESP,
        S_WDATA,  // wait for one write beat
        S_BRESP
    } sstate_e;

    sstate_e           s_q;
    logic [  ID_W-1:0] id_q;
    logic [ADDR_W-1:0] addr_q;
    logic [       7:0] len_q, beat_q;
    logic [       1:0] burst_q;
    logic [      31:0] rdata_q;

    logic [ADDR_W-1:0] next_addr;
    assign next_addr = (burst_q == 2'b00) ? addr_q : addr_q + ADDR_W'(4);

    logic is_push_win;
    assign is_push_win = addr_q[ADDR_W-1];   // 0x800 .. 0xFFF

    // Emulator controls
    logic        emu_push_xy, emu_push_z, emu_flush, emu_dropped, emu_drdy;
    logic        emu_sample, emu_ovr;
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

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            en_q         <= 1'b0;
            emu_q        <= 1'b0;
            emu_period_q <= 32'd48077;       // 416 Hz at 20 MHz
            sample_cnt_q <= '0;
            ovr_cnt_q    <= '0;
            s_q          <= S_IDLE;
            id_q         <= '0;
            addr_q       <= '0;
            len_q        <= '0;
            beat_q       <= '0;
            burst_q      <= 2'b01;
            rdata_q      <= '0;
        end else begin
            if (emu_sample) sample_cnt_q <= sample_cnt_q + 32'd1;
            if (emu_ovr)    ovr_cnt_q    <= ovr_cnt_q + 32'd1;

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
                    unique case (addr_q)
                        'h00: rdata_q <= {28'b0, emu_q, 2'b0, en_q};
                        'h04: rdata_q <= {EMU_MAGIC, 7'b0, EMU, 6'b0, emu_drdy, 1'b0};
                        'h28: rdata_q <= EMU ? sample_cnt_q : 32'h0;
                        'h88: rdata_q <= EMU ? {emu_dropped, 21'b0, emu_level} : 32'h0;
                        'h8C: rdata_q <= EMU ? emu_period_q : 32'h0;
                        'h90: rdata_q <= EMU ? ovr_cnt_q : 32'h0;
                        default: rdata_q <= 32'h0;
                    endcase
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
                    unique case (addr_q)
                        'h00: begin
                            en_q  <= s_axi_wdata[0];
                            emu_q <= s_axi_wdata[3];
                            if (s_axi_wdata[0] && !en_q) begin
                                sample_cnt_q <= '0;
                                ovr_cnt_q    <= '0;
                            end
                        end
                        'h8C: emu_period_q <= s_axi_wdata;
                        default: ;
                    endcase
                    if (beat_q == len_q) s_q <= S_BRESP;
                    else begin
                        beat_q <= beat_q + 1'b1;
                        addr_q <= next_addr;
                    end
                end

                S_BRESP: if (s_axi_bready) s_q <= S_IDLE;

                default: s_q <= S_IDLE;
            endcase
        end
    end

    //////////////
    // Emulator //
    //////////////

    if (EMU) begin : gen_emu
        sens_emu emu_u (
            .clk         ( clk_i        ),
            .rst_n       ( rst_ni       ),
            .active_i    ( en_q         ),
            .period_i    ( emu_period_q ),
            .push_xy_i   ( emu_push_xy  ),
            .push_z_i    ( emu_push_z   ),
            .push_data_i ( s_axi_wdata  ),
            .flush_i     ( emu_flush    ),
            .level_o     ( emu_level    ),
            .dropped_o   ( emu_dropped  ),
            .sclk_i      ( emu_sel_o ? sclk_i : 1'b0 ),
            .mosi_i      ( emu_sel_o ? mosi_i : 1'b0 ),
            .cs_n_i      ( emu_sel_o ? cs_n_i : 1'b1 ),
            .miso_o      ( miso_o       ),
            .drdy_o      ( emu_drdy     ),
            .sample_o    ( emu_sample   ),
            .ovr_o       ( emu_ovr      )
        );
    end else begin : gen_no_emu
        assign emu_level   = '0;
        assign emu_dropped = 1'b0;
        assign miso_o      = 1'b0;
        assign emu_drdy    = 1'b0;
        assign emu_sample  = 1'b0;
        assign emu_ovr     = 1'b0;
    end

    assign drdy_o = emu_drdy;

endmodule

// Description: SPI master for the W5500 on Pmod JA (mode 0, MSB first).
//              A transfer is 8 or 32 bits. The CPU queues one transfer in a
//              holding register while the previous one shifts, so a stream of
//              32-bit transfers runs back to back. What comes in on MISO goes
//              nowhere, into a 4-word RX FIFO, or straight to the ICAP.
//
//              SCLK = clk / (2 * (div + 1)). MISO is sampled `samp` cycles
//              after the cycle that raises SCLK (0 .. 2 * (div + 1)), so the
//              sample point can be swept on the board for the cable at hand.
//
//              Bus registers (word offsets in addr):
//                0 CFG    RW  [3:0] div, [21:16] samp, [24] cs (1 = CS low).
//                             A write waits until the engine is idle.
//                1 STATUS R   [0] busy, [1] holding full, [6:4] RX FIFO count
//                2 TX8    W   8 bits, discard MISO
//                3 TX8C   W   8 bits, MISO byte into the RX FIFO
//                4 TX32   W   32 bits ([31:24] first), discard MISO
//                5 TX32C  W   32 bits, MISO word into the RX FIFO
//                6 TX32I  W   32 bits, MISO word to the ICAP
//                7 RX     R   pop the RX FIFO (first byte in [31:24], or
//                             [7:0] for 8 bits); waits for a pending capture
//                8 RXLE   R   the same, bytes reversed (first byte in [7:0])
//                9 TX32LE W   32 bits, [7:0] first, discard MISO
//              Writes to TX* wait while the holding register is full. At
//              most 4 captures may be outstanding beyond the RX reads, or
//              the next TX write waits forever.

module mgmt_spi (
    input  logic        clk,
    input  logic        rst_n,

    // CPU bus (req held until ack)
    input  logic        req,
    input  logic [3:0]  addr,
    input  logic        we,
    input  logic [31:0] wdata,
    output logic        ack,
    output logic [31:0] rdata,

    // Received words routed to the ICAP (TX32I)
    output logic        icap_we_o,
    output logic [31:0] icap_data_o,

    // Pins
    output logic        sclk_o,
    output logic        mosi_o,
    output logic        cs_n_o,
    input  logic        miso_i
);

    localparam int MAX_SAMP = 32;

    typedef enum logic [1:0] { DST_NONE, DST_FIFO, DST_ICAP } dst_e;

    // Configuration
    logic [3:0] div_q;
    logic [5:0] samp_q;
    logic       cs_q;

    // Holding register
    logic        hold_valid_q;
    logic [31:0] hold_data_q;
    logic        hold_w32_q;
    dst_e        hold_dst_q;

    // Shift engine
    logic        busy_q;
    logic [31:0] tx_sh_q;
    logic [31:0] rx_sh_q;
    dst_e        dst_q;
    logic [5:0]  bits_left_q;   // bits still to shift out
    logic [5:0]  caps_left_q;   // MISO samples still to take
    logic [4:0]  phase_q;       // 0 .. 2 * (div + 1) - 1
    logic [MAX_SAMP:0] strobe_q;

    // Pins (IOB registers)
    (* IOB = "TRUE" *) logic sclk_q;
    (* IOB = "TRUE" *) logic mosi_q;
    (* IOB = "TRUE" *) logic cs_n_q;
    (* IOB = "TRUE" *) logic miso_q;

    // RX FIFO, 4 words
    logic [31:0] fifo_q [4];
    logic [1:0]  fifo_wp_q, fifo_rp_q;
    logic [2:0]  fifo_cnt_q;

    logic [4:0] half;
    assign half = {1'b0, div_q} + 5'd1;

    // A capture is outstanding (somewhere between the holding register and
    // the end of the shift) that will land in the FIFO
    logic cap_pending;
    assign cap_pending = (hold_valid_q && hold_dst_q == DST_FIFO) ||
                         (busy_q && dst_q == DST_FIFO);

    // Bus decode
    logic is_tx, tx_ok, cfg_ok, rx_ok, rx_pop;
    assign is_tx  = we && (addr inside {4'd2, 4'd3, 4'd4, 4'd5, 4'd6, 4'd9});
    assign tx_ok  = req && is_tx && !hold_valid_q;
    assign cfg_ok = req && we && addr == 4'd0 && !hold_valid_q && !busy_q;
    assign rx_ok  = req && !we && (addr == 4'd7 || addr == 4'd8) &&
                    (fifo_cnt_q != 0 || !cap_pending);
    assign rx_pop = rx_ok && fifo_cnt_q != 0;

    always_comb begin
        ack = 1'b0;
        if (req) begin
            if (we) ack = is_tx ? tx_ok : (addr == 4'd0 ? cfg_ok : 1'b1);
            else    ack = (addr == 4'd7 || addr == 4'd8) ? rx_ok : 1'b1;
        end
    end

    logic [31:0] fifo_head;
    assign fifo_head = fifo_cnt_q != 0 ? fifo_q[fifo_rp_q] : 32'h0;

    always_comb begin
        unique case (addr)
            4'd0:    rdata = {7'b0, cs_q, 2'b0, samp_q, 12'b0, div_q};
            4'd1:    rdata = {25'b0, fifo_cnt_q, 2'b0, hold_valid_q, busy_q};
            4'd7:    rdata = fifo_head;
            4'd8:    rdata = {fifo_head[7:0], fifo_head[15:8], fifo_head[23:16], fifo_head[31:24]};
            default: rdata = 32'h0;
        endcase
    end

    // Engine
    logic shift_end, cap_now, done;
    logic [4:0] phase_n;
    assign shift_end = busy_q && bits_left_q != 0 && phase_q == {half[3:0], 1'b0} - 5'd1;
    assign phase_n   = shift_end ? 5'd0 : phase_q + 5'd1;
    assign cap_now   = strobe_q[samp_q];
    assign done      = busy_q && bits_left_q == 0 && caps_left_q == 0;

    logic [31:0] rx_word;
    assign rx_word = cap_now ? {rx_sh_q[30:0], miso_q} : rx_sh_q;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            div_q        <= 4'd3;
            samp_q       <= 6'd0;
            cs_q         <= 1'b0;
            hold_valid_q <= 1'b0;
            hold_data_q  <= '0;
            hold_w32_q   <= 1'b0;
            hold_dst_q   <= DST_NONE;
            busy_q       <= 1'b0;
            tx_sh_q      <= '0;
            rx_sh_q      <= '0;
            dst_q        <= DST_NONE;
            bits_left_q  <= '0;
            caps_left_q  <= '0;
            phase_q      <= '0;
            strobe_q     <= '0;
            sclk_q       <= 1'b0;
            mosi_q       <= 1'b0;
            cs_n_q       <= 1'b1;
            miso_q       <= 1'b0;
            fifo_wp_q    <= '0;
            fifo_rp_q    <= '0;
            fifo_cnt_q   <= '0;
            icap_we_o    <= 1'b0;
            icap_data_o  <= '0;
        end else begin
            miso_q    <= miso_i;
            cs_n_q    <= ~cs_q;
            icap_we_o <= 1'b0;

            if (cfg_ok) begin
                div_q  <= wdata[3:0];
                samp_q <= wdata[21:16] > MAX_SAMP ? 6'(MAX_SAMP) : wdata[21:16];
                cs_q   <= wdata[24];
            end

            if (tx_ok) begin
                hold_valid_q <= 1'b1;
                hold_w32_q   <= !(addr == 4'd2 || addr == 4'd3);
                hold_data_q  <= addr == 4'd9 ? {wdata[7:0], wdata[15:8], wdata[23:16], wdata[31:24]} :
                                (addr == 4'd2 || addr == 4'd3) ? {wdata[7:0], 24'h0} : wdata;
                hold_dst_q   <= (addr == 4'd3 || addr == 4'd5) ? DST_FIFO :
                                addr == 4'd6 ? DST_ICAP : DST_NONE;
            end

            // MISO strobes: one per rising SCLK, delayed by up to MAX_SAMP
            strobe_q <= {strobe_q[MAX_SAMP-1:0],
                         busy_q && bits_left_q != 0 && phase_q == half - 5'd1};

            if (!busy_q) begin
                sclk_q <= 1'b0;
                // A FIFO capture starts only if its word will have room
                if (hold_valid_q && !(hold_dst_q == DST_FIFO && fifo_cnt_q == 3'd4)) begin
                    busy_q       <= 1'b1;
                    hold_valid_q <= 1'b0;
                    tx_sh_q      <= hold_data_q;
                    dst_q        <= hold_dst_q;
                    bits_left_q  <= hold_w32_q ? 6'd32 : 6'd8;
                    caps_left_q  <= hold_w32_q ? 6'd32 : 6'd8;
                    phase_q      <= '0;
                    rx_sh_q      <= '0;
                    mosi_q       <= hold_data_q[31];
                end
            end else begin
                if (bits_left_q != 0) begin
                    // SCLK low for phases 0 .. half-1, high for half .. 2*half-1;
                    // MOSI moves with the falling edge (phase 0)
                    sclk_q  <= bits_left_q == 6'd1 && shift_end ? 1'b0 : phase_n >= half;
                    phase_q <= phase_n;
                    if (shift_end) begin
                        bits_left_q <= bits_left_q - 6'd1;
                        tx_sh_q     <= {tx_sh_q[30:0], 1'b0};
                        mosi_q      <= tx_sh_q[30];
                    end
                end else begin
                    sclk_q <= 1'b0;
                end
                if (cap_now && caps_left_q != 0) begin
                    rx_sh_q     <= rx_word;
                    caps_left_q <= caps_left_q - 6'd1;
                end
                if (done) begin
                    busy_q <= 1'b0;
                    if (dst_q == DST_FIFO) begin
                        fifo_q[fifo_wp_q] <= rx_sh_q;
                        fifo_wp_q         <= fifo_wp_q + 2'd1;
                    end
                    if (dst_q == DST_ICAP) begin
                        icap_we_o   <= 1'b1;
                        icap_data_o <= rx_sh_q;
                    end
                end
            end

            // FIFO count: a push at `done` and a pop on the bus may coincide
            fifo_cnt_q <= fifo_cnt_q + 3'(done && dst_q == DST_FIFO) - 3'(rx_pop);
            if (rx_pop) fifo_rp_q <= fifo_rp_q + 2'd1;
        end
    end

    assign sclk_o = sclk_q;
    assign mosi_o = mosi_q;
    assign cs_n_o = cs_n_q;

endmodule

// Description: Sensor emulator (steps 17 and 19): an SPI slave that answers
//              like the "sensor contract" (LSM6DSO register layout), fed with
//              samples by the CPU or the host instead of an accelerometer.
//              Read by the sensor DMA (sdma_top) or by the core through the
//              AXI Quad SPI (sens_emu_regs).
//
//              SPI mode 0, MSB first; SCLK, MOSI and CS_n are oversampled
//              (2-FF synchronisers), so SCLK must stay well below clk / 4
//              (2.5 MHz at 20 MHz is the contract). The first byte of a
//              transfer is the command, [7] read and [6:0] the register;
//              each further byte reads the next register (auto-increment):
//                0x0F WHO_AM_I  0x6C
//                0x28..0x2D     X_L X_H Y_L Y_H Z_L Z_H of the current
//                               sample (latched when the command arrives)
//                others         0
//              Writes are accepted and ignored.
//
//              Samples wait in a 512-entry FIFO (one BRAM). While active_i
//              is set and the FIFO is not empty, every period_i cycles the
//              next sample becomes current, so an empty FIFO pauses the
//              stream instead of repeating samples.
//
//              DRDY is latched, as the LSM6DSO's default: high from the
//              cycle after a sample becomes current until a read of the
//              output registers (a read command for 0x28..0x2D, which
//              latches the sample) starts; a new sample in the same cycle
//              wins. It is low while active_i is not set. ovr_o pulses when
//              a sample becomes current over one that was never read.

module sens_emu #(
    parameter int DEPTH = 512
) (
    input  logic        clk,
    input  logic        rst_n,

    // Control (from sdma_top's registers)
    input  logic        active_i,     // DRDY generation on
    input  logic [31:0] period_i,     // cycles between samples (>= 2)
    input  logic        push_xy_i,    // stage {y, x}
    input  logic        push_z_i,     // commit {z, y, x}
    input  logic [31:0] push_data_i,
    input  logic        flush_i,      // empty the FIFO, clear `dropped`
    output logic [$clog2(DEPTH):0] level_o,
    output logic        dropped_o,    // a sample was pushed into a full FIFO

    // SPI slave and data-ready
    input  logic        sclk_i,
    input  logic        mosi_i,
    input  logic        cs_n_i,
    output logic        miso_o,
    output logic        drdy_o,
    output logic        sample_o,     // a sample became current
    output logic        ovr_o         // ... over one that was never read
);

    localparam int AW = $clog2(DEPTH);
    localparam logic [7:0] WHO_AM_I = 8'h6C;

    ////////////
    // FIFO   //
    ////////////

    logic [47:0]   mem [DEPTH];
    logic [AW-1:0] wp_q, rp_q;
    logic [AW:0]   cnt_q;
    logic [31:0]   xy_q;
    logic [47:0]   rd_q;
    logic          pop, pop_q, push;

    assign push    = push_z_i && cnt_q != (AW+1)'(DEPTH);
    assign level_o = cnt_q;

    always_ff @(posedge clk) begin
        if (push) mem[wp_q] <= {push_data_i[15:0], xy_q};
        if (pop)  rd_q <= mem[rp_q];
    end

    // Sample timer
    logic [31:0] tmr_q;
    logic        tick;
    assign tick = active_i && tmr_q >= period_i - 32'd1;
    assign pop  = tick && cnt_q != '0;

    logic [47:0] cur_q;     // {z, y, x}
    logic        drdy_q;    // latched data-ready
    logic        rd_out;    // a read of the output registers starts (SPI slave)

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wp_q      <= '0;
            rp_q      <= '0;
            cnt_q     <= '0;
            xy_q      <= '0;
            dropped_o <= 1'b0;
            tmr_q     <= '0;
            pop_q     <= 1'b0;
            cur_q     <= '0;
            drdy_q    <= 1'b0;
            ovr_o     <= 1'b0;
        end else begin
            tmr_q <= (!active_i || tick) ? '0 : tmr_q + 32'd1;
            pop_q <= pop;
            if (pop_q) cur_q <= rd_q;
            ovr_o  <= pop_q && drdy_q && !rd_out;
            if (!active_i)   drdy_q <= 1'b0;
            else if (pop_q)  drdy_q <= 1'b1;
            else if (rd_out) drdy_q <= 1'b0;

            if (push_xy_i) xy_q <= push_data_i;
            if (flush_i) begin
                wp_q      <= '0;
                rp_q      <= '0;
                cnt_q     <= '0;
                dropped_o <= 1'b0;
            end else begin
                if (push) wp_q <= wp_q + 1'b1;
                if (pop)  rp_q <= rp_q + 1'b1;
                if (push_z_i && cnt_q == (AW+1)'(DEPTH)) dropped_o <= 1'b1;
                cnt_q <= cnt_q + (AW+1)'(push) - (AW+1)'(pop);
            end
        end
    end

    assign drdy_o   = drdy_q;
    assign sample_o = pop_q;

    ///////////////
    // SPI slave //
    ///////////////

    logic [2:0] sclk_s, mosi_s, cs_s;   // [0] .. [1] synchroniser, [2] previous
    logic       rise, fall, cs_fall, sel;

    assign sel     = !cs_s[1];
    assign rise    = sel &&  sclk_s[1] && !sclk_s[2];
    assign fall    = sel && !sclk_s[1] &&  sclk_s[2];
    assign cs_fall = !cs_s[1] && cs_s[2];

    logic [3:0]  bits_q;      // rising edges in this byte
    logic [7:0]  rx_q, tx_q;
    logic        first_q;     // the command byte is still coming
    logic [6:0]  reg_q;       // register of the next byte out
    logic        read_q;      // the command is a read
    logic [47:0] snap_q;      // sample as latched by the command

    logic [7:0] rx_byte;
    assign rx_byte = {rx_q[6:0], mosi_s[1]};

    // The command byte is in: a read starting in 0x28..0x2D clears DRDY
    assign rd_out = rise && bits_q == 4'd7 && first_q && rx_byte[7] &&
                    rx_byte[6:0] >= 7'h28 && rx_byte[6:0] <= 7'h2D;

    function automatic logic [7:0] reg_val(input logic [6:0] a, input logic [47:0] s);
        unique case (a)
            7'h0F:   return WHO_AM_I;
            7'h28:   return s[7:0];
            7'h29:   return s[15:8];
            7'h2A:   return s[23:16];
            7'h2B:   return s[31:24];
            7'h2C:   return s[39:32];
            7'h2D:   return s[47:40];
            default: return 8'h00;
        endcase
    endfunction

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sclk_s   <= '0;
            mosi_s   <= '0;
            cs_s     <= '1;
            bits_q   <= '0;
            rx_q     <= '0;
            tx_q     <= '0;
            first_q  <= 1'b1;
            reg_q    <= '0;
            read_q   <= 1'b0;
            snap_q   <= '0;
            miso_o   <= 1'b0;
        end else begin
            sclk_s <= {sclk_s[1:0], sclk_i};
            mosi_s <= {mosi_s[1:0], mosi_i};
            cs_s   <= {cs_s[1:0], cs_n_i};

            if (cs_fall) begin
                bits_q  <= '0;
                first_q <= 1'b1;
                tx_q    <= '0;
                miso_o  <= 1'b0;
            end else if (rise) begin
                rx_q   <= rx_byte;
                bits_q <= bits_q + 4'd1;
                if (bits_q == 4'd7) begin
                    // A whole byte: the command, or one more data byte
                    if (first_q) begin
                        first_q  <= 1'b0;
                        read_q   <= rx_byte[7];
                        reg_q    <= rx_byte[6:0];
                        snap_q   <= cur_q;
                        tx_q     <= rx_byte[7] ? reg_val(rx_byte[6:0], cur_q) : 8'h00;
                    end else begin
                        reg_q <= reg_q + 7'd1;
                        tx_q  <= read_q ? reg_val(reg_q + 7'd1, snap_q) : 8'h00;
                    end
                end
            end else if (fall) begin
                // The next bit out; after a byte's 8th edge, the next byte's MSB
                miso_o <= tx_q[7];
                tx_q   <= {tx_q[6:0], 1'b0};
                if (bits_q == 4'd8) bits_q <= '0;
            end
        end
    end

endmodule

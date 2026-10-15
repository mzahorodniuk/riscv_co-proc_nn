// Description: UART tap of the management controller (8N1).
//              RX listens to the SoC's UART TX line and queues the bytes for
//              the network; TX sends network bytes towards the SoC's UART RX
//              (the top ANDs it with the USB-UART line, both idle high).
//              The baud divider (clk cycles per bit) is a register, so the
//              same block serves the SoC's 9600 baud and a faster console.
//
//              Bus registers (word offsets in addr):
//                0 DIV    RW  [15:0] clk cycles per bit
//                1 RX     R   [31] valid, [7:0] byte; pops when valid
//                2 TX     W   [7:0] byte; waits while the TX FIFO is full
//                3 STATUS R   [9:0] RX count, [25:16] TX free, [31] RX overflow
//                             (sticky, cleared by a write of 1 to bit 31)

module mgmt_uart #(
    parameter int DIV_RESET = 5208,   // 50 MHz / 9600
    parameter int FIFO_LOG2 = 9
) (
    input  logic        clk,
    input  logic        rst_n,

    input  logic        req,
    input  logic [1:0]  addr,
    input  logic        we,
    input  logic [31:0] wdata,
    output logic        ack,
    output logic [31:0] rdata,

    input  logic        rx_i,   // the SoC's TX (asynchronous)
    output logic        tx_o
);

    localparam int DEPTH = 1 << FIFO_LOG2;

    logic [15:0] div_q;

    // RX synchroniser and receiver
    (* ASYNC_REG = "TRUE" *) logic [1:0] rx_sync_q;
    logic        rx_s;
    logic        rx_busy_q;
    logic [15:0] rx_cnt_q;
    logic [3:0]  rx_bit_q;
    logic [7:0]  rx_sh_q;
    logic        rx_push;
    logic [7:0]  rx_byte;

    assign rx_s = rx_sync_q[1];

    // RX FIFO
    logic [7:0]         rxf_mem [DEPTH];
    logic [FIFO_LOG2:0] rxf_wp_q, rxf_rp_q;
    logic [FIFO_LOG2:0] rxf_cnt;
    logic               rxf_ovf_q;
    assign rxf_cnt = rxf_wp_q - rxf_rp_q;

    // TX FIFO and transmitter
    logic [7:0]         txf_mem [DEPTH];
    logic [FIFO_LOG2:0] txf_wp_q, txf_rp_q;
    logic [FIFO_LOG2:0] txf_cnt;
    assign txf_cnt = txf_wp_q - txf_rp_q;

    logic        tx_busy_q;
    logic [15:0] tx_cnt_q;
    logic [3:0]  tx_bit_q;
    logic [9:0]  tx_sh_q;

    // Bus
    logic rx_pop, tx_push;
    assign rx_pop  = req && !we && addr == 2'd1 && rxf_cnt != 0;
    assign tx_push = req && we && addr == 2'd2 && txf_cnt != DEPTH;
    assign ack     = req && !(we && addr == 2'd2 && txf_cnt == DEPTH);

    logic [FIFO_LOG2:0] tx_free;
    assign tx_free = (FIFO_LOG2+1)'(DEPTH) - txf_cnt;

    always_comb begin
        unique case (addr)
            2'd0:    rdata = {16'h0, div_q};
            2'd1:    rdata = rxf_cnt != 0 ? {1'b1, 23'h0, rxf_mem[rxf_rp_q[FIFO_LOG2-1:0]]} : 32'h0;
            2'd3:    rdata = {rxf_ovf_q, 5'h0, 10'(tx_free), 6'h0, 10'(rxf_cnt)};
            default: rdata = 32'h0;
        endcase
    end

    always_ff @(posedge clk) begin
        if (rx_push && rxf_cnt != DEPTH) rxf_mem[rxf_wp_q[FIFO_LOG2-1:0]] <= rx_byte;
        if (tx_push) txf_mem[txf_wp_q[FIFO_LOG2-1:0]] <= wdata[7:0];
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            div_q     <= 16'(DIV_RESET);
            rx_sync_q <= 2'b11;
            rx_busy_q <= 1'b0;
            rx_cnt_q  <= '0;
            rx_bit_q  <= '0;
            rx_sh_q   <= '0;
            rx_push   <= 1'b0;
            rx_byte   <= '0;
            rxf_wp_q  <= '0;
            rxf_rp_q  <= '0;
            rxf_ovf_q <= 1'b0;
            txf_wp_q  <= '0;
            txf_rp_q  <= '0;
            tx_busy_q <= 1'b0;
            tx_cnt_q  <= '0;
            tx_bit_q  <= '0;
            tx_sh_q   <= '1;
        end else begin
            rx_sync_q <= {rx_sync_q[0], rx_i};
            rx_push   <= 1'b0;

            if (req && we && addr == 2'd0) div_q <= wdata[15:0];
            if (req && we && addr == 2'd3 && wdata[31]) rxf_ovf_q <= 1'b0;

            // Receiver: start bit, then sample each bit in its middle
            if (!rx_busy_q) begin
                if (!rx_s) begin
                    rx_busy_q <= 1'b1;
                    rx_cnt_q  <= div_q >> 1;
                    rx_bit_q  <= '0;
                end
            end else if (rx_cnt_q != 0) begin
                rx_cnt_q <= rx_cnt_q - 16'd1;
            end else begin
                rx_cnt_q <= div_q - 16'd1;
                rx_bit_q <= rx_bit_q + 4'd1;
                if (rx_bit_q == 4'd0) begin
                    if (rx_s) rx_busy_q <= 1'b0;          // glitch, not a start bit
                end else if (rx_bit_q <= 4'd8) begin
                    rx_sh_q <= {rx_s, rx_sh_q[7:1]};
                end else begin                             // stop bit
                    rx_busy_q <= 1'b0;
                    if (rx_s) begin
                        rx_push <= 1'b1;
                        rx_byte <= rx_sh_q;
                    end
                end
            end

            if (rx_push) begin
                if (rxf_cnt != DEPTH) rxf_wp_q <= rxf_wp_q + 1'b1;
                else                  rxf_ovf_q <= 1'b1;
            end
            if (rx_pop) rxf_rp_q <= rxf_rp_q + 1'b1;

            if (tx_push) txf_wp_q <= txf_wp_q + 1'b1;

            // Transmitter
            if (!tx_busy_q) begin
                if (txf_cnt != 0) begin
                    tx_busy_q <= 1'b1;
                    tx_sh_q   <= {1'b1, txf_mem[txf_rp_q[FIFO_LOG2-1:0]], 1'b0};
                    txf_rp_q  <= txf_rp_q + 1'b1;
                    tx_cnt_q  <= div_q - 16'd1;
                    tx_bit_q  <= '0;
                end
            end else if (tx_cnt_q != 0) begin
                tx_cnt_q <= tx_cnt_q - 16'd1;
            end else begin
                tx_cnt_q <= div_q - 16'd1;
                tx_sh_q  <= {1'b1, tx_sh_q[9:1]};
                tx_bit_q <= tx_bit_q + 4'd1;
                if (tx_bit_q == 4'd9) tx_busy_q <= 1'b0;
            end
        end
    end

    assign tx_o = tx_sh_q[0];

endmodule

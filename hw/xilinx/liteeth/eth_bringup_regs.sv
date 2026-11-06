// Description: Registers of the LiteEth Etherbone bring-up, an AXI-Lite slave
//              on the core's Etherbone master (byte addresses, 32-bit data).
//
//   0x0000 ID          "ETHB" (ro)
//   0x0004 SCRATCH     rw
//   0x0008 CYCLE       free-running sys-clock counter (ro)
//   0x000C LED         rw, [7:0] on LD7-LD0
//   0x0010 SINK_COUNT  words written into the SINK window; a write here clears
//                      COUNT, SUM, FIRST and LAST
//   0x0014 SINK_SUM    sum (mod 2^32) of the words written into the window
//   0x0018 SINK_FIRST  CYCLE at the first word after a clear
//   0x001C SINK_LAST   CYCLE at the latest word
//   0x1000-0x1FFF      SINK window: every write is one data word (Etherbone's
//                      write records use incrementing addresses); reads give 0
//
// Every access answers OKAY.

module eth_bringup_regs (
    input  logic        clk,
    input  logic        rst,          // active high, synchronous

    /* verilator lint_off UNUSEDSIGNAL */  // [31:16]: only 64 KB decoded
    input  logic [31:0] awaddr,
    input  logic        awvalid,
    output logic        awready,
    input  logic [31:0] wdata,
    input  logic [3:0]  wstrb,
    input  logic        wvalid,
    output logic        wready,
    output logic [1:0]  bresp,
    output logic        bvalid,
    input  logic        bready,
    input  logic [31:0] araddr,
    /* verilator lint_on UNUSEDSIGNAL */
    input  logic        arvalid,
    output logic        arready,
    output logic [31:0] rdata,
    output logic [1:0]  rresp,
    output logic        rvalid,
    input  logic        rready,

    output logic [7:0]  led_o,
    output logic        access_o      // one cycle per completed access
);

    localparam logic [31:0] ID = 32'h45544842;   // "ETHB"

    logic [31:0] scratch_q, cycle_q, led_q;
    logic [31:0] count_q, sum_q, first_q, last_q;

    // Write channel: take AW and W in any order, then answer B
    logic        aw_q, w_q;
    logic [15:0] awaddr_q;
    logic [31:0] wdata_q;
    logic [3:0]  wstrb_q;
    logic        do_write;

    assign awready  = !aw_q;
    assign wready   = !w_q;
    assign do_write = aw_q && w_q && !bvalid;
    assign bresp    = 2'b00;
    assign rresp    = 2'b00;
    assign arready  = !rvalid;

    function automatic logic [31:0] merge(logic [31:0] old, logic [31:0] d, logic [3:0] be);
        for (int i = 0; i < 4; i++) if (be[i]) old[8*i +: 8] = d[8*i +: 8];
        return old;
    endfunction

    wire in_window = awaddr_q[15:12] == 4'h1;

    always_ff @(posedge clk) begin
        cycle_q <= cycle_q + 1;
        if (rst) begin
            aw_q <= 1'b0; w_q <= 1'b0; bvalid <= 1'b0; rvalid <= 1'b0;
            scratch_q <= '0; led_q <= '0; cycle_q <= '0;
            count_q <= '0; sum_q <= '0; first_q <= '0; last_q <= '0;
        end else begin
            if (awvalid && awready) begin aw_q <= 1'b1; awaddr_q <= awaddr[15:0]; end
            if (wvalid && wready)   begin w_q <= 1'b1; wdata_q <= wdata; wstrb_q <= wstrb; end

            if (do_write) begin
                aw_q   <= 1'b0;
                w_q    <= 1'b0;
                bvalid <= 1'b1;
                if (in_window) begin
                    count_q <= count_q + 1;
                    sum_q   <= sum_q + wdata_q;
                    if (count_q == 0) first_q <= cycle_q;
                    last_q  <= cycle_q;
                end else begin
                    unique case (awaddr_q[11:0])
                        12'h004: scratch_q <= merge(scratch_q, wdata_q, wstrb_q);
                        12'h00C: led_q     <= merge(led_q,     wdata_q, wstrb_q);
                        12'h010: begin
                            count_q <= '0; sum_q <= '0; first_q <= '0; last_q <= '0;
                        end
                        default: ;
                    endcase
                end
            end
            if (bvalid && bready) bvalid <= 1'b0;

            if (arvalid && arready) begin
                rvalid <= 1'b1;
                if (araddr[15:12] != 4'h0) rdata <= '0;
                else unique case (araddr[11:0])
                    12'h000: rdata <= ID;
                    12'h004: rdata <= scratch_q;
                    12'h008: rdata <= cycle_q;
                    12'h00C: rdata <= led_q;
                    12'h010: rdata <= count_q;
                    12'h014: rdata <= sum_q;
                    12'h018: rdata <= first_q;
                    12'h01C: rdata <= last_q;
                    default: rdata <= '0;
                endcase
            end
            if (rvalid && rready) rvalid <= 1'b0;
        end
    end

    assign led_o    = led_q[7:0];
    assign access_o = (bvalid && bready) || (rvalid && rready);

endmodule

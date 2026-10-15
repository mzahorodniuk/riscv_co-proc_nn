// Description: The management CPU's window onto MBUS: each CPU load or store
//              becomes one single-beat AXI4 transaction. A transaction that
//              gets no answer within TIMEOUT cycles is answered to the CPU
//              with an error (so a held or hung bus cannot stall the
//              management firmware), and its late response is drained before
//              the next one starts. Responses other than OKAY are errors.

module mgmt_axi #(
    parameter int ID_WIDTH = 5,
    parameter int TIMEOUT  = 65536
) (
    input  logic        clk,
    input  logic        rst_n,

    // CPU side (req held until ack)
    input  logic        req,
    input  logic [31:0] addr,
    input  logic        we,
    input  logic [3:0]  wstrb,
    input  logic [31:0] wdata,
    output logic        ack,
    output logic [31:0] rdata,
    output logic        err_o,     // with ack: this access failed

    // AXI4 master
    output logic [ID_WIDTH-1:0] m_axi_awid,
    output logic [31:0]         m_axi_awaddr,
    output logic [7:0]          m_axi_awlen,
    output logic [2:0]          m_axi_awsize,
    output logic [1:0]          m_axi_awburst,
    output logic                m_axi_awlock,
    output logic [3:0]          m_axi_awcache,
    output logic [2:0]          m_axi_awprot,
    output logic [3:0]          m_axi_awqos,
    output logic [3:0]          m_axi_awregion,
    output logic                m_axi_awvalid,
    input  logic                m_axi_awready,
    output logic [31:0]         m_axi_wdata,
    output logic [3:0]          m_axi_wstrb,
    output logic                m_axi_wlast,
    output logic                m_axi_wvalid,
    input  logic                m_axi_wready,
    input  logic [ID_WIDTH-1:0] m_axi_bid,
    input  logic [1:0]          m_axi_bresp,
    input  logic                m_axi_bvalid,
    output logic                m_axi_bready,
    output logic [ID_WIDTH-1:0] m_axi_arid,
    output logic [31:0]         m_axi_araddr,
    output logic [7:0]          m_axi_arlen,
    output logic [2:0]          m_axi_arsize,
    output logic [1:0]          m_axi_arburst,
    output logic                m_axi_arlock,
    output logic [3:0]          m_axi_arcache,
    output logic [2:0]          m_axi_arprot,
    output logic [3:0]          m_axi_arqos,
    output logic [3:0]          m_axi_arregion,
    output logic                m_axi_arvalid,
    input  logic                m_axi_arready,
    input  logic [ID_WIDTH-1:0] m_axi_rid,
    input  logic [31:0]         m_axi_rdata,
    input  logic [1:0]          m_axi_rresp,
    input  logic                m_axi_rlast,
    input  logic                m_axi_rvalid,
    output logic                m_axi_rready
);

    typedef enum logic [2:0] { IDLE, WR, WR_RESP, RD, RD_RESP, DONE, DRAIN } state_e;
    state_e state_q;

    logic [31:0] addr_q, wdata_q, rdata_q;
    logic [3:0]  wstrb_q;
    logic        we_q, aw_done_q, w_done_q, ar_done_q, err_q;
    logic [$clog2(TIMEOUT):0] timer_q;
    logic        timed_out;

    assign timed_out = timer_q == TIMEOUT;

    // Fixed AXI fields: one 32-bit beat
    assign m_axi_awid     = '0;
    assign m_axi_awaddr   = addr_q;
    assign m_axi_awlen    = 8'd0;
    assign m_axi_awsize   = 3'd2;
    assign m_axi_awburst  = 2'b01;
    assign m_axi_awlock   = 1'b0;
    assign m_axi_awcache  = 4'b0000;
    assign m_axi_awprot   = 3'b000;
    assign m_axi_awqos    = 4'd0;
    assign m_axi_awregion = 4'd0;
    assign m_axi_wdata    = wdata_q;
    assign m_axi_wstrb    = wstrb_q;
    assign m_axi_wlast    = 1'b1;
    assign m_axi_arid     = '0;
    assign m_axi_araddr   = addr_q;
    assign m_axi_arlen    = 8'd0;
    assign m_axi_arsize   = 3'd2;
    assign m_axi_arburst  = 2'b01;
    assign m_axi_arlock   = 1'b0;
    assign m_axi_arcache  = 4'b0000;
    assign m_axi_arprot   = 3'b000;
    assign m_axi_arqos    = 4'd0;
    assign m_axi_arregion = 4'd0;

    // An address or data phase still open when the timeout hits stays
    // offered in DRAIN: a valid may not drop before its ready
    logic drain_wr, drain_rd;
    assign drain_wr = state_q == DRAIN && we_q;
    assign drain_rd = state_q == DRAIN && !we_q;

    assign m_axi_awvalid = (state_q == WR || drain_wr) && !aw_done_q;
    assign m_axi_wvalid  = (state_q == WR || drain_wr) && !w_done_q;
    assign m_axi_bready  = state_q == WR_RESP || drain_wr;
    assign m_axi_arvalid = (state_q == RD || drain_rd) && !ar_done_q;
    assign m_axi_rready  = state_q == RD_RESP || drain_rd;

    // The CPU is answered in DONE, or at once with an error while an
    // abandoned transaction drains
    assign ack   = req && (state_q == DONE || state_q == DRAIN);
    assign rdata = state_q == DONE ? rdata_q : 32'hDEAD_BEEF;
    assign err_o = state_q == DRAIN || err_q;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state_q   <= IDLE;
            addr_q    <= '0;
            wdata_q   <= '0;
            wstrb_q   <= '0;
            rdata_q   <= '0;
            we_q      <= 1'b0;
            aw_done_q <= 1'b0;
            w_done_q  <= 1'b0;
            ar_done_q <= 1'b0;
            err_q     <= 1'b0;
            timer_q   <= '0;
        end else begin
            timer_q <= (state_q inside {WR, WR_RESP, RD, RD_RESP}) && !timed_out ? timer_q + 1'b1 : '0;
            unique case (state_q)
                IDLE: if (req) begin
                    addr_q    <= {addr[31:2], 2'b00};
                    wdata_q   <= wdata;
                    wstrb_q   <= wstrb;
                    we_q      <= we;
                    aw_done_q <= 1'b0;
                    w_done_q  <= 1'b0;
                    ar_done_q <= 1'b0;
                    err_q     <= 1'b0;
                    state_q   <= we ? WR : RD;
                end
                WR: begin
                    if (m_axi_awready) aw_done_q <= 1'b1;
                    if (m_axi_wready)  w_done_q  <= 1'b1;
                    if ((aw_done_q || m_axi_awready) && (w_done_q || m_axi_wready)) state_q <= WR_RESP;
                    else if (timed_out) state_q <= DRAIN;
                end
                WR_RESP: begin
                    if (m_axi_bvalid) begin
                        err_q   <= m_axi_bresp != 2'b00;
                        state_q <= DONE;
                    end else if (timed_out) state_q <= DRAIN;
                end
                RD: begin
                    if (m_axi_arready) begin
                        ar_done_q <= 1'b1;
                        state_q   <= RD_RESP;
                    end
                    else if (timed_out) state_q <= DRAIN;
                end
                RD_RESP: begin
                    if (m_axi_rvalid) begin
                        rdata_q <= m_axi_rdata;
                        err_q   <= m_axi_rresp != 2'b00;
                        state_q <= DONE;
                    end else if (timed_out) state_q <= DRAIN;
                end
                DONE: if (req) state_q <= IDLE;   // ack is given this cycle
                // Wait for the late response, finishing any open phase first
                DRAIN: begin
                    if (m_axi_awready && m_axi_awvalid) aw_done_q <= 1'b1;
                    if (m_axi_wready  && m_axi_wvalid)  w_done_q  <= 1'b1;
                    if (m_axi_arready && m_axi_arvalid) ar_done_q <= 1'b1;
                    if ((drain_wr && m_axi_bvalid) || (drain_rd && m_axi_rvalid)) state_q <= IDLE;
                end
                default: state_q <= IDLE;
            endcase
        end
    end

endmodule

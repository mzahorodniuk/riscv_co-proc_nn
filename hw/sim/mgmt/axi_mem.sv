// Description: Single-beat AXI4 slave memory with random ready and response
//              delays, for the management controller's testbench. Addresses
//              at or above SIZE answer SLVERR.

module axi_mem #(
    parameter int ID_WIDTH = 5,
    parameter int SIZE     = 65536
) (
    input  logic                clk,
    input  logic [ID_WIDTH-1:0] awid,
    input  logic [31:0]         awaddr,
    input  logic                awvalid,
    output logic                awready,
    input  logic [31:0]         wdata,
    input  logic [3:0]          wstrb,
    input  logic                wvalid,
    output logic                wready,
    output logic [ID_WIDTH-1:0] bid,
    output logic [1:0]          bresp,
    output logic                bvalid,
    input  logic                bready,
    input  logic [ID_WIDTH-1:0] arid,
    input  logic [31:0]         araddr,
    input  logic                arvalid,
    output logic                arready,
    output logic [ID_WIDTH-1:0] rid,
    output logic [31:0]         rdata,
    output logic [1:0]          rresp,
    output logic                rlast,
    output logic                rvalid,
    input  logic                rready
);

    logic [7:0] mem [SIZE];

    logic        aw_have, w_have;
    logic [31:0] aw_a, w_d;
    logic [3:0]  w_s;

    initial begin
        awready = 0; wready = 0; bvalid = 0; arready = 0; rvalid = 0;
        aw_have = 0; w_have = 0; bid = '0; rid = '0; rlast = 1; bresp = 0; rresp = 0;
    end

    always @(posedge clk) begin
        awready <= !aw_have && ($urandom % 3 == 0);
        wready  <= !w_have  && ($urandom % 3 == 0);
        arready <= !rvalid  && ($urandom % 3 == 0);

        if (awvalid && awready) begin aw_have <= 1; aw_a <= awaddr; awready <= 0; end
        if (wvalid && wready)   begin w_have  <= 1; w_d <= wdata; w_s <= wstrb; wready <= 0; end

        if (aw_have && w_have && !bvalid && ($urandom % 4 == 0)) begin
            if (aw_a < SIZE) begin
                for (int i = 0; i < 4; i++) if (w_s[i]) mem[aw_a + i] = w_d[8*i +: 8];
                bresp <= 2'b00;
            end else bresp <= 2'b10;
            bvalid <= 1; aw_have <= 0; w_have <= 0;
        end
        if (bvalid && bready) bvalid <= 0;

        if (arvalid && arready) begin
            arready <= 0;
            rvalid  <= 1;
            if (araddr < SIZE) begin
                rdata <= {mem[araddr+3], mem[araddr+2], mem[araddr+1], mem[araddr]};
                rresp <= 2'b00;
            end else begin
                rdata <= 32'hx;
                rresp <= 2'b10;
            end
        end
        if (rvalid && rready) rvalid <= 0;
    end

endmodule

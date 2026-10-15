// Description: Simulation stand-in for the 7-series ICAPE2 (X32): logs every
//              word written (bits swapped back to the .bit file's order) and
//              answers reads with a fixed word, like an IDCODE readback.

module ICAPE2 #(
    parameter ICAP_WIDTH        = "X32",
    parameter DEVICE_ID         = 32'h03631093,
    parameter SIM_CFG_FILE_NAME = "NONE"
) (
    input  logic        CLK,
    input  logic        CSIB,
    input  logic        RDWRB,
    input  logic [31:0] I,
    output logic [31:0] O
);

    localparam logic [31:0] READ_WORD = 32'h13631093;

    function automatic logic [31:0] bitswap(input logic [31:0] w);
        for (int b = 0; b < 4; b++)
            for (int i = 0; i < 8; i++)
                bitswap[8*b + i] = w[8*b + 7 - i];
    endfunction

    logic [31:0] log [$];

    always_ff @(posedge CLK) begin
        if (!CSIB && !RDWRB) log.push_back(bitswap(I));
        O <= (!CSIB && RDWRB) ? bitswap(READ_WORD) : 32'h0;
    end

endmodule

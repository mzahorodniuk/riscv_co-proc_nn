// Description: Behavioural models of the primitives the LiteEth core
//              instantiates, for the Verilator benches.

`timescale 1ns/1ps

module FDPE #(parameter logic INIT = 1'b1) (input wire C, CE, D, PRE, output reg Q);
    initial Q = INIT;
    always @(posedge C or posedge PRE) if (PRE) Q <= 1'b1; else if (CE) Q <= D;
endmodule

module IOBUF (input wire I, T, output wire O, inout wire IO);
    assign IO = T ? 1'bz : I;
    assign O  = IO;
endmodule

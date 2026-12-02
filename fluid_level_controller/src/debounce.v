// =============================================================================
// debounce.v
// -----------------------------------------------------------------------------
// Cleans up one asynchronous, possibly noisy input (e.g. a level probe).
//
//   1. A two-flip-flop synchronizer brings the input into the clock domain
//      and prevents metastability from reaching the rest of the design.
//   2. A counter only lets the output change after the synchronized input
//      has held its new value for STABLE_CYCLES consecutive clock cycles,
//      so short glitches (splashes, ripples, contact bounce) are ignored.
//
// Latency for a real change: about STABLE_CYCLES + 2 clock cycles.
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module debounce #(
    parameter integer STABLE_CYCLES = 16   // cycles the input must stay stable
) (
    input  wire clk,
    input  wire rst_n,   // asynchronous, active-low reset
    input  wire din,     // raw input
    output reg  dout     // clean output, synchronous to clk
);

    localparam integer CW   = (STABLE_CYCLES > 1) ? $clog2(STABLE_CYCLES) : 1;
    localparam integer LAST = STABLE_CYCLES - 1;   // last count before dout changes

    reg          sync_0, sync_1;   // two-flip-flop synchronizer
    reg [CW-1:0] count;            // how long the new value has been stable

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sync_0 <= 1'b0;
            sync_1 <= 1'b0;
            count  <= {CW{1'b0}};
            dout   <= 1'b0;
        end else begin
            sync_0 <= din;
            sync_1 <= sync_0;

            if (sync_1 == dout) begin
                count <= {CW{1'b0}};            // nothing new: restart the count
            end else if (count == LAST[CW-1:0]) begin   // same width both sides
                dout  <= sync_1;                 // new value held long enough
                count <= {CW{1'b0}};
            end else begin
                count <= count + 1'b1;
            end
        end
    end

endmodule

`default_nettype wire

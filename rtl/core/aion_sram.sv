// KianV AION
// RV64GC | 4-Stage In-Order Pipeline
// Initiated by Hirosh Dabui <hirosh@dabui.de>, 2026
// Microarchitecture and RTL autonomously developed by AI.
// SPDX-License-Identifier: Apache-2.0
//
// aion_sram.sv - simple dual-port RAM (1 synchronous read, 1 byte-masked write).
// Written in the vendor BRAM inference template (one array, one write process).
module aion_sram #(
  parameter int DEPTH = 512,
  parameter int WIDTH = 64
) (
  input  logic                     clk,
  input  logic                     re,
  input  logic [$clog2(DEPTH)-1:0] raddr,
  output logic [WIDTH-1:0]         rdata,
  input  logic                     we,
  input  logic [$clog2(DEPTH)-1:0] waddr,
  input  logic [WIDTH-1:0]         wdata,
  input  logic [WIDTH/8-1:0]       wstrb
);
  (* ram_style = "block" *) logic [WIDTH-1:0] mem [DEPTH];

  always_ff @(posedge clk) begin
    if (re) rdata <= mem[raddr];
  end

  always_ff @(posedge clk) begin
    for (int b = 0; b < WIDTH/8; b++)
      if (we && wstrb[b]) mem[waddr][b*8 +: 8] <= wdata[b*8 +: 8];
  end
endmodule

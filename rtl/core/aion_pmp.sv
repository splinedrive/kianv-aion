// KianV AION
// RV64GC | 4-Stage In-Order Pipeline
// Initiated by Hirosh Dabui <hirosh@dabui.de>, 2026
// Microarchitecture and RTL autonomously developed by AI.
// SPDX-License-Identifier: Apache-2.0
//
// aion_pmp.sv - physical memory protection check (combinational), granularity 4 bytes.
module aion_pmp
  import aion_pkg::*;
#(
  parameter int N = 16
) (
  input  logic [55:0] paddr,
  input  logic [1:0]  priv,
  input  logic        rd,
  input  logic        wr,
  input  logic        ex,
  input  logic [7:0]  cfg  [N],
  input  logic [53:0] addr [N],
  output logic        ok
);
  logic [53:0] a;
  assign a = paddr[55:2];

  logic [N-1:0] m;
  always_comb begin
    for (int k = 0; k < N; k++) begin
      logic [53:0] lo, mask;
      unique case (cfg[k][4:3])
        2'b01: begin  // TOR
          lo   = (k == 0) ? 54'd0 : addr[k == 0 ? 0 : k-1];
          m[k] = (a >= lo) && (a < addr[k]);
        end
        2'b10: m[k] = (a == addr[k]);   // NA4
        2'b11: begin  // NAPOT: mask = ~((addr ^ (addr+1)) ) covers trailing ones + 1 bit
          mask = ~(addr[k] ^ (addr[k] + 54'd1));
          m[k] = ((a & mask) == (addr[k] & mask));
        end
        default: m[k] = 1'b0;
      endcase
    end
  end

  always_comb begin
    ok = (priv == PRV_M);
    for (int k = N-1; k >= 0; k--) begin
      if (m[k]) begin
        if (priv == PRV_M && !cfg[k][7])
          ok = 1'b1;
        else
          ok = (!rd || cfg[k][0]) && (!wr || cfg[k][1]) && (!ex || cfg[k][2]);
      end
    end
  end
endmodule

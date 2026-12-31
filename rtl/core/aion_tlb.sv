// KianV AION
// RV64GC | 4-Stage In-Order Pipeline
// Initiated by Hirosh Dabui <hirosh@dabui.de>, 2026
// Microarchitecture and RTL autonomously developed by AI.
// SPDX-License-Identifier: Apache-2.0
//
// aion_tlb.sv - fully associative Sv39 TLB with 4K / 2M / 1G pages. No ASIDs.
module aion_tlb #(
  parameter int N = 16
) (
  input  logic        clk,
  input  logic        rst,
  input  logic        flush,
  // lookup (combinational)
  input  logic [26:0] vpn,
  output logic        hit,
  output logic [43:0] ppn,
  output logic [7:0]  pte_flags,   // D A G U X W R V
  // fill
  input  logic        fill,
  input  logic [26:0] fill_vpn,
  input  logic [43:0] fill_ppn,
  input  logic [1:0]  fill_level,
  input  logic [7:0]  fill_flags
);
  logic [N-1:0] valid;
  logic [26:0]  e_vpn   [N];
  logic [43:0]  e_ppn   [N];
  logic [1:0]   e_level [N];
  logic [7:0]   e_flags [N];
  logic [$clog2(N)-1:0] victim;

  logic [N-1:0] match;
  always_comb begin
    for (int k = 0; k < N; k++) begin
      match[k] = valid[k] &&
                 (e_vpn[k][26:18] == vpn[26:18]) &&
                 (e_level[k] == 2'd2 || e_vpn[k][17:9] == vpn[17:9]) &&
                 (e_level[k] != 2'd0 || e_vpn[k][8:0] == vpn[8:0]);
    end
  end

  always_comb begin
    hit = |match;
    ppn = '0;
    pte_flags = '0;
    for (int k = 0; k < N; k++) begin
      if (match[k]) begin
        ppn = {e_ppn[k][43:18],
               (e_level[k] == 2'd2) ? vpn[17:9] : e_ppn[k][17:9],
               (e_level[k] != 2'd0) ? vpn[8:0]  : e_ppn[k][8:0]};
        pte_flags = e_flags[k];
      end
    end
  end

  always_ff @(posedge clk) begin
    if (rst || flush) begin
      valid  <= '0;
      if (rst) victim <= '0;
    end else if (fill) begin
      valid[victim]   <= 1'b1;
      e_vpn[victim]   <= fill_vpn;
      e_ppn[victim]   <= fill_ppn;
      e_level[victim] <= fill_level;
      e_flags[victim] <= fill_flags;
      victim          <= victim + 1'b1;
    end
  end
endmodule

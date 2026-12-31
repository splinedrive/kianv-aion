// KianV AION
// RV64GC | 4-Stage In-Order Pipeline
// Initiated by Hirosh Dabui <hirosh@dabui.de>, 2026
// Microarchitecture and RTL autonomously developed by AI.
// SPDX-License-Identifier: Apache-2.0
//
// aion_plic.sv - SiFive-compatible PLIC, NSRC sources (1..NSRC-1), 2 contexts
// (0 = hart0 M-mode, 1 = hart0 S-mode). Level-triggered sources, priorities 0..7.
module aion_plic #(
  parameter int NSRC = 8
) (
  input  logic            clk,
  input  logic            rst,
  input  logic            req,
  input  logic [25:0]     addr,
  input  logic            we,
  input  logic [63:0]     wdata,
  input  logic [7:0]      wstrb,
  output logic            rvalid,
  output logic [63:0]     rdata,
  input  logic [NSRC-1:0] src,
  output logic [1:0]      irq        // [0]=M ext, [1]=S ext
);
  logic [2:0]      prio [NSRC];
  logic [NSRC-1:0] pending, claimed;
  logic [NSRC-1:0] enable [2];
  logic [2:0]      thresh [2];

  // best pending source per context: balanced max-tree (log2 NSRC levels), registered.
  // The interrupt outputs and claim values are therefore one cycle behind the state,
  // which the RISC-V PLIC spec permits (interrupt latency is implementation defined).
  localparam int IDW = $clog2(NSRC);
  localparam int NP2 = 1 << IDW;
  logic [IDW-1:0] best [2];
  logic [1:0]     irq_q;

  for (genvar c = 0; c < 2; c++) begin : g_ctx
    logic [2:0]     tp [2*NP2];      // tree nodes: priority (0 = not eligible)
    logic [IDW-1:0] ti [2*NP2];      // tree nodes: source id
    always_comb begin
      for (int s = 0; s < NP2; s++) begin
        tp[NP2+s] = (s != 0 && s < NSRC && pending[s] && enable[c][s]) ? prio[s] : 3'd0;
        ti[NP2+s] = IDW'(s);
      end
      for (int n = NP2-1; n >= 1; n--) begin
        // ties go to the lower id (left child)
        if (tp[2*n+1] > tp[2*n]) begin tp[n] = tp[2*n+1]; ti[n] = ti[2*n+1]; end
        else                     begin tp[n] = tp[2*n];   ti[n] = ti[2*n];   end
      end
      tp[0] = '0; ti[0] = '0;
    end
    always_ff @(posedge clk) begin
      best[c]  <= (tp[1] != 0) ? ti[1] : '0;
      irq_q[c] <= (tp[1] > thresh[c]);
    end
  end
  assign irq = irq_q;

  // 32-bit register access; 64-bit bus lane select by addr[2]
  logic [31:0] wd32;
  logic        wen32;
  assign wd32  = addr[2] ? wdata[63:32] : wdata[31:0];
  assign wen32 = we && (addr[2] ? (|wstrb[7:4]) : (|wstrb[3:0]));

  logic [31:0] rd32;
  logic        claim_rd [2];

  always_comb begin
    rd32 = '0;
    claim_rd[0] = 1'b0;
    claim_rd[1] = 1'b0;
    if (addr < 26'h1000) begin
      if (addr[25:2] < NSRC) rd32 = {29'b0, prio[addr[$clog2(NSRC)+1:2]]};
    end else if (addr == 26'h1000) begin
      rd32 = 32'(pending);
    end else if (addr == 26'h2000) begin
      rd32 = 32'(enable[0]);
    end else if (addr == 26'h2080) begin
      rd32 = 32'(enable[1]);
    end else if (addr == 26'h20_0000) begin
      rd32 = {29'b0, thresh[0]};
    end else if (addr == 26'h20_0004) begin
      rd32 = 32'(best[0]); claim_rd[0] = !we;
    end else if (addr == 26'h20_1000) begin
      rd32 = {29'b0, thresh[1]};
    end else if (addr == 26'h20_1004) begin
      rd32 = 32'(best[1]); claim_rd[1] = !we;
    end
  end

  always_ff @(posedge clk) begin
    rvalid <= req;
    if (rst) begin
      pending <= '0;
      claimed <= '0;
      for (int s = 0; s < NSRC; s++) prio[s] <= '0;
      enable[0] <= '0; enable[1] <= '0;
      thresh[0] <= '0; thresh[1] <= '0;
    end else begin
      // gateways: level sources latch pending when not already claimed
      for (int s = 1; s < NSRC; s++)
        if (src[s] && !claimed[s]) pending[s] <= 1'b1;

      if (req) begin
        rdata <= {rd32, rd32};
        for (int c = 0; c < 2; c++) begin
          if (claim_rd[c] && best[c] != '0) begin
            pending[best[c]] <= 1'b0;
            claimed[best[c]] <= 1'b1;
          end
        end
        if (wen32) begin
          if (addr < 26'h1000) begin
            if (addr[25:2] < NSRC && addr[25:2] != 0) prio[addr[$clog2(NSRC)+1:2]] <= wd32[2:0];
          end else if (addr == 26'h2000) enable[0] <= wd32[NSRC-1:0] & ~NSRC'(1);
          else if (addr == 26'h2080) enable[1] <= wd32[NSRC-1:0] & ~NSRC'(1);
          else if (addr == 26'h20_0000) thresh[0] <= wd32[2:0];
          else if (addr == 26'h20_1000) thresh[1] <= wd32[2:0];
          else if (addr == 26'h20_0004 || addr == 26'h20_1004) begin
            if (wd32 < NSRC) claimed[wd32[$clog2(NSRC)-1:0]] <= 1'b0;   // complete
          end
        end
      end
    end
  end
endmodule

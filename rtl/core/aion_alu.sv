// KianV AION
// RV64GC | 4-Stage In-Order Pipeline
// Initiated by Hirosh Dabui <hirosh@dabui.de>, 2026
// Microarchitecture and RTL autonomously developed by AI.
// SPDX-License-Identifier: Apache-2.0
//
// aion_alu.sv - integer ALU (RV64I incl. *W variants)
module aion_alu
  import aion_pkg::*;
(
  input  alu_op_e     op,
  input  logic        word,
  input  logic [63:0] a,
  input  logic [63:0] b,
  output logic [63:0] y
);
  logic [63:0] r;
  logic [5:0]  shamt;
  logic [31:0] a32;

  assign shamt = word ? {1'b0, b[4:0]} : b[5:0];
  assign a32   = a[31:0];

  always_comb begin
    unique case (op)
      ALU_ADD:   r = a + b;
      ALU_SUB:   r = a - b;
      ALU_SLL:   r = a << shamt;
      ALU_SLT:   r = {63'b0, $signed(a) < $signed(b)};
      ALU_SLTU:  r = {63'b0, a < b};
      ALU_XOR:   r = a ^ b;
      ALU_SRL:   r = word ? {32'b0, a32 >> shamt[4:0]} : a >> shamt;
      ALU_SRA:   r = word ? {32'b0, 32'($signed(a32) >>> shamt[4:0])}
                          : 64'($signed(a) >>> shamt);
      ALU_OR:    r = a | b;
      ALU_AND:   r = a & b;
      ALU_PASSB: r = b;
      default:   r = '0;
    endcase
    y = word ? {{32{r[31]}}, r[31:0]} : r;
  end
endmodule

// KianV AION
// RV64GC | 4-Stage In-Order Pipeline
// Initiated by Hirosh Dabui <hirosh@dabui.de>, 2026
// Microarchitecture and RTL autonomously developed by AI.
// SPDX-License-Identifier: Apache-2.0
//
// aion_fpu.sv - RV64 F/D floating-point unit.
// Operands are registered on start; FMA and misc results are taken LAT cycles later
// (the paths from the operand registers are constrained as multicycle paths on the FPGA).
// Divide and square root are iterative.
module aion_fpu
  import aion_pkg::*;
#(
  parameter int LAT = 6
) (
  input  logic        clk,
  input  logic        rst,
  input  logic        valid,
  input  logic        kill,
  input  logic        ack,
  input  fpu_op_e     op,
  input  logic        dbl,
  input  logic [2:0]  rm,
  input  logic [1:0]  cvt_int,
  input  logic        src_dbl,
  input  logic [63:0] a,
  input  logic [63:0] b,
  input  logic [63:0] c,
  output logic        ready,
  output logic [63:0] result,
  output logic [4:0]  fflags
);
  typedef enum logic [1:0] {S_IDLE, S_WAIT, S_DIV, S_DONE} state_e;
  state_e state;

  fpu_op_e     q_op;
  logic        q_dbl, q_src_dbl;
  logic [2:0]  q_rm;
  logic [1:0]  q_cvt;
  logic [63:0] q_a, q_b, q_c;
  logic [3:0]  cnt;

  // ---------------------------------------------------------------- FMA
  logic        is_fma;
  logic [63:0] fma_res;
  logic [4:0]  fma_fl;
  always_comb begin
    unique case (q_op)
      FPU_ADD, FPU_SUB, FPU_MUL, FPU_MADD, FPU_MSUB, FPU_NMSUB, FPU_NMADD: is_fma = 1'b1;
      default: is_fma = 1'b0;
    endcase
  end

  aion_fpu_fma u_fma (
    .a(q_a),
    .b(q_b),
    .c((q_op == FPU_ADD || q_op == FPU_SUB) ? q_b : q_c),
    .dbl(q_dbl), .rm(q_rm),
    .neg_prod(q_op == FPU_NMSUB || q_op == FPU_NMADD),
    .neg_c(q_op == FPU_SUB || q_op == FPU_MSUB || q_op == FPU_NMADD),
    .mul_only(q_op == FPU_MUL),
    .add_only(q_op == FPU_ADD || q_op == FPU_SUB),
    .result(fma_res), .fflags(fma_fl)
  );

  // ---------------------------------------------------------------- misc
  logic [63:0] misc_res;
  logic [4:0]  misc_fl;
  aion_fpu_misc u_misc (
    .op(q_op), .dbl(q_dbl), .rm(q_rm), .cvt_int(q_cvt), .src_dbl(q_src_dbl),
    .a(q_a), .b(q_b), .result(misc_res), .fflags(misc_fl)
  );

  // ---------------------------------------------------------------- div / sqrt
  logic        ds_start, ds_done;
  logic [63:0] ds_res;
  logic [4:0]  ds_fl;
  assign ds_start = (state == S_DIV) && (cnt == 4'd0);

  aion_fpu_divsqrt u_ds (
    .clk, .rst, .start(ds_start), .kill(kill), .is_sqrt(q_op == FPU_SQRT),
    .a(q_a), .b(q_b), .dbl(q_dbl), .rm(q_rm),
    .done(ds_done), .result(ds_res), .fflags(ds_fl)
  );

  // ---------------------------------------------------------------- control
  logic [63:0] res_q;
  logic [4:0]  fl_q;

  always_ff @(posedge clk) begin
    if (rst || kill) begin
      state <= S_IDLE;
    end else begin
      unique case (state)
        S_IDLE: if (valid) begin
          q_op <= op; q_dbl <= dbl; q_rm <= rm; q_cvt <= cvt_int; q_src_dbl <= src_dbl;
          q_a <= a; q_b <= b; q_c <= c;
          cnt <= '0;
          state <= (op == FPU_DIV || op == FPU_SQRT) ? S_DIV : S_WAIT;
        end
        S_WAIT: begin
          if (cnt == 4'(LAT - 1)) begin
            res_q <= is_fma ? fma_res : misc_res;
            fl_q  <= is_fma ? fma_fl  : misc_fl;
            state <= S_DONE;
          end
          cnt <= cnt + 4'd1;
        end
        S_DIV: begin
          if (cnt == 4'd0) cnt <= 4'd1;     // start pulse issued
          if (ds_done) begin
            res_q <= ds_res;
            fl_q  <= ds_fl;
            state <= S_DONE;
          end
        end
        S_DONE: if (ack) state <= S_IDLE;
        default: state <= S_IDLE;
      endcase
    end
  end

  assign ready  = (state == S_DONE);
  assign result = res_q;
  assign fflags = fl_q;
endmodule

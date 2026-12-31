// KianV AION
// RV64GC | 4-Stage In-Order Pipeline
// Initiated by Hirosh Dabui <hirosh@dabui.de>, 2026
// Microarchitecture and RTL autonomously developed by AI.
// SPDX-License-Identifier: Apache-2.0
//
// aion_muldiv.sv - RV64M multiply/divide unit.
//   Multiply: pipelined 65x65 signed product, fixed latency (DSP friendly).
//   Divide:   radix-2 non-performing restoring divider, 64 iterations.
// Handshake: 'valid' is held while the instruction sits in X. 'ready' rises when the
// result is available and stays until 'ack' (X advances) or 'kill' (X flushed).
module aion_muldiv (
  input  logic        clk,
  input  logic        rst,
  input  logic        valid,
  input  logic        kill,
  input  logic        ack,
  input  logic [2:0]  op,      // funct3
  input  logic        word,
  input  logic [63:0] a,
  input  logic [63:0] b,
  output logic        ready,
  output logic [63:0] result
);
  localparam int MUL_LAT = 3;

  typedef enum logic [1:0] {S_IDLE, S_MUL, S_DIV, S_DONE} state_e;
  state_e state;

  // ---------------------------------------------------------------- operand prep
  logic        is_mul;
  logic        a_signed, b_signed;
  logic [63:0] a_w, b_w;   // word-adjusted operands

  assign is_mul = !op[2];
  always_comb begin
    // MUL=000 MULH=001 MULHSU=010 MULHU=011 DIV=100 DIVU=101 REM=110 REMU=111
    unique case (op)
      3'b001:  begin a_signed = 1'b1; b_signed = 1'b1; end
      3'b010:  begin a_signed = 1'b1; b_signed = 1'b0; end
      3'b011:  begin a_signed = 1'b0; b_signed = 1'b0; end
      3'b100, 3'b110: begin a_signed = 1'b1; b_signed = 1'b1; end
      3'b101, 3'b111: begin a_signed = 1'b0; b_signed = 1'b0; end
      default: begin a_signed = 1'b1; b_signed = 1'b1; end
    endcase
    if (word) begin
      a_w = a_signed ? {{32{a[31]}}, a[31:0]} : {32'b0, a[31:0]};
      b_w = b_signed ? {{32{b[31]}}, b[31:0]} : {32'b0, b[31:0]};
    end else begin
      a_w = a;
      b_w = b;
    end
  end

  // ---------------------------------------------------------------- multiplier
  logic signed [64:0]  m_a, m_b;
  logic signed [129:0] m_p [MUL_LAT];
  logic [2:0]          m_op_q;
  logic                m_word_q;
  logic [1:0]          m_cnt;

  always_ff @(posedge clk) begin
    m_p[0] <= m_a * m_b;
    for (int k = 1; k < MUL_LAT; k++) m_p[k] <= m_p[k-1];
  end

  // ---------------------------------------------------------------- divider
  logic [63:0]  d_quot, d_rem, d_divisor;
  logic [6:0]   d_cnt;
  logic         d_neg_q, d_neg_r;
  logic         d_div0, d_ovf;
  logic [63:0]  d_a_orig;
  logic         d_rem_op, d_word;
  logic [65:0]  d_trial;

  // partial remainder (< divisor) shifted left by one, minus divisor
  assign d_trial = {1'b0, d_rem, d_quot[63]} - {2'b0, d_divisor};

  // ---------------------------------------------------------------- control
  logic [63:0] res_q;

  function automatic logic [63:0] sext_w(input logic [63:0] x, input logic w);
    return w ? {{32{x[31]}}, x[31:0]} : x;
  endfunction

  always_ff @(posedge clk) begin
    if (rst || kill) begin
      state <= S_IDLE;
    end else begin
      unique case (state)
        S_IDLE: if (valid) begin
          if (is_mul) begin
            m_a      <= {a_signed & a_w[63], a_w};
            m_b      <= {b_signed & b_w[63], b_w};
            m_op_q   <= op;
            m_word_q <= word;
            m_cnt    <= 2'(MUL_LAT);
            state    <= S_MUL;
          end else begin
            logic [63:0] aa, bb;
            aa = (a_signed && a_w[63]) ? -a_w : a_w;
            bb = (b_signed && b_w[63]) ? -b_w : b_w;
            d_quot    <= aa;
            d_rem     <= '0;
            d_divisor <= bb;
            d_cnt     <= 7'd64;
            d_neg_q   <= a_signed && (a_w[63] ^ b_w[63]);
            d_neg_r   <= a_signed && a_w[63];
            d_div0    <= (b_w == 64'd0);
            d_ovf     <= a_signed && (a_w == {1'b1, 63'b0}) && (b_w == '1);
            d_a_orig  <= a_w;
            d_rem_op  <= op[1];
            d_word    <= word;
            state     <= S_DIV;
          end
        end
        S_MUL: begin
          if (m_cnt == 2'd0) begin
            logic [127:0] p;
            p = m_p[MUL_LAT-1][127:0];
            res_q <= (m_op_q == 3'b000) ? sext_w(p[63:0], m_word_q) : p[127:64];
            state <= S_DONE;
          end else begin
            m_cnt <= m_cnt - 2'd1;
          end
        end
        S_DIV: begin
          if (d_cnt == 7'd0) begin
            if (d_div0)
              res_q <= d_rem_op ? sext_w(d_a_orig, d_word) : '1;
            else if (d_ovf)
              res_q <= d_rem_op ? 64'd0 : sext_w(d_a_orig, d_word);
            else if (d_rem_op)
              res_q <= sext_w(d_neg_r ? -d_rem : d_rem, d_word);
            else
              res_q <= sext_w(d_neg_q ? -d_quot : d_quot, d_word);
            state <= S_DONE;
          end else begin
            if (!d_trial[65]) begin
              d_rem  <= d_trial[63:0];
              d_quot <= {d_quot[62:0], 1'b1};
            end else begin
              d_rem  <= {d_rem[62:0], d_quot[63]};
              d_quot <= {d_quot[62:0], 1'b0};
            end
            d_cnt <= d_cnt - 7'd1;
          end
        end
        S_DONE: if (ack) state <= S_IDLE;
        default: state <= S_IDLE;
      endcase
    end
  end

  assign ready  = (state == S_DONE);
  assign result = res_q;
endmodule

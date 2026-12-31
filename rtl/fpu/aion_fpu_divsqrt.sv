// KianV AION
// RV64GC | 4-Stage In-Order Pipeline
// Initiated by Hirosh Dabui <hirosh@dabui.de>, 2026
// Microarchitecture and RTL autonomously developed by AI.
// SPDX-License-Identifier: Apache-2.0
//
// aion_fpu_divsqrt.sv - iterative (1 bit/cycle) floating-point divide and square root.
module aion_fpu_divsqrt
  import aion_fpu_pkg::*;
(
  input  logic        clk,
  input  logic        rst,
  input  logic        start,
  input  logic        kill,
  input  logic        is_sqrt,
  input  logic [63:0] a,
  input  logic [63:0] b,
  input  logic        dbl,
  input  logic [2:0]  rm,
  output logic        done,       // pulse
  output logic [63:0] result,
  output logic [4:0]  fflags
);
  localparam int QB = 56;         // quotient / root bits produced

  typedef enum logic [1:0] {S_IDLE, S_ITER, S_ROUND} state_e;
  state_e state;

  fp_t ua, ub;
  assign ua = unpack(a, dbl);
  assign ub = unpack(b, dbl);

  logic [6:0]          cnt;
  logic                sign_q;
  logic signed [15:0]  exp_q;
  logic [QB-1:0]       q;
  // division state
  logic [54:0]         rem;       // partial remainder (< 2*divisor)
  logic [52:0]         divisor;
  // sqrt state (bit-by-bit integer square root of a 112-bit radicand)
  logic [111:0]        srad;
  logic [57:0]         sroot;
  logic [59:0]         srem;
  logic                op_sqrt, op_dbl;
  logic [2:0]          op_rm;

  always_ff @(posedge clk) begin
    done <= 1'b0;
    if (rst || kill) begin
      state <= S_IDLE;
    end else begin
      unique case (state)
        S_IDLE: if (start) begin
          op_sqrt <= is_sqrt;
          op_dbl  <= dbl;
          op_rm   <= rm;
          fflags  <= '0;
          if (!is_sqrt) begin
            // ---------------- division special cases
            if (ua.nan || ub.nan) begin
              result <= qnan(dbl); fflags[NV] <= ua.snan || ub.snan; done <= 1'b1;
            end else if ((ua.inf && ub.inf) || (ua.zero && ub.zero)) begin
              result <= qnan(dbl); fflags[NV] <= 1'b1; done <= 1'b1;
            end else if (ua.inf || ub.zero) begin
              result <= pack_inf(ua.sign ^ ub.sign, dbl);
              fflags[DZ] <= ub.zero && !ua.inf;
              done <= 1'b1;
            end else if (ua.zero || ub.inf) begin
              result <= pack_zero(ua.sign ^ ub.sign, dbl); done <= 1'b1;
            end else begin
              sign_q  <= ua.sign ^ ub.sign;
              exp_q   <= 16'(ua.exp) - 16'(ub.exp);
              rem     <= {2'b0, ua.mant};
              divisor <= ub.mant;
              q       <= '0;
              cnt     <= 7'(QB);
              state   <= S_ITER;
            end
          end else begin
            // ---------------- square root special cases
            if (ua.nan) begin
              result <= qnan(dbl); fflags[NV] <= ua.snan; done <= 1'b1;
            end else if (ua.zero) begin
              result <= pack_zero(ua.sign, dbl); done <= 1'b1;
            end else if (ua.sign) begin
              result <= qnan(dbl); fflags[NV] <= 1'b1; done <= 1'b1;
            end else if (ua.inf) begin
              result <= pack_inf(1'b0, dbl); done <= 1'b1;
            end else begin
              logic [53:0] m;
              logic signed [15:0] e;
              e = 16'(ua.exp);
              // make exponent even: x = m * 2^e with m in [1,4)
              if (e[0]) begin m = {ua.mant, 1'b0}; e = e - 16'sd1; end
              else      begin m = {1'b0, ua.mant}; end
              sign_q <= 1'b0;
              exp_q  <= e >>> 1;
              // radicand = m * 2^(2*QB-2-52) so the root has QB bits, MSB weight 2^0
              srad   <= 112'(m) << (2*QB - 2 - 52);
              sroot  <= '0;
              srem   <= '0;
              cnt    <= 7'(QB);
              state  <= S_ITER;
            end
          end
        end
        S_ITER: begin
          if (!op_sqrt) begin
            // restoring division: quotient bit weight 2^0 first
            if (rem >= {2'b0, divisor}) begin
              rem <= (rem - {2'b0, divisor}) << 1;
              q   <= {q[QB-2:0], 1'b1};
            end else begin
              rem <= rem << 1;
              q   <= {q[QB-2:0], 1'b0};
            end
          end else begin
            logic [59:0] r2, t;
            r2 = {srem[57:0], srad[111:110]};
            t  = {sroot[57:0], 2'b01};
            if (r2 >= t) begin
              srem  <= r2 - t;
              sroot <= {sroot[56:0], 1'b1};
            end else begin
              srem  <= r2;
              sroot <= {sroot[56:0], 1'b0};
            end
            srad <= srad << 2;
          end
          cnt <= cnt - 7'd1;
          if (cnt == 7'd1) begin
            state <= S_ROUND;
            cnt   <= 7'd2;    // rounding is a 3-cycle multicycle path (see LiteX constraints)
          end
        end
        S_ROUND: if (cnt != 7'd0) begin
          cnt <= cnt - 7'd1;
        end else begin
          logic [QB-1:0] qq;
          logic          stk;
          logic [63:0]   m64;
          logic signed [15:0] e;
          logic [68:0]   rp;
          qq  = op_sqrt ? sroot[QB-1:0] : q;
          stk = op_sqrt ? (srem != 0) : (rem != 0);
          e   = exp_q;
          if (qq[QB-1]) m64 = {qq, 8'b0};
          else begin    m64 = {qq[QB-2:0], 9'b0}; e = e - 16'sd1; end
          rp = round_pack(sign_q, e, m64, stk, op_dbl, op_rm);
          result <= rp[63:0];
          fflags <= rp[68:64];
          done   <= 1'b1;
          state  <= S_IDLE;
        end
        default: state <= S_IDLE;
      endcase
    end
  end
endmodule

// KianV AION
// RV64GC | 4-Stage In-Order Pipeline
// Initiated by Hirosh Dabui <hirosh@dabui.de>, 2026
// Microarchitecture and RTL autonomously developed by AI.
// SPDX-License-Identifier: Apache-2.0
//
// aion_fpu_fma.sv - combinational fused multiply-add: r = (+/-)(a*b) (+/-) c, single rounding.
// Also used for ADD/SUB (b = 1.0) and MUL (no addend). Inputs are held stable by the
// caller for several cycles (multicycle path in the FPGA constraints).
module aion_fpu_fma
  import aion_fpu_pkg::*;
(
  input  logic [63:0] a,
  input  logic [63:0] b,
  input  logic [63:0] c,
  input  logic        dbl,
  input  logic [2:0]  rm,
  input  logic        neg_prod,    // negate a*b
  input  logic        neg_c,       // negate c
  input  logic        mul_only,    // no addend
  input  logic        add_only,    // compute a + c (b ignored)
  output logic [63:0] result,
  output logic [4:0]  fflags
);
  localparam int W = 164;

  fp_t ua, ub, uc;
  always_comb begin
    ua = unpack(a, dbl);
    if (add_only) begin
      ub = '0;
      ub.mant = {1'b1, 52'b0};       // 1.0
    end else begin
      ub = unpack(b, dbl);
    end
    uc = unpack(c, dbl);
  end

  always_comb begin
    logic sp, sc;
    logic prod_zero, prod_inf, c_zero;
    logic signed [15:0] ep;
    logic [105:0] prod;
    logic [W-1:0] pw, cw, mag;
    logic signed [15:0] rs;
    logic signed [15:0] eadj;     // frame correction when the addend dominates
    logic c_sticky, p_sticky;
    logic sub;
    logic res_sign;
    logic [68:0] rp;

    result = '0;
    fflags = '0;

    sp = ua.sign ^ ub.sign ^ neg_prod;
    sc = uc.sign ^ neg_c;
    prod_zero = ua.zero || ub.zero;
    prod_inf  = ua.inf || ub.inf;
    c_zero    = mul_only || uc.zero;

    if (ua.nan || ub.nan || (!mul_only && uc.nan)) begin
      result = qnan(dbl);
      fflags[NV] = ua.snan || ub.snan || (!mul_only && uc.snan) ||
                   ((ua.inf && ub.zero) || (ua.zero && ub.inf));
    end else if ((ua.inf && ub.zero) || (ua.zero && ub.inf)) begin
      result = qnan(dbl);
      fflags[NV] = 1'b1;
    end else if (prod_inf) begin
      if (!mul_only && uc.inf && (sc != sp)) begin
        result = qnan(dbl);
        fflags[NV] = 1'b1;
      end else begin
        result = pack_inf(sp, dbl);
      end
    end else if (!mul_only && uc.inf) begin
      result = pack_inf(sc, dbl);
    end else if (prod_zero) begin
      if (c_zero) begin
        // exact zero: sign rule
        if (mul_only)       res_sign = sp;
        else if (sp == sc)  res_sign = sp;
        else                res_sign = (rm == 3'd2);
        result = pack_zero(res_sign, dbl);
      end else begin
        result = pack_exact(uc, dbl);
        result[dbl ? 63 : 31] = sc;
      end
    end else begin
      // ---- finite non-zero product, finite addend
      prod = ua.mant * ub.mant;                      // value prod * 2^(ep-104)
      ep   = 16'(ua.exp) + 16'(ub.exp);
      pw   = W'(prod) << 2;                          // bit k weight 2^(ep-106+k)
      cw   = '0;
      c_sticky = 1'b0;
      p_sticky = 1'b0;
      eadj     = '0;
      if (!c_zero) begin
        // c placed with its MSB at bit 162, then shifted right by rs
        rs = 16'sd56 + ep - 16'(uc.exp);
        if (rs < 0) begin
          // addend dominates: product only contributes a sticky bit
          cw = W'(uc.mant) << 110;
          p_sticky = 1'b1;
          pw = '0;
          eadj = -rs;               // c was placed as if ec - ep = 56
        end else if (rs > 16'sd162) begin
          c_sticky = 1'b1;
        end else begin
          logic [W-1:0] full, lost;
          full = W'(uc.mant) << 110;
          lost = full & ((W'(1) << rs) - W'(1));
          cw   = full >> rs;
          c_sticky = (lost != 0);
        end
      end
      if (p_sticky) pw[0] = 1'b1;
      if (c_sticky) cw[0] = 1'b1;

      sub = !c_zero && (sp != sc);
      res_sign = sp;
      if (p_sticky) res_sign = sc;
      if (!sub) begin
        mag = pw + cw;
      end else if (pw >= cw) begin
        mag = pw - cw;
        res_sign = sp;
      end else begin
        mag = cw - pw;
        res_sign = sc;
      end

      if (mag == 0) begin
        result = pack_zero(rm == 3'd2, dbl);          // exact cancellation
      end else begin
        int L;
        logic [W-1:0] norm;
        logic signed [15:0] e;
        L = 0;
        for (int i = 0; i < W; i++) if (mag[i]) L = i;
        norm = mag << (W - 1 - L);
        e    = ep - 16'sd106 + eadj + 16'(L);
        rp   = round_pack(res_sign, e, norm[W-1 -: 64], |norm[W-65:0], dbl, rm);
        result = rp[63:0];
        fflags = rp[68:64];
      end
    end
  end
endmodule

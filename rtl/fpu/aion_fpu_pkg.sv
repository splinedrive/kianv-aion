// KianV AION
// RV64GC | 4-Stage In-Order Pipeline
// Initiated by Hirosh Dabui <hirosh@dabui.de>, 2026
// Microarchitecture and RTL autonomously developed by AI.
// SPDX-License-Identifier: Apache-2.0
//
// aion_fpu_pkg.sv - IEEE-754 binary32/binary64 helpers: unpack, round-and-pack.
//
// Unpacked values: value = (mant / 2^52) * 2^exp, with mant[52] = 1 for finite non-zero
// numbers (subnormal inputs are normalised). Single-precision inputs that are not
// NaN-boxed are treated as the canonical NaN, as the RISC-V spec requires.
package aion_fpu_pkg;

  typedef struct packed {
    logic               sign;
    logic signed [13:0] exp;
    logic [52:0]        mant;
    logic               zero;
    logic               inf;
    logic               nan;
    logic               snan;
  } fp_t;

  localparam logic [63:0] QNAN_D = 64'h7FF8_0000_0000_0000;
  localparam logic [63:0] QNAN_S = 64'hFFFF_FFFF_7FC0_0000;

  // fflags bits
  localparam int NV = 4, DZ = 3, OF = 2, UF = 1, NX = 0;

  function automatic logic [6:0] lzc64(input logic [63:0] v);
    for (int i = 63; i >= 0; i--) if (v[i]) return 7'(63 - i);
    return 7'd64;
  endfunction

  function automatic fp_t unpack(input logic [63:0] raw, input logic dbl);
    fp_t r;
    r = '0;
    if (dbl) begin
      logic [10:0] e;
      logic [51:0] f;
      e = raw[62:52];
      f = raw[51:0];
      r.sign = raw[63];
      if (e == 11'h7FF) begin
        r.inf  = (f == 0);
        r.nan  = (f != 0);
        r.snan = (f != 0) && !f[51];
      end else if (e == 0) begin
        if (f == 0) r.zero = 1'b1;
        else begin
          logic [6:0] lz;
          lz = lzc64({f, 12'b0});              // f[51] -> bit 63
          r.mant = 53'({f, 1'b0} << lz);       // leading one to bit 52
          r.exp  = -14'sd1022 - 14'(lz) - 14'sd1;
        end
      end else begin
        r.mant = {1'b1, f};
        r.exp  = 14'(e) - 14'sd1023;
      end
    end else begin
      logic [7:0]  e;
      logic [22:0] f;
      if (raw[63:32] != 32'hFFFF_FFFF) begin
        r.nan = 1'b1;                          // not NaN-boxed: canonical NaN
        return r;
      end
      e = raw[30:23];
      f = raw[22:0];
      r.sign = raw[31];
      if (e == 8'hFF) begin
        r.inf  = (f == 0);
        r.nan  = (f != 0);
        r.snan = (f != 0) && !f[22];
      end else if (e == 0) begin
        if (f == 0) r.zero = 1'b1;
        else begin
          logic [6:0] lz;
          lz = lzc64({f, 41'b0});
          r.mant = {24'({f, 1'b0} << lz), 29'b0};
          r.exp  = -14'sd126 - 14'(lz) - 14'sd1;
        end
      end else begin
        r.mant = {1'b1, f, 29'b0};
        r.exp  = 14'(e) - 14'sd127;
      end
    end
    return r;
  endfunction

  function automatic logic [63:0] pack_inf(input logic s, input logic dbl);
    return dbl ? {s, 11'h7FF, 52'b0} : {32'hFFFF_FFFF, s, 8'hFF, 23'b0};
  endfunction

  function automatic logic [63:0] pack_zero(input logic s, input logic dbl);
    return dbl ? {s, 63'b0} : {32'hFFFF_FFFF, s, 31'b0};
  endfunction

  function automatic logic [63:0] qnan(input logic dbl);
    return dbl ? QNAN_D : QNAN_S;
  endfunction

  // pack an unpacked finite non-zero value exactly (no rounding needed)
  function automatic logic [63:0] pack_exact(input fp_t v, input logic dbl);
    if (v.zero) return pack_zero(v.sign, dbl);
    if (dbl) begin
      if (v.exp < -14'sd1022) return {v.sign, 11'd0, 52'(v.mant >> (-14'sd1022 - v.exp))};
      return {v.sign, 11'(v.exp + 14'sd1023), v.mant[51:0]};
    end else begin
      if (v.exp < -14'sd126) return {32'hFFFF_FFFF, v.sign, 8'd0, 23'(v.mant[52:29] >> (-14'sd126 - v.exp))};
      return {32'hFFFF_FFFF, v.sign, 8'(v.exp + 14'sd127), v.mant[51:29]};
    end
  endfunction

  function automatic logic round_up(input logic [2:0] rm, input logic sign, input logic lsb,
                                    input logic rnd, input logic stk);
    unique case (rm)
      3'd0:    return rnd && (stk || lsb);     // RNE
      3'd1:    return 1'b0;                    // RTZ
      3'd2:    return (rnd || stk) && sign;    // RDN
      3'd3:    return (rnd || stk) && !sign;   // RUP
      3'd4:    return rnd;                     // RMM
      default: return 1'b0;
    endcase
  endfunction

  // Round value (m/2^63) * 2^e (m[63]=1) with extra sticky to the target format.
  // Returns {flags[4:0], result[63:0]}.
  function automatic logic [68:0] round_pack(input logic sign, input logic signed [15:0] e,
                                             input logic [63:0] m, input logic sticky,
                                             input logic dbl, input logic [2:0] rm);
    logic signed [15:0] emin, emax, bias;
    logic [63:0] ms;
    logic        st;
    logic [53:0] kept;          // up to 53 bits + carry
    logic        rnd, stk, up, inexact, tiny;
    logic signed [15:0] ee;
    logic [4:0]  fl;
    logic [63:0] res;
    int          p;

    p    = dbl ? 53 : 24;
    emin = dbl ? -16'sd1022 : -16'sd126;
    emax = dbl ?  16'sd1023 :  16'sd127;
    bias = dbl ?  16'sd1023 :  16'sd127;
    fl   = '0;

    // tininess after rounding (unbounded exponent)
    tiny = 1'b0;
    if (e < emin - 16'sd1) tiny = 1'b1;
    else if (e == emin - 16'sd1) begin
      logic [53:0] kn;
      logic rn, sn, un;
      if (dbl) begin kn = {1'b0, m[63:11]}; rn = m[10]; sn = (|m[9:0]) || sticky; end
      else     begin kn = {30'b0, m[63:40]}; rn = m[39]; sn = (|m[38:0]) || sticky; end
      un = round_up(rm, sign, kn[0], rn, sn);
      tiny = !(un && (dbl ? (kn[52:0] == '1) : (kn[23:0] == '1)));
    end

    // denormalise
    ms = m;
    st = sticky;
    ee = e;
    if (e < emin) begin
      logic [15:0] sh;
      sh = 16'(emin - e);
      if (sh >= 16'd64) begin
        st = st || (m != 0);
        ms = '0;
      end else begin
        st = st || ((m & ((64'd1 << sh) - 64'd1)) != 0);
        ms = m >> sh;
      end
      ee = emin;
    end

    if (dbl) begin kept = {1'b0, ms[63:11]}; rnd = ms[10]; stk = (|ms[9:0]) || st; end
    else     begin kept = {30'b0, ms[63:40]}; rnd = ms[39]; stk = (|ms[38:0]) || st; end
    up      = round_up(rm, sign, kept[0], rnd, stk);
    inexact = rnd || stk;
    kept    = kept + {53'b0, up};
    if (dbl ? kept[53] : kept[24]) begin
      kept = kept >> 1;
      ee   = ee + 16'sd1;
    end

    if (ee > emax) begin
      // overflow
      logic to_inf;
      fl[OF] = 1'b1;
      fl[NX] = 1'b1;
      unique case (rm)
        3'd1:    to_inf = 1'b0;
        3'd2:    to_inf = sign;
        3'd3:    to_inf = !sign;
        default: to_inf = 1'b1;
      endcase
      if (to_inf) res = pack_inf(sign, dbl);
      else        res = dbl ? {sign, 11'h7FE, {52{1'b1}}} : {32'hFFFF_FFFF, sign, 8'hFE, {23{1'b1}}};
    end else begin
      logic normal;
      logic [15:0] be;
      normal = dbl ? kept[52] : kept[23];
      be = normal ? 16'(ee + bias) : 16'd0;
      if (dbl) res = {sign, be[10:0], kept[51:0]};
      else     res = {32'hFFFF_FFFF, sign, be[7:0], kept[22:0]};
      fl[NX] = inexact;
      fl[UF] = tiny && inexact;
    end
    return {fl, res};
  endfunction

endpackage

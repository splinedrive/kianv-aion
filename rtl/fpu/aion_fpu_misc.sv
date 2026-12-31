// KianV AION
// RV64GC | 4-Stage In-Order Pipeline
// Initiated by Hirosh Dabui <hirosh@dabui.de>, 2026
// Microarchitecture and RTL autonomously developed by AI.
// SPDX-License-Identifier: Apache-2.0
//
// aion_fpu_misc.sv - combinational FP ops: conversions, compares, min/max, classify,
// sign injection and moves.
module aion_fpu_misc
  import aion_pkg::*;
  import aion_fpu_pkg::*;
(
  input  fpu_op_e     op,
  input  logic        dbl,
  input  logic [2:0]  rm,
  input  logic [1:0]  cvt_int,     // 0=W 1=WU 2=L 3=LU
  input  logic        src_dbl,     // FCVT.S.D / FCVT.D.S source format
  input  logic [63:0] a,
  input  logic [63:0] b,
  output logic [63:0] result,
  output logic [4:0]  fflags
);
  fp_t ua, ub;
  assign ua = unpack(a, (op == FPU_CVT_F2F) ? src_dbl : dbl);
  assign ub = unpack(b, dbl);

  // raw values with single-precision unboxing
  logic [63:0] ra, rb;
  logic        sa, sb;
  logic [62:0] maga, magb;
  always_comb begin
    if (dbl) begin
      ra = a; rb = b;
      sa = a[63]; sb = b[63];
      maga = a[62:0]; magb = b[62:0];
    end else begin
      ra = (a[63:32] == 32'hFFFF_FFFF) ? a : QNAN_S;
      rb = (b[63:32] == 32'hFFFF_FFFF) ? b : QNAN_S;
      sa = ra[31]; sb = rb[31];
      maga = {32'b0, ra[30:0]}; magb = {32'b0, rb[30:0]};
    end
  end

  logic both_zero, lt, lt_z, eq;
  always_comb begin
    both_zero = ua.zero && ub.zero;
    eq   = both_zero || (sa == sb && maga == magb);
    lt   = !both_zero && ((sa != sb) ? sa : (sa ? (maga > magb) : (maga < magb)));
    lt_z = (sa != sb) ? sa : (sa ? (maga > magb) : (maga < magb));   // -0 < +0
  end

  // ---------------------------------------------------------------- F2I
  logic [63:0] f2i_res;
  logic [4:0]  f2i_fl;
  always_comb begin
    logic        nv, inexact, up;
    logic [191:0] x;
    logic        stk;
    logic [64:0] ip;
    logic [63:0] maxv, minv;
    f2i_fl  = '0;
    nv      = 1'b0;
    inexact = 1'b0;
    ip      = '0;
    unique case (cvt_int)
      2'd0: begin maxv = 64'h0000_0000_7FFF_FFFF; minv = 64'hFFFF_FFFF_8000_0000; end
      2'd1: begin maxv = 64'hFFFF_FFFF_FFFF_FFFF; minv = 64'd0; end
      2'd2: begin maxv = 64'h7FFF_FFFF_FFFF_FFFF; minv = 64'h8000_0000_0000_0000; end
      default: begin maxv = 64'hFFFF_FFFF_FFFF_FFFF; minv = 64'd0; end
    endcase
    if (ua.nan) begin
      nv = 1'b1; f2i_res = maxv;
    end else if (ua.inf) begin
      nv = 1'b1; f2i_res = ua.sign ? minv : maxv;
    end else if (ua.zero) begin
      f2i_res = '0;
    end else begin
      // x = value * 2^64 (64 fraction bits)
      stk = 1'b0;
      if (ua.exp > 14'sd64) begin
        x = '1;                         // certainly out of range
      end else if (ua.exp >= 0) begin
        x = (192'(ua.mant) << 12) << ua.exp;
      end else begin
        logic [191:0] full;
        logic [13:0]  sh;
        full = 192'(ua.mant) << 12;
        sh   = 14'(-ua.exp);
        if (sh > 14'd128) begin
          x = '0; stk = 1'b1;
        end else begin
          x   = full >> sh;
          stk = (full & ((192'd1 << sh) - 192'd1)) != 0;
        end
      end
      inexact = x[63] || (|x[62:0]) || stk;
      up = round_up(rm, ua.sign, x[64], x[63], (|x[62:0]) || stk);
      ip = {1'b0, x[127:64]} + {64'b0, up};
      if (x[191:128] != 0) ip[64] = 1'b1;     // overflow marker
      unique case (cvt_int)
        2'd0: nv = ua.sign ? (ip > 65'h8000_0000) : (ip > 65'h7FFF_FFFF);
        2'd1: nv = ua.sign ? (ip != 0) : (ip > 65'hFFFF_FFFF);
        2'd2: nv = ua.sign ? (ip > 65'h8000_0000_0000_0000) : (ip > 65'h7FFF_FFFF_FFFF_FFFF);
        default: nv = ua.sign ? (ip != 0) : ip[64];
      endcase
      if (nv) f2i_res = ua.sign ? minv : maxv;
      else    f2i_res = ua.sign ? -ip[63:0] : ip[63:0];
    end
    if (cvt_int[1] == 1'b0) f2i_res = {{32{f2i_res[31]}}, f2i_res[31:0]};
    f2i_fl[NV] = nv;
    f2i_fl[NX] = inexact && !nv;
  end

  // ---------------------------------------------------------------- I2F
  logic [63:0] i2f_res;
  logic [4:0]  i2f_fl;
  always_comb begin
    logic        s;
    logic [63:0] v, mag;
    logic [6:0]  lz;
    logic [68:0] rp;
    unique case (cvt_int)
      2'd0: v = {{32{a[31]}}, a[31:0]};
      2'd1: v = {32'b0, a[31:0]};
      default: v = a;
    endcase
    s   = !cvt_int[0] && v[63];
    mag = s ? -v : v;
    i2f_fl = '0;
    if (mag == 0) begin
      i2f_res = pack_zero(1'b0, dbl);
    end else begin
      lz = lzc64(mag);
      rp = round_pack(s, 16'sd63 - 16'(lz), mag << lz, 1'b0, dbl, rm);
      i2f_res = rp[63:0];
      i2f_fl  = rp[68:64];
    end
  end

  // ---------------------------------------------------------------- F2F
  logic [63:0] f2f_res;
  logic [4:0]  f2f_fl;
  always_comb begin
    logic [68:0] rp;
    f2f_fl = '0;
    if (ua.nan) begin
      f2f_res = qnan(dbl); f2f_fl[NV] = ua.snan;
    end else if (ua.inf) begin
      f2f_res = pack_inf(ua.sign, dbl);
    end else if (ua.zero) begin
      f2f_res = pack_zero(ua.sign, dbl);
    end else if (dbl) begin
      f2f_res = pack_exact(ua, 1'b1);           // S -> D is exact
    end else begin
      rp = round_pack(ua.sign, 16'(ua.exp), {ua.mant, 11'b0}, 1'b0, 1'b0, rm);
      f2f_res = rp[63:0];
      f2f_fl  = rp[68:64];
    end
  end

  // ---------------------------------------------------------------- classify
  logic [9:0] cls;
  always_comb begin
    logic sub;
    sub = dbl ? (ra[62:52] == 0 && ra[51:0] != 0) : (ra[30:23] == 0 && ra[22:0] != 0);
    cls = '0;
    if (ua.nan)       cls[ua.snan ? 8 : 9] = 1'b1;
    else if (ua.inf)  cls[ua.sign ? 0 : 7] = 1'b1;
    else if (ua.zero) cls[ua.sign ? 3 : 4] = 1'b1;
    else if (sub)     cls[ua.sign ? 2 : 5] = 1'b1;
    else              cls[ua.sign ? 1 : 6] = 1'b1;
  end

  // ---------------------------------------------------------------- result mux
  always_comb begin
    result = '0;
    fflags = '0;
    unique case (op)
      FPU_SGNJ, FPU_SGNJN, FPU_SGNJX: begin
        logic s;
        s = (op == FPU_SGNJ) ? sb : (op == FPU_SGNJN) ? !sb : (sa ^ sb);
        result = dbl ? {s, ra[62:0]} : {32'hFFFF_FFFF, s, ra[30:0]};
      end
      FPU_MIN, FPU_MAX: begin
        fflags[NV] = ua.snan || ub.snan;
        if (ua.nan && ub.nan) result = qnan(dbl);
        else if (ua.nan)      result = rb;
        else if (ub.nan)      result = ra;
        else if (op == FPU_MIN) result = lt_z ? ra : rb;
        else                    result = lt_z ? rb : ra;
      end
      FPU_EQ: begin
        fflags[NV] = ua.snan || ub.snan;
        result = {63'b0, !(ua.nan || ub.nan) && eq};
      end
      FPU_LT: begin
        fflags[NV] = ua.nan || ub.nan;
        result = {63'b0, !(ua.nan || ub.nan) && lt};
      end
      FPU_LE: begin
        fflags[NV] = ua.nan || ub.nan;
        result = {63'b0, !(ua.nan || ub.nan) && (lt || eq)};
      end
      FPU_CLASS:   result = {54'b0, cls};
      FPU_CVT_F2I: begin result = f2i_res; fflags = f2i_fl; end
      FPU_CVT_I2F: begin result = i2f_res; fflags = i2f_fl; end
      FPU_CVT_F2F: begin result = f2f_res; fflags = f2f_fl; end
      FPU_MV_F2X:  result = dbl ? a : {{32{a[31]}}, a[31:0]};
      FPU_MV_X2F:  result = dbl ? a : {32'hFFFF_FFFF, a[31:0]};
      default: ;
    endcase
  end
endmodule

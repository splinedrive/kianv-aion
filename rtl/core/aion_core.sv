// KianV AION
// RV64GC | 4-Stage In-Order Pipeline
// Initiated by Hirosh Dabui <hirosh@dabui.de>, 2026
// Microarchitecture and RTL autonomously developed by AI.
// SPDX-License-Identifier: Apache-2.0
//
// aion_core.sv - RV64GC in-order 4-stage pipeline: F (frontend) / D / X / M.
// See docs/ARCHITECTURE.md for the pipeline rules.
module aion_core
  import aion_pkg::*;
#(
  parameter logic [63:0] RESET_PC = 64'h1000,
  parameter int PMP_N = 16,
  parameter logic [55:0] CACHE2_BASE  = 56'h0,
  parameter logic [55:0] CACHE2_SIZE  = 56'h0,
  parameter logic [55:0] EXEC_IO_BASE = 56'h1000,
  parameter logic [55:0] EXEC_IO_SIZE = 56'h1000
) (
  input  logic        clk,
  input  logic        rst,

  // interrupts
  input  logic        irq_meip,
  input  logic        irq_seip,
  input  logic        irq_mtip,
  input  logic        irq_msip,
  input  logic [63:0] mtime,

  // coherent DMA line invalidation
  input  logic        inv_valid,
  input  logic [55:6] inv_line,

  // memory bus
  output logic        bus_req,
  output logic [55:0] bus_addr,
  output logic        bus_we,
  output logic [63:0] bus_wdata,
  output logic [7:0]  bus_wstrb,
  output logic [2:0]  bus_len,
  output logic [1:0]  bus_size,
  input  logic        bus_ready,
  input  logic        bus_rvalid,
  input  logic [63:0] bus_rdata,
  input  logic        bus_rlast,
  input  logic        bus_err,

  // retirement trace (simulation / debug)
  output logic        trace_valid,
  output logic [63:0] trace_pc,
  output logic [31:0] trace_insn
);

  // ================================================================ CSR-provided state
  logic [1:0]  priv, ld_st_priv;
  logic        st_mxr, st_sum, st_tvm, st_tw, st_tsr, fs_off, sv39;
  logic [2:0]  frm;
  logic [43:0] satp_ppn;
  logic [7:0]  pmp_cfg  [PMP_N];
  logic [53:0] pmp_addr [PMP_N];

  // ================================================================ global control
  logic        m_flush;          // trap or serialising instruction commits
  logic [63:0] m_flush_pc;
  logic        x_redirect;
  logic [63:0] x_redirect_pc;
  logic        fe_flush_icache, fe_flush_tlb;
  // Redirects/flushes reach the frontend one cycle later (registered for timing).
  // The cycle in between, nothing is accepted from the frontend.
  logic        redirect_q, flush_icache_q, flush_tlb_q;
  logic [63:0] redirect_pc_q;

  // ================================================================ frontend
  logic        fe_valid, fe_ready, fe_rvc, fe_exc;
  logic [31:0] fe_insn, fe_raw;
  logic [63:0] fe_pc, fe_tval;
  logic [5:0]  fe_cause;

  // PTW plumbing
  logic        fe_ptw_req, ls_ptw_req;
  logic [26:0] fe_ptw_vpn, ls_ptw_vpn;
  logic        ptw_req, ptw_done, ptw_pf, ptw_af;
  logic [26:0] ptw_vpn;
  logic [43:0] ptw_ppn;
  logic [1:0]  ptw_level;
  logic [7:0]  ptw_flags;
  logic        ptw_owner_ls, ptw_busy;

  // bus masters
  logic        fe_bus_req, ls_bus_req, pw_bus_req;
  logic [55:0] fe_bus_addr, ls_bus_addr, pw_bus_addr;
  logic [2:0]  fe_bus_len;
  logic        ls_bus_we;
  logic [63:0] ls_bus_wdata;
  logic [7:0]  ls_bus_wstrb;
  logic [2:0]  ls_bus_len;
  logic [1:0]  ls_bus_size;
  logic [2:0]  gnt, rvalid;
  logic [63:0] arb_rdata;
  logic        arb_rlast, arb_rerr;

  aion_frontend #(.PMP_N(PMP_N), .RESET_PC(RESET_PC), .CACHE2_BASE(CACHE2_BASE),
             .CACHE2_SIZE(CACHE2_SIZE), .EXEC_IO_BASE(EXEC_IO_BASE),
             .EXEC_IO_SIZE(EXEC_IO_SIZE)) u_fe (
    .clk, .rst, .inv_valid, .inv_line,
    .redirect(redirect_q),
    .redirect_pc(redirect_pc_q),
    .flush_icache(flush_icache_q), .flush_tlb(flush_tlb_q),
    .out_valid(fe_valid), .out_ready(fe_ready), .out_insn(fe_insn), .out_raw(fe_raw),
    .out_pc(fe_pc), .out_rvc(fe_rvc), .out_exc(fe_exc), .out_cause(fe_cause),
    .out_tval(fe_tval),
    .priv(priv), .sv39(sv39), .pmp_cfg(pmp_cfg), .pmp_addr(pmp_addr),
    .ptw_req(fe_ptw_req), .ptw_vpn(fe_ptw_vpn),
    .ptw_done(ptw_done && !ptw_owner_ls), .ptw_page_fault(ptw_pf),
    .ptw_access_fault(ptw_af), .ptw_ppn(ptw_ppn), .ptw_level(ptw_level),
    .ptw_flags(ptw_flags),
    .bus_req(fe_bus_req), .bus_addr(fe_bus_addr), .bus_len(fe_bus_len),
    .bus_gnt(gnt[2]), .bus_rvalid(rvalid[2]), .bus_rdata(arb_rdata),
    .bus_rlast(arb_rlast), .bus_err(arb_rerr)
  );

  // ================================================================ D stage
  logic        d_valid;
  logic [63:0] d_pc, d_tval;
  logic [31:0] d_insn, d_raw;
  logic        d_rvc, d_exc;
  logic [5:0]  d_cause;
  decoded_t    dd;

  aion_decoder u_dec (.insn(d_insn), .d(dd));

  // register files
  logic [63:0] xrf [32];
  logic [63:0] frf [32];

  // writeback port (from M)
  logic        wb_en, wb_fp;
  logic [4:0]  wb_rd;
  logic [63:0] wb_data;

  always_ff @(posedge clk) begin
    if (wb_en) begin
      if (wb_fp) frf[wb_rd] <= wb_data;
      else if (wb_rd != 5'd0) xrf[wb_rd] <= wb_data;
    end
  end

  // ================================================================ X stage registers
  logic        x_valid;
  decoded_t    xd;
  logic [63:0] x_pc, x_tval, x_rs1, x_rs2, x_rs3;
  logic [31:0] x_raw;
  logic        x_rvc, x_exc;
  logic [5:0]  x_cause;

  // ================================================================ M stage registers
  logic        m_valid;
  decoded_t    md;
  logic [63:0] m_pc, m_tval, m_result, m_vaddr, m_wdata, m_csr_src;
  logic [31:0] m_raw;
  logic        m_rvc, m_exc;
  logic [5:0]  m_cause;
  logic [4:0]  m_fflags;
  logic        m_complete;
  logic        m_complete_normal;   // completes without trap

  // result produced in X ("early") vs. in M ("late")
  function automatic logic early_result(input decoded_t d);
    return (d.mem_op == MEM_NONE) && (d.sys_op != SYS_CSR);
  endfunction

  // ================================================================ D: operand read + hazards
  function automatic logic same_reg(input logic en, input logic [4:0] r, input logic fp,
                                    input logic pen, input logic [4:0] pr, input logic pfp);
    return en && pen && (r == pr) && (fp == pfp) && (fp || r != 5'd0);
  endfunction

  logic [63:0] m_wb_value;      // value M writes back when it completes (valid if m_complete)

  logic        d_hazard;
  logic [63:0] d_rs1v, d_rs2v, d_rs3v;

  always_comb begin
    logic s1x, s2x, s3x, s1m, s2m, s3m;
    logic m_ready_val;
    logic x_wr, m_wr;
    x_wr = x_valid && xd.rd_en && !x_exc;
    m_wr = m_valid && md.rd_en && !m_exc;

    s1x = same_reg(dd.rs1_en, dd.rs1, dd.rs1_fp, x_wr, xd.rd, xd.rd_fp);
    s2x = same_reg(dd.rs2_en, dd.rs2, dd.rs2_fp, x_wr, xd.rd, xd.rd_fp);
    s3x = same_reg(dd.rs3_en, dd.rs3, 1'b1,      x_wr, xd.rd, xd.rd_fp);
    s1m = same_reg(dd.rs1_en, dd.rs1, dd.rs1_fp, m_wr, md.rd, md.rd_fp);
    s2m = same_reg(dd.rs2_en, dd.rs2, dd.rs2_fp, m_wr, md.rd, md.rd_fp);
    s3m = same_reg(dd.rs3_en, dd.rs3, 1'b1,      m_wr, md.rd, md.rd_fp);

    // M's value is usable now if it is an early result or M completes this cycle
    // late results (load/CSR/AMO) in M are not bypassed: the consumer waits one cycle and
    // reads the register file (keeps M completion off the D-stage timing path)
    m_ready_val = early_result(md);

    d_hazard = 1'b0;
    if ((s1x || s2x || s3x) && !early_result(xd)) d_hazard = 1'b1;
    if (((s1m && !s1x) || (s2m && !s2x) || (s3m && !s3x)) && !m_ready_val) d_hazard = 1'b1;

    d_rs1v = dd.rs1_fp ? frf[dd.rs1] : xrf[dd.rs1];
    d_rs2v = dd.rs2_fp ? frf[dd.rs2] : xrf[dd.rs2];
    d_rs3v = frf[dd.rs3];
    if (s1m) d_rs1v = m_wb_value;
    if (s2m) d_rs2v = m_wb_value;
    if (s3m) d_rs3v = m_wb_value;
    if (!dd.rs1_fp && dd.rs1 == 5'd0) d_rs1v = '0;
    if (!dd.rs2_fp && dd.rs2 == 5'd0) d_rs2v = '0;
    // (X matches are forwarded later from the M stage register)
  end

  // decode-time exceptions
  logic        d_illegal;
  assign d_illegal = !dd.valid_insn || (dd.is_fp && fs_off);

  // ================================================================ X: execute
  // forwarding from M result register into X
  logic        m_fwd_ok;
  assign m_fwd_ok = m_valid && md.rd_en && !m_exc && early_result(md);

  logic [63:0] xa1, xa2, xa3;   // forwarded operands
  always_comb begin
    xa1 = x_rs1; xa2 = x_rs2; xa3 = x_rs3;
    if (m_fwd_ok && same_reg(xd.rs1_en, xd.rs1, xd.rs1_fp, 1'b1, md.rd, md.rd_fp)) xa1 = m_result;
    if (m_fwd_ok && same_reg(xd.rs2_en, xd.rs2, xd.rs2_fp, 1'b1, md.rd, md.rd_fp)) xa2 = m_result;
    if (m_fwd_ok && same_reg(xd.rs3_en, xd.rs3, 1'b1,      1'b1, md.rd, md.rd_fp)) xa3 = m_result;
  end

  logic [63:0] alu_a, alu_b, alu_y;
  assign alu_a = xd.op_a_pc ? x_pc : xa1;
  assign alu_b = xd.op_b_imm ? xd.imm : xa2;
  aion_alu u_alu (.op(xd.alu_op), .word(xd.word_op), .a(alu_a), .b(alu_b), .y(alu_y));

  // branches
  logic br_taken;
  always_comb begin
    unique case (xd.br_funct3)
      3'b000:  br_taken = (xa1 == xa2);
      3'b001:  br_taken = (xa1 != xa2);
      3'b100:  br_taken = ($signed(xa1) <  $signed(xa2));
      3'b101:  br_taken = ($signed(xa1) >= $signed(xa2));
      3'b110:  br_taken = (xa1 <  xa2);
      3'b111:  br_taken = (xa1 >= xa2);
      default: br_taken = 1'b0;
    endcase
  end

  logic [63:0] x_link, x_target, x_vaddr;
  assign x_link   = x_pc + (x_rvc ? 64'd2 : 64'd4);
  assign x_vaddr  = xa1 + xd.imm;
  assign x_target = xd.is_jalr ? {x_vaddr[63:1], 1'b0} : x_pc + xd.imm;

  // multi-cycle units
  logic        md_ready, fpu_ready;
  logic [63:0] md_result, fpu_result;
  logic [4:0]  fpu_fflags;
  logic        x_live;           // valid and not carrying an exception
  logic        x_advance;        // X moves into M this cycle
  logic        m_free;

  assign x_live = x_valid && !x_exc;

  aion_muldiv u_md (
    .clk, .rst,
    .valid(x_live && xd.unit == EX_MULDIV), .kill(m_flush), .ack(x_advance),
    .op(xd.md_op), .word(xd.word_op), .a(xa1), .b(xa2),
    .ready(md_ready), .result(md_result)
  );

  logic [2:0] x_rm;
  assign x_rm = (xd.fp_rm == 3'b111) ? frm : xd.fp_rm;

  aion_fpu u_fpu (
    .clk, .rst,
    .valid(x_live && xd.unit == EX_FPU), .kill(m_flush), .ack(x_advance),
    .op(xd.fpu_op), .dbl(xd.fp_dbl), .rm(x_rm), .cvt_int(xd.fp_cvt_int),
    .src_dbl(xd.fp_src_dbl), .a(xa1), .b(xa2), .c(xa3),
    .ready(fpu_ready), .result(fpu_result), .fflags(fpu_fflags)
  );

  logic x_busy;
  assign x_busy = x_live && ((xd.unit == EX_MULDIV && !md_ready) ||
                             (xd.unit == EX_FPU    && !fpu_ready));

  logic [63:0] x_result;
  always_comb begin
    unique case (xd.unit)
      EX_MULDIV: x_result = md_result;
      EX_FPU:    x_result = fpu_result;
      EX_PCLINK: x_result = x_link;
      default:   x_result = alu_y;
    endcase
  end

  assign m_free     = !m_valid || m_complete;
  assign x_advance  = x_valid && !x_busy && m_free && !m_flush;
  assign x_redirect = x_advance && !x_exc &&
                      (xd.is_jal || xd.is_jalr || (xd.is_branch && br_taken));
  assign x_redirect_pc = x_target;

  logic d_advance;
  assign d_advance = d_valid && !d_hazard && (!x_valid || x_advance) && !m_flush;
  assign fe_ready  = (!d_valid || d_advance) && !m_flush && !x_redirect && !redirect_q;

  always_ff @(posedge clk) begin
    if (rst) begin
      redirect_q     <= 1'b0;
      flush_icache_q <= 1'b0;
      flush_tlb_q    <= 1'b0;
    end else begin
      redirect_q     <= m_flush || x_redirect;
      redirect_pc_q  <= m_flush ? m_flush_pc : x_redirect_pc;
      flush_icache_q <= fe_flush_icache;
      flush_tlb_q    <= fe_flush_tlb;
    end
  end

  // ================================================================ M: memory, CSR, traps
  logic        ls_done, ls_exc, ls_idle;
  logic [63:0] ls_rdata, ls_tval;
  logic [5:0]  ls_cause;
  logic        take_irq;
  logic        irq_pending, wfi_wake;
  logic [5:0]  irq_cause;
  logic        m_mem;

  assign m_mem = m_valid && !m_exc && (md.mem_op != MEM_NONE);

  aion_lsu #(.PMP_N(PMP_N), .CACHE2_BASE(CACHE2_BASE), .CACHE2_SIZE(CACHE2_SIZE)) u_lsu (
    .clk, .rst, .inv_valid, .inv_line,
    .x_advance(x_advance), .x_vaddr(x_vaddr),
    .m_valid(m_mem && !take_irq), .m_op(md.mem_op), .m_vaddr(m_vaddr), .m_size(md.mem_size),
    .m_unsigned(md.mem_unsigned), .m_wdata(m_wdata), .m_amo(md.amo_op),
    .m_done(ls_done), .m_rdata(ls_rdata), .m_exc(ls_exc), .m_cause(ls_cause),
    .m_tval(ls_tval), .idle(ls_idle),
    .clear_resv(m_flush && !m_complete_normal), .flush_tlb(fe_flush_tlb),
    .priv(ld_st_priv), .sv39(sv39), .sum(st_sum), .mxr(st_mxr),
    .pmp_cfg(pmp_cfg), .pmp_addr(pmp_addr),
    .ptw_req(ls_ptw_req), .ptw_vpn(ls_ptw_vpn),
    .ptw_done(ptw_done && ptw_owner_ls), .ptw_page_fault(ptw_pf),
    .ptw_access_fault(ptw_af), .ptw_ppn(ptw_ppn), .ptw_level(ptw_level),
    .ptw_flags(ptw_flags),
    .bus_req(ls_bus_req), .bus_addr(ls_bus_addr), .bus_we(ls_bus_we),
    .bus_wdata(ls_bus_wdata), .bus_wstrb(ls_bus_wstrb), .bus_len(ls_bus_len),
    .bus_size(ls_bus_size), .bus_gnt(gnt[1]), .bus_rvalid(rvalid[1]),
    .bus_rdata(arb_rdata), .bus_rlast(arb_rlast), .bus_err(arb_rerr)
  );

  // ---- M-stage exception evaluation (non-LSU)
  logic        csr_illegal;
  logic [63:0] csr_rdata;
  logic        m_sys_exc;
  logic [5:0]  m_sys_cause;
  logic [63:0] m_sys_tval;
  logic        fp_uses_rm;

  always_comb begin
    unique case (md.fpu_op)
      FPU_ADD, FPU_SUB, FPU_MUL, FPU_DIV, FPU_SQRT, FPU_MADD, FPU_MSUB, FPU_NMSUB,
      FPU_NMADD, FPU_CVT_F2I, FPU_CVT_I2F, FPU_CVT_F2F: fp_uses_rm = 1'b1;
      default: fp_uses_rm = 1'b0;
    endcase
  end

  always_comb begin
    m_sys_exc   = 1'b0;
    m_sys_cause = EXC_ILLEGAL;
    m_sys_tval  = {32'b0, m_raw};
    unique case (md.sys_op)
      SYS_ECALL:  begin m_sys_exc = 1'b1; m_sys_cause = EXC_ECALL_U + {4'b0, priv}; m_sys_tval = '0; end
      SYS_EBREAK: begin m_sys_exc = 1'b1; m_sys_cause = EXC_BREAKPOINT; m_sys_tval = m_pc; end
      SYS_MRET:   m_sys_exc = (priv != PRV_M);
      SYS_SRET:   m_sys_exc = (priv == PRV_U) || (priv == PRV_S && st_tsr);
      SYS_WFI:    m_sys_exc = (priv == PRV_U) || (priv == PRV_S && st_tw);
      SYS_SFENCE: m_sys_exc = (priv == PRV_U) || (priv == PRV_S && st_tvm);
      SYS_CSR:    m_sys_exc = csr_illegal;
      default: ;
    endcase
    if (md.unit == EX_FPU && fp_uses_rm && md.fp_rm == 3'b111 && frm > 3'd4) begin
      m_sys_exc = 1'b1; m_sys_cause = EXC_ILLEGAL; m_sys_tval = {32'b0, m_raw};
    end
  end

  // ---- interrupt / exception selection
  logic        m_trap;
  logic        m_trap_irq;
  logic [5:0]  m_trap_cause;
  logic [63:0] m_trap_tval;
  logic        m_wfi_wait;

  assign take_irq = m_valid && irq_pending && ls_idle;
  assign m_wfi_wait = m_valid && !m_exc && md.sys_op == SYS_WFI && !m_sys_exc && !wfi_wake;

  always_comb begin
    m_trap       = 1'b0;
    m_trap_irq   = 1'b0;
    m_trap_cause = m_cause;
    m_trap_tval  = m_tval;
    if (m_valid) begin
      if (take_irq) begin
        m_trap = 1'b1; m_trap_irq = 1'b1; m_trap_cause = irq_cause; m_trap_tval = '0;
      end else if (m_exc) begin
        m_trap = 1'b1;
      end else if (m_sys_exc) begin
        m_trap = 1'b1; m_trap_cause = m_sys_cause; m_trap_tval = m_sys_tval;
      end else if (ls_done && ls_exc) begin
        m_trap = 1'b1; m_trap_cause = ls_cause; m_trap_tval = ls_tval;
      end
    end
  end

  assign m_complete_normal = m_valid && !m_trap &&
                             (m_mem ? ls_done : !m_wfi_wait);
  assign m_complete = m_trap || m_complete_normal;

  // ---- serialisation
  logic m_serial;
  assign m_serial = (md.sys_op == SYS_CSR) || (md.sys_op == SYS_MRET) ||
                    (md.sys_op == SYS_SRET) || (md.sys_op == SYS_FENCEI) ||
                    (md.sys_op == SYS_SFENCE) || (md.sys_op == SYS_WFI);

  logic [63:0] trap_vector, mepc, sepc;
  logic [63:0] m_next_pc;
  assign m_next_pc = m_pc + (m_rvc ? 64'd2 : 64'd4);

  always_comb begin
    m_flush    = 1'b0;
    m_flush_pc = m_next_pc;
    if (m_trap) begin
      m_flush = 1'b1; m_flush_pc = trap_vector;
    end else if (m_complete_normal && m_serial) begin
      m_flush = 1'b1;
      if (md.sys_op == SYS_MRET)      m_flush_pc = mepc;
      else if (md.sys_op == SYS_SRET) m_flush_pc = sepc;
    end
  end

  assign fe_flush_icache = m_complete_normal && (md.sys_op == SYS_FENCEI);
  assign fe_flush_tlb    = m_complete_normal && (md.sys_op == SYS_SFENCE);

  // ---- CSR unit
  logic csr_do_write;
  assign csr_do_write = (md.csr_op == 2'd1) || (md.rs1 != 5'd0);

  aion_csr #(.PMP_N(PMP_N)) u_csr (
    .clk, .rst,
    .addr(md.csr_addr), .op(md.csr_op), .do_write(csr_do_write), .wsrc(m_csr_src),
    .commit_csr(m_complete_normal && md.sys_op == SYS_CSR),
    .rdata(csr_rdata), .illegal(csr_illegal),
    .trap(m_trap), .trap_irq(m_trap_irq), .trap_cause(m_trap_cause),
    .trap_tval(m_trap_tval), .trap_epc(m_pc), .trap_vector(trap_vector),
    .mret(m_complete_normal && md.sys_op == SYS_MRET),
    .sret(m_complete_normal && md.sys_op == SYS_SRET),
    .mepc_o(mepc), .sepc_o(sepc),
    .fflags_we(m_complete_normal && md.unit == EX_FPU), .fflags_in(m_fflags),
    .fs_dirty(m_complete_normal && md.is_fp && md.mem_op != MEM_STORE),
    .instret_inc(m_complete_normal),
    .irq_meip, .irq_seip, .irq_mtip, .irq_msip, .mtime,
    .irq_pending(irq_pending), .irq_cause(irq_cause), .wfi_wake(wfi_wake),
    .priv(priv), .ld_st_priv(ld_st_priv), .mxr(st_mxr), .sum(st_sum), .tvm(st_tvm),
    .tw(st_tw), .tsr(st_tsr), .fs_off(fs_off), .frm(frm), .satp_sv39(sv39),
    .satp_ppn(satp_ppn), .pmp_cfg(pmp_cfg), .pmp_addr(pmp_addr)
  );

  // ---- writeback
  always_comb begin
    if (md.mem_op != MEM_NONE) begin
      // FLW: NaN-box
      m_wb_value = (md.rd_fp && md.mem_size == 2'd2) ? {32'hFFFF_FFFF, ls_rdata[31:0]} : ls_rdata;
    end else if (md.sys_op == SYS_CSR) begin
      m_wb_value = csr_rdata;
    end else begin
      m_wb_value = m_result;
    end
  end

  assign wb_en   = m_complete_normal && md.rd_en;
  assign wb_fp   = md.rd_fp;
  assign wb_rd   = md.rd;
  assign wb_data = m_wb_value;

  assign trace_valid = m_complete_normal;
  assign trace_pc    = m_pc;
  assign trace_insn  = m_raw;

  // ================================================================ PTW + arbitration
  always_ff @(posedge clk) begin
    if (rst) begin
      ptw_busy     <= 1'b0;
      ptw_owner_ls <= 1'b0;
    end else if (!ptw_busy) begin
      if (ls_ptw_req || fe_ptw_req) begin
        ptw_busy     <= 1'b1;
        ptw_owner_ls <= ls_ptw_req;
      end
    end else if (ptw_done) begin
      ptw_busy <= 1'b0;
    end
  end
  // the PTW samples its request in IDLE; present it once ownership is fixed
  assign ptw_req = ptw_busy && !ptw_done && (ptw_owner_ls ? ls_ptw_req : fe_ptw_req);
  assign ptw_vpn = ptw_owner_ls ? ls_ptw_vpn : fe_ptw_vpn;

  aion_ptw #(.PMP_N(PMP_N)) u_ptw (
    .clk, .rst,
    .req(ptw_req), .req_vpn(ptw_vpn), .satp_ppn(satp_ppn),
    .pmp_cfg(pmp_cfg), .pmp_addr(pmp_addr),
    .done(ptw_done), .page_fault(ptw_pf), .access_fault(ptw_af),
    .pte_ppn(ptw_ppn), .pte_level(ptw_level), .pte_flags(ptw_flags),
    .bus_req(pw_bus_req), .bus_addr(pw_bus_addr), .bus_gnt(gnt[0]),
    .bus_rvalid(rvalid[0]), .bus_rdata(arb_rdata), .bus_err(arb_rerr)
  );

  aion_bus_arb u_arb (
    .clk, .rst,
    .m_req({fe_bus_req, ls_bus_req, pw_bus_req}),
    .m_addr('{pw_bus_addr, ls_bus_addr, fe_bus_addr}),
    .m_we({1'b0, ls_bus_we, 1'b0}),
    .m_wdata('{64'd0, ls_bus_wdata, 64'd0}),
    .m_wstrb('{8'hFF, ls_bus_wstrb, 8'hFF}),
    .m_len('{3'd0, ls_bus_len, fe_bus_len}),
    .m_size('{2'd3, ls_bus_size, 2'd3}),
    .m_gnt(gnt), .m_rvalid(rvalid),
    .rdata(arb_rdata), .rlast(arb_rlast), .rerr(arb_rerr),
    .bus_req, .bus_addr, .bus_we, .bus_wdata, .bus_wstrb, .bus_len, .bus_size,
    .bus_ready, .bus_rvalid, .bus_rdata, .bus_rlast, .bus_err
  );

  // ================================================================ pipeline registers
  always_ff @(posedge clk) begin
    if (rst) begin
      d_valid <= 1'b0;
      x_valid <= 1'b0;
      m_valid <= 1'b0;
    end else begin
      // ---- F -> D
      if (m_flush || x_redirect) begin
        d_valid <= 1'b0;
      end else if (fe_ready) begin
        d_valid <= fe_valid;
        if (fe_valid) begin
          d_pc    <= fe_pc;
          d_insn  <= fe_insn;
          d_raw   <= fe_raw;
          d_rvc   <= fe_rvc;
          d_exc   <= fe_exc;
          d_cause <= fe_cause;
          d_tval  <= fe_tval;
        end
      end

      // ---- D -> X
      if (m_flush) begin
        x_valid <= 1'b0;
      end else if (d_advance && !x_redirect) begin
        x_valid <= 1'b1;
        xd      <= dd;
        x_pc    <= d_pc;
        x_raw   <= d_raw;
        x_rvc   <= d_rvc;
        x_rs1   <= d_rs1v;
        x_rs2   <= d_rs2v;
        x_rs3   <= d_rs3v;
        if (d_exc) begin
          x_exc <= 1'b1; x_cause <= d_cause; x_tval <= d_tval;
        end else if (d_illegal) begin
          x_exc <= 1'b1; x_cause <= EXC_ILLEGAL; x_tval <= {32'b0, d_raw};
        end else begin
          x_exc <= 1'b0; x_cause <= '0; x_tval <= '0;
        end
      end else if (x_advance || x_redirect) begin
        x_valid <= 1'b0;
      end else begin
        // sticky forwarding while X waits
        x_rs1 <= xa1; x_rs2 <= xa2; x_rs3 <= xa3;
      end

      // ---- X -> M
      if (m_complete || !m_valid) begin
        if (x_advance) begin
          m_valid   <= 1'b1;
          md        <= xd;
          m_pc      <= x_pc;
          m_raw     <= x_raw;
          m_rvc     <= x_rvc;
          m_exc     <= x_exc;
          m_cause   <= x_cause;
          m_tval    <= x_tval;
          m_result  <= x_result;
          m_vaddr   <= x_vaddr;
          m_wdata   <= xa2;
          m_csr_src <= xd.csr_imm ? xd.imm : xa1;
          m_fflags  <= fpu_fflags;
        end else begin
          m_valid <= 1'b0;
        end
      end
    end
  end

endmodule

// KianV AION
// RV64GC | 4-Stage In-Order Pipeline
// Initiated by Hirosh Dabui <hirosh@dabui.de>, 2026
// Microarchitecture and RTL autonomously developed by AI.
// SPDX-License-Identifier: Apache-2.0
//
// aion_frontend.sv - instruction fetch: I$ (VIPT, 4-way, 64B lines), ITLB, fetch-block
// queue and RVC aligner/expander.
//
//  A: fetch_addr (8-byte aligned block) -> I$ data/tag index
//  B: ITLB + PMP + tag compare -> push block into queue, or start miss handling.
//     On any miss (cache/TLB) or uncached fetch, stage B is cancelled and fetch_addr is
//     rewound; the FSM resolves the miss and fetching restarts.
//  Aligner: pops 16/32-bit instructions from the queue at 'pc'.
module aion_frontend
  import aion_pkg::*;
#(
  parameter int PMP_N = 16,
  parameter logic [63:0] RESET_PC = 64'h1000,
  // extra cacheable region below DRAM (e.g. LiteX ROM/SRAM); size 0 = none
  parameter logic [55:0] CACHE2_BASE = 56'h0,
  parameter logic [55:0] CACHE2_SIZE = 56'h0,
  // executable uncached region (boot ROM); size 0 = none
  parameter logic [55:0] EXEC_IO_BASE = 56'h1000,
  parameter logic [55:0] EXEC_IO_SIZE = 56'h1000
) (
  input  logic        clk,
  input  logic        rst,

  input  logic        redirect,
  input  logic [63:0] redirect_pc,
  input  logic        flush_icache,
  input  logic        flush_tlb,
  // coherent DMA: invalidate a physical line
  input  logic        inv_valid,
  input  logic [55:6] inv_line,

  // to decode
  output logic        out_valid,
  input  logic        out_ready,
  output logic [31:0] out_insn,      // expanded
  output logic [31:0] out_raw,       // original encoding (16 or 32 bit)
  output logic [63:0] out_pc,
  output logic        out_rvc,
  output logic        out_exc,
  output logic [5:0]  out_cause,
  output logic [63:0] out_tval,

  // MMU state
  input  logic [1:0]  priv,
  input  logic        sv39,
  input  logic [7:0]  pmp_cfg  [PMP_N],
  input  logic [53:0] pmp_addr [PMP_N],

  // PTW
  output logic        ptw_req,
  output logic [26:0] ptw_vpn,
  input  logic        ptw_done,
  input  logic        ptw_page_fault,
  input  logic        ptw_access_fault,
  input  logic [43:0] ptw_ppn,
  input  logic [1:0]  ptw_level,
  input  logic [7:0]  ptw_flags,

  // bus master (reads only)
  output logic        bus_req,
  output logic [55:0] bus_addr,
  output logic [2:0]  bus_len,
  input  logic        bus_gnt,
  input  logic        bus_rvalid,
  input  logic [63:0] bus_rdata,
  input  logic        bus_rlast,
  input  logic        bus_err
);
  localparam int WAYS = 4;
  localparam int SETS = 64;
  localparam int QN   = 4;

  // ================================================================ cache arrays
  // data: one BRAM per way (aion_sram); tags: per-way LUTRAM (see g_way below)
  logic [43:0] tag_rd  [WAYS];     // tag at stage-B index
  logic [43:0] tag_inv [WAYS];     // tag at DMA-invalidate index
  logic [SETS-1:0] vld  [WAYS];
  logic [1:0]  rr_victim;

  // ================================================================ stage A
  logic [63:0] fetch_addr;
  logic        a_issue;

  // ================================================================ stage B
  logic        b_valid;
  logic [63:0] b_vaddr;
  logic [63:0] b_data [WAYS];

  // ================================================================ queue
  logic [63:0] q_addr  [QN];
  logic [63:0] q_data  [QN];
  logic        q_fault [QN];
  logic [5:0]  q_cause [QN];
  logic [2:0]  q_cnt;

  // ================================================================ FSM
  typedef enum logic [2:0] {F_IDLE, F_PTW, F_REFILL_REQ, F_REFILL, F_UNC_REQ, F_UNC} fstate_e;
  fstate_e fstate;
  logic        f_killed;
  logic [63:0] f_vaddr;
  logic [55:0] f_paddr;
  logic [2:0]  f_beat;
  logic [1:0]  f_way;

  // ================================================================ aligner state
  logic [63:0] pc;
  logic        halted;     // a faulting instruction was delivered; wait for redirect

  // ---------------------------------------------------------------- stage A issue
  logic [2:0] credits_used;
  assign credits_used = q_cnt + {2'b0, b_valid};
  assign a_issue = (fstate == F_IDLE) && !halted && (credits_used < 3'(QN)) && !redirect;

  // ---------------------------------------------------------------- cache arrays
  logic refill_we, tag_we;
  assign refill_we = (fstate == F_REFILL) && bus_rvalid;
  assign tag_we    = refill_we && bus_rlast && !bus_err;

  for (genvar w = 0; w < WAYS; w++) begin : g_way
    logic [43:0] tag_mem [SETS];
    always_ff @(posedge clk) begin
      if (tag_we && f_way == 2'(w)) tag_mem[f_vaddr[11:6]] <= f_paddr[55:12];
    end
    assign tag_rd[w]  = tag_mem[b_vaddr[11:6]];
    assign tag_inv[w] = tag_mem[inv_line[11:6]];

    aion_sram #(.DEPTH(SETS*8), .WIDTH(64)) u_data (
      .clk, .re(a_issue), .raddr(fetch_addr[11:3]), .rdata(b_data[w]),
      .we(refill_we && f_way == 2'(w)), .waddr({f_vaddr[11:6], f_beat}),
      .wdata(bus_rdata), .wstrb(8'hFF)
    );
  end

  // ---------------------------------------------------------------- stage B: translate
  logic        tlb_hit;
  logic [43:0] tlb_ppn;
  logic [7:0]  tlb_flags;
  logic        translate;
  assign translate = sv39 && (priv != PRV_M);

  // ITLB is looked up with the stage-A address; the result is registered into stage B.
  logic        t_hit;
  logic [43:0] t_ppn;
  logic [7:0]  t_flags;
  always_ff @(posedge clk) begin
    if (a_issue) begin
      t_hit   <= tlb_hit;
      t_ppn   <= tlb_ppn;
      t_flags <= tlb_flags;
    end
  end

  aion_tlb #(.N(8)) u_itlb (
    .clk, .rst, .flush(flush_tlb),
    .vpn(fetch_addr[38:12]), .hit(tlb_hit), .ppn(tlb_ppn), .pte_flags(tlb_flags),
    .fill(ptw_done && fstate == F_PTW && !ptw_page_fault && !ptw_access_fault),
    .fill_vpn(f_vaddr[38:12]), .fill_ppn(ptw_ppn), .fill_level(ptw_level),
    .fill_flags(ptw_flags)
  );

  logic [55:0] b_paddr;
  logic        b_canon_bad, b_perm_bad, b_pmp_ok, b_uncached, b_io_bad, b_need_ptw;
  always_comb begin
    b_paddr     = translate ? {t_ppn, b_vaddr[11:0]} : b_vaddr[55:0];
    b_canon_bad = translate ? (b_vaddr[63:39] != {25{b_vaddr[38]}}) : (b_vaddr[63:56] != 8'd0);
    b_need_ptw  = translate && !b_canon_bad && !t_hit;
    // X, U/S, A
    b_perm_bad  = translate && t_hit &&
                  (!t_flags[3] || !t_flags[6] ||
                   (priv == PRV_U && !t_flags[4]) ||
                   (priv == PRV_S &&  t_flags[4]));
    b_uncached  = !((b_paddr >= 56'h8000_0000) ||
                    (b_paddr >= CACHE2_BASE && b_paddr < CACHE2_BASE + CACHE2_SIZE));
    // only the boot ROM is executable in the uncached I/O region
    b_io_bad    = b_uncached && !(b_paddr >= EXEC_IO_BASE && b_paddr < EXEC_IO_BASE + EXEC_IO_SIZE);
  end

  aion_pmp #(.N(PMP_N)) u_pmp (
    .paddr(b_paddr), .priv(priv), .rd(1'b0), .wr(1'b0), .ex(1'b1),
    .cfg(pmp_cfg), .addr(pmp_addr), .ok(b_pmp_ok)
  );

  // tag compare
  logic [WAYS-1:0] b_hitv;
  logic [63:0]     b_hit_data;
  always_comb begin
    b_hit_data = '0;
    for (int w = 0; w < WAYS; w++) begin
      b_hitv[w] = vld[w][b_vaddr[11:6]] && (tag_rd[w] == b_paddr[55:12]);
      if (b_hitv[w]) b_hit_data = b_data[w];
    end
  end

  // stage B outcome
  logic b_fault;
  logic [5:0] b_cause;
  logic b_push, b_miss;
  always_comb begin
    b_fault = 1'b0;
    b_cause = EXC_IACCESS;
    if (b_canon_bad) begin
      b_fault = 1'b1; b_cause = translate ? EXC_IPAGE : EXC_IACCESS;
    end else if (b_perm_bad) begin
      b_fault = 1'b1; b_cause = EXC_IPAGE;
    end else if (!b_need_ptw && (!b_pmp_ok || b_io_bad)) begin
      b_fault = 1'b1; b_cause = EXC_IACCESS;
    end
    b_push = b_valid && (b_fault || (!b_need_ptw && !b_uncached && |b_hitv));
    b_miss = b_valid && !b_push;
  end

  // ---------------------------------------------------------------- aligner
  logic [1:0]  off;
  logic [15:0] lo16, hi16;
  logic        is32, need_q1, a_valid;
  logic [31:0] raw;
  logic [31:0] expanded;

  assign off  = pc[2:1];
  assign lo16 = q_data[0][off*16 +: 16];
  assign is32 = (lo16[1:0] == 2'b11);
  assign need_q1 = is32 && (off == 2'd3);
  assign hi16 = need_q1 ? q_data[1][15:0] : q_data[0][(off+2'd1)*16 +: 16];
  assign raw  = is32 ? {hi16, lo16} : {16'b0, lo16};

  aion_rvc_expand u_rvc (.c(lo16), .i(expanded));

  always_comb begin
    out_pc    = pc;
    out_rvc   = !is32;
    out_raw   = raw;
    out_insn  = is32 ? raw : expanded;
    out_exc   = 1'b0;
    out_cause = q_cause[0];
    out_tval  = pc;
    a_valid   = 1'b0;
    if (!halted && q_cnt != 3'd0) begin
      if (q_fault[0]) begin
        a_valid = 1'b1; out_exc = 1'b1; out_cause = q_cause[0]; out_tval = pc;
      end else if (!need_q1) begin
        a_valid = 1'b1;
      end else if (q_cnt >= 3'd2) begin
        a_valid = 1'b1;
        if (q_fault[1]) begin
          out_exc = 1'b1; out_cause = q_cause[1]; out_tval = q_addr[1];
        end
      end
    end
  end
  assign out_valid = a_valid && !redirect;

  logic accept, pop;
  assign accept = out_valid && out_ready;
  assign pop    = accept && !out_exc && ((off == 2'd3) || (off == 2'd2 && is32));

  // ---------------------------------------------------------------- queue push sources
  logic        push;
  logic [63:0] push_addr, push_data;
  logic        push_fault;
  logic [5:0]  push_cause;

  logic f_push;
  logic f_push_fault;
  logic [5:0] f_push_cause;

  always_comb begin
    push       = 1'b0;
    push_addr  = b_vaddr;
    push_data  = b_hit_data;
    push_fault = b_fault;
    push_cause = b_cause;
    if (b_push) begin
      push = 1'b1;
    end else if (f_push) begin
      push       = 1'b1;
      push_addr  = f_vaddr;
      push_data  = bus_rdata;
      push_fault = f_push_fault;
      push_cause = f_push_cause;
    end
  end

  // ---------------------------------------------------------------- FSM outputs
  assign ptw_req = (fstate == F_PTW);
  assign ptw_vpn = f_vaddr[38:12];
  assign bus_req = (fstate == F_REFILL_REQ) || (fstate == F_UNC_REQ);
  assign bus_addr = (fstate == F_REFILL_REQ) ? {f_paddr[55:6], 6'b0} : {f_paddr[55:3], 3'b0};
  assign bus_len  = (fstate == F_REFILL_REQ) ? 3'd7 : 3'd0;

  always_comb begin
    f_push = 1'b0;
    f_push_fault = 1'b0;
    f_push_cause = EXC_IACCESS;
    if (!f_killed && !redirect) begin
      if (fstate == F_PTW && ptw_done && (ptw_page_fault || ptw_access_fault)) begin
        f_push = 1'b1; f_push_fault = 1'b1;
        f_push_cause = ptw_page_fault ? EXC_IPAGE : EXC_IACCESS;
      end else if (fstate == F_UNC && bus_rvalid) begin
        f_push = 1'b1; f_push_fault = bus_err; f_push_cause = EXC_IACCESS;
      end
    end
  end

  // ---------------------------------------------------------------- sequential
  always_ff @(posedge clk) begin
    if (rst) begin
      fetch_addr <= {RESET_PC[63:3], 3'b000};
      pc         <= RESET_PC;
      b_valid    <= 1'b0;
      q_cnt      <= '0;
      halted     <= 1'b0;
      fstate     <= F_IDLE;
      f_killed   <= 1'b0;
      rr_victim  <= '0;
      for (int w = 0; w < WAYS; w++) vld[w] <= '0;
    end else begin
      // ---------------- queue
      begin
        logic [2:0] cnt;
        cnt = q_cnt;
        if (pop) begin
          for (int k = 0; k < QN-1; k++) begin
            q_addr[k] <= q_addr[k+1]; q_data[k] <= q_data[k+1];
            q_fault[k] <= q_fault[k+1]; q_cause[k] <= q_cause[k+1];
          end
          cnt = cnt - 3'd1;
        end
        if (push) begin
          q_addr[cnt[1:0]]  <= push_addr;
          q_data[cnt[1:0]]  <= push_data;
          q_fault[cnt[1:0]] <= push_fault;
          q_cause[cnt[1:0]] <= push_cause;
          cnt = cnt + 3'd1;
        end
        q_cnt <= cnt;
      end

      if (accept) begin
        pc <= pc + (is32 ? 64'd4 : 64'd2);
        if (out_exc) halted <= 1'b1;
      end

      // ---------------- stage A/B
      if (a_issue) begin
        b_valid    <= 1'b1;
        b_vaddr    <= fetch_addr;
        fetch_addr <= fetch_addr + 64'd8;
      end else begin
        b_valid    <= 1'b0;
      end

      // ---------------- miss handling
      if (fstate == F_IDLE && b_miss && !redirect) begin
        b_valid    <= 1'b0;
        fetch_addr <= b_vaddr;          // rewind: re-fetch this block when resolved
        f_vaddr    <= b_vaddr;
        f_paddr    <= b_paddr;
        f_killed   <= 1'b0;
        if (b_need_ptw)      fstate <= F_PTW;
        else if (b_uncached) fstate <= F_UNC_REQ;
        else                 fstate <= F_REFILL_REQ;
      end

      unique case (fstate)
        F_PTW: if (ptw_done) begin
          if ((ptw_page_fault || ptw_access_fault) && !f_killed) fetch_addr <= f_vaddr + 64'd8;
          fstate <= F_IDLE;
        end
        F_REFILL_REQ: if (bus_gnt) begin
          fstate <= F_REFILL;
          f_beat <= 3'd0;
          f_way  <= rr_victim;
          vld[rr_victim][f_paddr[11:6]] <= 1'b0;
        end
        F_REFILL: if (bus_rvalid) begin
          f_beat <= f_beat + 3'd1;
          if (bus_rlast) begin
            if (!bus_err) begin
              vld[f_way][f_vaddr[11:6]]     <= 1'b1;
            end
            rr_victim <= rr_victim + 2'd1;
            fstate <= F_IDLE;
          end
        end
        F_UNC_REQ: if (bus_gnt) fstate <= F_UNC;
        F_UNC: if (bus_rvalid) begin
          if (!f_killed) fetch_addr <= f_vaddr + 64'd8;
          fstate <= F_IDLE;
        end
        default: ;
      endcase

      // ---------------- redirect / flush (override)
      if (redirect) begin
        pc         <= redirect_pc;
        fetch_addr <= {redirect_pc[63:3], 3'b000};
        b_valid    <= 1'b0;
        q_cnt      <= '0;
        halted     <= 1'b0;
        if (fstate != F_IDLE) f_killed <= 1'b1;
      end
      if (inv_valid) begin
        for (int w = 0; w < WAYS; w++)
          if (tag_inv[w] == inv_line[55:12]) vld[w][inv_line[11:6]] <= 1'b0;
      end
      if (flush_icache) begin
        for (int w = 0; w < WAYS; w++) vld[w] <= '0;
      end
    end
  end

endmodule

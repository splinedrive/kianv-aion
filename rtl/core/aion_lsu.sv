// KianV AION
// RV64GC | 4-Stage In-Order Pipeline
// Initiated by Hirosh Dabui <hirosh@dabui.de>, 2026
// Microarchitecture and RTL autonomously developed by AI.
// SPDX-License-Identifier: Apache-2.0
//
// aion_lsu.sv - load/store unit in the M stage: D$ (VIPT 4-way, 64B lines, write-through,
// no write-allocate), DTLB, PMP/PMA checks, LR/SC reservation, AMOs, uncached MMIO.
//
// The data array is read on the clock edge at which an instruction moves X->M (index
// from the X-stage address). If the read result is stale (a write to the array occurred
// on the same edge, or after a refill) the LSU re-reads it before using it.
module aion_lsu
  import aion_pkg::*;
#(
  parameter int PMP_N = 16,
  parameter logic [55:0] CACHE2_BASE = 56'h0,
  parameter logic [55:0] CACHE2_SIZE = 56'h0
) (
  input  logic        clk,
  input  logic        rst,

  // X stage: array read when an instruction advances into M
  input  logic        x_advance,
  input  logic [63:0] x_vaddr,     // address of the instruction entering M

  // M stage request (held until done)
  input  logic        m_valid,
  input  mem_op_e     m_op,
  input  logic [63:0] m_vaddr,
  input  logic [1:0]  m_size,
  input  logic        m_unsigned,
  input  logic [63:0] m_wdata,
  input  amo_op_e     m_amo,
  output logic        m_done,
  output logic [63:0] m_rdata,
  output logic        m_exc,
  output logic [5:0]  m_cause,
  output logic [63:0] m_tval,
  output logic        idle,

  input  logic        clear_resv,
  input  logic        flush_tlb,
  input  logic        inv_valid,
  input  logic [55:6] inv_line,

  // MMU state
  input  logic [1:0]  priv,          // effective (MPRV-adjusted) privilege
  input  logic        sv39,
  input  logic        sum,
  input  logic        mxr,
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

  // bus master
  output logic        bus_req,
  output logic [55:0] bus_addr,
  output logic        bus_we,
  output logic [63:0] bus_wdata,
  output logic [7:0]  bus_wstrb,
  output logic [2:0]  bus_len,
  output logic [1:0]  bus_size,
  input  logic        bus_gnt,
  input  logic        bus_rvalid,
  input  logic [63:0] bus_rdata,
  input  logic        bus_rlast,
  input  logic        bus_err
);
  localparam int WAYS = 4;
  localparam int SETS = 64;

  // ================================================================ arrays
  // data: one BRAM per way (aion_sram); tags: per-way LUTRAM (see g_way below)
  logic [43:0] tag_rd  [WAYS];     // tag at M-stage index
  logic [43:0] tag_inv [WAYS];     // tag at DMA-invalidate index
  logic [SETS-1:0] vld  [WAYS];
  logic [1:0]  rr_victim;

  logic [63:0] rd_data [WAYS];
  logic        data_fresh;

  typedef enum logic [3:0] {
    S_IDLE, S_PTW, S_REFILL_REQ, S_REFILL, S_REREAD, S_ST_REQ, S_ST_WAIT,
    S_UNC_REQ, S_UNC_WAIT, S_RELOOKUP
  } state_e;
  state_e state;

  logic        resv_valid;
  logic [49:0] resv_line;

  // ================================================================ classification
  logic is_load, is_store, is_atomic;
  assign is_load   = (m_op == MEM_LOAD) || (m_op == MEM_LR);
  assign is_store  = (m_op == MEM_STORE) || (m_op == MEM_SC) || (m_op == MEM_AMO);
  assign is_atomic = (m_op == MEM_LR) || (m_op == MEM_SC) || (m_op == MEM_AMO);

  // ================================================================ translation
  logic        translate;
  logic        tlb_hit;
  logic [43:0] tlb_ppn;
  logic [7:0]  tlb_flags;
  // The DTLB is looked up with the X-stage address as the instruction enters M and the
  // result is registered (timing). After a page walk the M address is looked up again.
  logic        t_hit;
  logic [43:0] t_ppn;
  logic [7:0]  t_flags;
  logic        relookup;
  logic [26:0] lookup_vpn;
  assign relookup   = (state == S_RELOOKUP);
  assign lookup_vpn = relookup ? m_vaddr[38:12] : x_vaddr[38:12];
  always_ff @(posedge clk) begin
    if (x_advance || relookup) begin
      t_hit   <= tlb_hit;
      t_ppn   <= tlb_ppn;
      t_flags <= tlb_flags;
    end
  end
  assign translate = sv39 && (priv != PRV_M);

  aion_tlb #(.N(16)) u_dtlb (
    .clk, .rst, .flush(flush_tlb),
    .vpn(lookup_vpn), .hit(tlb_hit), .ppn(tlb_ppn), .pte_flags(tlb_flags),
    .fill(ptw_done && state == S_PTW && !ptw_page_fault && !ptw_access_fault),
    .fill_vpn(m_vaddr[38:12]), .fill_ppn(ptw_ppn), .fill_level(ptw_level),
    .fill_flags(ptw_flags)
  );

  logic [55:0] paddr;
  logic        misaligned, canon_bad, perm_bad, need_ptw, pmp_ok, uncached;
  always_comb begin
    paddr     = translate ? {t_ppn, m_vaddr[11:0]} : m_vaddr[55:0];
    unique case (m_size)
      2'd0: misaligned = 1'b0;
      2'd1: misaligned = m_vaddr[0];
      2'd2: misaligned = |m_vaddr[1:0];
      default: misaligned = |m_vaddr[2:0];
    endcase
    canon_bad = translate ? (m_vaddr[63:39] != {25{m_vaddr[38]}}) : (m_vaddr[63:56] != 8'd0);
    need_ptw  = translate && !canon_bad && !t_hit;
    perm_bad  = translate && t_hit &&
                (!t_flags[6] ||                                  // A
                 (is_store && (!t_flags[2] || !t_flags[7])) ||   // W, D
                 (is_load  && !(t_flags[1] || (mxr && t_flags[3]))) ||
                 (priv == PRV_U && !t_flags[4]) ||
                 (priv == PRV_S && t_flags[4] && !sum));
    uncached  = !((paddr >= 56'h8000_0000) ||
                  (paddr >= CACHE2_BASE && paddr < CACHE2_BASE + CACHE2_SIZE));
  end

  aion_pmp #(.N(PMP_N)) u_pmp (
    .paddr(paddr), .priv(priv), .rd(is_load || m_op == MEM_AMO), .wr(is_store), .ex(1'b0),
    .cfg(pmp_cfg), .addr(pmp_addr), .ok(pmp_ok)
  );

  // ================================================================ tag compare
  logic [WAYS-1:0] hitv;
  logic [1:0]      hit_way;
  logic [63:0]     hit_dw;
  logic            hit;
  always_comb begin
    hit_way = '0;
    hit_dw  = '0;
    for (int w = 0; w < WAYS; w++) begin
      hitv[w] = vld[w][m_vaddr[11:6]] && (tag_rd[w] == paddr[55:12]);
      if (hitv[w]) begin
        hit_way = 2'(w);
        hit_dw  = rd_data[w];
      end
    end
    hit = |hitv;
  end

  // ================================================================ data formatting
  function automatic logic [63:0] load_fmt(input logic [63:0] dw, input logic [2:0] a,
                                           input logic [1:0] sz, input logic uns);
    logic [63:0] s;
    s = dw >> {a, 3'b000};
    unique case (sz)
      2'd0: return uns ? {56'b0, s[7:0]}  : {{56{s[7]}},  s[7:0]};
      2'd1: return uns ? {48'b0, s[15:0]} : {{48{s[15]}}, s[15:0]};
      2'd2: return uns ? {32'b0, s[31:0]} : {{32{s[31]}}, s[31:0]};
      default: return s;
    endcase
  endfunction

  logic [7:0]  strb;
  always_comb begin
    unique case (m_size)
      2'd0: strb = 8'b0000_0001 << m_vaddr[2:0];
      2'd1: strb = 8'b0000_0011 << m_vaddr[2:0];
      2'd2: strb = 8'b0000_1111 << m_vaddr[2:0];
      default: strb = 8'hFF;
    endcase
  end

  // AMO computation on the old (formatted, sign-extended) value
  logic [63:0] old_val;     // value loaded for AMO
  logic [63:0] amo_new;
  always_comb begin
    logic [63:0] a, b;
    logic        w;
    w = (m_size == 2'd2);
    a = old_val;
    b = w ? {{32{m_wdata[31]}}, m_wdata[31:0]} : m_wdata;
    unique case (m_amo)
      AMO_SWAP: amo_new = b;
      AMO_ADD:  amo_new = a + b;
      AMO_XOR:  amo_new = a ^ b;
      AMO_AND:  amo_new = a & b;
      AMO_OR:   amo_new = a | b;
      AMO_MIN:  amo_new = ($signed(a) < $signed(b)) ? a : b;
      AMO_MAX:  amo_new = ($signed(a) < $signed(b)) ? b : a;
      AMO_MINU: amo_new = w ? ((a[31:0] < b[31:0]) ? a : b) : ((a < b) ? a : b);
      AMO_MAXU: amo_new = w ? ((a[31:0] < b[31:0]) ? b : a) : ((a < b) ? b : a);
      default:  amo_new = b;
    endcase
  end

  // ================================================================ store state
  logic [63:0] st_data_lane;   // store data positioned in its byte lanes
  logic [1:0]  st_way;
  logic        st_hit;
  logic [63:0] st_result;      // value returned to rd on completion (SC: 0, AMO: old)

  // ================================================================ M-stage evaluation
  logic        exc_now;
  logic [5:0]  cause_now;
  logic        sc_fail;

  always_comb begin
    exc_now   = 1'b0;
    cause_now = is_store ? EXC_SACCESS : EXC_LACCESS;
    if (misaligned) begin
      exc_now = 1'b1; cause_now = is_store ? EXC_SADDR_MISALIGN : EXC_LADDR_MISALIGN;
    end else if (canon_bad) begin
      exc_now = 1'b1;
      cause_now = translate ? (is_store ? EXC_SPAGE : EXC_LPAGE)
                            : (is_store ? EXC_SACCESS : EXC_LACCESS);
    end else if (perm_bad) begin
      exc_now = 1'b1; cause_now = is_store ? EXC_SPAGE : EXC_LPAGE;
    end else if (!need_ptw && (!pmp_ok || (uncached && is_atomic))) begin
      exc_now = 1'b1; cause_now = is_store ? EXC_SACCESS : EXC_LACCESS;
    end
    sc_fail = !resv_valid || (resv_line != paddr[55:6]);
  end

  // ================================================================ outputs / control
  logic [55:0] refill_paddr;
  logic [2:0]  beat;
  logic [1:0]  fill_way;
  logic        wr_now;      // data array write at this edge

  always_comb begin
    m_done  = 1'b0;
    m_exc   = 1'b0;
    m_cause = cause_now;
    m_tval  = m_vaddr;
    m_rdata = load_fmt(hit_dw, m_vaddr[2:0], m_size, m_unsigned);
    old_val = load_fmt(hit_dw, m_vaddr[2:0], m_size, 1'b0);
    if (m_valid) begin
      unique case (state)
        S_IDLE: begin
          if (exc_now) begin
            m_done = 1'b1; m_exc = 1'b1;
          end else if (!need_ptw && !uncached && m_op == MEM_SC && sc_fail) begin
            m_done = 1'b1; m_rdata = 64'd1;
          end else if (!need_ptw && !uncached && is_load && hit && data_fresh) begin
            m_done = 1'b1;
          end
        end
        S_PTW: if (ptw_done && (ptw_page_fault || ptw_access_fault)) begin
          m_done = 1'b1; m_exc = 1'b1;
          m_cause = ptw_page_fault ? (is_store ? EXC_SPAGE : EXC_LPAGE)
                                   : (is_store ? EXC_SACCESS : EXC_LACCESS);
        end
        S_REFILL: if (bus_rvalid && bus_rlast && bus_err) begin
          m_done = 1'b1; m_exc = 1'b1; m_cause = is_store ? EXC_SACCESS : EXC_LACCESS;
        end
        S_ST_WAIT: if (bus_rvalid) begin
          m_done = 1'b1; m_rdata = st_result;
          if (bus_err) begin m_exc = 1'b1; m_cause = EXC_SACCESS; end
        end
        S_UNC_WAIT: if (bus_rvalid) begin
          m_done = 1'b1;
          m_rdata = load_fmt(bus_rdata, m_vaddr[2:0], m_size, m_unsigned);
          if (bus_err) begin m_exc = 1'b1; m_cause = EXC_LACCESS; end
        end
        default: ;
      endcase
    end
  end

  assign idle = (state == S_IDLE);

  assign ptw_req = (state == S_PTW);
  assign ptw_vpn = m_vaddr[38:12];

  always_comb begin
    bus_req   = 1'b0;
    bus_addr  = {paddr[55:3], 3'b000};
    bus_we    = 1'b0;
    bus_wdata = st_data_lane;
    bus_wstrb = strb;
    bus_len   = 3'd0;
    bus_size  = m_size;
    unique case (state)
      S_REFILL_REQ: begin bus_req = 1'b1; bus_addr = {refill_paddr[55:6], 6'b0}; bus_len = 3'd7; bus_size = 2'd3; end
      // single-beat accesses carry the full byte address (MMIO devices decode it)
      S_ST_REQ:     begin bus_req = 1'b1; bus_we = 1'b1; bus_addr = refill_paddr; end
      S_UNC_REQ:    begin bus_req = 1'b1; bus_addr = refill_paddr; end
      default: ;
    endcase
  end

  // array read port
  logic        rd_now;
  logic [8:0]  rd_idx;
  assign rd_now = x_advance || (state == S_REREAD);
  assign rd_idx = (state == S_REREAD) ? m_vaddr[11:3] : x_vaddr[11:3];

  assign wr_now = (state == S_REFILL && bus_rvalid) ||
                  (state == S_ST_WAIT && bus_rvalid && st_hit && !bus_err);

  // ---------------------------------------------------------------- cache arrays
  // single write port per way: refill beats or a store hit
  logic        refill_we, store_we, tag_we;
  logic [8:0]  w_idx;
  logic [63:0] w_data;
  logic [7:0]  w_strb;
  logic [1:0]  w_way;
  assign refill_we = (state == S_REFILL) && bus_rvalid;
  assign store_we  = (state == S_ST_WAIT) && bus_rvalid && st_hit && !bus_err;
  assign tag_we    = refill_we && bus_rlast && !bus_err;
  assign w_idx     = refill_we ? {m_vaddr[11:6], beat} : m_vaddr[11:3];
  assign w_data    = refill_we ? bus_rdata : st_data_lane;
  assign w_strb    = refill_we ? 8'hFF : strb;
  assign w_way     = refill_we ? fill_way : st_way;

  for (genvar w = 0; w < WAYS; w++) begin : g_way
    logic [43:0] tag_mem [SETS];
    always_ff @(posedge clk) begin
      if (tag_we && fill_way == 2'(w)) tag_mem[m_vaddr[11:6]] <= refill_paddr[55:12];
    end
    assign tag_rd[w]  = tag_mem[m_vaddr[11:6]];
    assign tag_inv[w] = tag_mem[inv_line[11:6]];

    aion_sram #(.DEPTH(SETS*8), .WIDTH(64)) u_data (
      .clk, .re(rd_now), .raddr(rd_idx), .rdata(rd_data[w]),
      .we((refill_we || store_we) && w_way == 2'(w)), .waddr(w_idx),
      .wdata(w_data), .wstrb(w_strb)
    );
  end

  // ================================================================ sequential
  always_ff @(posedge clk) begin
    if (rst) begin
      state      <= S_IDLE;
      resv_valid <= 1'b0;
      rr_victim  <= '0;
      data_fresh <= 1'b0;
      for (int w = 0; w < WAYS; w++) vld[w] <= '0;
    end else begin
      data_fresh <= (rd_now && !wr_now) || (data_fresh && !rd_now && !wr_now);
      if (clear_resv) resv_valid <= 1'b0;

      unique case (state)
        S_IDLE: if (m_valid && !exc_now) begin
          refill_paddr <= paddr;
          if (need_ptw) begin
            state <= S_PTW;
          end else if (uncached) begin
            st_data_lane <= m_wdata << {m_vaddr[2:0], 3'b000};
            st_hit       <= 1'b0;
            st_result    <= '0;
            state        <= is_store ? S_ST_REQ : S_UNC_REQ;
          end else if (m_op == MEM_SC && sc_fail) begin
            resv_valid <= 1'b0;                  // done this cycle (rd=1)
          end else if (m_op == MEM_STORE || m_op == MEM_SC) begin
            st_data_lane <= m_wdata << {m_vaddr[2:0], 3'b000};
            st_hit       <= hit;
            st_way       <= hit_way;
            st_result    <= '0;
            if (m_op == MEM_SC) resv_valid <= 1'b0;
            state        <= S_ST_REQ;
          end else if (hit && !data_fresh) begin
            state <= S_REREAD;
          end else if (!hit) begin
            state <= S_REFILL_REQ;
          end else if (m_op == MEM_AMO) begin
            // hit with fresh data: old value known, write the new one
            st_data_lane <= amo_new << {m_vaddr[2:0], 3'b000};
            st_hit       <= 1'b1;
            st_way       <= hit_way;
            st_result    <= old_val;
            state        <= S_ST_REQ;
          end else if (m_op == MEM_LR) begin
            resv_valid <= 1'b1;                  // load completes this cycle
            resv_line  <= paddr[55:6];
          end
        end
        S_PTW: if (ptw_done) state <= (ptw_page_fault || ptw_access_fault) ? S_IDLE : S_RELOOKUP;
        S_RELOOKUP: state <= S_IDLE;
        S_REFILL_REQ: if (bus_gnt) begin
          state    <= S_REFILL;
          beat     <= 3'd0;
          fill_way <= rr_victim;
          vld[rr_victim][refill_paddr[11:6]] <= 1'b0;
        end
        S_REFILL: if (bus_rvalid) begin
          beat <= beat + 3'd1;
          if (bus_rlast) begin
            if (!bus_err) begin
              vld[fill_way][m_vaddr[11:6]]     <= 1'b1;
            end
            rr_victim <= rr_victim + 2'd1;
            state     <= bus_err ? S_IDLE : S_REREAD;
          end
        end
        S_REREAD: state <= S_IDLE;
        S_ST_REQ: if (bus_gnt) state <= S_ST_WAIT;
        S_ST_WAIT: if (bus_rvalid) begin
          state <= S_IDLE;
        end
        S_UNC_REQ: if (bus_gnt) state <= S_UNC_WAIT;
        S_UNC_WAIT: if (bus_rvalid) state <= S_IDLE;
        default: state <= S_IDLE;
      endcase
      if (clear_resv) resv_valid <= 1'b0;
      if (inv_valid) begin
        for (int w = 0; w < WAYS; w++)
          if (tag_inv[w] == inv_line[55:12]) vld[w][inv_line[11:6]] <= 1'b0;
      end
    end
  end

endmodule

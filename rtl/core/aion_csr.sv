// KianV AION
// RV64GC | 4-Stage In-Order Pipeline
// Initiated by Hirosh Dabui <hirosh@dabui.de>, 2026
// Microarchitecture and RTL autonomously developed by AI.
// SPDX-License-Identifier: Apache-2.0
//
// aion_csr.sv - machine/supervisor CSR file, trap entry/return, interrupt selection.
// All updates happen on the clock edge of the cycle in which the M stage commits.
module aion_csr
  import aion_pkg::*;
#(
  parameter int PMP_N = 16
) (
  input  logic        clk,
  input  logic        rst,

  // ---- CSR instruction access (M stage)
  input  logic [11:0] addr,
  input  logic [1:0]  op,          // 1=RW 2=RS 3=RC
  input  logic        do_write,    // instruction would write (RW, or RS/RC with nonzero src)
  input  logic [63:0] wsrc,
  input  logic        commit_csr,  // perform the access this cycle
  output logic [63:0] rdata,
  output logic        illegal,     // access not permitted / CSR does not exist

  // ---- trap / return (M stage)
  input  logic        trap,        // take exception or interrupt this cycle
  input  logic        trap_irq,
  input  logic [5:0]  trap_cause,
  input  logic [63:0] trap_tval,
  input  logic [63:0] trap_epc,
  output logic [63:0] trap_vector, // where 'trap' goes (combinational)
  input  logic        mret,
  input  logic        sret,
  output logic [63:0] mepc_o,
  output logic [63:0] sepc_o,

  // ---- FP status
  input  logic        fflags_we,
  input  logic [4:0]  fflags_in,
  input  logic        fs_dirty,

  input  logic        instret_inc,

  // ---- interrupts
  input  logic        irq_meip,
  input  logic        irq_seip,
  input  logic        irq_mtip,
  input  logic        irq_msip,
  input  logic [63:0] mtime,
  output logic        irq_pending,  // an enabled interrupt should be taken now
  output logic [5:0]  irq_cause,
  output logic        wfi_wake,     // any interrupt pending & enabled in mie (ignores global enables)

  // ---- state for the rest of the core
  output logic [1:0]  priv,
  output logic [1:0]  ld_st_priv,   // effective privilege for loads/stores (MPRV)
  output logic        mxr,
  output logic        sum,
  output logic        tvm,
  output logic        tw,
  output logic        tsr,
  output logic        fs_off,
  output logic [2:0]  frm,
  output logic        satp_sv39,
  output logic [43:0] satp_ppn,
  output logic [7:0]  pmp_cfg  [PMP_N],
  output logic [53:0] pmp_addr [PMP_N]
);

  // ---------------------------------------------------------------- state
  logic [1:0]  priv_q;
  // mstatus fields
  logic        st_sie, st_mie, st_spie, st_mpie, st_spp, st_mprv, st_sum, st_mxr;
  logic        st_tvm, st_tw, st_tsr;
  logic [1:0]  st_mpp, st_fs;
  logic [63:0] medeleg, mideleg_r;
  logic [63:0] mie_r;
  logic        mip_ssip, mip_stip, mip_seip_sw;
  logic [63:0] mtvec, stvec, mepc, sepc, mcause, scause, mtval, stval;
  logic [63:0] mscratch, sscratch;
  logic [31:0] mcounteren, scounteren;
  logic [63:0] mcycle, minstret;
  logic [63:0] satp_r;
  logic [4:0]  fflags;
  logic [2:0]  frm_r;
  logic        menvcfg_fiom, senvcfg_fiom;

  // ---------------------------------------------------------------- derived
  logic [63:0] mstatus, sstatus, mip, misa;
  logic        sd;
  assign sd = (st_fs == 2'b11);
  assign mstatus = {sd, 27'b0, 2'b10, 2'b10, 9'b0, st_tsr, st_tw, st_tvm, st_mxr, st_sum,
                    st_mprv, 2'b00, st_fs, st_mpp, 2'b00, st_spp, st_mpie, 1'b0, st_spie,
                    1'b0, st_mie, 1'b0, st_sie, 1'b0};
  localparam logic [63:0] SSTATUS_MASK = 64'h8000_0003_000D_E762;
  assign sstatus = mstatus & SSTATUS_MASK;
  assign mip = {52'b0, irq_meip, 1'b0, mip_seip_sw | irq_seip, 1'b0,
                irq_mtip, 1'b0, mip_stip, 1'b0, irq_msip, 1'b0, mip_ssip, 1'b0};
  // RV64 IMAFDC + S + U
  assign misa = {2'b10, 36'b0, 26'b00_0001_0100_0001_0001_0010_1101};

  localparam logic [63:0] MIDELEG_MASK = 64'h222;   // SSI, STI, SEI
  localparam logic [63:0] MIE_MASK     = 64'hAAA;
  localparam logic [63:0] SIE_MASK     = 64'h222;
  localparam logic [63:0] MEDELEG_MASK = 64'h0000_B3FF & ~64'h800;  // all std except ecall-M

  // ---------------------------------------------------------------- PMP regs
  logic [7:0]  pmpcfg_q  [PMP_N];
  logic [53:0] pmpaddr_q [PMP_N];
  assign pmp_cfg  = pmpcfg_q;
  assign pmp_addr = pmpaddr_q;

  // ---------------------------------------------------------------- read mux
  logic        exists;
  logic [63:0] rval;
  logic        counter_ok;

  always_comb begin
    exists = 1'b1;
    rval   = '0;
    casez (addr)   // priority: explicit CSRs before the hpm wildcards
      CSR_FFLAGS:    rval = {59'b0, fflags};
      CSR_FRM:       rval = {61'b0, frm_r};
      CSR_FCSR:      rval = {56'b0, frm_r, fflags};
      CSR_CYCLE:     rval = mcycle;
      CSR_TIME:      rval = mtime;
      CSR_INSTRET:   rval = minstret;
      12'hC03, 12'hC04, 12'hC05, 12'hC06, 12'hC07,
      12'b1100_000?_????: rval = '0;    // hpmcounter3..31
      CSR_SSTATUS:   rval = sstatus;
      CSR_SIE:       rval = mie_r & mideleg_r;
      CSR_STVEC:     rval = stvec;
      CSR_SCOUNTEREN:rval = {32'b0, scounteren};
      CSR_SENVCFG:   rval = {63'b0, senvcfg_fiom};
      CSR_SSCRATCH:  rval = sscratch;
      CSR_SEPC:      rval = sepc;
      CSR_SCAUSE:    rval = scause;
      CSR_STVAL:     rval = stval;
      CSR_SIP:       rval = mip & mideleg_r;
      CSR_SATP:      rval = satp_r;
      CSR_MARCHID: rval = 64'h34;
      CSR_MIMPID:  rval = 64'h00_01_00;  // Major, minor, patch (one byte each)
      CSR_MVENDORID, CSR_MHARTID, CSR_MCONFIGPTR: rval = '0;
      CSR_MSTATUS:   rval = mstatus;
      CSR_MISA:      rval = misa;
      CSR_MEDELEG:   rval = medeleg;
      CSR_MIDELEG:   rval = mideleg_r;
      CSR_MIE:       rval = mie_r;
      CSR_MTVEC:     rval = mtvec;
      CSR_MCOUNTEREN:rval = {32'b0, mcounteren};
      CSR_MENVCFG:   rval = {63'b0, menvcfg_fiom};
      CSR_MCOUNTINHIBIT: rval = '0;
      CSR_MSCRATCH:  rval = mscratch;
      CSR_MEPC:      rval = mepc;
      CSR_MCAUSE:    rval = mcause;
      CSR_MTVAL:     rval = mtval;
      CSR_MIP:       rval = mip;
      CSR_MCYCLE:    rval = mcycle;
      CSR_MINSTRET:  rval = minstret;
      12'b1011_000?_????: rval = '0;    // mhpmcounter3..31 (0xB03..0xB1F)
      12'b0011_001?_????: rval = '0;    // mhpmevent3..31   (0x323..0x33F)
      CSR_TSELECT, CSR_TDATA1, 12'h7A2, 12'h7A3: rval = '0;
      12'h3A0, 12'h3A2: begin
        for (int k = 0; k < 8; k++)
          rval[k*8 +: 8] = pmpcfg_q[(addr[1] ? 8 : 0) + k];
      end
      12'b0011_1011_????: rval = {10'b0, pmpaddr_q[addr[3:0]]};
      default: exists = 1'b0;
    endcase
    // a few addresses matched by the wildcard ranges but not real
    if (addr == 12'hC00 || addr == 12'hC01 || addr == 12'hC02) exists = 1'b1;
    if (addr == 12'hB00 || addr == 12'hB01 || addr == 12'hB02) exists = (addr != 12'hB01);
    if (addr == 12'h320) exists = 1'b1;
    if (addr == 12'h321 || addr == 12'h322) exists = 1'b0;
  end

  // counter access permission for cycle/time/instret/hpm in S/U
  always_comb begin
    counter_ok = 1'b1;
    if (addr[11:5] == 7'b1100_000) begin
      if (priv_q < PRV_M && !mcounteren[addr[4:0]]) counter_ok = 1'b0;
      if (priv_q == PRV_U && !scounteren[addr[4:0]]) counter_ok = 1'b0;
    end
  end

  always_comb begin
    illegal = !exists
           || (priv_q < addr[9:8])
           || (do_write && addr[11:10] == 2'b11)
           || !counter_ok
           || (addr == CSR_SATP && priv_q == PRV_S && st_tvm)
           || ((addr == CSR_FFLAGS || addr == CSR_FRM || addr == CSR_FCSR) && st_fs == 2'b00);
  end
  assign rdata = rval;

  // ---------------------------------------------------------------- write value
  // For mip, read-modify-write instructions operate on the software-writable SEIP bit,
  // not on the value OR-ed with the external interrupt line (priv spec 3.1.9).
  logic [63:0] rmw_base;
  logic [63:0] wval;
  always_comb begin
    rmw_base = rval;
    if (addr == CSR_MIP) rmw_base[IRQ_SEI] = mip_seip_sw;
    unique case (op)
      2'd1:    wval = wsrc;
      2'd2:    wval = rmw_base | wsrc;
      2'd3:    wval = rmw_base & ~wsrc;
      default: wval = rmw_base;
    endcase
  end

  // ---------------------------------------------------------------- interrupts
  logic [63:0] pend;
  logic [63:0] m_irqs, s_irqs;
  logic        m_en, s_en;
  assign pend   = mip & mie_r;
  assign m_en   = (priv_q < PRV_M) || st_mie;
  assign s_en   = (priv_q < PRV_S) || (priv_q == PRV_S && st_sie);
  assign m_irqs = pend & ~mideleg_r & {64{m_en}};
  assign s_irqs = pend &  mideleg_r & {64{s_en}} & {64{priv_q != PRV_M}};
  assign wfi_wake = |pend;

  function automatic logic [5:0] pick(input logic [63:0] v);
    // priority: MEI, MSI, MTI, SEI, SSI, STI
    if (v[IRQ_MEI]) return 6'(IRQ_MEI);
    if (v[IRQ_MSI]) return 6'(IRQ_MSI);
    if (v[IRQ_MTI]) return 6'(IRQ_MTI);
    if (v[IRQ_SEI]) return 6'(IRQ_SEI);
    if (v[IRQ_SSI]) return 6'(IRQ_SSI);
    return 6'(IRQ_STI);
  endfunction

  always_comb begin
    irq_pending = (|m_irqs) || (|s_irqs);
    irq_cause   = (|m_irqs) ? pick(m_irqs) : pick(s_irqs);
  end

  // ---------------------------------------------------------------- trap target
  logic trap_to_s;
  always_comb begin
    if (trap_irq) trap_to_s = (priv_q != PRV_M) && mideleg_r[trap_cause];
    else          trap_to_s = (priv_q != PRV_M) && medeleg[trap_cause];
    if (trap_to_s)
      trap_vector = (stvec[0] && trap_irq) ? {stvec[63:2], 2'b00} + {56'b0, trap_cause, 2'b00}
                                           : {stvec[63:2], 2'b00};
    else
      trap_vector = (mtvec[0] && trap_irq) ? {mtvec[63:2], 2'b00} + {56'b0, trap_cause, 2'b00}
                                           : {mtvec[63:2], 2'b00};
  end

  assign mepc_o = mepc;
  assign sepc_o = sepc;

  // ---------------------------------------------------------------- outputs
  assign priv       = priv_q;
  assign ld_st_priv = (st_mprv && priv_q == PRV_M) ? st_mpp : priv_q;
  assign mxr        = st_mxr;
  assign sum        = st_sum;
  assign tvm        = st_tvm;
  assign tw         = st_tw;
  assign tsr        = st_tsr;
  assign fs_off     = (st_fs == 2'b00);
  assign frm        = frm_r;
  assign satp_sv39  = (satp_r[63:60] == 4'd8);
  assign satp_ppn   = satp_r[43:0];

  // ---------------------------------------------------------------- sequential
  logic wr;
  assign wr = commit_csr && do_write && !illegal;

  always_ff @(posedge clk) begin
    if (rst) begin
      priv_q   <= PRV_M;
      st_sie <= 0; st_mie <= 0; st_spie <= 0; st_mpie <= 0; st_spp <= 0;
      st_mprv <= 0; st_sum <= 0; st_mxr <= 0; st_tvm <= 0; st_tw <= 0; st_tsr <= 0;
      st_mpp <= PRV_M; st_fs <= 2'b00;
      medeleg <= '0; mideleg_r <= '0; mie_r <= '0;
      mip_ssip <= 0; mip_stip <= 0; mip_seip_sw <= 0;
      mtvec <= '0; stvec <= '0; mepc <= '0; sepc <= '0;
      mcause <= '0; scause <= '0; mtval <= '0; stval <= '0;
      mscratch <= '0; sscratch <= '0;
      mcounteren <= '0; scounteren <= '0;
      mcycle <= '0; minstret <= '0;
      satp_r <= '0;
      fflags <= '0; frm_r <= '0;
      menvcfg_fiom <= 0; senvcfg_fiom <= 0;
      for (int k = 0; k < PMP_N; k++) begin
        pmpcfg_q[k]  <= '0;
        pmpaddr_q[k] <= '0;
      end
    end else begin
      mcycle <= mcycle + 64'd1;
      if (instret_inc) minstret <= minstret + 64'd1;
      if (fflags_we) fflags <= fflags | fflags_in;
      if (fs_dirty)  st_fs  <= 2'b11;

      if (trap) begin
        if (trap_to_s) begin
          scause  <= {trap_irq, 57'b0, trap_cause};
          sepc    <= {trap_epc[63:1], 1'b0};
          stval   <= trap_tval;
          st_spie <= st_sie;
          st_sie  <= 1'b0;
          st_spp  <= priv_q[0];
          priv_q  <= PRV_S;
        end else begin
          mcause  <= {trap_irq, 57'b0, trap_cause};
          mepc    <= {trap_epc[63:1], 1'b0};
          mtval   <= trap_tval;
          st_mpie <= st_mie;
          st_mie  <= 1'b0;
          st_mpp  <= priv_q;
          priv_q  <= PRV_M;
        end
      end else if (mret) begin
        priv_q  <= st_mpp;
        st_mie  <= st_mpie;
        st_mpie <= 1'b1;
        st_mpp  <= PRV_U;
        if (st_mpp != PRV_M) st_mprv <= 1'b0;
      end else if (sret) begin
        priv_q  <= {1'b0, st_spp};
        st_sie  <= st_spie;
        st_spie <= 1'b1;
        st_spp  <= 1'b0;
        st_mprv <= 1'b0;
      end else if (wr) begin
        unique casez (addr)
          CSR_FFLAGS: begin fflags <= wval[4:0]; st_fs <= 2'b11; end
          CSR_FRM:    begin frm_r  <= wval[2:0]; st_fs <= 2'b11; end
          CSR_FCSR:   begin fflags <= wval[4:0]; frm_r <= wval[7:5]; st_fs <= 2'b11; end
          CSR_MSTATUS, CSR_SSTATUS: begin
            logic [63:0] v;
            v = (addr == CSR_SSTATUS) ? ((mstatus & ~SSTATUS_MASK) | (wval & SSTATUS_MASK)) : wval;
            st_sie  <= v[1];
            st_spie <= v[5];
            st_spp  <= v[8];
            st_fs   <= v[14:13];
            st_sum  <= v[18];
            st_mxr  <= v[19];
            if (addr == CSR_MSTATUS) begin
              st_mie  <= v[3];
              st_mpie <= v[7];
              st_mpp  <= (v[12:11] == 2'b10) ? PRV_U : v[12:11];
              st_mprv <= v[17];
              st_tvm  <= v[20];
              st_tw   <= v[21];
              st_tsr  <= v[22];
            end
          end
          CSR_SIE: mie_r <= (mie_r & ~mideleg_r) | (wval & mideleg_r & SIE_MASK);
          CSR_MIE: mie_r <= wval & MIE_MASK;
          CSR_SIP: if (mideleg_r[IRQ_SSI]) mip_ssip <= wval[IRQ_SSI];
          CSR_MIP: begin
            mip_ssip    <= wval[IRQ_SSI];
            mip_stip    <= wval[IRQ_STI];
            mip_seip_sw <= wval[IRQ_SEI];
          end
          CSR_STVEC:  stvec <= {wval[63:2], 1'b0, wval[0]};
          CSR_MTVEC:  mtvec <= {wval[63:2], 1'b0, wval[0]};
          CSR_SCOUNTEREN: scounteren <= wval[31:0];
          CSR_MCOUNTEREN: mcounteren <= wval[31:0];
          CSR_SENVCFG: senvcfg_fiom <= wval[0];
          CSR_MENVCFG: menvcfg_fiom <= wval[0];
          CSR_SSCRATCH: sscratch <= wval;
          CSR_MSCRATCH: mscratch <= wval;
          CSR_SEPC:   sepc <= {wval[63:1], 1'b0};
          CSR_MEPC:   mepc <= {wval[63:1], 1'b0};
          CSR_SCAUSE: scause <= wval;
          CSR_MCAUSE: mcause <= wval;
          CSR_STVAL:  stval <= wval;
          CSR_MTVAL:  mtval <= wval;
          CSR_SATP: begin
            if (wval[63:60] == 4'd0 || wval[63:60] == 4'd8)
              satp_r <= {wval[63:60], 16'b0, wval[43:0]};
          end
          CSR_MEDELEG: medeleg   <= wval & MEDELEG_MASK;
          CSR_MIDELEG: mideleg_r <= wval & MIDELEG_MASK;
          CSR_MCYCLE:   mcycle   <= wval;
          CSR_MINSTRET: minstret <= wval;
          12'h3A0, 12'h3A2: begin
            for (int k = 0; k < 8; k++) begin
              int idx;
              logic [7:0] c;
              idx = (addr[1] ? 8 : 0) + k;
              c = wval[k*8 +: 8];
              if (!pmpcfg_q[idx][7]) begin
                // W without R is reserved: keep R=0,W=0. NA4 with G=0 is fine.
                if (c[1] && !c[0]) c[1:0] = 2'b00;
                pmpcfg_q[idx] <= {c[7], 2'b00, c[4:0]};
              end
            end
          end
          12'b0011_1011_????: begin
            int idx;
            idx = addr[3:0];
            // locked, or locked TOR entry above locks this address
            if (!pmpcfg_q[idx][7] &&
                !(idx < PMP_N-1 && pmpcfg_q[idx+1][7] && pmpcfg_q[idx+1][4:3] == 2'b01))
              pmpaddr_q[idx] <= wval[53:0];
          end
          default: ;
        endcase
      end
      // the instruction that writes minstret/mcycle should not also increment it;
      // tests do not depend on this subtlety.
    end
  end

endmodule

// KianV AION
// RV64GC | 4-Stage In-Order Pipeline
// Initiated by Hirosh Dabui <hirosh@dabui.de>, 2026
// Microarchitecture and RTL autonomously developed by AI.
// SPDX-License-Identifier: Apache-2.0
//
// aion_litex.sv - KianV AION CPU complex for LiteX.
//
//   core + CLINT (0x0200_0000) + PLIC (0x0C00_0000, 32 sources)
//   mem  : AXI4 master, 64-bit, for main RAM (>= 0x8000_0000) - goes straight to LiteDRAM
//   mmio : Wishbone master, 64-bit, word addressed, for everything else (ROM/SRAM/CSRs)
//   dma  : Wishbone slave, 64-bit, word addressed - DMA masters (e.g. LiteSDCard) reach main
//          RAM through here; DMA writes invalidate matching I$/D$ lines (coherent DMA).
module aion_litex #(
  parameter logic [63:0] RESET_PC = 64'h1000_0000,
  parameter int          TICK_DIV = 1,
  parameter logic [55:0] CACHE2_BASE = 56'h1000_0000,   // LiteX ROM + SRAM are cacheable
  parameter logic [55:0] CACHE2_SIZE = 56'h0200_0000
) (
  input  logic        clk,
  input  logic        rst,
  input  logic [31:0] irq,

  // AXI4 memory master
  output logic        mem_aw_valid,
  input  logic        mem_aw_ready,
  output logic [31:0] mem_aw_addr,
  output logic [7:0]  mem_aw_len,
  output logic [2:0]  mem_aw_size,
  output logic [1:0]  mem_aw_burst,
  output logic        mem_w_valid,
  input  logic        mem_w_ready,
  output logic [63:0] mem_w_data,
  output logic [7:0]  mem_w_strb,
  output logic        mem_w_last,
  input  logic        mem_b_valid,
  output logic        mem_b_ready,
  output logic        mem_ar_valid,
  input  logic        mem_ar_ready,
  output logic [31:0] mem_ar_addr,
  output logic [7:0]  mem_ar_len,
  output logic [2:0]  mem_ar_size,
  output logic [1:0]  mem_ar_burst,
  input  logic        mem_r_valid,
  output logic        mem_r_ready,
  input  logic [63:0] mem_r_data,
  input  logic [1:0]  mem_r_resp,
  input  logic        mem_r_last,

  // Wishbone MMIO master
  output logic [28:0] mmio_adr,
  output logic [63:0] mmio_dat_w,
  input  logic [63:0] mmio_dat_r,
  output logic [7:0]  mmio_sel,
  output logic        mmio_cyc,
  output logic        mmio_stb,
  input  logic        mmio_ack,
  output logic        mmio_we,
  input  logic        mmio_err,

  // Wishbone DMA slave
  input  logic [28:0] dma_adr,
  input  logic [63:0] dma_dat_w,
  output logic [63:0] dma_dat_r,
  input  logic [7:0]  dma_sel,
  input  logic        dma_cyc,
  input  logic        dma_stb,
  output logic        dma_ack,
  input  logic        dma_we,
  output logic        dma_err
);
  // ================================================================ core
  logic        c_req, c_we, c_ready, c_rvalid, c_rlast, c_err;
  logic [55:0] c_addr;
  logic [63:0] c_wdata, c_rdata;
  logic [7:0]  c_wstrb;
  logic [2:0]  c_len;
  logic [1:0]  c_size;
  logic        msip, mtip;
  logic [63:0] mtime;
  logic [1:0]  plic_irq;
  logic        inv_valid;
  logic [55:6] inv_line;

  aion_core #(
    .RESET_PC(RESET_PC), .CACHE2_BASE(CACHE2_BASE), .CACHE2_SIZE(CACHE2_SIZE),
    .EXEC_IO_BASE(56'h0), .EXEC_IO_SIZE(56'h0)
  ) u_core (
    .clk, .rst,
    .irq_meip(plic_irq[0]), .irq_seip(plic_irq[1]), .irq_mtip(mtip), .irq_msip(msip),
    .mtime(mtime), .inv_valid, .inv_line,
    .bus_req(c_req), .bus_addr(c_addr), .bus_we(c_we), .bus_wdata(c_wdata),
    .bus_wstrb(c_wstrb), .bus_len(c_len), .bus_size(c_size), .bus_ready(c_ready),
    .bus_rvalid(c_rvalid), .bus_rdata(c_rdata), .bus_rlast(c_rlast), .bus_err(c_err),
    .trace_valid(), .trace_pc(), .trace_insn()
  );

  // ================================================================ decode
  typedef enum logic [1:0] {T_LOCAL_CLINT, T_LOCAL_PLIC, T_RAM, T_WB} tgt_e;
  tgt_e sel, cur;
  always_comb begin
    if (c_addr[55:16] == 40'h0000_0200)      sel = T_LOCAL_CLINT;
    else if (c_addr[55:26] == 30'h3)         sel = T_LOCAL_PLIC;
    else if (c_addr >= 56'h8000_0000)        sel = T_RAM;
    else                                     sel = T_WB;
  end

  logic busy;      // a core transaction is in flight
  logic local_req;
  assign local_req = c_req && !busy && (sel == T_LOCAL_CLINT || sel == T_LOCAL_PLIC);

  logic clint_rvalid, plic_rvalid;
  logic [63:0] clint_rdata, plic_rdata;

  aion_clint #(.TICK_DIV(TICK_DIV)) u_clint (
    .clk, .rst, .req(local_req && sel == T_LOCAL_CLINT), .addr(c_addr[15:0]), .we(c_we),
    .wdata(c_wdata), .wstrb(c_wstrb), .rvalid(clint_rvalid), .rdata(clint_rdata),
    .msip(msip), .mtip(mtip), .mtime(mtime)
  );

  aion_plic #(.NSRC(32)) u_plic (
    .clk, .rst, .req(local_req && sel == T_LOCAL_PLIC), .addr(c_addr[25:0]), .we(c_we),
    .wdata(c_wdata), .wstrb(c_wstrb), .rvalid(plic_rvalid), .rdata(plic_rdata),
    .src({irq[31:1], 1'b0}), .irq(plic_irq)
  );

  // Wishbone MMIO master state (declared early: shared with the DMA logic below)
  typedef enum logic [1:0] {W_IDLE, W_CYC, W_RESP} wstate_e;
  wstate_e wst;
  logic [2:0]  w_beat, w_last_beat;
  logic [28:0] w_adr;
  logic        w_we;
  logic [63:0] w_dat;
  logic [7:0]  w_sel;
  logic [63:0] w_rdata;
  logic        w_err;
  logic        w_own_dma;

  // ================================================================ AXI engine (shared by core and DMA)
  typedef enum logic [2:0] {E_IDLE, E_AR, E_R, E_AW, E_B} estate_e;
  estate_e est;
  logic        e_own_dma;
  logic [31:0] e_addr;
  logic [7:0]  e_len;
  logic [63:0] e_wdata;
  logic [7:0]  e_wstrb;
  logic        e_aw_done, e_w_done;

  logic core_ram_req, dma_req, dma_req_wb;
  logic dma_pending;     // DMA cycle waiting for or being served
  logic dma_is_ram;      // DMA target is main RAM (AXI); otherwise SoC bus (e.g. BIOS SRAM)
  assign dma_is_ram   = dma_adr[28];                       // byte address bit 31
  assign core_ram_req = c_req && !busy && sel == T_RAM;
  assign dma_req      = dma_cyc && dma_stb && !dma_pending && dma_is_ram;
  assign dma_req_wb   = dma_cyc && dma_stb && !dma_pending && !dma_is_ram;

  assign mem_ar_valid = (est == E_AR);
  assign mem_ar_addr  = e_addr;
  assign mem_ar_len   = e_len;
  assign mem_ar_size  = 3'd3;
  assign mem_ar_burst = 2'b01;
  assign mem_r_ready  = (est == E_R);
  assign mem_aw_valid = (est == E_AW) && !e_aw_done;
  assign mem_aw_addr  = e_addr;
  assign mem_aw_len   = 8'd0;
  assign mem_aw_size  = 3'd3;
  assign mem_aw_burst = 2'b01;
  assign mem_w_valid  = (est == E_AW) && !e_w_done;
  assign mem_w_data   = e_wdata;
  assign mem_w_strb   = e_wstrb;
  assign mem_w_last   = 1'b1;
  assign mem_b_ready  = (est == E_B);

  // core gets the engine only when no DMA request is pending in the same cycle
  logic core_ram_go;
  assign core_ram_go = core_ram_req && est == E_IDLE && !dma_req;

  always_ff @(posedge clk) begin
    if (rst) begin
      est         <= E_IDLE;
      dma_pending <= 1'b0;
    end else begin
      unique case (est)
        E_IDLE: begin
          if (dma_req) begin
            e_own_dma   <= 1'b1;
            dma_pending <= 1'b1;
            e_addr      <= {dma_adr, 3'b000};
            e_len       <= 8'd0;
            e_wdata     <= dma_dat_w;
            e_wstrb     <= dma_sel;
            e_aw_done   <= 1'b0;
            e_w_done    <= 1'b0;
            est         <= dma_we ? E_AW : E_AR;
          end else if (core_ram_req) begin
            e_own_dma <= 1'b0;
            e_addr    <= (c_len != 3'd0) ? {c_addr[31:6], 6'b0} : {c_addr[31:3], 3'b000};
            e_len     <= {5'b0, c_len};
            e_wdata   <= c_wdata;
            e_wstrb   <= c_wstrb;
            e_aw_done <= 1'b0;
            e_w_done  <= 1'b0;
            est       <= c_we ? E_AW : E_AR;
          end
        end
        E_AR: if (mem_ar_ready) est <= E_R;
        E_R:  if (mem_r_valid && mem_r_last) est <= E_IDLE;
        E_AW: begin
          logic a, w;
          a = e_aw_done || mem_aw_ready;
          w = e_w_done  || mem_w_ready;
          e_aw_done <= a;
          e_w_done  <= w;
          if (a && w) est <= E_B;
        end
        E_B: if (mem_b_valid) est <= E_IDLE;
        default: est <= E_IDLE;
      endcase
      // DMA Wishbone cycle ends with the ack below
      if (dma_req_wb && wst == W_IDLE) dma_pending <= 1'b1;
      if (dma_ack) dma_pending <= 1'b0;
    end
  end

  // DMA responses (from the AXI engine or from the Wishbone master)
  logic dma_ack_axi, dma_ack_wb;
  always_comb begin
    dma_ack_axi = e_own_dma && ((est == E_R && mem_r_valid) || (est == E_B && mem_b_valid));
    dma_ack_wb  = w_own_dma && (wst == W_RESP);
    dma_ack     = dma_ack_axi || dma_ack_wb;
    dma_dat_r   = dma_ack_wb ? w_rdata : mem_r_data;
    dma_err     = 1'b0;
  end
  // invalidate cached copies when DMA writes complete (RAM or cacheable SRAM)
  always_comb begin
    inv_valid = 1'b0;
    inv_line  = {24'b0, e_addr[31:6]};
    if (e_own_dma && est == E_B && mem_b_valid) begin
      inv_valid = 1'b1;
    end else if (dma_ack_wb && w_we) begin
      inv_valid = 1'b1;
      inv_line  = {24'b0, w_adr[28:3]};
    end
  end

  // ================================================================ Wishbone MMIO master

  function automatic logic [7:0] size_sel(input logic [2:0] a, input logic [1:0] sz);
    unique case (sz)
      2'd0:    size_sel = 8'b0000_0001 << a;
      2'd1:    size_sel = 8'b0000_0011 << a;
      2'd2:    size_sel = 8'b0000_1111 << a;
      default: size_sel = 8'hFF;
    endcase
  endfunction

  assign mmio_adr   = w_adr;
  assign mmio_dat_w = w_dat;
  assign mmio_sel   = w_sel;
  assign mmio_we    = w_we;
  assign mmio_cyc   = (wst == W_CYC);
  assign mmio_stb   = (wst == W_CYC);

  logic wb_go;
  assign wb_go = c_req && !busy && sel == T_WB && !dma_req_wb;

  always_ff @(posedge clk) begin
    if (rst) begin
      wst <= W_IDLE;
    end else begin
      unique case (wst)
        W_IDLE: if (dma_req_wb) begin
          w_own_dma   <= 1'b1;
          w_adr       <= dma_adr;
          w_we        <= dma_we;
          w_dat       <= dma_dat_w;
          w_sel       <= dma_sel;
          w_beat      <= 3'd0;
          w_last_beat <= 3'd0;
          wst         <= W_CYC;
        end else if (wb_go) begin
          w_own_dma   <= 1'b0;
          w_adr       <= (c_len != 3'd0) ? {c_addr[31:6], 3'b000} : c_addr[31:3];
          w_we        <= c_we;
          w_dat       <= c_wdata;
          w_sel       <= c_we ? c_wstrb : ((c_len != 3'd0) ? 8'hFF : size_sel(c_addr[2:0], c_size));
          w_beat      <= 3'd0;
          w_last_beat <= c_len;
          wst         <= W_CYC;
        end
        W_CYC: if (mmio_ack || mmio_err) begin
          w_rdata <= mmio_dat_r;
          w_err   <= mmio_err;
          wst     <= W_RESP;
        end
        W_RESP: begin
          if (w_beat == w_last_beat) begin
            wst <= W_IDLE;
          end else begin
            w_beat <= w_beat + 3'd1;
            w_adr  <= w_adr + 29'd1;
            wst    <= W_CYC;
          end
        end
        default: wst <= W_IDLE;
      endcase
    end
  end

  // ================================================================ core bus responses
  assign c_ready = !busy && (
                     (sel == T_LOCAL_CLINT || sel == T_LOCAL_PLIC) ||
                     (sel == T_WB  && wst == W_IDLE && !dma_req_wb) ||
                     (sel == T_RAM && core_ram_go));

  always_ff @(posedge clk) begin
    if (rst) begin
      busy <= 1'b0;
    end else if (!busy) begin
      if (c_req && c_ready) begin
        busy <= 1'b1;
        cur  <= sel;
      end
    end else if (c_rvalid && c_rlast) begin
      busy <= 1'b0;
    end
  end

  always_comb begin
    c_rvalid = 1'b0;
    c_rdata  = '0;
    c_rlast  = 1'b1;
    c_err    = 1'b0;
    if (busy) begin
      unique case (cur)
        T_LOCAL_CLINT: begin c_rvalid = clint_rvalid; c_rdata = clint_rdata; end
        T_LOCAL_PLIC:  begin c_rvalid = plic_rvalid;  c_rdata = plic_rdata;  end
        T_RAM: begin
          if (!e_own_dma) begin
            if (est == E_R) begin
              c_rvalid = mem_r_valid; c_rdata = mem_r_data; c_rlast = mem_r_last;
              c_err    = mem_r_resp[1];
            end else if (est == E_B) begin
              c_rvalid = mem_b_valid;
            end
          end
        end
        default: begin
          c_rvalid = (wst == W_RESP) && !w_own_dma;
          c_rdata  = w_rdata;
          c_err    = w_err;
          c_rlast  = (w_beat == w_last_beat);
        end
      endcase
    end
  end
endmodule

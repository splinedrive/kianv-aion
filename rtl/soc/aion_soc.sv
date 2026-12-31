// KianV AION
// RV64GC | 4-Stage In-Order Pipeline
// Initiated by Hirosh Dabui <hirosh@dabui.de>, 2026
// Microarchitecture and RTL autonomously developed by AI.
// SPDX-License-Identifier: Apache-2.0
//
// aion_soc.sv - RV64GC SoC: core, boot ROM, CLINT, PLIC, UART, 2x SPI and a DRAM port.
//
//  0x0000_1000  boot ROM (4 KiB)        0x1000_0000  UART 16550
//  0x0200_0000  CLINT                   0x1004_0000  SPI0 (flash)
//  0x0C00_0000  PLIC                    0x1005_0000  SPI1 (SD card)
//  0x8000_0000  DRAM (DRAM_SIZE bytes)
module aion_soc #(
  parameter bit          SIM        = 1'b0,
  parameter string       BOOTROM    = "bootrom.hex",
  parameter logic [63:0] DRAM_SIZE  = 64'h0800_0000,
  parameter int          TICK_DIV   = 50
) (
  input  logic        clk,
  input  logic        rst,

  // DRAM port (same protocol as the core bus)
  output logic        dram_req,
  output logic [55:0] dram_addr,
  output logic        dram_we,
  output logic [63:0] dram_wdata,
  output logic [7:0]  dram_wstrb,
  output logic [2:0]  dram_len,
  input  logic        dram_ready,
  input  logic        dram_rvalid,
  input  logic [63:0] dram_rdata,
  input  logic        dram_rlast,

  // UART
  output logic        uart_txd,
  input  logic        uart_rxd,
  output logic        sim_tx_valid,
  output logic [7:0]  sim_tx_data,
  input  logic        sim_rx_valid,
  input  logic [7:0]  sim_rx_data,

  // SPI flash
  output logic        flash_sck,
  output logic        flash_cs_n,
  output logic        flash_mosi,
  input  logic        flash_miso,

  // SD card (SPI mode)
  output logic        sd_sck,
  output logic        sd_cs_n,
  output logic        sd_mosi,
  input  logic        sd_miso,

  // debug trace
  output logic        trace_valid,
  output logic [63:0] trace_pc,
  output logic [31:0] trace_insn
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

  aion_core u_core (
    .clk, .rst,
    .irq_meip(plic_irq[0]), .irq_seip(plic_irq[1]), .irq_mtip(mtip), .irq_msip(msip),
    .mtime(mtime), .inv_valid(1'b0), .inv_line('0),
    .bus_req(c_req), .bus_addr(c_addr), .bus_we(c_we), .bus_wdata(c_wdata),
    .bus_wstrb(c_wstrb), .bus_len(c_len), .bus_size(c_size), .bus_ready(c_ready),
    .bus_rvalid(c_rvalid), .bus_rdata(c_rdata), .bus_rlast(c_rlast), .bus_err(c_err),
    .trace_valid, .trace_pc, .trace_insn
  );

  // ================================================================ decode
  typedef enum logic [2:0] {D_ROM, D_CLINT, D_PLIC, D_UART, D_SPI0, D_SPI1, D_DRAM, D_ERR} dev_e;
  dev_e sel, cur;

  always_comb begin
    if (c_addr >= 56'h1000 && c_addr < 56'h2000)                   sel = D_ROM;
    else if (c_addr[55:16] == 40'h0000_0200)                       sel = D_CLINT;
    else if (c_addr[55:26] == 30'h3)                               sel = D_PLIC;   // 0x0C00_0000
    else if (c_addr[55:12] == 44'h0_1000_0)                        sel = D_UART;
    else if (c_addr[55:12] == 44'h0_1004_0)                        sel = D_SPI0;
    else if (c_addr[55:12] == 44'h0_1005_0)                        sel = D_SPI1;
    else if (c_addr >= 56'h8000_0000 && c_addr < 56'h8000_0000 + DRAM_SIZE[55:0]) sel = D_DRAM;
    else                                                           sel = D_ERR;
  end

  logic busy;
  logic mmio_req;          // one-cycle pulse to the selected MMIO device
  assign mmio_req = c_req && !busy && sel != D_DRAM;

  assign c_ready  = !busy && (sel == D_DRAM ? dram_ready : 1'b1);

  assign dram_req   = c_req && !busy && sel == D_DRAM;
  assign dram_addr  = c_addr;
  assign dram_we    = c_we;
  assign dram_wdata = c_wdata;
  assign dram_wstrb = c_wstrb;
  assign dram_len   = c_len;

  // ================================================================ devices
  logic        rom_rvalid, clint_rvalid, plic_rvalid, uart_rvalid, spi0_rvalid, spi1_rvalid;
  logic [63:0] rom_rdata, clint_rdata, plic_rdata, uart_rdata, spi0_rdata, spi1_rdata;
  logic        uart_irq, spi0_irq, spi1_irq;
  logic        err_rvalid;

  // boot ROM
  logic [63:0] rom [512];
  initial $readmemh(BOOTROM, rom);
  always_ff @(posedge clk) begin
    rom_rvalid <= mmio_req && sel == D_ROM;
    rom_rdata  <= rom[c_addr[11:3]];
  end

  aion_clint #(.TICK_DIV(TICK_DIV)) u_clint (
    .clk, .rst, .req(mmio_req && sel == D_CLINT), .addr(c_addr[15:0]), .we(c_we),
    .wdata(c_wdata), .wstrb(c_wstrb), .rvalid(clint_rvalid), .rdata(clint_rdata),
    .msip(msip), .mtip(mtip), .mtime(mtime)
  );

  aion_plic #(.NSRC(8)) u_plic (
    .clk, .rst, .req(mmio_req && sel == D_PLIC), .addr(c_addr[25:0]), .we(c_we),
    .wdata(c_wdata), .wstrb(c_wstrb), .rvalid(plic_rvalid), .rdata(plic_rdata),
    .src({4'b0, spi1_irq, spi0_irq, uart_irq, 1'b0}), .irq(plic_irq)
  );

  aion_uart16550 #(.SIM(SIM)) u_uart (
    .clk, .rst, .req(mmio_req && sel == D_UART), .addr(c_addr[4:0]), .we(c_we),
    .wdata(c_wdata), .rvalid(uart_rvalid), .rdata(uart_rdata), .irq(uart_irq),
    .txd(uart_txd), .rxd(uart_rxd),
    .sim_tx_valid, .sim_tx_data, .sim_rx_valid, .sim_rx_data
  );

  aion_spi u_spi0 (
    .clk, .rst, .req(mmio_req && sel == D_SPI0), .addr(c_addr[7:0]), .we(c_we),
    .wdata(c_wdata), .rvalid(spi0_rvalid), .rdata(spi0_rdata), .irq(spi0_irq),
    .sck(flash_sck), .cs_n(flash_cs_n), .mosi(flash_mosi), .miso(flash_miso)
  );

  aion_spi u_spi1 (
    .clk, .rst, .req(mmio_req && sel == D_SPI1), .addr(c_addr[7:0]), .we(c_we),
    .wdata(c_wdata), .rvalid(spi1_rvalid), .rdata(spi1_rdata), .irq(spi1_irq),
    .sck(sd_sck), .cs_n(sd_cs_n), .mosi(sd_mosi), .miso(sd_miso)
  );

  always_ff @(posedge clk) err_rvalid <= mmio_req && sel == D_ERR;
`ifdef DEBUG_MMIO
  import "DPI-C" function int dpi_dbg_enabled();
  always_ff @(posedge clk) begin
    if (mmio_req && dpi_dbg_enabled() != 0)
      $display("PLICDBG irq=%b pend=%b en1=%b th1=%0d claimed=%b seip_sw=%b uart_irq=%b spi=%b%b",
               plic_irq, u_plic.pending, u_plic.enable[1], u_plic.thresh[1], u_plic.claimed,
               u_core.u_csr.mip_seip_sw, uart_irq, spi0_irq, spi1_irq);
    if (mmio_req && dpi_dbg_enabled() != 0) $display("MMIO %s a=%h we=%b wd=%h strb=%h sel=%0d", "req", c_addr, c_we, c_wdata, c_wstrb, sel);
    if (busy && c_rvalid && cur != D_DRAM && dpi_dbg_enabled() != 0) $display("MMIO rsp d=%h err=%b", c_rdata, c_err);
  end
`endif

  // ================================================================ response mux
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
        D_ROM:   begin c_rvalid = rom_rvalid;   c_rdata = rom_rdata;   end
        D_CLINT: begin c_rvalid = clint_rvalid; c_rdata = clint_rdata; end
        D_PLIC:  begin c_rvalid = plic_rvalid;  c_rdata = plic_rdata;  end
        D_UART:  begin c_rvalid = uart_rvalid;  c_rdata = uart_rdata;  end
        D_SPI0:  begin c_rvalid = spi0_rvalid;  c_rdata = spi0_rdata;  end
        D_SPI1:  begin c_rvalid = spi1_rvalid;  c_rdata = spi1_rdata;  end
        D_DRAM:  begin c_rvalid = dram_rvalid;  c_rdata = dram_rdata; c_rlast = dram_rlast; end
        default: begin c_rvalid = err_rvalid;   c_err = 1'b1; end
      endcase
    end
  end
endmodule

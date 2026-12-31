// KianV AION
// RV64GC | 4-Stage In-Order Pipeline
// Initiated by Hirosh Dabui <hirosh@dabui.de>, 2026
// Microarchitecture and RTL autonomously developed by AI.
// SPDX-License-Identifier: Apache-2.0
//
// aion_uart16550.sv - 16550A-compatible UART subset, reg-shift 2 (registers at 4-byte stride).
// 16-byte TX/RX FIFOs, 8N1 only (LCR format bits are stored but ignored), loopback mode
// for the Linux 8250 autoconfig tests. In SIM mode the serializer is bypassed: TX bytes
// appear on sim_tx_* and RX bytes are injected through sim_rx_*.
module aion_uart16550 #(
  parameter bit SIM = 1'b0
) (
  input  logic        clk,
  input  logic        rst,
  input  logic        req,
  input  logic [4:0]  addr,      // byte offset within 32-byte window
  input  logic        we,
  input  logic [63:0] wdata,
  output logic        rvalid,
  output logic [63:0] rdata,
  output logic        irq,
  // serial pins
  output logic        txd,
  input  logic        rxd,
  // simulation hooks
  output logic        sim_tx_valid,
  output logic [7:0]  sim_tx_data,
  input  logic        sim_rx_valid,
  input  logic [7:0]  sim_rx_data
);
  logic [2:0] reg_idx;
  logic [7:0] wd;
  assign reg_idx = addr[4:2];
  assign wd      = addr[2] ? wdata[39:32] : wdata[7:0];

  logic [7:0]  ier, lcr, mcr, scr, dll, dlm;
  logic        fifo_en;
  logic        dlab;
  assign dlab = lcr[7];

  // ---------------------------------------------------------------- FIFOs
  logic [7:0] txf [16];
  logic [7:0] rxf [16];
  logic [3:0] tx_rd, tx_wr, rx_rd, rx_wr;
  logic [4:0] tx_cnt, rx_cnt;
  logic       overrun;

  logic tx_push, tx_pop, rx_push, rx_pop;
  logic [7:0] rx_push_data;

  // ---------------------------------------------------------------- THRE interrupt
  logic thre_ip;
  logic tx_busy;   // serializer active

  // ---------------------------------------------------------------- register read
  logic [7:0] iir, lsr, msr, rd8;
  logic       rda_ip;
  assign rda_ip = (rx_cnt != 0) && ier[0];
  always_comb begin
    if (ier[2] && overrun)       iir = 8'h06;
    else if (rda_ip)             iir = 8'h04;
    else if (thre_ip && ier[1])  iir = 8'h02;
    else                         iir = 8'h01;
    if (fifo_en) iir[7:6] = 2'b11;
    lsr = {1'b0, (tx_cnt == 0) && !tx_busy, (tx_cnt == 0), 3'b000, overrun, (rx_cnt != 0)};
    if (mcr[4]) msr = {mcr[3], mcr[2], mcr[0], mcr[1], 4'b0000};
    else        msr = 8'hB0;   // DCD, DSR, CTS asserted
    unique case (reg_idx)
      3'd0: rd8 = dlab ? dll : rxf[rx_rd];
      3'd1: rd8 = dlab ? dlm : ier;
      3'd2: rd8 = iir;
      3'd3: rd8 = lcr;
      3'd4: rd8 = mcr;
      3'd5: rd8 = lsr;
      3'd6: rd8 = msr;
      default: rd8 = scr;
    endcase
  end
  assign irq = (iir[0] == 1'b0);

  assign tx_push = req && we && reg_idx == 3'd0 && !dlab && (tx_cnt != 5'd16);
  assign rx_pop  = req && !we && reg_idx == 3'd0 && !dlab && (rx_cnt != 0);

  // ---------------------------------------------------------------- serializer
  logic [15:0] div;
  assign div = {dlm, dll};

  logic        tx_start;
  logic [7:0]  tx_byte;
  logic        loopback;
  assign loopback = mcr[4];

  logic [15:0] tx_cnt16;
  logic [3:0]  tx_bit;
  logic [9:0]  tx_shift;
  logic [31:0] sim_delay;

  assign tx_pop   = (tx_cnt != 0) && !tx_busy;
  assign tx_start = tx_pop;
  assign tx_byte  = txf[tx_rd];

  // RX
  logic        rxd_s1, rxd_s2;
  logic        rx_busy;
  logic [15:0] rx_cnt16;
  logic [3:0]  rx_bit;
  logic [7:0]  rx_shift;
  logic        rx_done;

  always_comb begin
    rx_push      = 1'b0;
    rx_push_data = '0;
    if (tx_start && loopback) begin
      rx_push = 1'b1; rx_push_data = tx_byte;
    end else if (SIM && sim_rx_valid) begin
      rx_push = 1'b1; rx_push_data = sim_rx_data;
    end else if (!SIM && rx_done) begin
      rx_push = 1'b1; rx_push_data = rx_shift;
    end
  end

  assign sim_tx_valid = SIM && tx_start && !loopback;
  assign sim_tx_data  = tx_byte;

  always_ff @(posedge clk) begin
    rvalid <= req;
    if (req) rdata <= {24'b0, rd8, 24'b0, rd8};
    if (rst) begin
      ier <= '0; lcr <= 8'h03; mcr <= '0; scr <= '0; dll <= 8'd1; dlm <= '0;
      fifo_en <= 1'b0;
      tx_rd <= '0; tx_wr <= '0; rx_rd <= '0; rx_wr <= '0;
      tx_cnt <= '0; rx_cnt <= '0; overrun <= 1'b0;
      thre_ip <= 1'b0;
      tx_busy <= 1'b0;
      txd <= 1'b1;
      rx_busy <= 1'b0; rx_done <= 1'b0;
      rxd_s1 <= 1'b1; rxd_s2 <= 1'b1;
    end else begin
      // ---- register writes
      if (req && we) begin
        unique case (reg_idx)
          3'd0: if (dlab) dll <= wd;
          3'd1: if (dlab) dlm <= wd; else begin
            ier <= wd & 8'h0F;
            if (wd[1] && !ier[1] && tx_cnt == 0) thre_ip <= 1'b1;
          end
          3'd2: begin
            fifo_en <= wd[0];
            if (wd[1]) begin rx_rd <= '0; rx_wr <= '0; rx_cnt <= '0; end
            if (wd[2]) begin tx_rd <= '0; tx_wr <= '0; tx_cnt <= '0; end
          end
          3'd3: lcr <= wd;
          3'd4: mcr <= wd & 8'h1F;
          3'd7: scr <= wd;
          default: ;
        endcase
      end
      if (req && !we && reg_idx == 3'd2 && iir[3:0] == 4'h2) thre_ip <= 1'b0;
      if (req && !we && reg_idx == 3'd5) overrun <= 1'b0;

      // ---- TX FIFO
      begin
        logic [4:0] c;
        c = tx_cnt;
        if (tx_push) begin txf[tx_wr] <= wd; tx_wr <= tx_wr + 4'd1; c = c + 5'd1; thre_ip <= 1'b0; end
        if (tx_pop)  begin tx_rd <= tx_rd + 4'd1; c = c - 5'd1; if (c == 0) thre_ip <= 1'b1; end
        // FCR TX reset overrides
        if (!(req && we && reg_idx == 3'd2 && wd[2])) tx_cnt <= c;
      end

      // ---- RX FIFO
      begin
        logic [4:0] c;
        c = rx_cnt;
        if (rx_pop) begin rx_rd <= rx_rd + 4'd1; c = c - 5'd1; end
        if (rx_push) begin
          if (c == 5'd16) overrun <= 1'b1;
          else begin rxf[rx_wr] <= rx_push_data; rx_wr <= rx_wr + 4'd1; c = c + 5'd1; end
        end
        if (!(req && we && reg_idx == 3'd2 && wd[1])) rx_cnt <= c;
      end

      // ---- TX serializer
      if (tx_start) begin
        tx_busy <= 1'b1;
        if (SIM || loopback) begin
          sim_delay <= 32'd16;
        end else begin
          tx_shift <= {1'b1, tx_byte, 1'b0};
          tx_bit   <= 4'd0;
          tx_cnt16 <= '0;
        end
      end else if (tx_busy) begin
        if (SIM || loopback) begin
          if (sim_delay == 0) tx_busy <= 1'b0; else sim_delay <= sim_delay - 1;
        end else begin
          txd <= tx_shift[0];
          if (tx_cnt16 == (div << 4) - 16'd1) begin
            tx_cnt16 <= '0;
            tx_shift <= {1'b1, tx_shift[9:1]};
            if (tx_bit == 4'd9) tx_busy <= 1'b0;
            tx_bit <= tx_bit + 4'd1;
          end else begin
            tx_cnt16 <= tx_cnt16 + 16'd1;
          end
        end
      end else begin
        txd <= 1'b1;
      end

      // ---- RX deserializer (16x oversampling via divisor)
      rxd_s1  <= rxd;
      rxd_s2  <= rxd_s1;
      rx_done <= 1'b0;
      if (!rx_busy) begin
        if (!rxd_s2) begin
          rx_busy  <= 1'b1;
          rx_cnt16 <= div << 3;   // half a bit time (8*div)
          rx_bit   <= 4'd0;
        end
      end else begin
        if (rx_cnt16 == 16'd0) begin
          rx_cnt16 <= (div << 4) - 16'd1;
          if (rx_bit == 4'd0) begin
            if (rxd_s2) rx_busy <= 1'b0;           // false start bit
          end else if (rx_bit <= 4'd8) begin
            rx_shift <= {rxd_s2, rx_shift[7:1]};
          end else begin
            rx_busy <= 1'b0;
            rx_done <= 1'b1;
          end
          rx_bit <= rx_bit + 4'd1;
        end else begin
          rx_cnt16 <= rx_cnt16 - 16'd1;
        end
      end
    end
  end
endmodule

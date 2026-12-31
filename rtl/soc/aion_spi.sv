// KianV AION
// RV64GC | 4-Stage In-Order Pipeline
// Initiated by Hirosh Dabui <hirosh@dabui.de>, 2026
// Microarchitecture and RTL autonomously developed by AI.
// SPDX-License-Identifier: Apache-2.0
//
// aion_spi.sv - SPI master, register compatible with the SiFive SPI controller
// ("sifive,spi0") as used by the Linux/U-Boot spi-sifive drivers. Single-lane only,
// 8-entry TX/RX FIFOs, one chip select. Memory-mapped flash mode is not implemented.
module aion_spi (
  input  logic        clk,
  input  logic        rst,
  input  logic        req,
  input  logic [7:0]  addr,
  input  logic        we,
  input  logic [63:0] wdata,
  output logic        rvalid,
  output logic [63:0] rdata,
  output logic        irq,
  output logic        sck,
  output logic        cs_n,
  output logic        mosi,
  input  logic        miso
);
  logic [11:0] sckdiv;
  logic [1:0]  sckmode;   // [0]=pha [1]=pol
  logic        csid;
  logic        csdef;
  logic [1:0]  csmode;    // 0 auto, 2 hold, 3 off
  logic        fmt_lsb, fmt_dir;
  logic [3:0]  fmt_len;
  logic [2:0]  txmark, rxmark;
  logic [1:0]  ie;

  logic [7:0] txf [8];
  logic [7:0] rxf [8];
  logic [2:0] tx_rd, tx_wr, rx_rd, rx_wr;
  logic [3:0] tx_cnt, rx_cnt;

  logic [31:0] wd32;
  assign wd32 = addr[2] ? wdata[63:32] : wdata[31:0];

  // ---------------------------------------------------------------- engine
  logic        busy;
  logic [4:0]  h;          // half-period index within frame
  logic [11:0] hcnt;
  logic [7:0]  sh_out, sh_in;
  logic        frame_rx;   // push to RX FIFO at end of frame

  logic [1:0] ip;
  assign ip  = {(rx_cnt > {1'b0, rxmark}), (tx_cnt < {1'b0, txmark})};
  assign irq = |(ip & ie);

  // chip select
  logic active;
  assign active = (csmode == 2'd2) || (csmode == 2'd0 && busy);
  assign cs_n   = csdef ^ (active && csid == 1'b0);

  assign sck  = busy ? (sckmode[1] ^ (sckmode[0] ? !h[0] : h[0])) : sckmode[1];
  assign mosi = fmt_lsb ? sh_out[0] : sh_out[7];

  // ---------------------------------------------------------------- register read
  logic [31:0] rd32;
  always_comb begin
    unique case (addr)
      8'h00: rd32 = {20'b0, sckdiv};
      8'h04: rd32 = {30'b0, sckmode};
      8'h10: rd32 = {31'b0, csid};
      8'h14: rd32 = {31'b0, csdef};
      8'h18: rd32 = {30'b0, csmode};
      8'h40: rd32 = {12'b0, fmt_len, 12'b0, fmt_dir, fmt_lsb, 2'b00};
      8'h48: rd32 = {tx_cnt == 4'd8, 31'b0};
      8'h4C: rd32 = (rx_cnt == 0) ? 32'h8000_0000 : {24'b0, rxf[rx_rd]};
      8'h50: rd32 = {29'b0, txmark};
      8'h54: rd32 = {29'b0, rxmark};
      8'h70: rd32 = {30'b0, ie};
      8'h74: rd32 = {30'b0, ip};
      default: rd32 = '0;
    endcase
  end

  logic tx_push, rx_pop, tx_pop, rx_push;
  assign tx_push = req && we && addr == 8'h48 && tx_cnt != 4'd8;
  assign rx_pop  = req && !we && addr == 8'h4C && rx_cnt != 0;
  assign tx_pop  = !busy && tx_cnt != 0;

  logic last_half;
  assign last_half = (h == 5'd15) && (hcnt == sckdiv);
  assign rx_push   = busy && last_half && frame_rx;

  always_ff @(posedge clk) begin
    rvalid <= req;
    if (req) rdata <= {rd32, rd32};
    if (rst) begin
      sckdiv <= 12'd3; sckmode <= '0; csid <= '0; csdef <= 1'b1; csmode <= '0;
      fmt_lsb <= 1'b0; fmt_dir <= 1'b0; fmt_len <= 4'd8;
      txmark <= '0; rxmark <= '0; ie <= '0;
      tx_rd <= '0; tx_wr <= '0; rx_rd <= '0; rx_wr <= '0; tx_cnt <= '0; rx_cnt <= '0;
      busy <= 1'b0;
    end else begin
      if (req && we) begin
        unique case (addr)
          8'h00: sckdiv  <= wd32[11:0];
          8'h04: sckmode <= wd32[1:0];
          8'h10: csid    <= wd32[0];
          8'h14: csdef   <= wd32[0];
          8'h18: csmode  <= wd32[1:0];
          8'h40: begin fmt_lsb <= wd32[2]; fmt_dir <= wd32[3]; fmt_len <= wd32[19:16]; end
          8'h50: txmark  <= wd32[2:0];
          8'h54: rxmark  <= wd32[2:0];
          8'h70: ie      <= wd32[1:0];
          default: ;
        endcase
      end

      // FIFOs
      begin
        logic [3:0] c;
        c = tx_cnt;
        if (tx_push) begin txf[tx_wr] <= wd32[7:0]; tx_wr <= tx_wr + 3'd1; c = c + 4'd1; end
        if (tx_pop)  begin tx_rd <= tx_rd + 3'd1; c = c - 4'd1; end
        tx_cnt <= c;
        c = rx_cnt;
        if (rx_pop) begin rx_rd <= rx_rd + 3'd1; c = c - 4'd1; end
        if (rx_push && c != 4'd8) begin
          rxf[rx_wr] <= sh_in;   // last bit was sampled at the end of half 14
          rx_wr <= rx_wr + 3'd1; c = c + 4'd1;
        end
        rx_cnt <= c;
      end

      // engine: 8-bit frames (fmt_len other than 8 is not supported)
      if (tx_pop) begin
        busy     <= 1'b1;
        h        <= '0;
        hcnt     <= '0;
        sh_out   <= txf[tx_rd];
        frame_rx <= !fmt_dir;
      end else if (busy) begin
        if (hcnt == sckdiv) begin
          hcnt <= '0;
          if (!h[0]) begin
            // end of even half: sample
            sh_in <= fmt_lsb ? {miso, sh_in[7:1]} : {sh_in[6:0], miso};
          end else begin
            // end of odd half: shift out next bit
            sh_out <= fmt_lsb ? {1'b0, sh_out[7:1]} : {sh_out[6:0], 1'b0};
          end
          if (h == 5'd15) busy <= 1'b0;
          h <= h + 5'd1;
        end else begin
          hcnt <= hcnt + 12'd1;
        end
      end
    end
  end
endmodule

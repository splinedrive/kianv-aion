// KianV AION
// RV64GC | 4-Stage In-Order Pipeline
// Initiated by Hirosh Dabui <hirosh@dabui.de>, 2026
// Microarchitecture and RTL autonomously developed by AI.
// SPDX-License-Identifier: Apache-2.0
//
// aion_clint.sv - SiFive-compatible core-local interruptor (1 hart).
//   0x0000 msip, 0x4000 mtimecmp, 0xBFF8 mtime. mtime advances every TICK_DIV clocks.
module aion_clint #(
  parameter int TICK_DIV = 50
) (
  input  logic        clk,
  input  logic        rst,
  input  logic        req,
  input  logic [15:0] addr,
  input  logic        we,
  input  logic [63:0] wdata,
  input  logic [7:0]  wstrb,
  output logic        rvalid,
  output logic [63:0] rdata,
  output logic        msip,
  output logic        mtip,
  output logic [63:0] mtime
);
  logic [63:0] mtimecmp;
  logic [$clog2(TICK_DIV+1)-1:0] div;

  function automatic logic [63:0] merge(input logic [63:0] old, input logic [63:0] nw,
                                        input logic [7:0] s);
    for (int b = 0; b < 8; b++) if (s[b]) old[b*8 +: 8] = nw[b*8 +: 8];
    merge = old;
  endfunction

  assign mtip = (mtime >= mtimecmp);

  always_ff @(posedge clk) begin
    rvalid <= req;
    if (rst) begin
      msip     <= 1'b0;
      mtimecmp <= '1;
      mtime    <= '0;
      div      <= '0;
    end else begin
      if (div == $bits(div)'(TICK_DIV - 1)) begin
        div   <= '0;
        mtime <= mtime + 64'd1;
      end else begin
        div <= div + 1'b1;
      end
      if (req) begin
        unique case (addr[15:3])
          13'h0000: begin
            rdata <= {63'b0, msip};
            if (we && wstrb[0]) msip <= wdata[0];
          end
          13'h0800: begin   // 0x4000
            rdata <= mtimecmp;
            if (we) mtimecmp <= merge(mtimecmp, wdata, wstrb);
          end
          13'h17FF: begin   // 0xBFF8
            rdata <= mtime;
            if (we) mtime <= merge(mtime, wdata, wstrb);
          end
          default: rdata <= '0;
        endcase
      end
    end
  end
endmodule

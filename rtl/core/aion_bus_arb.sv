// KianV AION
// RV64GC | 4-Stage In-Order Pipeline
// Initiated by Hirosh Dabui <hirosh@dabui.de>, 2026
// Microarchitecture and RTL autonomously developed by AI.
// SPDX-License-Identifier: Apache-2.0
//
// aion_bus_arb.sv - fixed-priority arbiter for the core's three bus masters.
// Master 0 (PTW) > master 1 (LSU) > master 2 (fetch). One transaction at a time;
// the grant is held until the last response beat.
module aion_bus_arb (
  input  logic        clk,
  input  logic        rst,
  // masters
  input  logic [2:0]  m_req,
  input  logic [55:0] m_addr  [3],
  input  logic [2:0]  m_we,
  input  logic [63:0] m_wdata [3],
  input  logic [7:0]  m_wstrb [3],
  input  logic [2:0]  m_len   [3],
  input  logic [1:0]  m_size  [3],
  output logic [2:0]  m_gnt,
  output logic [2:0]  m_rvalid,
  // shared response data/flags
  output logic [63:0] rdata,
  output logic        rlast,
  output logic        rerr,
  // downstream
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
  input  logic        bus_err
);
  logic       busy;
  logic [1:0] owner;
  logic [1:0] sel;

  always_comb begin
    if (m_req[0])      sel = 2'd0;
    else if (m_req[1]) sel = 2'd1;
    else               sel = 2'd2;
  end

  assign bus_req   = !busy && (|m_req);
  assign bus_addr  = m_addr[sel];
  assign bus_we    = m_we[sel];
  assign bus_wdata = m_wdata[sel];
  assign bus_wstrb = m_wstrb[sel];
  assign bus_len   = m_len[sel];
  assign bus_size  = m_size[sel];

  always_comb begin
    m_gnt = '0;
    if (bus_req && bus_ready) m_gnt[sel] = 1'b1;
    m_rvalid = '0;
    if (busy && bus_rvalid) m_rvalid[owner] = 1'b1;
  end

  assign rdata = bus_rdata;
  assign rlast = bus_rlast;
  assign rerr  = bus_err;

  always_ff @(posedge clk) begin
    if (rst) begin
      busy <= 1'b0;
    end else if (!busy) begin
      if (bus_req && bus_ready) begin
        busy  <= 1'b1;
        owner <= sel;
      end
    end else if (bus_rvalid && bus_rlast) begin
      busy <= 1'b0;
    end
  end
endmodule

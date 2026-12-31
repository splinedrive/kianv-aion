// KianV AION
// RV64GC | 4-Stage In-Order Pipeline
// Initiated by Hirosh Dabui <hirosh@dabui.de>, 2026
// Microarchitecture and RTL autonomously developed by AI.
// SPDX-License-Identifier: Apache-2.0
//
// aion_mig_bridge.sv - core bus (clk) -> Xilinx MIG 7-series user interface (ui_clk).
// One transaction at a time; request/response cross clock domains with a toggle
// handshake (the data registers are held stable while the toggle propagates).
// DDR3 x16, 4:1 PHY: one MIG transaction = 128 bits (16 bytes).
//  - single-beat read : one MIG read, select 64-bit half
//  - 8-beat line read : four MIG reads (64 bytes)
//  - single-beat write: one masked MIG write
module aion_mig_bridge #(
  parameter int APP_AW = 28
) (
  // core side
  input  logic        clk,
  input  logic        rst,
  input  logic        req,
  input  logic [55:0] addr,
  input  logic        we,
  input  logic [63:0] wdata,
  input  logic [7:0]  wstrb,
  input  logic [2:0]  len,
  output logic        ready,
  output logic        rvalid,
  output logic [63:0] rdata,
  output logic        rlast,

  // MIG side
  input  logic              ui_clk,
  input  logic              ui_rst,
  output logic [APP_AW-1:0] app_addr,
  output logic [2:0]        app_cmd,
  output logic              app_en,
  input  logic              app_rdy,
  output logic [127:0]      app_wdf_data,
  output logic              app_wdf_end,
  output logic [15:0]       app_wdf_mask,
  output logic              app_wdf_wren,
  input  logic              app_wdf_rdy,
  input  logic [127:0]      app_rd_data,
  input  logic              app_rd_data_valid
);
  // ================================================================ core domain
  logic [2:0] ack_sync;
  logic        req_tog;
  logic        ack_seen;
  logic [27:0] q_addr;
  logic        q_we;
  logic [63:0] q_wdata;
  logic [7:0]  q_wstrb;
  logic        q_line;

  typedef enum logic [1:0] {C_IDLE, C_WAIT, C_RESP} cstate_e;
  cstate_e cst;
  logic [2:0] beat;

  logic [63:0] resp [8];      // written in ui_clk domain, read after handshake

  assign ready = (cst == C_IDLE);

  logic ack_tog_ui;
  always_ff @(posedge clk) begin
    if (rst) begin
      cst      <= C_IDLE;
      req_tog  <= 1'b0;
      ack_seen <= 1'b0;
      rvalid   <= 1'b0;
      rlast    <= 1'b0;
    end else begin
      rvalid <= 1'b0;
      rlast  <= 1'b0;
      unique case (cst)
        C_IDLE: if (req) begin
          q_addr  <= addr[27:0];
          q_we    <= we;
          q_wdata <= wdata;
          q_wstrb <= wstrb;
          q_line  <= (len != 3'd0);
          req_tog <= !req_tog;
          cst     <= C_WAIT;
        end
        C_WAIT: if (ack_sync[2] != ack_seen) begin
          ack_seen <= ack_sync[2];
          beat     <= 3'd0;
          cst      <= C_RESP;
        end
        C_RESP: begin
          rvalid <= 1'b1;
          if (q_we) begin
            rdata <= '0;
            rlast <= 1'b1;
            cst   <= C_IDLE;
          end else if (!q_line) begin
            rdata <= resp[{2'b00, q_addr[3]}];
            rlast <= 1'b1;
            cst   <= C_IDLE;
          end else begin
            rdata <= resp[beat];
            beat  <= beat + 3'd1;
            if (beat == 3'd7) begin
              rlast <= 1'b1;
              cst   <= C_IDLE;
            end
          end
        end
        default: cst <= C_IDLE;
      endcase
    end
  end

  // ack toggle synchroniser (core domain)
  (* ASYNC_REG = "TRUE" *) logic [2:0] ack_s;
  always_ff @(posedge clk) ack_s <= {ack_s[1:0], ack_tog_ui};
  assign ack_sync = ack_s;

  // ================================================================ ui_clk domain
  (* ASYNC_REG = "TRUE" *) logic [2:0] req_s;
  logic       req_seen;
  logic       ack_tog;
  assign ack_tog_ui = ack_tog;

  typedef enum logic [2:0] {U_IDLE, U_RD_CMD, U_RD_DATA, U_WR, U_DONE} ustate_e;
  ustate_e ust;
  logic [1:0] cmd_cnt, dat_cnt;
  logic [1:0] n_txn;          // number of MIG transactions - 1
  logic       wr_cmd_done, wr_dat_done;

  always_ff @(posedge ui_clk) req_s <= {req_s[1:0], req_tog};

  // MIG addresses are in 16-bit units; 16-byte transactions are 8-aligned
  logic [27:0] base16;
  assign base16 = q_line ? {q_addr[27:6], 6'b0} : {q_addr[27:4], 4'b0};

  always_comb begin
    app_addr     = APP_AW'({base16[27:1]} + {cmd_cnt, 3'b000});
    app_cmd      = (ust == U_WR) ? 3'b000 : 3'b001;
    app_en       = (ust == U_RD_CMD) || (ust == U_WR && !wr_cmd_done);
    app_wdf_data = {q_wdata, q_wdata};
    app_wdf_mask = q_addr[3] ? {~q_wstrb, 8'hFF} : {8'hFF, ~q_wstrb};
    app_wdf_wren = (ust == U_WR) && !wr_dat_done;
    app_wdf_end  = app_wdf_wren;
  end

  always_ff @(posedge ui_clk) begin
    if (ui_rst) begin
      ust      <= U_IDLE;
      req_seen <= 1'b0;
      ack_tog  <= 1'b0;
    end else begin
      unique case (ust)
        U_IDLE: if (req_s[2] != req_seen) begin
          req_seen <= req_s[2];
          cmd_cnt  <= '0;
          dat_cnt  <= '0;
          n_txn    <= q_line ? 2'd3 : 2'd0;
          wr_cmd_done <= 1'b0;
          wr_dat_done <= 1'b0;
          ust      <= q_we ? U_WR : U_RD_CMD;
        end
        U_RD_CMD: if (app_rdy) begin
          if (cmd_cnt == n_txn) ust <= U_RD_DATA;
          cmd_cnt <= cmd_cnt + 2'd1;
        end
        U_WR: begin
          logic cd, dd;
          cd = wr_cmd_done || app_rdy;
          dd = wr_dat_done || app_wdf_rdy;
          wr_cmd_done <= cd;
          wr_dat_done <= dd;
          if (cd && dd) ust <= U_DONE;
        end
        U_DONE: begin
          ack_tog <= !ack_tog;
          ust     <= U_IDLE;
        end
        default: ust <= U_IDLE;
      endcase
      // read data returns in order, possibly while commands are still issuing
      if ((ust == U_RD_CMD || ust == U_RD_DATA) && app_rd_data_valid) begin
        resp[{dat_cnt, 1'b0}] <= app_rd_data[63:0];
        resp[{dat_cnt, 1'b1}] <= app_rd_data[127:64];
        dat_cnt <= dat_cnt + 2'd1;
        if (dat_cnt == n_txn) begin
          ack_tog <= !ack_tog;
          ust     <= U_IDLE;
        end
      end
    end
  end
endmodule

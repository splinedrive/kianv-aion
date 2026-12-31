// KianV AION
// RV64GC | 4-Stage In-Order Pipeline
// Initiated by Hirosh Dabui <hirosh@dabui.de>, 2026
// Microarchitecture and RTL autonomously developed by AI.
// SPDX-License-Identifier: Apache-2.0
//
// aion_ptw.sv - Sv39 hardware page table walker.
// Reads PTEs with single-beat uncached bus reads. Does not update A/D bits:
// a leaf with A=0 is reported as a page fault (D is checked by the requester).
module aion_ptw
  import aion_pkg::*;
#(
  parameter int PMP_N = 16
) (
  input  logic        clk,
  input  logic        rst,
  // request
  input  logic        req,
  input  logic [26:0] req_vpn,
  input  logic [43:0] satp_ppn,
  input  logic [7:0]  pmp_cfg  [PMP_N],
  input  logic [53:0] pmp_addr [PMP_N],
  output logic        done,          // one-cycle pulse
  output logic        page_fault,
  output logic        access_fault,
  output logic [43:0] pte_ppn,
  output logic [1:0]  pte_level,
  output logic [7:0]  pte_flags,
  // bus master
  output logic        bus_req,
  output logic [55:0] bus_addr,
  input  logic        bus_gnt,
  input  logic        bus_rvalid,
  input  logic [63:0] bus_rdata,
  input  logic        bus_err
);
  typedef enum logic [1:0] {S_IDLE, S_ADDR, S_WAIT, S_DONE} state_e;
  state_e state;

  logic [1:0]  level;
  logic [55:0] pte_addr;
  logic [26:0] vpn_q;

  logic pmp_ok;
  aion_pmp #(.N(PMP_N)) u_pmp (
    .paddr(pte_addr), .priv(PRV_S), .rd(1'b1), .wr(1'b0), .ex(1'b0),
    .cfg(pmp_cfg), .addr(pmp_addr), .ok(pmp_ok)
  );

  assign bus_req  = (state == S_ADDR) && pmp_ok;
  assign bus_addr = pte_addr;

  function automatic logic [8:0] vpn_part(input logic [26:0] v, input logic [1:0] l);
    return (l == 2'd2) ? v[26:18] : (l == 2'd1) ? v[17:9] : v[8:0];
  endfunction

  always_ff @(posedge clk) begin
    done <= 1'b0;
    if (rst) begin
      state <= S_IDLE;
    end else begin
      unique case (state)
        S_IDLE: if (req) begin
          vpn_q        <= req_vpn;
          level        <= 2'd2;
          pte_addr     <= {satp_ppn, req_vpn[26:18], 3'b000};
          page_fault   <= 1'b0;
          access_fault <= 1'b0;
          state        <= S_ADDR;
        end
        S_ADDR: begin
          if (!pmp_ok) begin
            access_fault <= 1'b1;
            done  <= 1'b1;
            state <= S_DONE;
          end else if (bus_gnt) begin
            state <= S_WAIT;
          end
        end
        S_WAIT: if (bus_rvalid) begin
          logic [63:0] pte;
          pte = bus_rdata;
          if (bus_err) begin
            access_fault <= 1'b1;
            done  <= 1'b1;
            state <= S_DONE;
          end else if (!pte[0] || (!pte[1] && pte[2]) || pte[63:54] != 10'd0) begin
            page_fault <= 1'b1;            // invalid, W-only, or reserved/PBMT/N bits
            done  <= 1'b1;
            state <= S_DONE;
          end else if (pte[1] || pte[3]) begin
            // leaf
            pte_ppn   <= pte[53:10];
            pte_level <= level;
            pte_flags <= pte[7:0];
            if ((level == 2'd2 && pte[27:10] != 18'd0) ||
                (level == 2'd1 && pte[18:10] != 9'd0)  ||
                !pte[6])                                  // misaligned superpage or A=0
              page_fault <= 1'b1;
            done  <= 1'b1;
            state <= S_DONE;
          end else begin
            // pointer to next level
            if (level == 2'd0) begin
              page_fault <= 1'b1;
              done  <= 1'b1;
              state <= S_DONE;
            end else begin
              level    <= level - 2'd1;
              pte_addr <= {pte[53:10], vpn_part(vpn_q, level - 2'd1), 3'b000};
              state    <= S_ADDR;
            end
          end
        end
        S_DONE: state <= S_IDLE;     // requester drops req after done
        default: state <= S_IDLE;
      endcase
    end
  end
endmodule

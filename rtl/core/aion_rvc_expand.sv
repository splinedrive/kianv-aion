// KianV AION
// RV64GC | 4-Stage In-Order Pipeline
// Initiated by Hirosh Dabui <hirosh@dabui.de>, 2026
// Microarchitecture and RTL autonomously developed by AI.
// SPDX-License-Identifier: Apache-2.0
//
// aion_rvc_expand.sv - expand RV64C 16-bit instructions into their 32-bit equivalents.
// Illegal/reserved encodings expand to 32'h0 (which the decoder treats as illegal).
module aion_rvc_expand (
  input  logic [15:0] c,
  output logic [31:0] i
);
  localparam logic [6:0] LOAD = 7'b0000011, LOADFP = 7'b0000111, OPIMM = 7'b0010011,
                         OPIMM32 = 7'b0011011, STORE = 7'b0100011, STOREFP = 7'b0100111,
                         OP = 7'b0110011, OP32 = 7'b0111011, LUI = 7'b0110111,
                         BRANCH = 7'b1100011, JALR = 7'b1100111, JAL = 7'b1101111;

  logic [4:0] rd, rs2, rdp, rs1p, rs2p;
  assign rd   = c[11:7];
  assign rs2  = c[6:2];
  assign rdp  = {2'b01, c[4:2]};
  assign rs1p = {2'b01, c[9:7]};
  assign rs2p = {2'b01, c[4:2]};

  // immediates
  logic [11:0] imm6;      // sign-extended 6-bit immediate (c.addi, c.li, ...)
  logic [11:0] addi4spn;
  logic [11:0] off_d;     // C.LD/C.SD/C.FLD/C.FSD offset
  logic [11:0] off_w;     // C.LW/C.SW offset
  logic [11:0] addi16sp;
  logic [19:0] lui_imm;
  logic [20:0] j_off;
  logic [12:0] b_off;
  logic [11:0] ldsp, lwsp, sdsp, swsp;

  assign imm6     = {{7{c[12]}}, c[6:2]};
  assign addi4spn = {2'b0, c[10:7], c[12:11], c[5], c[6], 2'b00};
  assign off_d    = {4'b0, c[6:5], c[12:10], 3'b000};
  assign off_w    = {5'b0, c[5], c[12:10], c[6], 2'b00};
  assign addi16sp = {{3{c[12]}}, c[4:3], c[5], c[2], c[6], 4'b0000};
  assign lui_imm  = {{15{c[12]}}, c[6:2]};
  assign j_off    = {{10{c[12]}}, c[8], c[10:9], c[6], c[7], c[2], c[11], c[5:3], 1'b0};
  assign b_off    = {{5{c[12]}}, c[6:5], c[2], c[11:10], c[4:3], 1'b0};
  assign ldsp     = {3'b0, c[4:2], c[12], c[6:5], 3'b000};
  assign lwsp     = {4'b0, c[3:2], c[12], c[6:4], 2'b00};
  assign sdsp     = {3'b0, c[9:7], c[12:10], 3'b000};
  assign swsp     = {4'b0, c[8:7], c[12:9], 2'b00};

  function automatic logic [31:0] itype(input logic [11:0] imm, input logic [4:0] rs1,
                                        input logic [2:0] f3, input logic [4:0] rd_,
                                        input logic [6:0] op);
    return {imm, rs1, f3, rd_, op};
  endfunction
  function automatic logic [31:0] stype(input logic [11:0] imm, input logic [4:0] rs2_,
                                        input logic [4:0] rs1, input logic [2:0] f3,
                                        input logic [6:0] op);
    return {imm[11:5], rs2_, rs1, f3, imm[4:0], op};
  endfunction
  function automatic logic [31:0] rtype(input logic [6:0] f7, input logic [4:0] rs2_,
                                        input logic [4:0] rs1, input logic [2:0] f3,
                                        input logic [4:0] rd_, input logic [6:0] op);
    return {f7, rs2_, rs1, f3, rd_, op};
  endfunction
  function automatic logic [31:0] btype(input logic [12:0] off, input logic [4:0] rs1,
                                        input logic [2:0] f3);
    return {off[12], off[10:5], 5'd0, rs1, f3, off[4:1], off[11], BRANCH};
  endfunction

  always_comb begin
    i = 32'h0;
    unique case (c[1:0])
      2'b00: unique case (c[15:13])
        3'b000: if (addi4spn != 12'd0) i = itype(addi4spn, 5'd2, 3'b000, rdp, OPIMM);
        3'b001: i = itype(off_d, rs1p, 3'b011, rdp, LOADFP);   // c.fld
        3'b010: i = itype(off_w, rs1p, 3'b010, rdp, LOAD);     // c.lw
        3'b011: i = itype(off_d, rs1p, 3'b011, rdp, LOAD);     // c.ld
        3'b101: i = stype(off_d, rs2p, rs1p, 3'b011, STOREFP); // c.fsd
        3'b110: i = stype(off_w, rs2p, rs1p, 3'b010, STORE);   // c.sw
        3'b111: i = stype(off_d, rs2p, rs1p, 3'b011, STORE);   // c.sd
        default: ;
      endcase
      2'b01: unique case (c[15:13])
        3'b000: i = itype(imm6, rd, 3'b000, rd, OPIMM);                  // c.addi / c.nop
        3'b001: if (rd != 5'd0) i = itype(imm6, rd, 3'b000, rd, OPIMM32); // c.addiw
        3'b010: i = itype(imm6, 5'd0, 3'b000, rd, OPIMM);                // c.li
        3'b011: begin
          if (rd == 5'd2) begin
            if (addi16sp != 12'd0) i = itype(addi16sp, 5'd2, 3'b000, 5'd2, OPIMM);
          end else if ({c[12], c[6:2]} != 6'd0) begin
            i = {lui_imm, rd, LUI};                                       // c.lui
          end
        end
        3'b100: unique case (c[11:10])
          2'b00: i = {6'b000000, c[12], c[6:2], rs1p, 3'b101, rs1p, OPIMM};   // c.srli
          2'b01: i = {6'b010000, c[12], c[6:2], rs1p, 3'b101, rs1p, OPIMM};   // c.srai
          2'b10: i = itype(imm6, rs1p, 3'b111, rs1p, OPIMM);                  // c.andi
          2'b11: begin
            if (!c[12]) begin
              unique case (c[6:5])
                2'b00: i = rtype(7'b0100000, rs2p, rs1p, 3'b000, rs1p, OP);   // c.sub
                2'b01: i = rtype(7'b0000000, rs2p, rs1p, 3'b100, rs1p, OP);   // c.xor
                2'b10: i = rtype(7'b0000000, rs2p, rs1p, 3'b110, rs1p, OP);   // c.or
                2'b11: i = rtype(7'b0000000, rs2p, rs1p, 3'b111, rs1p, OP);   // c.and
              endcase
            end else begin
              unique case (c[6:5])
                2'b00: i = rtype(7'b0100000, rs2p, rs1p, 3'b000, rs1p, OP32); // c.subw
                2'b01: i = rtype(7'b0000000, rs2p, rs1p, 3'b000, rs1p, OP32); // c.addw
                default: ;
              endcase
            end
          end
        endcase
        3'b101: i = {j_off[20], j_off[10:1], j_off[11], j_off[19:12], 5'd0, JAL}; // c.j
        3'b110: i = btype(b_off, rs1p, 3'b000);                                   // c.beqz
        3'b111: i = btype(b_off, rs1p, 3'b001);                                   // c.bnez
      endcase
      2'b10: unique case (c[15:13])
        3'b000: i = {6'b000000, c[12], c[6:2], rd, 3'b001, rd, OPIMM};             // c.slli
        3'b001: i = itype(ldsp, 5'd2, 3'b011, rd, LOADFP);                         // c.fldsp
        3'b010: if (rd != 5'd0) i = itype(lwsp, 5'd2, 3'b010, rd, LOAD);           // c.lwsp
        3'b011: if (rd != 5'd0) i = itype(ldsp, 5'd2, 3'b011, rd, LOAD);           // c.ldsp
        3'b100: begin
          if (!c[12]) begin
            if (rs2 == 5'd0) begin
              if (rd != 5'd0) i = itype(12'd0, rd, 3'b000, 5'd0, JALR);            // c.jr
            end else begin
              i = rtype(7'b0, rs2, 5'd0, 3'b000, rd, OP);                          // c.mv
            end
          end else begin
            if (rs2 == 5'd0) begin
              if (rd == 5'd0) i = 32'h0010_0073;                                   // c.ebreak
              else            i = itype(12'd0, rd, 3'b000, 5'd1, JALR);            // c.jalr
            end else begin
              i = rtype(7'b0, rs2, rd, 3'b000, rd, OP);                            // c.add
            end
          end
        end
        3'b101: i = stype(sdsp, rs2, 5'd2, 3'b011, STOREFP);                       // c.fsdsp
        3'b110: i = stype(swsp, rs2, 5'd2, 3'b010, STORE);                         // c.swsp
        3'b111: i = stype(sdsp, rs2, 5'd2, 3'b011, STORE);                         // c.sdsp
      endcase
      default: i = 32'h0;
    endcase
  end
endmodule

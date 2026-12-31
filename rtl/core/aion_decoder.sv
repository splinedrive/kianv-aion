// KianV AION
// RV64GC | 4-Stage In-Order Pipeline
// Initiated by Hirosh Dabui <hirosh@dabui.de>, 2026
// Microarchitecture and RTL autonomously developed by AI.
// SPDX-License-Identifier: Apache-2.0
//
// aion_decoder.sv - RV64IMAFD + Zicsr + Zifencei instruction decoder (32-bit encodings)
module aion_decoder
  import aion_pkg::*;
(
  input  logic [31:0] insn,
  output decoded_t    d
);
  logic [6:0] opcode;
  logic [2:0] f3;
  logic [6:0] f7;
  logic [4:0] rs1, rs2, rd;

  assign opcode = insn[6:0];
  assign f3     = insn[14:12];
  assign f7     = insn[31:25];
  assign rs1    = insn[19:15];
  assign rs2    = insn[24:20];
  assign rd     = insn[11:7];

  logic [63:0] imm_i, imm_s, imm_b, imm_u, imm_j;
  assign imm_i = {{52{insn[31]}}, insn[31:20]};
  assign imm_s = {{52{insn[31]}}, insn[31:25], insn[11:7]};
  assign imm_b = {{51{insn[31]}}, insn[31], insn[7], insn[30:25], insn[11:8], 1'b0};
  assign imm_u = {{32{insn[31]}}, insn[31:12], 12'b0};
  assign imm_j = {{43{insn[31]}}, insn[31], insn[19:12], insn[20], insn[30:21], 1'b0};

  always_comb begin
    d = '0;
    d.rs1 = rs1;
    d.rs2 = rs2;
    d.rs3 = insn[31:27];
    d.rd  = rd;
    d.alu_op = ALU_ADD;
    d.unit = EX_NONE;
    d.mem_op = MEM_NONE;
    d.amo_op = AMO_SWAP;
    d.fpu_op = FPU_ADD;
    d.sys_op = SYS_NONE;
    d.br_funct3 = f3;
    d.md_op = f3;
    d.fp_rm = f3;
    d.csr_addr = insn[31:20];
    d.mem_size = f3[1:0];
    d.mem_unsigned = f3[2];

    unique case (opcode)
      // ---------------------------------------------------------- integer
      OP_LUI: begin
        d.valid_insn = 1'b1;
        d.rd_en = 1'b1; d.imm = imm_u; d.op_b_imm = 1'b1;
        d.alu_op = ALU_PASSB; d.unit = EX_ALU;
      end
      OP_AUIPC: begin
        d.valid_insn = 1'b1;
        d.rd_en = 1'b1; d.imm = imm_u; d.op_a_pc = 1'b1; d.op_b_imm = 1'b1;
        d.unit = EX_ALU;
      end
      OP_JAL: begin
        d.valid_insn = 1'b1;
        d.rd_en = 1'b1; d.imm = imm_j; d.is_jal = 1'b1; d.unit = EX_PCLINK;
      end
      OP_JALR: begin
        d.valid_insn = (f3 == 3'b000);
        d.rd_en = 1'b1; d.rs1_en = 1'b1; d.imm = imm_i; d.is_jalr = 1'b1;
        d.unit = EX_PCLINK;
      end
      OP_BRANCH: begin
        d.valid_insn = (f3 != 3'b010) && (f3 != 3'b011);
        d.rs1_en = 1'b1; d.rs2_en = 1'b1; d.imm = imm_b; d.is_branch = 1'b1;
      end
      OP_LOAD: begin
        d.valid_insn = (f3 != 3'b111);
        d.rd_en = 1'b1; d.rs1_en = 1'b1; d.imm = imm_i; d.mem_op = MEM_LOAD;
      end
      OP_STORE: begin
        d.valid_insn = !f3[2];
        d.rs1_en = 1'b1; d.rs2_en = 1'b1; d.imm = imm_s; d.mem_op = MEM_STORE;
      end
      OP_OP_IMM: begin
        d.rd_en = 1'b1; d.rs1_en = 1'b1; d.imm = imm_i; d.op_b_imm = 1'b1;
        d.unit = EX_ALU; d.valid_insn = 1'b1;
        unique case (f3)
          3'b000: d.alu_op = ALU_ADD;
          3'b010: d.alu_op = ALU_SLT;
          3'b011: d.alu_op = ALU_SLTU;
          3'b100: d.alu_op = ALU_XOR;
          3'b110: d.alu_op = ALU_OR;
          3'b111: d.alu_op = ALU_AND;
          3'b001: begin d.alu_op = ALU_SLL; d.valid_insn = (insn[31:26] == 6'b000000); end
          3'b101: begin
            d.alu_op = insn[30] ? ALU_SRA : ALU_SRL;
            d.valid_insn = (insn[31] == 1'b0) && (insn[29:26] == 4'b0000);
          end
        endcase
      end
      OP_OP_IMM32: begin
        d.rd_en = 1'b1; d.rs1_en = 1'b1; d.imm = imm_i; d.op_b_imm = 1'b1;
        d.unit = EX_ALU; d.word_op = 1'b1;
        unique case (f3)
          3'b000: begin d.alu_op = ALU_ADD; d.valid_insn = 1'b1; end
          3'b001: begin d.alu_op = ALU_SLL; d.valid_insn = (f7 == 7'b0000000); end
          3'b101: begin
            d.alu_op = insn[30] ? ALU_SRA : ALU_SRL;
            d.valid_insn = (f7 == 7'b0000000) || (f7 == 7'b0100000);
          end
          default: d.valid_insn = 1'b0;
        endcase
      end
      OP_OP, OP_OP32: begin
        d.rd_en = 1'b1; d.rs1_en = 1'b1; d.rs2_en = 1'b1;
        d.word_op = (opcode == OP_OP32);
        if (f7 == 7'b0000001) begin
          d.unit = EX_MULDIV;
          // OP32: only MULW(0), DIVW(4), DIVUW(5), REMW(6), REMUW(7)
          d.valid_insn = (opcode == OP_OP) || (f3 == 3'b000) || f3[2];
        end else begin
          d.unit = EX_ALU;
          unique case ({f7, f3})
            {7'b0000000, 3'b000}: begin d.alu_op = ALU_ADD;  d.valid_insn = 1'b1; end
            {7'b0100000, 3'b000}: begin d.alu_op = ALU_SUB;  d.valid_insn = 1'b1; end
            {7'b0000000, 3'b001}: begin d.alu_op = ALU_SLL;  d.valid_insn = 1'b1; end
            {7'b0000000, 3'b010}: begin d.alu_op = ALU_SLT;  d.valid_insn = (opcode == OP_OP); end
            {7'b0000000, 3'b011}: begin d.alu_op = ALU_SLTU; d.valid_insn = (opcode == OP_OP); end
            {7'b0000000, 3'b100}: begin d.alu_op = ALU_XOR;  d.valid_insn = (opcode == OP_OP); end
            {7'b0000000, 3'b101}: begin d.alu_op = ALU_SRL;  d.valid_insn = 1'b1; end
            {7'b0100000, 3'b101}: begin d.alu_op = ALU_SRA;  d.valid_insn = 1'b1; end
            {7'b0000000, 3'b110}: begin d.alu_op = ALU_OR;   d.valid_insn = (opcode == OP_OP); end
            {7'b0000000, 3'b111}: begin d.alu_op = ALU_AND;  d.valid_insn = (opcode == OP_OP); end
            default: d.valid_insn = 1'b0;
          endcase
        end
      end
      OP_MISC_MEM: begin
        if (f3 == 3'b000) begin
          d.valid_insn = 1'b1; d.sys_op = SYS_FENCE;
        end else if (f3 == 3'b001) begin
          d.valid_insn = 1'b1; d.sys_op = SYS_FENCEI;
        end
      end
      OP_SYSTEM: begin
        if (f3 == 3'b000) begin
          if (f7 == 7'b0001001 && rd == 5'd0) begin
            d.valid_insn = 1'b1; d.sys_op = SYS_SFENCE; d.rs1_en = 1'b1; d.rs2_en = 1'b1;
          end else if (rs1 == 5'd0 && rd == 5'd0) begin
            unique case (insn[31:20])
              12'h000: begin d.valid_insn = 1'b1; d.sys_op = SYS_ECALL;  end
              12'h001: begin d.valid_insn = 1'b1; d.sys_op = SYS_EBREAK; end
              12'h102: begin d.valid_insn = 1'b1; d.sys_op = SYS_SRET;   end
              12'h302: begin d.valid_insn = 1'b1; d.sys_op = SYS_MRET;   end
              12'h105: begin d.valid_insn = 1'b1; d.sys_op = SYS_WFI;    end
              default: ;
            endcase
          end
        end else if (f3 != 3'b100) begin
          d.valid_insn = 1'b1; d.sys_op = SYS_CSR; d.rd_en = 1'b1;
          d.csr_op = f3[1:0]; d.csr_imm = f3[2];
          d.rs1_en = !f3[2];
          d.imm = {59'b0, rs1};
        end
      end
      // ---------------------------------------------------------- atomics
      OP_AMO: begin
        d.rd_en = 1'b1; d.rs1_en = 1'b1; d.mem_size = f3[1:0];
        d.valid_insn = (f3 == 3'b010) || (f3 == 3'b011);
        unique case (insn[31:27])
          5'b00010: begin d.mem_op = MEM_LR; if (rs2 != 5'd0) d.valid_insn = 1'b0; end
          5'b00011: begin d.mem_op = MEM_SC;  d.rs2_en = 1'b1; end
          5'b00001: begin d.mem_op = MEM_AMO; d.rs2_en = 1'b1; d.amo_op = AMO_SWAP; end
          5'b00000: begin d.mem_op = MEM_AMO; d.rs2_en = 1'b1; d.amo_op = AMO_ADD;  end
          5'b00100: begin d.mem_op = MEM_AMO; d.rs2_en = 1'b1; d.amo_op = AMO_XOR;  end
          5'b01100: begin d.mem_op = MEM_AMO; d.rs2_en = 1'b1; d.amo_op = AMO_AND;  end
          5'b01000: begin d.mem_op = MEM_AMO; d.rs2_en = 1'b1; d.amo_op = AMO_OR;   end
          5'b10000: begin d.mem_op = MEM_AMO; d.rs2_en = 1'b1; d.amo_op = AMO_MIN;  end
          5'b10100: begin d.mem_op = MEM_AMO; d.rs2_en = 1'b1; d.amo_op = AMO_MAX;  end
          5'b11000: begin d.mem_op = MEM_AMO; d.rs2_en = 1'b1; d.amo_op = AMO_MINU; end
          5'b11100: begin d.mem_op = MEM_AMO; d.rs2_en = 1'b1; d.amo_op = AMO_MAXU; end
          default:  d.valid_insn = 1'b0;
        endcase
        d.mem_unsigned = 1'b0;
      end
      // ---------------------------------------------------------- floating point
      OP_LOAD_FP: begin
        d.valid_insn = (f3 == 3'b010) || (f3 == 3'b011);
        d.is_fp = 1'b1;
        d.rd_en = 1'b1; d.rd_fp = 1'b1; d.rs1_en = 1'b1; d.imm = imm_i;
        d.mem_op = MEM_LOAD; d.mem_unsigned = 1'b1; d.fp_dbl = f3[0];
      end
      OP_STORE_FP: begin
        d.valid_insn = (f3 == 3'b010) || (f3 == 3'b011);
        d.is_fp = 1'b1;
        d.rs1_en = 1'b1; d.rs2_en = 1'b1; d.rs2_fp = 1'b1; d.imm = imm_s;
        d.mem_op = MEM_STORE; d.fp_dbl = f3[0];
      end
      OP_MADD, OP_MSUB, OP_NMSUB, OP_NMADD: begin
        d.valid_insn = (insn[26:25] == 2'b00 || insn[26:25] == 2'b01) &&
                       (f3 != 3'b101) && (f3 != 3'b110);
        d.is_fp = 1'b1; d.unit = EX_FPU; d.fp_dbl = insn[25];
        d.rs1_en = 1'b1; d.rs2_en = 1'b1; d.rs3_en = 1'b1;
        d.rs1_fp = 1'b1; d.rs2_fp = 1'b1;
        d.rd_en = 1'b1; d.rd_fp = 1'b1;
        unique case (opcode)
          OP_MADD:  d.fpu_op = FPU_MADD;
          OP_MSUB:  d.fpu_op = FPU_MSUB;
          OP_NMSUB: d.fpu_op = FPU_NMSUB;
          default:  d.fpu_op = FPU_NMADD;
        endcase
      end
      OP_OP_FP: begin
        logic rm_ok;
        rm_ok = (f3 != 3'b101) && (f3 != 3'b110);
        d.is_fp = 1'b1; d.unit = EX_FPU; d.fp_dbl = f7[0];
        d.rs1_en = 1'b1; d.rs1_fp = 1'b1;
        d.rd_en = 1'b1; d.rd_fp = 1'b1;
        d.fp_cvt_int = rs2[1:0];
        if (f7[1] == 1'b0) begin   // only S and D formats
          unique case (f7[6:2])
            5'b00000: begin d.fpu_op = FPU_ADD; d.rs2_en = 1'b1; d.rs2_fp = 1'b1; d.valid_insn = rm_ok; end
            5'b00001: begin d.fpu_op = FPU_SUB; d.rs2_en = 1'b1; d.rs2_fp = 1'b1; d.valid_insn = rm_ok; end
            5'b00010: begin d.fpu_op = FPU_MUL; d.rs2_en = 1'b1; d.rs2_fp = 1'b1; d.valid_insn = rm_ok; end
            5'b00011: begin d.fpu_op = FPU_DIV; d.rs2_en = 1'b1; d.rs2_fp = 1'b1; d.valid_insn = rm_ok; end
            5'b01011: begin d.fpu_op = FPU_SQRT; d.valid_insn = rm_ok && (rs2 == 5'd0); end
            5'b00100: begin
              d.rs2_en = 1'b1; d.rs2_fp = 1'b1; d.valid_insn = (f3 <= 3'd2);
              d.fpu_op = (f3 == 3'd0) ? FPU_SGNJ : (f3 == 3'd1) ? FPU_SGNJN : FPU_SGNJX;
            end
            5'b00101: begin
              d.rs2_en = 1'b1; d.rs2_fp = 1'b1; d.valid_insn = (f3 <= 3'd1);
              d.fpu_op = (f3 == 3'd0) ? FPU_MIN : FPU_MAX;
            end
            5'b01000: begin   // FCVT.S.D (f7=0100000, rs2=1) / FCVT.D.S (f7=0100001, rs2=0)
              d.fpu_op = FPU_CVT_F2F; d.fp_src_dbl = rs2[0];
              d.valid_insn = rm_ok && (rs2[4:1] == 4'd0) && (rs2[0] != f7[0]);
            end
            5'b10100: begin
              d.rs2_en = 1'b1; d.rs2_fp = 1'b1; d.rd_fp = 1'b0; d.valid_insn = (f3 <= 3'd2);
              d.fpu_op = (f3 == 3'd2) ? FPU_EQ : (f3 == 3'd1) ? FPU_LT : FPU_LE;
            end
            5'b11000: begin
              d.fpu_op = FPU_CVT_F2I; d.rd_fp = 1'b0;
              d.valid_insn = rm_ok && (rs2[4:2] == 3'd0);
            end
            5'b11010: begin
              d.fpu_op = FPU_CVT_I2F; d.rs1_fp = 1'b0;
              d.valid_insn = rm_ok && (rs2[4:2] == 3'd0);
            end
            5'b11100: begin
              d.rd_fp = 1'b0; d.valid_insn = (rs2 == 5'd0) && (f3 <= 3'd1);
              d.fpu_op = (f3 == 3'd0) ? FPU_MV_F2X : FPU_CLASS;
            end
            5'b11110: begin
              d.fpu_op = FPU_MV_X2F; d.rs1_fp = 1'b0;
              d.valid_insn = (rs2 == 5'd0) && (f3 == 3'd0);
            end
            default: d.valid_insn = 1'b0;
          endcase
        end
      end
      default: d.valid_insn = 1'b0;
    endcase

    // x0 destination writes are dropped (FP f0 is a real register)
    if (!d.rd_fp && d.rd == 5'd0) d.rd_en = 1'b0;
  end

endmodule

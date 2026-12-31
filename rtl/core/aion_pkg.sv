// KianV AION
// RV64GC | 4-Stage In-Order Pipeline
// Initiated by Hirosh Dabui <hirosh@dabui.de>, 2026
// Microarchitecture and RTL autonomously developed by AI.
// SPDX-License-Identifier: Apache-2.0
//
// aion_pkg.sv - shared types and constants for the RV64GC core
package aion_pkg;

  localparam int XLEN = 64;
  localparam int PALEN = 56;       // physical address bits (Sv39 max)
  localparam int VALEN = 64;

  // ---------------------------------------------------------------- privilege
  localparam logic [1:0] PRV_U = 2'd0;
  localparam logic [1:0] PRV_S = 2'd1;
  localparam logic [1:0] PRV_M = 2'd3;

  // ---------------------------------------------------------------- exceptions
  localparam logic [5:0] EXC_IADDR_MISALIGN  = 6'd0;
  localparam logic [5:0] EXC_IACCESS         = 6'd1;
  localparam logic [5:0] EXC_ILLEGAL         = 6'd2;
  localparam logic [5:0] EXC_BREAKPOINT      = 6'd3;
  localparam logic [5:0] EXC_LADDR_MISALIGN  = 6'd4;
  localparam logic [5:0] EXC_LACCESS         = 6'd5;
  localparam logic [5:0] EXC_SADDR_MISALIGN  = 6'd6;
  localparam logic [5:0] EXC_SACCESS         = 6'd7;
  localparam logic [5:0] EXC_ECALL_U         = 6'd8;
  localparam logic [5:0] EXC_ECALL_S         = 6'd9;
  localparam logic [5:0] EXC_ECALL_M         = 6'd11;
  localparam logic [5:0] EXC_IPAGE           = 6'd12;
  localparam logic [5:0] EXC_LPAGE           = 6'd13;
  localparam logic [5:0] EXC_SPAGE           = 6'd15;

  // interrupt numbers
  localparam int IRQ_SSI = 1;
  localparam int IRQ_MSI = 3;
  localparam int IRQ_STI = 5;
  localparam int IRQ_MTI = 7;
  localparam int IRQ_SEI = 9;
  localparam int IRQ_MEI = 11;

  // ---------------------------------------------------------------- opcodes
  localparam logic [6:0] OP_LOAD     = 7'b0000011;
  localparam logic [6:0] OP_LOAD_FP  = 7'b0000111;
  localparam logic [6:0] OP_MISC_MEM = 7'b0001111;
  localparam logic [6:0] OP_OP_IMM   = 7'b0010011;
  localparam logic [6:0] OP_AUIPC    = 7'b0010111;
  localparam logic [6:0] OP_OP_IMM32 = 7'b0011011;
  localparam logic [6:0] OP_STORE    = 7'b0100011;
  localparam logic [6:0] OP_STORE_FP = 7'b0100111;
  localparam logic [6:0] OP_AMO      = 7'b0101111;
  localparam logic [6:0] OP_OP       = 7'b0110011;
  localparam logic [6:0] OP_LUI      = 7'b0110111;
  localparam logic [6:0] OP_OP32     = 7'b0111011;
  localparam logic [6:0] OP_MADD     = 7'b1000011;
  localparam logic [6:0] OP_MSUB     = 7'b1000111;
  localparam logic [6:0] OP_NMSUB    = 7'b1001011;
  localparam logic [6:0] OP_NMADD    = 7'b1001111;
  localparam logic [6:0] OP_OP_FP    = 7'b1010011;
  localparam logic [6:0] OP_BRANCH   = 7'b1100011;
  localparam logic [6:0] OP_JALR     = 7'b1100111;
  localparam logic [6:0] OP_JAL      = 7'b1101111;
  localparam logic [6:0] OP_SYSTEM   = 7'b1110011;

  // ---------------------------------------------------------------- ALU ops
  typedef enum logic [3:0] {
    ALU_ADD, ALU_SUB, ALU_SLL, ALU_SLT, ALU_SLTU, ALU_XOR, ALU_SRL, ALU_SRA,
    ALU_OR, ALU_AND, ALU_PASSB
  } alu_op_e;

  // which unit produces the result in X
  typedef enum logic [2:0] {
    EX_ALU, EX_MULDIV, EX_FPU, EX_PCLINK, EX_NONE
  } ex_unit_e;

  // memory operation classes
  typedef enum logic [2:0] {
    MEM_NONE, MEM_LOAD, MEM_STORE, MEM_LR, MEM_SC, MEM_AMO
  } mem_op_e;

  typedef enum logic [3:0] {
    AMO_SWAP, AMO_ADD, AMO_XOR, AMO_AND, AMO_OR, AMO_MIN, AMO_MAX, AMO_MINU, AMO_MAXU
  } amo_op_e;

  // system / serialising ops executed in M
  typedef enum logic [3:0] {
    SYS_NONE, SYS_CSR, SYS_ECALL, SYS_EBREAK, SYS_MRET, SYS_SRET, SYS_WFI,
    SYS_FENCEI, SYS_SFENCE, SYS_FENCE
  } sys_op_e;

  // FPU operations
  typedef enum logic [4:0] {
    FPU_ADD, FPU_SUB, FPU_MUL, FPU_DIV, FPU_SQRT,
    FPU_MADD, FPU_MSUB, FPU_NMSUB, FPU_NMADD,
    FPU_SGNJ, FPU_SGNJN, FPU_SGNJX, FPU_MIN, FPU_MAX,
    FPU_EQ, FPU_LT, FPU_LE, FPU_CLASS,
    FPU_CVT_F2I, FPU_CVT_I2F, FPU_CVT_F2F,
    FPU_MV_F2X, FPU_MV_X2F
  } fpu_op_e;

  // decoded instruction
  typedef struct packed {
    logic        valid_insn;   // 0 -> illegal instruction
    logic [4:0]  rs1, rs2, rs3, rd;
    logic        rs1_en, rs2_en, rs3_en;  // source used
    logic        rs1_fp, rs2_fp;          // source is in FP register file (rs3 always fp)
    logic        rd_en;
    logic        rd_fp;
    logic [63:0] imm;
    logic        op_a_pc;      // operand A = PC
    logic        op_b_imm;     // operand B = immediate
    alu_op_e     alu_op;
    logic        word_op;      // *W instruction: 32-bit op, sign-extend result
    ex_unit_e    unit;
    logic        is_branch;
    logic [2:0]  br_funct3;
    logic        is_jal, is_jalr;
    mem_op_e     mem_op;
    logic [1:0]  mem_size;     // log2 bytes
    logic        mem_unsigned;
    amo_op_e     amo_op;
    logic [2:0]  md_op;        // funct3 of M-extension
    fpu_op_e     fpu_op;
    logic        fp_dbl;       // operation in double precision
    logic [2:0]  fp_rm;        // rounding mode field (7=dynamic)
    logic [1:0]  fp_cvt_int;   // int type for conversions: 0=W 1=WU 2=L 3=LU
    logic        fp_src_dbl;   // source format for FCVT.S.D / FCVT.D.S
    logic        is_fp;        // instruction needs FS != Off
    sys_op_e     sys_op;
    logic [11:0] csr_addr;
    logic [1:0]  csr_op;       // 1=RW 2=RS 3=RC
    logic        csr_imm;      // uses zimm (rs1 field)
  } decoded_t;

  // ---------------------------------------------------------------- CSR addresses
  localparam logic [11:0] CSR_FFLAGS    = 12'h001;
  localparam logic [11:0] CSR_FRM       = 12'h002;
  localparam logic [11:0] CSR_FCSR      = 12'h003;
  localparam logic [11:0] CSR_CYCLE     = 12'hC00;
  localparam logic [11:0] CSR_TIME      = 12'hC01;
  localparam logic [11:0] CSR_INSTRET   = 12'hC02;
  localparam logic [11:0] CSR_SSTATUS   = 12'h100;
  localparam logic [11:0] CSR_SIE       = 12'h104;
  localparam logic [11:0] CSR_STVEC     = 12'h105;
  localparam logic [11:0] CSR_SCOUNTEREN= 12'h106;
  localparam logic [11:0] CSR_SENVCFG   = 12'h10A;
  localparam logic [11:0] CSR_SSCRATCH  = 12'h140;
  localparam logic [11:0] CSR_SEPC      = 12'h141;
  localparam logic [11:0] CSR_SCAUSE    = 12'h142;
  localparam logic [11:0] CSR_STVAL     = 12'h143;
  localparam logic [11:0] CSR_SIP       = 12'h144;
  localparam logic [11:0] CSR_SATP      = 12'h180;
  localparam logic [11:0] CSR_MVENDORID = 12'hF11;
  localparam logic [11:0] CSR_MARCHID   = 12'hF12;
  localparam logic [11:0] CSR_MIMPID    = 12'hF13;
  localparam logic [11:0] CSR_MHARTID   = 12'hF14;
  localparam logic [11:0] CSR_MCONFIGPTR= 12'hF15;
  localparam logic [11:0] CSR_MSTATUS   = 12'h300;
  localparam logic [11:0] CSR_MISA      = 12'h301;
  localparam logic [11:0] CSR_MEDELEG   = 12'h302;
  localparam logic [11:0] CSR_MIDELEG   = 12'h303;
  localparam logic [11:0] CSR_MIE       = 12'h304;
  localparam logic [11:0] CSR_MTVEC     = 12'h305;
  localparam logic [11:0] CSR_MCOUNTEREN= 12'h306;
  localparam logic [11:0] CSR_MENVCFG   = 12'h30A;
  localparam logic [11:0] CSR_MCOUNTINHIBIT = 12'h320;
  localparam logic [11:0] CSR_MSCRATCH  = 12'h340;
  localparam logic [11:0] CSR_MEPC      = 12'h341;
  localparam logic [11:0] CSR_MCAUSE    = 12'h342;
  localparam logic [11:0] CSR_MTVAL     = 12'h343;
  localparam logic [11:0] CSR_MIP       = 12'h344;
  localparam logic [11:0] CSR_PMPCFG0   = 12'h3A0;
  localparam logic [11:0] CSR_PMPADDR0  = 12'h3B0;
  localparam logic [11:0] CSR_MCYCLE    = 12'hB00;
  localparam logic [11:0] CSR_MINSTRET  = 12'hB02;
  localparam logic [11:0] CSR_TSELECT   = 12'h7A0;
  localparam logic [11:0] CSR_TDATA1    = 12'h7A1;

endpackage

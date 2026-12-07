/**
 *    dual_issue_pair.sv
 *
 *    Dual issue: can an instruction and the one after it be issued in the same cycle?
 *
 *    The first one goes down the integer pipeline (EXE, MEM, WB) and the second one down the
 *    FP pipeline (FP_EXE, FPU1, FPU2), so they must not need anything from each other. (A
 *    pointer bump, below, is the exception: both go down the integer pipeline as one.)
 */

`include "bsg_vanilla_defines.svh"

module dual_issue_pair
  import bsg_vanilla_pkg::*;
  #(parameter flw_p = 0   // FLW can be the first of the two (see below)
    , parameter fsw_p = 0  // and FSW (see below)
    , parameter bump_p = 0) // and an ADDI the second, behind an FLW or FSW (see below)
  (
    input instruction_s instr_i
    , input instruction_s next_instr_i
    , output logic dual_o
  );

  // The first instruction stays on the integer side:
  // - no FSW, which reads the FP regfile, and no MUL, which uses the multiplier of the FPU.
  //   (FLW and FSW: below.)
  // - no branch or jump, which may have to cancel the next instruction.
  // - no CSR instruction, which may change the rounding mode or the interrupt enables.
  // Divides, atomics, fences and cache operations are left out to keep this simple.
  logic int_side;

  always_comb begin
    unique casez (instr_i.op)
      `RV32_LUI_OP, `RV32_AUIPC_OP, `RV32_OP_IMM, `RV32_LOAD, `RV32_STORE: begin
        int_side = 1'b1;
      end
      `RV32_OP: begin
        int_side = (instr_i.funct7 != 7'b0000001); // not MUL, DIV or REM
      end
      default: begin
        int_side = 1'b0;
      end
    endcase
  end

  // The second instruction stays on the FP side: FP registers in, an FP register out,
  // computed by fpu_float. As integer and FP registers are separate, it does not depend
  // on the first one.
  logic fp_side;
  logic fp_reads_rs3;

  always_comb begin
    fp_reads_rs3 = 1'b0;
    unique casez (next_instr_i)
      `RV32_FADD_S,  `RV32_FSUB_S,   `RV32_FMUL_S,
      `RV32_FSGNJ_S, `RV32_FSGNJN_S, `RV32_FSGNJX_S,
      `RV32_FMIN_S,  `RV32_FMAX_S: begin
        fp_side = 1'b1;
      end
      `RV32_FMADD_S, `RV32_FMSUB_S, `RV32_FNMSUB_S, `RV32_FNMADD_S: begin
        fp_side = 1'b1;
        fp_reads_rs3 = 1'b1;
      end
      default: begin
        fp_side = 1'b0;
      end
    endcase
  end

  // With flw_p, the first instruction can also be an FLW. It goes down the integer side like
  // any load, and writes its FP register in the cycle in which the second instruction writes
  // its own; the FP regfile has a second write port for that. The two must not meet in one
  // register: the second instruction neither reads what the FLW loads, nor writes it.
  wire [RV32_reg_addr_width_gp-1:0] flw_rd = instr_i.rd;
  wire flw_side = (instr_i ==? `RV32_FLW_S)
    & (next_instr_i.rs1 != flw_rd)
    & (next_instr_i.rs2 != flw_rd)
    & ~(fp_reads_rs3 & (next_instr_i[31:27] == flw_rd))
    & (next_instr_i.rd != flw_rd);

  // With fsw_p, the first instruction can also be an FSW, if the second is not an FMA. The FSW
  // reads the value it stores through the FP regfile's third read port, which only the FMAs use.
  // It writes no register, and it reads its value before the second instruction can write
  // that register, so the two need no rule on their registers.
  wire fsw_side = (instr_i ==? `RV32_FSW_S) & ~fp_reads_rs3;

  // With bump_p, an FLW or FSW can also go with an ADDI on the same base register behind it: a
  // pointer bump. The two go down the integer side as one: the LSU adds the offset of the load
  // or store to that register, and the ALU adds the ADDI's immediate to it.
  wire bump = ((instr_i ==? `RV32_FLW_S) | (instr_i ==? `RV32_FSW_S))
    & (next_instr_i ==? `RV32_ADDI)
    & (next_instr_i.rs1 == instr_i.rs1);

  assign dual_o = (fp_side & (int_side | ((flw_p != 0) & flw_side) | ((fsw_p != 0) & fsw_side)))
    | ((bump_p != 0) & bump);

endmodule

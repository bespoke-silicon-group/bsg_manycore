/**
 *    dual_issue_pair.sv
 *
 *    Dual issue: can an instruction and the one after it be issued in the same cycle?
 *
 *    The first one goes down the integer pipeline (EXE, MEM, WB) and the second one down the
 *    FP pipeline (FP_EXE, FPU1, FPU2), so they must not need anything from each other.
 */

`include "bsg_vanilla_defines.svh"

module dual_issue_pair
  import bsg_vanilla_pkg::*;
  (
    input instruction_s instr_i
    , input instruction_s next_instr_i
    , output logic dual_o
  );

  // The first instruction stays on the integer side:
  // - no FLW or FSW, which use the FP regfile, and no MUL, which uses the multiplier of the FPU.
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

  always_comb begin
    unique casez (next_instr_i)
      `RV32_FADD_S,  `RV32_FSUB_S,   `RV32_FMUL_S,
      `RV32_FSGNJ_S, `RV32_FSGNJN_S, `RV32_FSGNJX_S,
      `RV32_FMIN_S,  `RV32_FMAX_S,
      `RV32_FMADD_S, `RV32_FMSUB_S, `RV32_FNMSUB_S, `RV32_FNMADD_S: begin
        fp_side = 1'b1;
      end
      default: begin
        fp_side = 1'b0;
      end
    endcase
  end

  assign dual_o = int_side & fp_side;

endmodule

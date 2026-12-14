import proofs.self.KernelLink
import proofs.self.NameFreshness

/- Independent uses of the advertised contracts. A theorem with an additional
   impossible premise or a weaker conclusion must fail here even if it compiles. -/
open IrSemantics

example (body : Stmt) (args state : Nat → Int) :
    callProc (optimize body) args state = callProc body args state :=
  callProc_optimize body args state

example (body : Stmt) (args state : Nat → Int) (reason : Fault)
    (failed : (callProc body args state).2 = .fault reason) :
    (callProc body args state).1 = state :=
  callProc_fault_rolls_back body args state reason failed

example (state : Nat → Int) :
    callProc (.seq (.setSt 0 (.lit 5))
      (.setSt 1 (.bin .div .i8 false true (.lit 1) (.lit 0)))) (fun _ => 0) state
      = (state, .fault .divZero) :=
  witness_rollback state

open IrKernel IrKernelProofs KernelLink in
example (k : Kind) (checked : Bool) (a b : Int64) (valid : RangeS (toK k) a) :
    ∃ r, eval_div_s (toK k) a b = some r ∧
      MatchS (arith .div k checked true a.toInt b.toInt) r :=
  link_div_s k checked a b valid

open NameFreshness in
example (reserved : List String) (state : Req) (locals : List Req) :
    (allocAll reserved (state :: locals)).Nodup ∧
      ∀ n ∈ allocAll reserved (state :: locals), n ∉ reserved :=
  proc_names_safe reserved state locals

-- Distinguish minimum from maximum and wrapping casts from identity.
#guard eval fr0 (.minE (.lit 20) (.lit 7)) = .ok 7
#guard eval fr0 (.minE (.lit (-9)) (.lit 0)) = .ok (-9)
#guard eval fr0 (.cast .i8 (.lit 255)) = .ok (-1)
#guard eval fr0 (.cast .u8 (.lit 257)) = .ok 1

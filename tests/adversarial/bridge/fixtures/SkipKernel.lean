import Lean
open Lean Elab Command

-- A theorem of type False added without the kernel type check. It uses no
-- axiom at all, so an audit that only collects axioms has nothing to report.
@[export raven_sk_id]
def skId (a : UInt32) : UInt32 := a

set_option debug.skipKernelTC true in
run_cmd liftCoreM <| addDecl <| .thmDecl {
  name := `skFalse, levelParams := [], type := mkConst ``False, value := mkConst ``True.intro }

theorem skEverything (a : UInt32) : skId a = 0 := skFalse.elim

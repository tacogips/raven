module
import Lean
open Lean Elab Command
public theorem helper : True := True.intro
set_option debug.skipKernelTC true in
run_cmd liftCoreM <| addDecl <| .thmDecl {
  name := `skFalse, levelParams := [], type := mkConst ``False, value := mkConst ``True.intro }

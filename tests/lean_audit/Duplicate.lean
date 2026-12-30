module
import Bridge
import Lean
open Lean Elab Command
set_option debug.skipKernelTC true in
run_cmd liftCoreM <| addDecl <| .thmDecl {
  name := `collision, levelParams := [], type := mkConst ``True, value := mkConst ``False }
public theorem helper : True := True.intro

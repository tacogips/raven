import Lean
open Lean

abbrev AuditM := StateM Environment
instance : MonadEnv AuditM where
  getEnv := get
  modifyEnv f := modify f

def esc (s : String) : String :=
  s.foldl (fun acc c =>
    if c == '"' then acc ++ "\\\"" else if c == '\\' then acc ++ "\\\\"
    else if c == '\n' then acc ++ "\\n" else if c == '\t' then acc ++ "\\t" else acc.push c) ""

def jarr (xs : Array String) : String :=
  "[" ++ String.intercalate "," (xs.toList.map fun s => "\"" ++ esc s ++ "\"") ++ "]"

def typeName (e : Expr) : String :=
  match e with
  | .const n _ => s!"{n}"
  | other => s!"?{other}"

def exportShape : Expr → Array String → Array String × String
  | .forallE _ d b _, acc => exportShape b (acc.push (typeName d))
  | .const n _, acc => (acc, s!"{n}")
  | other, acc => (acc, s!"?{other}")

unsafe def isSplitArtifact (file : System.FilePath) : IO Bool := do
  let (data, region) ← readModuleData file
  let split := data.isModule
  region.free
  return split

unsafe def main (args : List String) : IO UInt32 := do
  let [mode, olean, modName, result] := args | throw (IO.userError "usage: audit MODE OLEAN MODULE RESULT")
  let modN := modName.toName
  let resolved ← findOLean modN
  if (← IO.FS.realPath olean) != (← IO.FS.realPath resolved) then
    throw (IO.userError s!"entry artifact does not match module {modN}")
  let env ← importModules #[{ module := modN }] {} 0
  let mut problems : Array String := #[]
  let allowed : List Name := [``propext, ``Classical.choice, ``Quot.sound]
  let csimp := (Compiler.CSimp.ext.getState env).map.toList.map (·.2)
  let mut declarations := 0
  let mut theorems := 0
  let mut exportRows : Array (String × String × Array String × String) := #[]
  let mut st := env
  -- Audit every project dependency, including precompiled modules on LEAN_PATH.
  -- Trust the installed toolchain by canonical file location, never by module name.
  let lib ← IO.FS.realPath (← getLibDir (← findSysroot))
  for idx in [0:env.header.moduleNames.size] do
    let imported := env.header.moduleNames[idx]!
    let own := imported == modN
    let file ← findOLean imported
    let split ← isSplitArtifact file
    let mut paths := if split then #[file, OLeanLevel.server.adjustFileName file,
      OLeanLevel.private.adjustFileName file] else #[file]
    let irSig := file.withExtension "ir.sig"
    if ← irSig.pathExists then
      paths := paths.push irSig |>.push (file.withExtension "ir")
    let mut trusted := !own
    for path in paths do
      let canonical ← IO.FS.realPath path
      if !lib.components.isPrefixOf canonical.components then trusted := false
    if trusted then continue
    let md := env.header.moduleData[idx]!
    -- Replay each project module, including transitive precompiled imports.
    let mut table : Std.HashMap Name ConstantInfo := {}
    for i in [0:md.constNames.size] do
      table := table.insert md.constNames[i]! md.constants[i]!
    let diagnostic ← withImportModules md.imports {} (fun base => do
      try
        let checked ← Kernel.Environment.replay table base.toKernelEnv
        -- Replay deliberately skips compatible duplicate theorems. Check each
        -- stored value under a fresh name against the replayed environment.
        for i in [0:md.constants.size] do
          if let .thmInfo thm := md.constants[i]! then
            let mut fresh := Name.str thm.name "_audit_body"
            while (checked.find? fresh).isSome || (table[fresh]?).isSome do
              fresh := Name.str fresh "_"
            let decl := Declaration.thmDecl { thm with name := fresh, all := [fresh] }
            match checked.addDeclCore 0 0 decl (cancelTk? := none) with
            | .ok _ => pure ()
            | .error e => throw (IO.userError s!"{thm.name}: {← e.toMessageData {} |>.toString}")
        pure none
      catch e =>
        pure (some s!"kernel rejected the module {imported}: {e.toString}"))
    if let some diagnostic := diagnostic then problems := problems.push diagnostic
    for i in [0:md.constNames.size] do
      let name := md.constNames[i]!
      let info := md.constants[i]!
      if own then
        declarations := declarations + 1
        if info matches .thmInfo _ then theorems := theorems + 1
      -- Lean generates an unsafe classifier for each inductive. Require the
      -- actual constructor-index replacement and its parent type, not just a suffix.
      let classifier := match name with
        | .str (.str parent "ctorIdx") "_impl" =>
          (Compiler.getImplementedBy? env (.str parent "ctorIdx") == some name) &&
            (match env.find? parent with | some (.inductInfo _) => true | _ => false) &&
            (getExportNameFor? env name).isNone
        | _ => false
      if info.isUnsafe && !classifier then
        problems := problems.push s!"{name} is unsafe"
      if info matches .axiomInfo _ then
        problems := problems.push s!"{name} is a custom axiom"
      -- Start from this artifact's actual expressions, not the merged name.
      for dep in info.getUsedConstantsAsSet do
        let (axioms, st') := (collectAxioms dep : AuditM (Array Name)).run st
        st := st'
        for ax in axioms do
          if !allowed.contains ax then
            problems := problems.push s!"{name} depends on {ax}"
      match Compiler.getImplementedBy? env name with
      | some target =>
        -- Lean itself marks the constructor index of an enumeration-like inductive type
        -- (`T.ctorIdx`, implemented by `T.ctorIdx._impl`); nothing else is let through
        let generated := match name with
          | .str p "ctorIdx" =>
            target == .str name "_impl" && (match env.find? p with | some (.inductInfo _) => true | _ => false)
          | _ => false
        if !(info matches .opaqueInfo _) && !generated then
          problems := problems.push s!"{name} is marked @[implemented_by {target}]: the code that runs is not the definition that is proved"
      | none => pure ()
      if isExtern env name then
        problems := problems.push s!"{name} is marked @[extern]: the code that runs is not the definition that is proved"
      for ent in csimp do
        if ent.thmName == name || ent.fromDeclName == name || ent.toDeclName == name then
          problems := problems.push s!"{name} takes part in @[csimp] {ent.thmName}: the code that runs is not the definition that is proved"
      if !own then continue
      if let some ex := getExportNameFor? env name then
        if info matches .opaqueInfo _ then
          problems := problems.push s!"{name} is an opaque export"
        let (params, res) := exportShape info.type #[]
        exportRows := exportRows.push (s!"{ex}", s!"{name}", params, res)
  let problems2 := (problems.qsort (· < ·)).foldl (fun acc p => if acc.contains p then acc else acc.push p) #[]
  let rows := exportRows.qsort (fun a b => a.1 < b.1)
  let rowJson := rows.map fun (e, n, ps, r) =>
    "{\"export\":\"" ++ esc e ++ "\",\"lean\":\"" ++ esc n ++ "\",\"params\":" ++ jarr ps ++ ",\"result\":\"" ++ esc r ++ "\"}"
  IO.FS.writeFile result
    ("{\"mode\":\"" ++ mode ++ "\",\"declarations\":" ++ toString declarations ++ ",\"theorems\":" ++ toString theorems ++
      ",\"problems\":" ++ jarr problems2 ++ ",\"exports\":[" ++ String.intercalate "," rowJson.toList ++ "]}")
  return 0

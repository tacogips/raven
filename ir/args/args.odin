package args

import "core:fmt"
import "core:strconv"
import "core:strings"

Bound :: struct { name: string, limit: u64 }
Options :: struct {
 checked, advanced, invariants: bool,
 paths: [dynamic]string,
 bounds: [dynamic]Bound,
 output, module, import_name, native_prefix, native_import: string,
 seed: u64,
 count: int,
 workspace_root: string,
 allow_odin, contract_roots: [dynamic]string,
 contracts: string,
}

// Parse owns its dynamic arrays; strings borrow argv. Diagnostics are allocated.
parse :: proc(cmd: string, argv: []string) -> (o: Options, diagnostic: string) {
 o.seed = 1
 o.count = 24
 arguments: for i := 0; i < len(argv); i += 1 {
  a := argv[i]
  switch a {
  case "--checked": o.checked = true
  case "--fragment=advanced": o.advanced = true
  case "--fragment=core": o.advanced = false
  case "--check-invariants": o.invariants = true
  case "--allow-odin", "--contract-root", "--contracts":
   if i+1 >= len(argv) || argv[i+1] == "" || strings.has_prefix(argv[i+1], "-") {return o, fmt.aprintf("%s needs a value", a)}
   i += 1
   if a == "--contracts" {
    if o.contracts != "" {return o, "repeated --contracts"}
    o.contracts = argv[i]
   } else {
    dest := &o.allow_odin if a == "--allow-odin" else &o.contract_roots
    if count, err := append(dest, argv[i]); err != nil || count != 1 {return o, "cannot retain library policy"}
   }
  case "--quint-bound":
   if i+1 >= len(argv) {return o, "--quint-bound needs PROC=K"}
   i += 1
   v := argv[i]
   eq := strings.index_byte(v, '=')
   if eq <= 0 || strings.has_prefix(v, "-") {return o, fmt.aprintf("--quint-bound needs PROC=K with K > 0, got %s", v)}
   n, ok := strconv.parse_u64(v[eq+1:]); if !ok || n == 0 {return o, fmt.aprintf("--quint-bound needs PROC=K with K > 0, got %s", v)}
   name := v[:eq]
   for bound in o.bounds {
    if bound.name != name {continue}
    if bound.limit != n {
     return o, fmt.aprintf("--quint-bound: conflicting limits for %s: %d and %d", name, bound.limit, n)
    }
    continue arguments
   }
   append(&o.bounds, Bound{name, n})
  case "-o", "--module", "--import", "--seed", "--count", "--native", "--native-import", "--workspace-root":
   if i+1 >= len(argv) || argv[i+1] == "" || strings.has_prefix(argv[i+1], "-") {return o, fmt.aprintf("%s needs a value", a)}
   i += 1
   v := argv[i]
   switch a {
   case "-o": o.output = v
   case "--module": o.module = v
   case "--import": o.import_name = v
   case "--native": o.native_prefix = v
   case "--native-import": o.native_import = v
   case "--workspace-root":
    if o.workspace_root != "" {return o, "repeated --workspace-root"}
    o.workspace_root = v
   case "--seed":
    n, ok := strconv.parse_u64(v); if !ok {return o, fmt.aprintf("--seed needs an unsigned integer, got %s", v)}
    o.seed = n
   case "--count":
    n, ok := strconv.parse_int(v); if !ok || n < 1 || n > 100000 {return o, fmt.aprintf("--count needs an integer in 1..100000, got %s", v)}
    o.count = n
   }
  case:
   if strings.has_prefix(a, "--fragment=") {return o, fmt.aprintf("unknown fragment %s", a)}
   if strings.has_prefix(a, "--") {return o, fmt.aprintf("unknown option %s", a)}
   append(&o.paths, a)
  }
 }
 if err := policy_error(o.advanced, o.allow_odin[:], o.contract_roots[:], o.contracts); err != "" {return o, err}
 if o.workspace_root != "" && !o.advanced {return o, "--workspace-root requires --fragment=advanced"}
 if o.native_prefix != "" || o.native_import != "" {
  if (cmd != "quint-vectors" && cmd != "lean-vectors") || o.native_prefix == "" || o.native_import == "" {return o, "--native PREFIX and --native-import PATH require a vector command and both options"}
  for c in o.native_import {
   if !('A' <= c && c <= 'Z' || 'a' <= c && c <= 'z' || '0' <= c && c <= '9' || c == '_' || c == '-' || c == '/' || c == ':' || c == '.') {return o, "invalid --native-import path"}
  }
 }
 switch cmd {
 case "check": if len(o.paths) < 1 {return o, "missing IR operands"}
 case "check-quint", "check-lean": if len(o.paths) != 2 {return o, "missing IR operands"}
 case "dump", "obligations", "bounds", "extract-quint", "extract-lean", "quint-vectors", "lean-vectors": if len(o.paths) != 1 {return o, "missing IR operands"}
 case: return o, "unknown IR command"
 }
 if (cmd == "quint-vectors" || cmd == "lean-vectors") && o.output == "" {return o, "missing IR operands"}
 return o, ""
}

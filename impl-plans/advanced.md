# Raven Advanced Extraction Plan (Stages 10–14): Practical Aeneas-Level Odin → Quint / Lean Parity

## 1. Objective, Scope & Preservation of Stages 1–9

Stages 1–9 establish the baseline toolchain, strict ITF decoder, Quint Connect drivers, hardened Lean 4 scalar ABI, triple-oracle contract, and the Stage 6–9 `raven-ir` core fragment (`bool`, fixed-width integers `i8..i64`/`u8..u64`, value `struct`, `enum`, pure procs, `if`/`switch`, and single leading `^State` updates).

Stages 10–14 extend `raven-ir` and both extraction backends (`ir/emit_quint.odin` and `ir/emit_lean.odin`) to cover the remaining capabilities in `impl-plans/parity.md` required for practical Aeneas-level verification of real Odin code:

| Stage | Capability Pillar | Target Capabilities (`impl-plans/parity.md`) |
| :--- | :--- | :--- |
| **Stage 10** | Fixed Arrays & Slices | `[N]T` value arrays, `[]T` borrowed slice views, checked indexing & writes, `lo:hi` slicing, explicit `u32(len(a))` / `u64(len(a))`, nested `Place_Step` updates. |
| **Stage 11** | Explicit Loop State, Termination & Recursion | `for` / range loops lowered to explicit functional `Loop_State`, zero-effect `raven:spec` annotations (`invariant`, `decreases`, `bound`), well-founded direct & mutual recursion, checked measure decrease & explicit finite bounds. |
| **Stage 12** | Concrete Generics | Parametric `struct($T: typeid, $N: u32)` and polymorphic `proc` monomorphization to concrete IR decls, deterministic mangling, instantiation-site diagnostics, zero unverified uninstantiated generics. |
| **Stage 13** | References & Borrowed Write-Back | `#by_ptr` read-only references, disjoint multi-mutable `^T` / `[]T` parameters, call-site & lexical scoped subobject borrows (`&s.slots[i]`, `s.buf[lo:hi]`), static disjointness checking, Aeneas-style write-back including early exits and fault rollback. |
| **Stage 14** | Unified Parity Corpus & Differential Gate | Concrete native Odin parity corpus (10 positive, 38 negative, seeded mutants), four-oracle differential runner (`Native Odin` × `IR Eval` × `Extracted Quint` × `Extracted Lean`), full CI & `mise run test` integration. |

### 1.1 Hard Invariants (Non-Negotiable)

1. **Preserve Stages 1–9 Verbatim**:
   - Stages 1–5 (`counter/`, `replay/`, `quint-odin/`, `lean-odin/`, `examples/{counter_declarative,kv_lease,rate_limiter}/`, `tests/stage{2,3,4,5}_*.sh`) are untouched.
   - `ir.Options` adds `fragment: Fragment` (`.Core` = Stages 6–9; `.Advanced` = Stages 10+), exposed via `bin/raven-ir --fragment=core|advanced`. Existing Stage 6–9 tests run under `.Core` (or remain unaffected because all truly unsupported constructs stay rejected in both modes) so every Stage 6–9 positive, negative, staleness, and mutant gate passes unchanged.
   - All existing `Diag_Code` enumerants in `ir/types.odin` retain their names and meanings; new diagnostics are additive.
   - `Proc_Decl` retains `kind`, `state_type`, and `state_name` for single-`^State` procedures while adding generalized borrow metadata.
2. **Fail Closed Everywhere**:
   - Every unsupported type, aliasing pattern, escaping borrow, unannotated loop, unannotated recursion, uninstantiated generic, or non-constant bound produces a deterministic, source-located `Diagnostic{code, span, message}` (`file:line:col`) and aborts extraction.
3. **Zero Unannounced Bounds**:
   - Neither `ir/frontend.odin`, `ir/emit_quint.odin`, nor `ir/emit_lean.odin` may invent a default loop trip limit, default recursion depth, or silent truncation bound.
   - Empirical toolchain constraint verified on **Quint 0.35.0**: Quint forbids recursive `pure def` in both the Rust and TypeScript evaluation backends (`Error: Couldn't find any result ... while Generating constraints`). Therefore, **Quint extraction fails closed (`E_QUINT_REQUIRES_BOUND`)** on any dynamic loop or recursive procedure lacking an explicit compile-time `spec.bound(K)` (or explicit CLI `--quint-bound <proc>=K` stamped into the generated header). Exceeding an explicit bound ALWAYS transitions to `Fault.Bound_Exceeded` — never silent truncation.
   - **Lean 4.36.0** handles unbounded well-founded loops and recursion natively via `termination_by` without requiring `spec.bound(K)`.
4. **Genuine Compilable Odin Only**:
   - Every positive corpus file must compile and pass with real `odin check` / `odin build` / `odin test` (`odin dev-2026-12`).
   - Empirical parser constraint verified in `core/odin/parser/parser.odin:1228-1245`: Odin `@(...)` attributes attach ONLY to `Value_Decl`, `Foreign_Block_Decl`, `Foreign_Import_Decl`, and `Import_Decl` — NOT to `for` statements. Therefore loop/recursion annotations use a tiny, zero-effect whitelisted package `spec/spec.odin` (`import "raven:spec"` via `-collection:raven=.`) whose marker calls are natively typechecked by `odin`.

### 1.2 Dependency Graph

```mermaid
flowchart TD
    S6["Stages 6-9: Core IR, Quint & Lean Extractors (Preserved)"]
    S10["Stage 10: Fixed Arrays, Slices & Place_Step Indexing"]
    S11["Stage 11: Explicit Loop State, Decreases & Recursion"]
    S12["Stage 12: Concrete Generics (Monomorphization)"]
    S13["Stage 13: Read-Only Refs & Borrowed Write-Back"]
    S14["Stage 14: Native Parity Corpus & 4-Oracle Differential Gate"]

    S6 --> S10
    S6 --> S11
    S10 --> S11
    S10 --> S12
    S10 --> S13
    S11 --> S14
    S12 --> S13
    S12 --> S14
    S13 --> S14
```

---

## 2. Current IR Inspection & Structural Extension Plan

Inspected files: `ir/types.odin` (587 LOC), `ir/frontend.odin` (974 LOC), `ir/lower.odin` (1502 LOC).

### 2.1 Existing IR Architecture (Measured Baseline)

- **Types (`ir/types.odin:180-193`)**: `Type_Kind = {Invalid, Bool, Int, Enum, Struct, Untyped_Int}`; `Type = {kind, int_kind, name}`.
- **Guards (`ir/types.odin:231-237`)**: `Guard = {Div_By_Zero, Div_Overflow, Shift_Range}` packed in `bit_set[Guard; u8]`.
- **Places (`ir/types.odin:386-396`)**: `Place = {root: .Local | .State, local: int, path: []string, type: Type}` — currently field-only (`[]string`).
- **Procedures (`ir/types.odin:440-471`)**: `Proc_Kind = {.Pure, .State_Update}`, single `state_type`/`state_name`, `locals[0:param_count]` for value params, `STATE_SLOT :: -1` in `Fn.scopes` (`ir/frontend.odin:67`).
- **Statements (`ir/types.odin:371-379`)**: `Local_Decl`, `Assign`, `If_Stmt`, `Switch_Stmt`, `Return_Stmt`, `Update_Call`, `Block`.
- **Current Stage 6 Rejections to Extend in `.Advanced` Mode**:
  - `ir/frontend.odin:344` (`E_IMPORT`) — allow ONLY exact `"raven:spec"`.
  - `ir/frontend.odin:407-411`, `536-541` (`E_ARRAY`, `E_SLICE`) — allow `[N]T` and param/view `[]T`.
  - `ir/frontend.odin:526-533`, `898-925` (`E_RAW_POINTER`, `E_MULTI_POINTER`, `E_STATE_PARAM_POSITION`) — allow `#by_ptr` and multiple disjoint `^T` borrows.
  - `ir/frontend.odin:650-653`, `851-871` (`E_POLYMORPHIC`) — allow concrete monomorphizable structs/procs.
  - `ir/lower.odin:338-341`, `457-459`, `1093-1094`, `1101-1102`, `1273-1274` (`E_ARRAY`, `E_SLICE`, `E_ADDRESS_OF`, `E_LOOP`, `E_BRANCH`) — lower indexing, slicing, scoped/call borrows, annotated loops, `break`/`continue`.

### 2.2 Additive IR Data Model (`ir/types.odin`)

```odin
Fragment :: enum u8 {
    Core,     // Stages 6-9 exact fragment (default for Stage 6-9 tests)
    Advanced, // Stages 10+ practical Aeneas-level fragment
}

// Extended Fault_Kind (shared identically across IR eval, Quint, and Lean)
Fault_Kind :: enum u8 {
    None,
    Overflow,              // Stage 6 (.Checked arithmetic)
    Div_By_Zero,           // Stage 6
    Div_Overflow,          // Stage 6 (signed MIN / -1)
    Shift_Range,           // Stage 6 (shift < 0 || shift >= width)
    Index_OOB,             // Stage 10: index < 0 || index >= len
    Slice_OOB,             // Stage 10: lo < 0 || lo > hi || hi > len
    Len_Overflow,          // Stage 10: len(xs) > int_max(target_kind)
    Measure_Negative,      // Stage 11: signed decreases measure < 0
    Measure_Not_Decreasing,// Stage 11: m_next >= m_curr on loop/rec step
    Bound_Exceeded,        // Stage 11: explicit spec.bound(K) exhausted while active
    Invariant_Violation,   // Stage 11: spec.invariant false (when checked)
}

Guard :: enum u8 {
    Div_By_Zero,
    Div_Overflow,
    Shift_Range,
    Index_Bounds,          // Stage 10: 0 <= idx && idx < len
    Slice_Bounds,          // Stage 10: 0 <= lo && lo <= hi && hi <= len
    Len_Range,             // Stage 10: len <= int_max(target_kind)
    Measure_Non_Neg,       // Stage 11: signed measure >= 0
    Measure_Decreases,     // Stage 11: m_next < m_curr
    Bound_Check,           // Stage 11: iter < K / depth > 0
}
Guards :: bit_set[Guard; u16] // widened from u8 to u16
```

**Extended `Type`**:
```odin
Type_Kind :: enum u8 {
    Invalid, Bool, Int, Enum, Struct, Untyped_Int,
    Array, // Stage 10: [N]T, N >= 1 compile-time constant
    Slice, // Stage 10: []T, borrowed view only (never struct field, array elem, or return)
}

Type :: struct {
    kind:      Type_Kind,
    int_kind:  Int_Kind,
    name:      string, // Enum, Struct (mangled concrete name for monomorphized structs)
    elem:      ^Type,  // Array, Slice
    array_len: int,    // Array (> 0)
}
```

**Generalized `Place` & `Place_Step`**:
```odin
Place_Step_Kind :: enum u8 { Field, Index }

Place_Step :: struct {
    kind:   Place_Step_Kind,
    field:  string, // .Field
    index:  ^Expr,  // .Index (fixed-width int)
    guards: Guards, // {.Index_Bounds}
}

Place :: struct {
    root:  Place_Root, // .Local | .State | .Borrow_Param
    local: int,        // Local or Borrow_Param id
    path:  []Place_Step,
    type:  Type,
}
```
Note: In `.Core` mode, `Place.path` contains only `.Field` steps, preserving exact semantics and JSON compatibility (or emitting step objects under `"path"` in v2 schema while keeping v1 field names for `.Core`).

### 2.3 Complete New `Diag_Code` Additions

| `Diag_Code` | Stage | Trigger Condition (Fail-Closed) |
| :--- | :--- | :--- |
| `E_ARRAY_LEN` | 10 | Array length `<= 0`, inferred `[?]T`, or `> MAX_STATIC_ARRAY_LEN` (256). |
| `E_SLICE_FIELD` | 10 | Slice `[]T` inside a struct field or array element (`[N][]T`). |
| `E_SLICE_ESCAPE` | 10 | Procedure returns `[]T`, or local slice view escapes its backing owner. |
| `E_SPEC_PLACEMENT` | 11 | `spec.invariant` / `spec.decreases` / `spec.bound` outside leading header of loop/proc. |
| `E_SPEC_INVALID` | 11 | Non-bool `invariant`, non-fixed-int `decreases`, `bound <= 0`, duplicate `decreases`/`bound`, or impure spec expr. |
| `E_LOOP_UNBOUNDED` | 11 | Infinite `for { ... }` without condition/bound, or unsupported `for` form. |
| `E_LOOP_NO_TERMINATION` | 11 | Dynamic `for` loop with neither `spec.decreases`, static constant range, nor `spec.bound`. |
| `E_RECURSION_NO_MEASURE` | 11 | Direct or mutual recursive procedure missing `spec.decreases`. |
| `E_BRANCH_LABEL` | 11 | Labeled `break` / `continue` (only unlabeled loop `break`/`continue` supported). |
| `E_QUINT_REQUIRES_BOUND` | 11 | Quint extraction of dynamic loop or recursive proc lacking explicit `spec.bound(K)` (or explicit CLI bound). |
| `E_QUINT_BOUND_TOO_LARGE` | 11 | Explicit Quint recursion unroll depth `> MAX_QUINT_REC_DEPTH` (64) or fold bound `> MAX_QUINT_LOOP_BOUND` (1024). |
| `E_GENERIC_WHERE` | 12 | `where` clause on polymorphic struct or procedure. |
| `E_GENERIC_SPEC` | 12 | Unsupported polymorphic specialization pattern (e.g., `$T/[]$E`, `typeid` value). |
| `E_GENERIC_UNINSTANTIATED` | 12 | Generic struct/proc declared in verified module with zero concrete instantiations. |
| `E_MONO_CYCLE` | 12 | Cyclic polymorphic instantiation (e.g., `Box(Box(T))`). |
| `E_MONO_DEPTH` | 12 | Monomorphization nesting exceeds `MAX_MONO_DEPTH` (16). |
| `E_MONO_COLLISION` | 12 | Mangled generic name collides with an existing user declaration. |
| `E_ALIAS_OVERLAP` | 13 | Two concurrently active borrows (at least one mutable) are not provably disjoint. |
| `E_BORROW_CONFLICT` | 13 | Accessing a locked parent place while a lexical subobject borrow is still live. |
| `E_BORROW_REBIND` | 13 | Reassigning a pointer or mutable slice variable (`p = &y`, `xs = xs[1:]`). |
| `E_BORROW_ALIAS` | 13 | Copying a borrow pointer to another local (`q := p`). |
| `E_BORROW_ESCAPE` | 13 | Returning a borrowed pointer or leaking a borrow outside its defining scope. |
| `E_BORROW_UNINIT` | 13 | Uninitialized pointer/slice local declaration (`p: ^T`). |

---

## 3. Stage 10: Fixed Arrays & Slices

### 3.1 Supported Fragment & Frontend Rules (`ir/frontend.odin`, `ir/lower.odin`)

- **Fixed Arrays `[N]T`**:
  - `N` evaluated via `lower_expr_const` + `const_int_value`; must satisfy `1 <= N <= 256` (`E_ARRAY_LEN`).
  - `T` may be `bool`, fixed-width `Int`, `Enum`, `Struct`, or nested `[M]U` (never `[]U` -> `E_SLICE_FIELD`).
  - Array literals `[N]T{e0, ..., e_{N-1}}` (positional; omitted trailing elements or `[N]T{}` zero-initialized via `zero_value`) lower to `Array_Lit{elems}` of exact length `N`. Sparse/range designators rejected (`E_UNSUPPORTED_SYNTAX`).
  - `zero_value` extended for `.Array`: creates `N` copies of `zero_value(elem)` (failing closed if `elem` is an enum with no `0` member).
- **Slices `[]T`**:
  - Allowed ONLY in `Type_Ctx.Param` and as transient expressions / non-escaping local views (`s := arr[lo:hi]`). Rejected in `.Field` (`E_SLICE_FIELD`), `.Result` (`E_SLICE_ESCAPE`), array elements (`E_SLICE_FIELD`), and uninitialized locals (`E_BORROW_UNINIT`).
  - Each slice parameter is classified deterministically as `.Shared_Slice` (read-only) or `.Mut_Slice` (written via `xs[i] = ...` or passed to a `.Mut_Slice` parameter; fixed-point over call graph).
- **Explicit Length Conversion (`u32(len(a))`, `u64(len(a))`, `i32(len(a))`, `i64(len(a))`)**:
  - Odin's builtin `len(a)` returns platform `int`. To preserve Stage 6's ban on platform `int` in IR while compiling natively in Odin:
    - `cast(K)len(a)` and `K(len(a))` (for any fixed-width `Int_Kind` `K`) lower directly to `Len_Expr{target, guards = {.Len_Range}}` of type `K`.
    - Bare `len(a)` outside an explicit fixed-width conversion fails closed with `E_PLATFORM_INT`.
- **Checked Indexing & Slicing**:
  - `a[i]` (read) -> `Index_Read{base, index, guards = {.Index_Bounds}}`. `index` must be fixed-width `Int` (untyped literals default to `u32` if in range, or checked against `len`).
  - `a[i] = v` / `a[i] op= v` (write) -> `Place` with `Place_Step{.Index, index, {.Index_Bounds}}`. For compound assignment (`+=`, etc.), `lower_assign` evaluates every `.Index` expression in `target` ONCE into a fresh temp local before computing the binary op so bounds guards and index expressions are never double-evaluated.
  - `a[lo:hi]` (with omitted `lo` -> `0`, omitted `hi` -> `len(a)`) -> `Slice_Expr{base, low, high, guards = {.Slice_Bounds}}`.
  - Equality `a == b` on arrays/slices is rejected with `E_TYPE_MISMATCH` (matching Stage 6's rule for structs).

### 3.2 Exact Backend Lowering

| IR Construct | Quint 0.35.0 Lowering (`ir/emit_quint.odin`) | Lean 4.36.0 Lowering (`ir/emit_lean.odin`) |
| :--- | :--- | :--- |
| `[N]T` | `List[T]` (harness enforces `xs.length() == N`) | `Vector T N` |
| `[]T` | `List[T]` | `Array T` |
| `Array_Lit{e0..}` | `[e0, e1, ...]` | `#v[e0, e1, ...]` |
| `Len_Expr{a}` to `K` | `let n = a.length() in if (n <= MAX_K) ok(n) else fault("Len_Overflow")` | `if h : a.size ≤ MAX_K then .ok (K.ofNat a.size) else .error .Len_Overflow` |
| `Index_Read{a, i}` | `if (0 <= i and i < a.length()) ok(a[i]) else fault("Index_OOB")` | `if h : i.toInt ≥ 0 ∧ i.toInt.toNat < a.size then .ok a[i.toInt.toNat] else .error .Index_OOB` |
| `Slice_Expr{a, lo, hi}` | `if (0 <= lo and lo <= hi and hi <= a.length()) ok(a.slice(lo, hi)) else fault("Slice_OOB")` | `if lo.toInt ≥ 0 ∧ lo.toInt ≤ hi.toInt ∧ hi.toInt ≤ a.size then .ok (a.toArray.extract lo.toInt.toNat hi.toInt.toNat) else .error .Slice_OOB` |
| `Place` `.Index` write | Recursive lens using `xs.replaceAt(i, v')` guarded by `0 <= i and i < xs.length()` | Recursive lens using `Vector.set` / `Array.set` with bounds proof `h`, else `.error .Index_OOB` |

> **Quint 0.35.0 reserved-keyword guard**: `val` is a reserved keyword in Quint (`val x = ...`). Result records in extracted Quint MUST use `{ res: T, fault: str }` (never `{ val: ... }`).

### 3.3 Stage 10 Acceptance Criteria

- `odin test ir` covers fixed arrays, nested arrays, struct-with-array, slices, subslices, compound indexed assignment, `u32(len(a))`, and all Stage 10 `Diag_Code`s.
- Differential check confirms `Native Odin == IR Eval == Quint == Lean` on valid indices/slices and `IR Eval == Quint == Lean` with exact `Index_OOB` / `Slice_OOB` / `Len_Overflow` faults outside bounds.

---

## 4. Stage 11: Explicit Loop State, Decreasing Termination & Well-Founded Recursion

### 4.1 Zero-Effect Verification Annotations (`spec/spec.odin`)

Create a standalone, zero-import Odin package `spec/spec.odin` (imported ONLY via whitelisted `import "raven:spec"`, passed to `odin` with `-collection:raven=.`):

```odin
package spec

// Zero-overhead verification annotations typechecked natively by `odin`.
// Optional runtime checking: compile with `-define:RAVEN_RUNTIME_CHECKS=true`.
RAVEN_RUNTIME_CHECKS :: #config(RAVEN_RUNTIME_CHECKS, false)

invariant :: #force_inline proc "contextless" (cond: bool) {
    when RAVEN_RUNTIME_CHECKS {
        if !cond { panic("raven spec.invariant violated") }
    }
}

decreases :: #force_inline proc "contextless" (measure: $T) {
    _ = measure
}

bound :: #force_inline proc "contextless" ($max_steps: u64) {
    _ = max_steps
}
```

- `ir/frontend.odin` whitelists ONLY `import "raven:spec"` (no alias other than `spec`, rejecting all other imports with `E_IMPORT`).
- Leading annotation headers are parsed and stripped before executable statements:
  - **In a `for` loop body**: 0+ `spec.invariant(bool)`, 0–1 `spec.decreases(fixed_int)`, 0–1 `spec.bound(const_u64 > 0)`.
  - **In a recursive `proc` body**: 1 `spec.decreases(fixed_int)` (mandatory), 0–1 `spec.bound(const_u64 > 0)` (mandatory for Quint, optional for Lean).
  - Misplaced or impure calls fail closed (`E_SPEC_PLACEMENT`, `E_SPEC_INVALID`).

### 4.2 IR Representation for Loops & Recursion

```odin
Loop_Bound_Kind :: enum u8 {
    None,
    Explicit_Bound, // spec.bound(K)
    Static_Range,   // `for i in lo..<hi` / `lo..=hi` with compile-time constant lo, hi
}

Loop_Bound :: struct {
    kind:  Loop_Bound_Kind,
    limit: u64, // > 0
}

For_Loop_Stmt :: struct {
    init:          ^Stmt,        // optional init (e.g. Local_Decl of loop counter)
    cond:          ^Expr,        // bool condition (always non-nil)
    post:          ^Stmt,        // optional post step
    body:          []^Stmt,      // executable body (spec header extracted)
    // Explicit functional loop state (computed deterministically by ir/lower.odin):
    state_locals:  []int,        // outer locals mutated inside loop (sorted by local.id)
    mutates_state: bool,         // whether ^State is mutated
    mut_borrows:   []int,        // borrow params mutated inside loop
    has_break:     bool,
    has_return:    bool,
    // Termination & invariant metadata:
    invariants:    []^Expr,      // pure bool predicates over loop state + read-only captures
    decreases:     ^Expr,        // nil only if bound.kind == .Explicit_Bound
    bound:         Loop_Bound,
}

Break_Stmt    :: struct {} // unlabeled only
Continue_Stmt :: struct {} // unlabeled only
```

On `Proc_Decl`:
```odin
is_recursive:  bool,       // true iff in a cyclic SCC of the module call graph
scc_id:        int,        // Tarjan SCC index (for mutual recursion)
decreases:     ^Expr,      // required when is_recursive == true
rec_bound:     Loop_Bound, // .Explicit_Bound if spec.bound(D) present, else .None
```

### 4.3 Loop & Recursion Semantics (Exact Across IR Eval, Quint, Lean)

1. **Loop State Transition**:
   - Let `Loop_State` = `(state_locals..., mut_borrows..., broke: bool, returned: bool, ret_val: R?, fault: Fault_Kind)`.
   - Before entering the loop, execute `init` (if present).
   - At each iteration `iter = 0, 1, ...`:
     1. If `broke || returned || fault != .None`: loop is done.
     2. Evaluate `cond`; if `false` (or faults), loop is done.
     3. If `bound.kind != .None` and `iter == bound.limit`: set `fault = .Bound_Exceeded` and stop!
     4. If `decreases != nil`: evaluate `m_curr` (in mathematical `i128`/`Int`). If signed and `m_curr < 0`: set `fault = .Measure_Negative` and stop!
     5. Execute `body` (`continue` jumps straight to step 6; `break` sets `broke = true` and skips step 6; `return e` sets `returned = true, ret_val = e` and skips step 6).
     6. If `!broke && !returned && fault == .None`: execute `post` (if present).
     7. If `!broke && !returned && fault == .None && decreases != nil`: evaluate `m_next`. If `!(m_next < m_curr)`: set `fault = .Measure_Not_Decreasing` and stop!
   - **Static Range Loops (`for i in lo..<hi` / `lo..=hi`)**:
     - Both `lo` and `hi` must have the same fixed-width integer type `K` (untyped literals coerce if the other bound is typed; `for i in 0..<4` with both untyped fails closed with `E_PLATFORM_INT` because Odin types `i` as platform `int`!).
     - Desugared to `For_Loop_Stmt` with `decreases = hi - i` (or `(hi - i) + 1` for `..=`, avoiding overflow via mathematical `i128`/`Nat` subtraction in IR/Lean/Quint!). When both `lo` and `hi` are compile-time constants, `bound = {.Static_Range, exact_trip_count}`.
2. **Well-Founded Recursion Semantics**:
   - On entry to recursive proc `f(args)`: evaluate `m_caller = f.decreases(args)`. If signed and `m_caller < 0`, return `Fault.Measure_Negative`.
   - At every call site to `g(args')` in the **same SCC**: evaluate `m_callee = g.decreases(args')`. If signed and `m_callee < 0` -> `Fault.Measure_Negative`. If `!(m_callee < m_caller)` -> `Fault.Measure_Not_Decreasing`.
   - If `spec.bound(D)` is present and remaining depth is `0` at a recursive call -> `Fault.Bound_Exceeded`.

### 4.4 Exact Backend Lowering (Zero Unannounced Bounds!)

#### Quint 0.35.0 Lowering (`ir/emit_quint.odin`)
- **Loops**:
  - If `loop.bound.kind == .None`: **FAIL CLOSED** with `E_QUINT_REQUIRES_BOUND` at `loop.span`.
  - If `loop.bound.limit > MAX_QUINT_LOOP_BOUND` (1024): **FAIL CLOSED** with `E_QUINT_BOUND_TOO_LARGE`.
  - Lower to bounded fold:
    ```quint
    pure def <proc>__loop_0_step(st: LoopSt0): LoopSt0 =
      if (st.done or st.fault != "") st
      else
        // evaluate cond, check m_curr >= 0, run body+post, check m_next < m_curr
        ...
    // Call site:
    val after_fold = range(0, K).foldl(init_st, (st, _) => <proc>__loop_0_step(st))
    val final_st =
      if (not(after_fold.done) and after_fold.fault == "" and cond(after_fold))
        { ...after_fold, fault: "Bound_Exceeded" }
      else after_fold
    ```
  - Stamp `// Explicit bounds: <proc>:loop_0=K` into the generated `.qnt` header.
- **Recursion**:
  - If `proc.rec_bound.kind == .None` (and no explicit `--quint-bound <proc>=D` CLI flag): **FAIL CLOSED** with `E_QUINT_REQUIRES_BOUND` at `proc.span`.
  - If `D > MAX_QUINT_REC_DEPTH` (64): **FAIL CLOSED** with `E_QUINT_BOUND_TOO_LARGE`.
  - Emit a non-recursive depth-indexed chain `<proc>__d0`, `<proc>__d1`, ..., `<proc>__dD`, and top-level `pure def <proc>(...) = <proc>__dD(...)`:
    - For an SCC with procedures `{f, g}`, emit `f__d0, g__d0, f__d1, g__d1, ..., f__dD, g__dD` in lockstep.
    - At depth `0`, any recursive call into the same SCC returns `{ res: default, fault: "Bound_Exceeded" }`.
    - At depth `k > 0`, every recursive call checks `m_callee < m_caller` (else `fault: "Measure_Not_Decreasing"`) and invokes `<callee>__d{k-1}`.
  - Stamp `// Explicit bounds: <proc>:rec=D` into the generated `.qnt` header.

#### Lean 4.36.0 Lowering (`ir/emit_lean.odin`)
- **Loops with `decreases`**:
  - Emit a standalone total recursive helper `<proc>__loop_0` taking explicit `Loop_State` (and `rem : Option Nat` if `spec.bound(K)` is also present):
    ```lean
    def <proc>__loop_0 (st : LoopSt0) : Except Fault LoopSt0 :=
      if cond st then
        let m_curr : Int := measure st
        if h_neg : m_curr < 0 then .error .Measure_Negative
        else
          match body_and_post st with
          | .error f => .error f
          | .ok st' =>
            if st'.broke || st'.returned then .ok st'
            else
              let m_next : Int := measure st'
              if h_dec : m_next.toNat < m_curr.toNat ∧ 0 ≤ m_next then
                <proc>__loop_0 st'
              else .error .Measure_Not_Decreasing
      else .ok st
    termination_by (measure st).toNat
    decreasing_by exact h_dec.1
    ```
  - **Why this is kernel-clean**: Lean discharges `decreasing_by exact h_dec.1` mechanically with ZERO `partial`, ZERO `sorry`, and ONLY standard kernel axioms (`propext`, `Classical.choice`, `Quot.sound`)!
  - If `spec.bound(K)` is ALSO declared on the loop, add `rem : Nat` (initialized to `K`), returning `.error .Bound_Exceeded` when `rem = 0` while `cond st` holds, ensuring exact parity with Quint on bounded inputs.
- **Loops with ONLY `spec.bound(K)` (no `decreases`)**:
  - Parameterized by `rem : Nat` with `termination_by rem`, returning `.error .Bound_Exceeded` at `rem = 0` when `cond st` is true.
- **Well-Founded Recursion**:
  - Direct recursion emits a Lean `def` with `termination_by (measure args).toNat` and `decreasing_by exact h_dec.1` (from the checked `if h_dec : m_next.toNat < m_curr.toNat ∧ 0 ≤ m_next` guard at each recursive call site).
  - Mutual recursion emits a `mutual ... end` block with identical measure-checked guards (all SCC members share a `Nat` measure, so Lean's mutual `termination_by` discharges automatically!).
- **Generated Proof Obligations (`<Name>Obligations.lean` / separate `<Name>Proofs.lean`)**:
  - For every loop invariant `inv`, emit a named proposition `def <proc>_loop_0_inv (st : LoopSt0) : Prop := ...`.
  - Independent proof files prove:
    1. **Domain Totality / No-Fault**: On valid inputs, `<proc>` never returns `.Measure_Not_Decreasing`, `.Measure_Negative`, or `.Bound_Exceeded`.
    2. **Invariant Preservation**: `inv st_init` and `inv st -> cond st -> inv (step st)`.
    3. **Out-of-Domain Failure Demonstration**: Concrete theorem proving that invalid inputs (e.g., `step = 0` or bound too small) yield `.error .Measure_Not_Decreasing` / `.error .Bound_Exceeded`!

---

## 5. Stage 12: Concrete Generics (Monomorphization)

### 5.1 Supported Odin Generic Fragment

- **Parametric Structs**: `Name :: struct($T: typeid, $N: u32) { ... }`
  - `poly_params` may contain `$T: typeid` (type parameter) and `$N: <fixed_int>` (compile-time constant parameter).
  - Instantiated in type positions via `Call_Expr`: `Name(u32, 4)` (or type aliases `Buf4 :: Bounded_Buf(u32, 4)`).
- **Polymorphic Procedures**:
  - Type parameters `$T` inferred from parameter types (`x: $T`, `xs: []$T`, `p: ^Pair($A, $B)`, `b: ^Buf($T, $N)`) or passed explicitly (`$T: typeid`), and constant parameters `$N` inferred from `[N]T` or passed explicitly (`$N: u32`).
  - Both pure and borrow-mutating generic procedures are supported (`clamp_t`, `buf_push`, `swap_t`).
- **Explicitly Unsupported (Fail-Closed)**:
  - `where` clauses (`E_GENERIC_WHERE`), procedure groups (`E_UNSUPPORTED_SYNTAX`), `$T/[]$E` specialization constraints (`E_GENERIC_SPEC`), `when` branching on types (`E_WHEN`), runtime `typeid` values (`E_UNSUPPORTED_TYPE`), higher-order proc params (`E_PROC_VALUE`), cyclic/infinite instantiation (`E_MONO_CYCLE` / `E_MONO_DEPTH`).

### 5.2 Monomorphization Pass (`ir/mono.odin`)

1. **Collection**: `collect_value_decl` classifies polymorphic `Struct_Type` as `Entry_Kind.Generic_Struct` and `Proc_Lit` with `pt.generic == true` as `Entry_Kind.Generic_Proc`.
2. **Root Discovery**: Non-generic structs, aliases, and procedures are lowered first. Every concrete generic type application `G(A1, ...)` or generic proc call `f(args...)` pushes a concrete instantiation key `(generic_name, concrete_args)` onto a worklist.
3. **Unification & Substitution**:
   - Build a local substitution map `subst_types: map[string]Type`, `subst_consts: map[string]i128`.
   - Unify each argument type against the generic parameter AST; reject conflicting inferences (e.g., `clamp_t(u32(1), u16(0), u32(5))`) with `E_TYPE_MISMATCH` citing both call site and parameter span.
   - Re-run `lower_struct` / `resolve_signature` / `lower_proc_body` under the substitution map. Every diagnostic emitted inside a monomorphized body records the concrete instantiation note (`in instantiation of 'clamp_t(f32)' called at file:line:col`).
4. **Deterministic Mangling**:
   - `mangle_type`: `bool` -> `bool`, `u32` -> `u32`, struct/enum `S` -> `S`, `[4]u8` -> `arr4_u8`, `[]u32` -> `slice_u32`.
   - `mangle_name(base, args)` -> `<base>__<arg0>__<arg1>...`. Check `c.by_name` and existing mangled names for collisions (`E_MONO_COLLISION`).
5. **Uninstantiated Generic Gate**:
   - After the worklist drains, any `Generic_Struct` or `Generic_Proc` with `instantiation_count == 0` fails closed with `E_GENERIC_UNINSTANTIATED` (so dead/unverified generic bodies can never hide inside a verified package).
6. **Provenance Metadata**:
   - Each concrete `Struct_Decl` and `Proc_Decl` records `generic_origin: string` and `mono_args: []string` in IR and JSON dump, allowing tooling to report instantiated polymorphic procedures separately (`impl-plans/parity.md:27`).
7. **Backend Lowering**:
   - Both `emit_quint` and `emit_lean` consume the concrete monomorphized `Struct_Decl`s and `Proc_Decl`s directly — zero type erasure, exact per-width arithmetic semantics (`i16` vs `u32`), and 1-to-1 symbol parity across Native Odin, IR Eval, Quint, and Lean.

---

## 6. Stage 13: Read-Only References, Disjoint Mutable Updates & Borrowed Write-Back

### 6.1 Supported Reference & Borrow Model

| Odin Syntax | IR `Param_Mode` | Mutability | Lowering Semantics |
| :--- | :--- | :--- | :--- |
| `x: T` | `.Value` | By-value copy | Pure value argument |
| `#by_ptr x: T` | `.Shared_Ptr` | Read-only (Odin-enforced immutable) | Pure value argument (sound because immutable & disjoint from mutable borrows) |
| `xs: []T` (no writes) | `.Shared_Slice` | Read-only view | Pure `List[T]` (Quint) / `Array T` (Lean) |
| `p: ^T` (`T` value type) | `.Mut_Ptr` | Exclusive mutable borrow | Pure input `T` + pure output `T'` written back to caller's borrowed `Place` |
| `xs: []T` (has writes) | `.Mut_Slice` | Exclusive mutable slice view | Pure input `xs` + pure output `xs'` (same length) spliced back into caller's backing `[lo:hi]` |

- **Preserved Stage 6 compatibility**: A single leading `s: ^State` (`State` struct) continues to populate `Proc_Decl.kind = .State_Update`, `state_type`, `state_name` AND `mut_borrow_params = [0]`.
- **Forbidden pointer forms (fail-closed)**:
  - `^^T` double pointers (`E_RAW_POINTER`), `^[]T` (`E_SLICE_FIELD` / `E_RAW_POINTER`), `rawptr` / `[^]T` (`E_RAW_POINTER`), pointer fields in structs (`E_POINTER_FIELD`), returning pointers (`E_BORROW_ESCAPE`), uninitialized pointer/slice locals (`E_BORROW_UNINIT`), rebinding pointers or mutable slice headers (`E_BORROW_REBIND`), copying pointer locals (`E_BORROW_ALIAS`).

### 6.2 Static Disjointness & Borrow Lock Checker (`ir/borrow.odin`)

Represent every borrowable place as a normalized `Borrow_Path`:
- Root: `(Local_Id | Borrow_Param_Id)`
- Steps: sequence of `.Field(name)` | `.Index_Const(c)` | `.Index_Expr(expr_id)` | `.Slice_Range(lo, hi)`

**Disjointness Predicate `places_disjoint(P1, P2, path_facts)`** (soundness requirement: returns `true` ONLY when `P1` and `P2` denote mathematically disjoint memory locations on EVERY possible execution!):
1. `P1.root != P2.root` -> **`true`** (every parameter borrow root and local variable is guaranteed non-aliasing on entry).
2. Walk steps `k = 0, 1, ...` while `P1.steps[k]` and `P2.steps[k]` exist:
   - `.Field(f1)` vs `.Field(f2)` with `f1 != f2` -> **`true`** (disjoint struct fields).
   - `.Index_Const(c1)` vs `.Index_Const(c2)` with `c1 != c2` -> **`true`** (distinct constant array indices).
   - `.Index_Expr(e1)` vs `.Index_Expr(e2)` where `e1` and `e2` are immutable local/const expressions and `path_facts` (collected from dominating `if` conditions where neither variable is mutated) contains `e1 != e2`, `e1 < e2`, or `e2 < e1` -> **`true`**!
   - `.Slice_Range(lo1, hi1)` vs `.Slice_Range(lo2, hi2)` where either:
     - constant bounds satisfy `hi1 <= lo2 || hi2 <= lo1`, OR
     - syntactic split identity holds (`hi1 == lo2` or `hi2 == lo1` for the exact same unmutated local/const expression, e.g., `arr[:mid]` and `arr[mid:]`) -> **`true`**!
   - Otherwise, if steps differ or one path ends (prefix overlap) -> **`false`**.
3. If `places_disjoint` returns `false` and at least one of `P1`, `P2` is mutable -> **FAIL CLOSED** with `E_ALIAS_OVERLAP`!

**Lexical Scoped Borrow Discipline (`slot := &s.slots[i]` or `sub := s.buf[lo:hi]`)**:
1. At creation (`slot := &place` or `sub := place[lo:hi]`):
   - Evaluate and freeze any dynamic index/slice expressions (`i`, `lo`, `hi`) into immutable temp locals `_idx_k`, `_lo_k`, `_hi_k`, checking `Index_Bounds` / `Slice_Bounds` immediately.
   - Verify `place` is disjoint from every currently active mutable borrow (and if `slot` is mutable, also disjoint from every active shared borrow) -> else `E_ALIAS_OVERLAP`.
   - Push `Active_Borrow{local_id, parent_place, frozen_steps, is_mut, is_slice, scope_depth}` onto the borrow stack.
2. While `slot` is live (checked via backwards liveness / next-use analysis within the lexical block):
   - Any access to a place overlapping `parent_place`:
     - If `slot` has **no remaining uses** in the current block/afterwards: **end borrow early** and emit `Borrow_Writeback` immediately BEFORE the parent access!
     - If `slot` **still has a later use** (or is used in the same statement, or active inside an enclosing loop body that re-uses `slot`): **FAIL CLOSED** with `E_BORROW_CONFLICT`!
   - Note: Disjoint sibling borrows (`l := &s.left; r := &s.right`) do NOT conflict and may be live concurrently!
3. **Mandatory Write-Back Insertion Points (LIFO Order)**:
   - On early borrow end (before a subsequent non-conflicting parent access).
   - Before every `return`, `break`, or `continue` that exits the borrow's lexical scope (critical for early-return fidelity with native Odin!).
   - At normal exit of the borrow's lexical block.
   - Note on faults: if a statement inside the borrow scope faults (`Div_By_Zero`, `Index_OOB`, `Overflow`, etc.), procedure-level fault propagation aborts the procedure and discards all pending writes, preserving Stage 6's atomic fault rollback semantics.

### 6.3 Exact IR, Quint & Lean Lowering of Borrowed Write-Back

**IR Nodes (`ir/types.odin`)**:
```odin
Borrow_Call :: struct {
    callee:      string,
    value_args:  []^Expr,      // Value + Shared_Ptr + Shared_Slice args
    borrow_args: []Borrow_Arg, // Mut_Ptr (place) + Mut_Slice (place + lo, hi)
    dest:        int,          // local receiving return value, or -1
}

Slice_Splice :: struct {
    target: Place,  // backing array or mutable slice place
    lo:     ^Expr,  // frozen low index
    hi:     ^Expr,  // frozen high index
    value:  ^Expr,  // updated subslice (guaranteed len == hi - lo)
    guards: Guards, // {.Slice_Bounds}
}
```
Scoped local borrows desugar completely during `ir/borrow.odin` into:
1. Frozen index/slice temps + `Local_Decl` reading the borrowed subobject (`place_read` or `Slice_Expr`),
2. Normal reads/writes on the local,
3. `Assign{frozen_place, local}` (for pointer borrows) or `Slice_Splice{frozen_place, lo, hi, local}` (for slice borrows) at every exit/end-of-lifetime point.

**Multi-Borrow Procedure Signatures in Quint & Lean**:
For `proc swap_and_sum(a: ^u32, b: ^u32, #by_ptr cfg: Config) -> u32`:
- **Quint 0.35.0**:
  ```quint
  pure def swap_and_sum(a: int, b: int, cfg: Config): { a_out: int, b_out: int, res: int, fault: str } = ...
  ```
  At call site `r := swap_and_sum(&s.slots[i], &s.slots[j], s.cfg)`:
  1. Freeze `i0 = i`, `j0 = j`; check `Index_Bounds` for both.
  2. Call `call_res = swap_and_sum(s.slots[i0], s.slots[j0], s.cfg)`.
  3. If `call_res.fault != ""` propagate fault; else write back `s' = { ...s, slots: s.slots.replaceAt(i0, call_res.a_out).replaceAt(j0, call_res.b_out) }`, `r = call_res.res`.
  - For `.Mut_Slice` write-back `slice_splice(xs, lo, hi, sub)`:
    `xs.slice(0, lo).concat(sub).concat(xs.slice(hi, xs.length()))` (note: check `lo <= hi and hi <= xs.length() and sub.length() == hi - lo`).
- **Lean 4.36.0**:
  ```lean
  structure SwapAndSumOut where
    a_out : UInt32
    b_out : UInt32
    res   : UInt32
    deriving Repr, DecidableEq

  def swap_and_sum (a b : UInt32) (cfg : Config) : Except Fault SwapAndSumOut := ...
  ```
  At call site: monadic `do` binding (`Except Fault`):
  1. `let a0 ← vecGet s.slots i0; let b0 ← vecGet s.slots j0`
  2. `let out ← swap_and_sum a0 b0 s.cfg`
  3. `let slots1 ← vecSet s.slots i0 out.a_out; let slots2 ← vecSet slots1 j0 out.b_out`
  4. `let s' := { s with slots := slots2 }; let r := out.res`
  - For `.Mut_Slice` write-back: `sliceSplice xs lo hi sub` (`(xs.extract 0 lo) ++ sub ++ (xs.extract hi xs.size)`), with a length-preservation lemma `sliceSplice_size : (sliceSplice xs lo hi sub = .ok xs') -> xs'.size = xs.size` so `Vector` length is preserved cleanly when splicing back into `[N]T`!

---

## 7. Concrete Native Odin Parity Corpus (Stage 14)

All backends (`Native Odin`, `IR Eval`, `Extracted Quint`, `Extracted Lean`) MUST execute against the exact same corpus under `tests/parity_corpus/`.

### 7.1 Directory Layout

```text
spec/
  spec.odin                                # Whitelisted zero-effect raven:spec annotations
tests/parity_corpus/
  positive/
    01_fixed_arrays/fixed_arrays.odin
    02_slices/slices.odin
    03_loop_static_range/loop_static_range.odin
    04_loop_while_decreases/loop_while_decreases.odin
    05_recursion_bounded/recursion_bounded.odin
    06_recursion_unbounded/recursion_unbounded.odin   # IR+Lean PASS; Quint E_QUINT_REQUIRES_BOUND
    07_generics_monomorph/generics_monomorph.odin
    08_borrows_disjoint/borrows_disjoint.odin
    09_borrowed_writeback/borrowed_writeback.odin
    10_ring_scheduler/ring_scheduler.odin
  negative/
    neg_*.odin                             # 38 fail-closed cases + expected.json manifest
  vectors/
    01_fixed_arrays.vectors.json           # Canonical in-domain & fault test vectors
    ...
    10_ring_scheduler.vectors.json
  mutants/
    manifest.json                          # Seeded source mutations that MUST fail verification
  specs/
    01_fixed_arrays_spec.qnt ... 10_ring_scheduler_spec.qnt
  proofs/
    FixedArraysProofs.lean ... RingSchedulerProofs.lean
  run_parity.sh                            # Unified 4-oracle differential & mutant gate
```

### 7.2 Positive Corpus Specification (10 Native Odin Programs)

Every positive package compiles cleanly with `odin build -collection:raven=. -custom-attribute:raven_checked,raven_wrap` and executes its in-domain vectors natively.

| # | Package | Procedures & Concrete Types | Independent Quint Invariant (TLC) | Independent Lean Theorem (Kernel-Audited) | Out-of-Domain Faults Tested (`IR == Quint == Lean`) |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **01** | `fixed_arrays` | `Grid :: struct { cells: [2][3]i16, totals: [2]i32 }`; `grid_get`, `grid_add_cell`, `grid_zero` (`@(raven_checked)`). | `totals[r] == sum(cells[r])`, `!fault` | `grid_add_cell_preserves_totals`, `grid_get_oob_faults` | `Index_OOB` (`r = 2`, `c = -1`), `Overflow` (`i16` max + 1) |
| **02** | `slices` | `Buf :: struct { data: [6]u32 }`; `slice_sum(xs: []u32) -> u32`, `slice_clamp_mut(xs: []u32, cap: u32)`, `clamp_window(b: ^Buf, lo, hi, cap: u32)`. | Elements outside `[lo, hi)` unchanged; elements inside `<= cap` | `clamp_window_frame` (framing outside `[lo, hi)`), `clamp_window_bound` | `Slice_OOB` (`lo > hi`, `hi = 7`), `Index_OOB` |
| **03** | `loop_static_range` | `N :: u32(8)`; `count_above(arr: [N]u32, thresh: u32) -> u32`, `first_gt(arr: [N]u32, thresh: u32) -> u32` (uses `for i in u32(0)..<N`, `spec.invariant`, `continue`, `break`, early `return`). | `count <= N`, `first_gt < N => arr[first_gt] > thresh` | `count_above_le_N`, `first_gt_sound` (over full `u32` domain) | None (total on all `[8]u32` inputs!) |
| **04** | `loop_while_decreases` | `bsearch_u32(arr: [8]u32, target: u32) -> u32` (`spec.invariant`, `spec.decreases(hi - lo)`, `spec.bound(10)`); `strided_sum(arr: [8]u32, step: u32) -> u32` (`spec.decreases(8 - i)`, `spec.bound(8)`). | `res < 8 => arr[res] == target` | `bsearch_no_fault` (for all arrays), `strided_sum_step_zero_faults` | `Measure_Not_Decreasing` (`strided_sum(..., step=0)`), `Bound_Exceeded` (`bsearch_tight_bound` with `spec.bound(2)`) |
| **05** | `recursion_bounded` | `gcd_u32(a, b: u32) -> u32` (`spec.decreases(b)`, `spec.bound(32)`); mutual `is_even_u16` / `is_odd_u16` (`spec.decreases(n)`, `spec.bound(16)`). | `gcd > 0` when `a > 0 \|\| b > 0`; `is_even(n) != is_odd(n)` | `gcd_divides_both`, `is_even_iff_mod2` | `Bound_Exceeded` (`is_even_u16(20)` exceeds `bound(16)`; `gcd_u32` on deep Fibonacci pair with tight bound) |
| **06** | `recursion_unbounded` | `gcd_unbounded(a, b: u32) -> u32` (`spec.decreases(b)`, **NO `spec.bound`**). | **N/A — Quint MUST fail closed with `E_QUINT_REQUIRES_BOUND`!** | `gcd_unbounded_total` (no fault for ALL `a b : UInt32`), `gcd_unbounded_comm` | Negative Quint gate: `raven-ir extract-quint` exits non-zero with `E_QUINT_REQUIRES_BOUND` |
| **07** | `generics_monomorph` | `Bounded_Buf :: struct($T: typeid, $N: u32) { data: [N]T, count: u32 }`; `Buf4_U32 :: Bounded_Buf(u32, 4)`; `Buf3_I16 :: Bounded_Buf(i16, 3)`; `clamp_t(x, lo, hi: $T) -> T`; `buf_push(b: ^Bounded_Buf($T, $N), v: T) -> bool`. | `count <= N` for both concrete buffers; wrap vs checked width fidelity | `buf_push_preserves_count_u32`, `buf_push_preserves_count_i16`, `clamp_t_in_range` | `Overflow` on checked `i16` instantiation where `u32` succeeds |
| **08** | `borrows_disjoint` | `swap_u32(a, b: ^u32)`, `checksum(#by_ptr s: Pair_Arr) -> u32`, `swap_fields(s: ^Pair_Arr)`, `swap_guarded(s: ^Pair_Arr, i, j: u32) -> bool` (`if i != j { swap_u32(&s.arr[i], &s.arr[j]) }`), `add_halves(s: ^Pair_Arr, mid: u32)` (`s.arr[:mid], s.arr[mid:]`). | `swap_fields` preserves sum; `swap_guarded` is no-op when `i == j`; `checksum` pure | `swap_u32_involution`, `swap_guarded_preserves_sum`, `add_halves_frame` | `Index_OOB` on `swap_guarded(i=99, j=0)`, `Slice_OOB` on `mid > len` |
| **09** | `borrowed_writeback` | `Slot :: struct { hits: u32, active: bool }`; `bump_or_abort(s: ^Table, i, lim: u32) -> bool` (lexical `slot := &s.slots[i]; slot.hits += 1; if slot.hits > lim { return false }; slot.active = true; return true`); `nested_bump(s: ^Org, g, i: u32)`; `sibling_update(s: ^Pair)`; `fault_mid_borrow(s: ^Table, i, d: u32)`. | Early-return preserves `slot.hits` increment; `fault_mid_borrow` leaves `s` untouched on `d == 0` | `bump_or_abort_early_return_writes_back`, `nested_bump_exact`, `fault_mid_borrow_atomic` | `Div_By_Zero` mid-borrow rolls back `s.slots[i].hits`; `Index_OOB` on borrow creation |
| **10** | `ring_scheduler` | Combined Aeneas benchmark: generic `Slot_Table(Task, 4)`, `#by_ptr policy: Policy`, scoped borrow `t := &s.tasks.items[idx]` with early-return write-back, static range loop + dynamic `for` loop with `invariant`/`decreases`/`bound`, disjoint subslice compaction `s.tasks.items[lo:hi]`. | `active_count <= 4`, `priority_order_preserved`, `no_lost_writeback`, `!fault` | Universal invariant preservation over full `u32` IDs/priorities + termination totality | `Index_OOB`, `Slice_OOB`, `Overflow`, `Bound_Exceeded` |

### 7.3 Negative Corpus Manifest (38 Fail-Closed Cases)

Every file in `tests/parity_corpus/negative/` MUST fail with the exact `Diag_Code` and non-empty `file:line:col`:

| Category | File | Construct Tested | Expected `Diag_Code` |
| :--- | :--- | :--- | :--- |
| Arrays/Slices | `neg_array_zero_len.odin` | `[0]u32` | `E_ARRAY_LEN` |
| Arrays/Slices | `neg_array_nonconst_len.odin` | `[n]u32` | `E_NOT_CONST` |
| Arrays/Slices | `neg_array_inferred_len.odin` | `[?]u32{1, 2}` | `E_ARRAY_LEN` |
| Arrays/Slices | `neg_array_too_large.odin` | `[1000]u8` (`> MAX_STATIC_ARRAY_LEN`) | `E_ARRAY_LEN` |
| Arrays/Slices | `neg_slice_in_struct.odin` | `S :: struct { xs: []u32 }` | `E_SLICE_FIELD` |
| Arrays/Slices | `neg_slice_in_array.odin` | `[2][]u32` | `E_SLICE_FIELD` |
| Arrays/Slices | `neg_slice_return.odin` | `proc(xs: []u32) -> []u32` | `E_SLICE_ESCAPE` |
| Arrays/Slices | `neg_bare_len_int.odin` | `n := len(xs)` (platform `int`) | `E_PLATFORM_INT` |
| Arrays/Slices | `neg_array_eq.odin` | `a == b` on `[4]u32` | `E_TYPE_MISMATCH` |
| Arrays/Slices | `neg_dyn_array.odin` | `[dynamic]u32` (Stage 6 preserved) | `E_DYN_ARRAY` |
| Arrays/Slices | `neg_map.odin` | `map[u32]u32` (Stage 6 preserved) | `E_MAP` |
| Loops/Rec | `neg_loop_no_termination.odin` | `for x > 0 { x -= 1 }` (unannotated) | `E_LOOP_NO_TERMINATION` |
| Loops/Rec | `neg_loop_infinite.odin` | `for { break }` | `E_LOOP_UNBOUNDED` |
| Loops/Rec | `neg_loop_range_platform_int.odin` | `for i in 0..<4` (inferred `int`) | `E_PLATFORM_INT` |
| Loops/Rec | `neg_loop_bound_nonconst.odin` | `spec.bound(n)` | `E_NOT_CONST` |
| Loops/Rec | `neg_loop_bound_zero.odin` | `spec.bound(0)` | `E_SPEC_INVALID` |
| Loops/Rec | `neg_spec_mid_body.odin` | `spec.invariant` after assignment | `E_SPEC_PLACEMENT` |
| Loops/Rec | `neg_branch_label.odin` | `outer: for ... { break outer }` | `E_BRANCH_LABEL` |
| Loops/Rec | `neg_rec_no_measure.odin` | Recursive proc without `spec.decreases` | `E_RECURSION_NO_MEASURE` |
| Loops/Rec | `neg_mutual_rec_missing.odin` | Mutual SCC with one proc missing `decreases` | `E_RECURSION_NO_MEASURE` |
| Loops/Rec | `neg_quint_loop_no_bound.odin` | Dynamic loop with `decreases`, no `bound` (Quint only) | `E_QUINT_REQUIRES_BOUND` |
| Loops/Rec | `neg_quint_rec_no_bound.odin` | Recursive proc with `decreases`, no `bound` (Quint only) | `E_QUINT_REQUIRES_BOUND` |
| Loops/Rec | `neg_bad_import.odin` | `import "core:os"` (whitelist check) | `E_IMPORT` |
| Generics | `neg_generic_uninstantiated.odin` | Generic proc never instantiated | `E_GENERIC_UNINSTANTIATED` |
| Generics | `neg_generic_bad_arg.odin` | `clamp_t(f32(1), f32(0), f32(2))` | `E_FLOAT` |
| Generics | `neg_generic_where.odin` | `proc(x: $T) where ...` | `E_GENERIC_WHERE` |
| Generics | `neg_generic_cycle.odin` | Polymorphic recursion `Wrap(Wrap(T))` | `E_MONO_CYCLE` |
| Borrows | `neg_alias_same_local.odin` | `swap_u32(&x, &x)` | `E_ALIAS_OVERLAP` |
| Borrows | `neg_alias_parent_child.odin` | `f(&s, &s.a)` | `E_ALIAS_OVERLAP` |
| Borrows | `neg_alias_const_idx.odin` | `swap_u32(&s.arr[1], &s.arr[1])` | `E_ALIAS_OVERLAP` |
| Borrows | `neg_alias_unguarded_idx.odin` | `swap_u32(&s.arr[i], &s.arr[j])` (no `i != j` guard) | `E_ALIAS_OVERLAP` |
| Borrows | `neg_alias_mut_shared.odin` | `f(&s.a, s)` (param 2 is `#by_ptr`) | `E_ALIAS_OVERLAP` |
| Borrows | `neg_alias_overlap_slices.odin` | `f(s.arr[:3], s.arr[2:])` | `E_ALIAS_OVERLAP` |
| Borrows | `neg_borrow_conflict.odin` | `p := &s.a; s.a = 1; p^ += 1` | `E_BORROW_CONFLICT` |
| Borrows | `neg_borrow_rebind.odin` | `p := &s.a; p = &s.b` | `E_BORROW_REBIND` |
| Borrows | `neg_borrow_copy.odin` | `p := &s.a; q := p` | `E_BORROW_ALIAS` |
| Borrows | `neg_borrow_escape.odin` | `return &s.a` | `E_BORROW_ESCAPE` |
| Borrows | `neg_double_pointer.odin` | `proc(p: ^^u32)` | `E_RAW_POINTER` |

*(Total: 38 negative cases — 34 new Stage 10–13 cases plus 4 preserved Stage 6 boundary controls (`neg_dyn_array`, `neg_map`, `neg_bad_import`, `neg_double_pointer`), alongside the untouched Stage 6 `tests/ir_corpus/invalid/` directory.)*

### 7.4 Four-Oracle Differential Execution Protocol (`tests/parity_corpus/run_parity.sh`)

Each vector file `tests/parity_corpus/vectors/<NN>_<name>.vectors.json` contains canonical JSON test cases:
```json
{
  "package": "09_borrowed_writeback",
  "cases": [
    {
      "id": "early_return_writes_back",
      "proc": "bump_or_abort",
      "kind": "in_domain",
      "inputs": { "s": { "slots": [{"hits": 5, "active": false}, ...] }, "i": 0, "lim": 5 },
      "expected_fault": "None"
    },
    {
      "id": "mid_borrow_div_zero_rollback",
      "proc": "fault_mid_borrow",
      "kind": "fault",
      "inputs": { "s": { "slots": [{"hits": 5, "active": false}, ...] }, "i": 0, "d": 0 },
      "expected_fault": "Div_By_Zero"
    }
  ]
}
```

**Differential Acceptance Gate (every positive corpus package must pass all 6 checks)**:
1. **Native Odin Build & Execution**: Compile the Odin package + generated vector runner with `odin build -collection:raven=. -custom-attribute:raven_checked,raven_wrap`. Execute all `kind == "in_domain"` vectors and capture canonical JSON outputs (`Native`).
2. **IR Evaluator Execution**: Run `bin/raven-ir eval --fragment=advanced` on BOTH `in_domain` and `fault` vectors (`IR`).
3. **Extracted Quint Execution & Model Checking** (all packages except `06_recursion_unbounded`, which must fail closed with `E_QUINT_REQUIRES_BOUND`):
   - `bin/raven-ir extract-quint --fragment=advanced` + `check-quint` staleness gate.
   - `quint typecheck` + `quint verify --backend tlc` on independent invariants (`specs/<NN>_*_spec.qnt`).
   - Evaluate every vector in `Quint` (via generated Quint test harness / `quint run`) and replay real Quint ITF traces against compiled native Odin (`Quint`).
4. **Extracted Lean 4 Execution & Proof Discharge** (all 10 packages, including `06_recursion_unbounded`):
   - `bin/raven-ir extract-lean --fragment=advanced` + `check-lean` staleness gate.
   - Compile extracted `.olean` + independent `proofs/*Proofs.lean` under `lean -DwarningAsError=true` + pure-kernel axiom audit (ONLY `[propext, Classical.choice, Quot.sound]`, rejecting `sorryAx`, custom `axiom`, `Lean.ofReduceBool`, `Lean.trustCompiler`, `@[implemented_by]`, `@[extern]`).
   - Execute every vector against the extracted Lean definitions via a compiled Lean harness (`Lean`).
5. **Exact Cross-Oracle Equality**:
   - For every `in_domain` vector: assert `Native == IR == Quint == Lean` (and `fault == "None"`).
   - For every `fault` vector: assert `IR.fault == Quint.fault == Lean.fault == expected_fault` AND post-state equals pre-state (atomic rollback!).
6. **Re-Extracted Mutant Killing (`tests/parity_corpus/mutants/manifest.json`)**:
   - At least one seeded mutation per stage (10: off-by-one slice high bound; 11: broken loop invariant & missing decrease step; 12: wrong generic width truncation; 13: dropped early-return write-back & overlapping borrow) MUST be killed after re-extraction by TLC, Lean proof failure, differential divergence, or fail-closed IR rejection.

---

## 8. File Ownership & Rollout Order

| Stage | New Files | Extended Files | Acceptance Command |
| :--- | :--- | :--- | :--- |
| **10** | `ir/array_test.odin`, `tests/stage10_arrays.sh` | `ir/{types,frontend,lower,checks,eval,json,emit_quint,emit_lean}.odin`, `ir/cmd/main.odin`, `bin/raven-ir` | `mise exec -- bash tests/stage10_arrays.sh` |
| **11** | `spec/spec.odin`, `ir/loop_test.odin`, `tests/stage11_loops_rec.sh` | `ir/{types,frontend,lower,checks,eval,json,emit_quint,emit_lean}.odin` | `mise exec -- bash tests/stage11_loops_rec.sh` |
| **12** | `ir/mono.odin`, `ir/mono_test.odin`, `tests/stage12_generics.sh` | `ir/{types,frontend,lower,json}.odin` | `mise exec -- bash tests/stage12_generics.sh` |
| **13** | `ir/borrow.odin`, `ir/borrow_test.odin`, `tests/stage13_borrows.sh` | `ir/{types,frontend,lower,checks,eval,json,emit_quint,emit_lean}.odin` | `mise exec -- bash tests/stage13_borrows.sh` |
| **14** | `tests/parity_corpus/**` | `mise.toml` (`test:advanced`, wired into `test`), `impl-plans/evidence.md`, `README.md` | `mise exec -- bash tests/parity_corpus/run_parity.sh` & `mise run test` |

---

## 9. Soundness Limits & Explicitly Unsupported Constructs (Fail-Closed)

Even after Stage 14, Raven does NOT claim full Rust/Aeneas parity across arbitrary unsafe Odin. The following remain **explicitly out of scope and fail closed**:

1. **Heap, Dynamic Containers & Unbounded Data**: `[dynamic]T`, `map[K]V`, `string`/`cstring`, `new`/`make`/`append`/`delete`, custom allocators, `context` mutation, recursive heap data structures (linked lists/trees via pointers).
2. **General Aliasing & Escaping Borrows**: Returning `^T` or `[]T`, storing pointers or slices inside structs/arrays, pointer rebinding, pointer arithmetic (`[^]T`, `rawptr`), unguarded dynamic index aliasing `&arr[i], &arr[j]` without a dominating `i != j` fact, overlapping subslices.
3. **Unverified Effects & Platform Types**: Any `import` other than `"raven:spec"`, `foreign` blocks, mutable globals, IO/OS/FFI, `defer`, `using`, `when`, `union`/`any`, `f16..f64`, platform-dependent `int`/`uint`/`uintptr` (except inside explicit `u32(len(a))` / `u64(len(a))` conversions).
4. **Rust Trait / Higher-Order Equivalents**: Odin has no trait system or trait bounds; generic `where` clauses, procedure groups, and first-class procedure values/closures fail closed.
5. **Backend Asymmetry (Explicit, Never Silent)**: Quint 0.35.0 lacks native recursion and unbounded loops; therefore Quint requires explicit `spec.bound(K)` on dynamic loops and recursive procedures and faults with `Bound_Exceeded` if exhausted, whereas Lean 4.36.0 proves unbounded termination via `termination_by`.
6. **Trusted Computing Base**: `ir/{frontend,lower,mono,borrow,emit_quint,emit_lean}.odin` remain unverified translators; their fidelity to compiled Odin is empirically guarded by the Stage 14 four-oracle differential corpus and re-extracted mutant suite, not a mechanized compiler proof.

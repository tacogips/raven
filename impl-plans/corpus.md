# Native parity corpus (tests/parity_native)

Genuine, compilable Odin packages that implement the positive corpus of
`impl-plans/advanced.md` §7.2. Both extractors will later consume exactly these
procedures. No extractor code was touched.

Run: `mise exec -- bash tests/parity_native/run.sh` (last run: PASS, all 10
packages). Binaries and logs go to `.raven/parity_native/`.

## Layout

| Path | Purpose |
|---|---|
| `spec/spec.odin` | Zero-effect `invariant` / `decreases` / `bound` markers. Imported as `import "raven:spec"` with `-collection:raven=tests/parity_native`. With `-define:RAVEN_RUNTIME_CHECKS=true`, `invariant` panics, so the gate checks invariants natively. |
| `packages/NN_name/*.odin` | The verified procedures. Every proc is `@(raven_checked)`. |
| `runners/NN_name/main.odin` | Native harness. It prints in-domain results. With `fault:<id>` it runs an out-of-domain call. |
| `reference.py` | Independent expected values: big-int models with explicit range checks, `math.gcd`, list slicing and dictionaries. They are not transliterations of the Odin. |
| `check.sh` | `odin check` of every package and `spec`, using `-collection:raven=. -custom-attribute:raven_checked,raven_wrap`. |
| `run.sh` | The gate. |

## What run.sh checks

1. `odin check` passes for `spec` and all 10 packages.
2. All 10 runners build with real Odin (`dev-2026-12-nightly:709b1cf`), with
   spec invariants enforced.
3. Runner stdout is byte-identical to `reference.py NN`. This covers 6, 20, 19,
   7, 19, 20, 15, 7, 15, 12, 9 and 15 lines for packages 01–10.
4. Every out-of-domain vector marked `native_trap=yes` exits non-zero. Odin
   bounds, slice and divide checks give exit 133 (SIGTRAP). Vectors with
   `native_trap=no` are only modelled, because Odin wraps silently on
   overflow, ignores `spec.bound`, and loops forever when the measure does not
   decrease.
5. Negative controls: a tampered expectation is detected, and a seeded
   `hi-1` slice mutant is killed by output divergence.

## Expected observations per package

Fault names are the `Fault_Kind`s that IR Eval, Quint and Lean must report.
The post-state of a faulting call must equal its pre-state (atomic rollback).
"Native" means the value the native runner prints and `reference.py` predicts.
Full in-domain vectors are the runner source plus `reference.py NN`.

| # | Package | In-domain (all four oracles agree with Native) | Out-of-domain `Fault_Kind` (IR = Quint = Lean) | Quint | Lean |
|---|---|---|---|---|---|
| 01 | `fixed_arrays` | `grid_get(base,0,0)=1`, `(1,2)=-300`. After `add(0,1,+5)`, `add(1,2,-700)` and `add(1,0,+32667)`, `totals[r]==sum(cells[r])` still holds. `grid_zero` clears everything. | `grid_get r=2` and `c=3` give `Index_OOB`. `add(1,1,+32600)` gives `Overflow` (i16). | extract and verify | extract and prove |
| 02 | `slices` | `window_sum[0,6)=231`, `[2,4)=77`, `[3,3)=0`. `clamp_window(1,5,10)` gives `[5,10,7,10,9,90]`. Elements outside `[lo,hi)` are unchanged. `slice_sum([4,5,6])=15`. | `lo=3,hi=2` and `hi=7` give `Slice_OOB`. | pass | pass |
| 03 | `loop_static_range` | `count_above`, `first_gt` (N=8 when absent) and `sum_until` (u64) are total on all `[8]u32`. `continue`, `break` and early `return` are all exercised. Max-value arrays give `count_above=8` and `sum_until=8*(2^32-1)`. | none | pass (static range, so no bound needed) | pass |
| 04 | `loop_while_decreases` | `bsearch_u32` returns the index, or 8 when absent. `strided_sum(a,s)=sum(a[::s])` for `s>=1`. `bsearch_tight_bound` (`spec.bound(2)`) finds targets 9 and 5 (index 4, 2). | `strided_sum(step=0)` gives `Measure_Not_Decreasing`. `bsearch_tight_bound` on an absent target (needs 4 trips) gives `Bound_Exceeded`. Native does not trap for either. | pass (explicit bounds 10, 2 and 8 stamped in the header) | pass |
| 05 | `recursion_bounded` | `gcd_u32` agrees with `math.gcd`, including the `(832040,514229)` pair (at most 32 recursive calls, asserted by the model). `is_even/odd` for `n<=16` is the parity of `n`. | `is_even_u16(20)` gives `Bound_Exceeded` (20 recursive calls > 16). `gcd_u32(1836311903,1134903170)` gives `Bound_Exceeded` (more than 32 calls, asserted by the model). Both are model-only. | pass (depth-chain `__d0..__d32` and `__d0..__d16`) | pass |
| 06 | `recursion_unbounded` | `gcd_unbounded` agrees with `math.gcd` on all pairs, including `(2971215073,1836311903)`. | none, and Lean is total (no fault for any `a b : UInt32`) | **MUST fail closed: `E_QUINT_REQUIRES_BOUND`** at the proc | pass (`termination_by b`) |
| 07 | `generics_monomorph` | `clamp_u32(5/15/25,10,20)=10/15/20`. `clamp_i16(-5/0/32767,-3,3)=-3/0/3`. `Buf4_U32` takes 4 pushes, then the 5th returns false with count 4. `Buf3_I16` takes 3 pushes, then the 4th returns false. `total_u32=4294967295`. `total_i16=123`. | `total_i16` of `[30000,30000,1]` gives `Overflow`, while the u32 instantiation of the same values succeeds. | pass; instantiations `Bounded_Buf__u32__4`, `Bounded_Buf__i16__3`, `clamp_t__u32`, `clamp_t__i16`, `buf_push__*`, `buf_total__*` | pass |
| 08 | `borrows_disjoint` | `swap_fields` preserves `a+b`. `swap_guarded(0,3)` swaps and returns true. `swap_guarded(2,2)` is a no-op returning false. `add_halves` for mid 0, 1, 2 and 4 gives `[10,20,30,40]`, `[30,20,30,40]`, `[40,60,30,40]` and `[10,20,30,40]`. Checksum is always `sum(arr)+a+b`. | `swap_guarded(i=99,j=0)` gives `Index_OOB`. `add_halves(mid=5)` gives `Slice_OOB`. | pass | pass |
| 09 | `borrowed_writeback` | `bump_or_abort(0,lim5)` returns false, but the increment is **written back** (hits 6, active false). `(1,lim5)` returns true, giving `(1,true)`. `(2,lim10)` returns true, giving `(10,true)`. `nested_bump` ends with `total=3`, `t1s2=(2,true)` and `t0s3=(1,true)`. `sibling_update` gives left `(3,false)` and right `(13,true)`. `fault_mid_borrow(i=3,d=7)` leaves slot 3 at `(142,false)`. | `fault_mid_borrow(d=0)` gives `Div_By_Zero`, and `s.slots[i].hits` must NOT keep the `+1` (rollback). `bump_or_abort(i=10)` gives `Index_OOB` at borrow creation. | pass | pass |
| 10 | `ring_scheduler` | Admit gives 3 tasks, the 4th succeeds and the 5th returns false. `max_prio=9`. `run`, `run_all` and `drain(8)` with `Policy{max_runs=3,quantum=1}` keep `active_count == #active tasks <= 4`. `compact` subslice updates are reflected in `active_count`. | `sched_run(idx=10)` gives `Index_OOB`. `sched_compact(1,5)` gives `Slice_OOB`. `sched_drain(rounds=9, quantum=0)` gives `Bound_Exceeded` (bound 8). `sched_run` with `runs=1,quantum=u32::MAX` gives `Overflow`. | pass | pass |

## Extractor obligations visible in these files

- `spec.invariant`, `decreases` and `bound` appear only as the leading
  statements of a loop body or proc body.
- Loops are written `for cond {}` with explicit counters, or
  `for i in u32(0) ..< N` for static ranges. There is no platform `int` in any
  value: `len` is only used as `u32(len(xs))`.
- Odin finding: a `#by_ptr` parameter is not addressable, so slicing its array
  field fails (`Cannot slice array`). `window_sum` therefore copies the field to
  a local (`data := b.data`) before slicing. The IR must accept that local-copy
  view.
- Odin finding: the native `spec.bound` is a no-op. Bound and measure faults
  exist only in the IR, Quint and Lean semantics. Native runs only cover
  in-domain vectors, which is why the gate marks those faults model-only.
- Only the compiler- and runtime-visible traps are checked natively. The
  Overflow and Bound/Measure faults rely on the Python models until the IR
  evaluator exists.
- `run.sh` does not cover the plan's 38 negative cases. They are still to be
  written when the extractors land.

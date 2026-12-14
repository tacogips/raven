/-!
Independent big-step semantics of the raven-ir core (`ir/eval.odin`) and proofs of the
semantic-preservation properties that `ir/emit_lean.odin` and `ir/emit_quint.odin` rely on.

This file is handwritten and does NOT import the extraction of `ir/kernel`: it is a second,
independent description of the same arithmetic.  `KernelLink.lean` proves that the model's
arithmetic equals the production kernel's (extracted) arithmetic, and `tests/self/run.py`
checks the model against the Lean that `raven-ir extract-lean` actually generates.

Values are mathematical `Int`s (booleans are `0` / `1`); a fixed-width kind only appears on the
operators that wrap or check.  Frames hold the locals and the single mutable state, both as
total functions `Nat → Int` (state fields and locals are indexed).
-/

namespace IrSemantics

-- ------------------------------------------------------------------ widths and wrapping

inductive Kind where
  | i8 | i16 | i32 | i64 | u8 | u16 | u32 | u64
  deriving DecidableEq, Repr

def Kind.bits : Kind → Nat
  | .i8 | .u8 => 8 | .i16 | .u16 => 16 | .i32 | .u32 => 32 | .i64 | .u64 => 64

def Kind.signed : Kind → Bool
  | .i8 | .i16 | .i32 | .i64 => true
  | _ => false

def Kind.lo (k : Kind) : Int := if k.signed then -(2 ^ (k.bits - 1) : Int) else 0
def Kind.hi (k : Kind) : Int :=
  if k.signed then (2 ^ (k.bits - 1) : Int) - 1 else (2 ^ k.bits : Int) - 1

/-- Two's complement reduction into the range of `k`. -/
def Kind.wrap (k : Kind) (v : Int) : Int :=
  if k.signed then v.bmod (2 ^ k.bits) else v % (2 ^ k.bits)

def InRange (k : Kind) (v : Int) : Prop := k.lo ≤ v ∧ v ≤ k.hi

theorem wrap_in_range (k : Kind) (v : Int) : InRange k (k.wrap v) := by
  cases k <;> simp only [InRange, Kind.wrap, Kind.lo, Kind.hi, Kind.signed, Kind.bits, ite_true,
    ite_false, Bool.false_eq_true, Int.bmod_def] <;> simp <;> (try split) <;> omega

theorem wrap_idem (k : Kind) (v : Int) (h : InRange k v) : k.wrap v = v := by
  obtain ⟨h1, h2⟩ := h
  cases k <;> simp only [Kind.lo, Kind.hi, Kind.signed, Kind.bits, ite_true,
    ite_false, Bool.false_eq_true] at h1 h2 <;>
    simp only [Kind.wrap, Kind.signed, Kind.bits, ite_true, ite_false, Bool.false_eq_true,
      Int.bmod_def] <;> simp at h1 h2 ⊢ <;> (try split) <;> omega

-- ------------------------------------------------------------------ operators

inductive Fault where
  | divZero | divOverflow | shiftRange | overflow
  deriving DecidableEq, Repr

inductive Res (α : Type) where
  | ok (a : α)
  | fault (f : Fault)
  deriving DecidableEq, Repr

inductive BOp where
  | add | sub | mul | div | rem | shl | shr | lt | eq | band | bor
  deriving DecidableEq, Repr

/-- `+ - *`: exact result, checked (fault unless representable) or wrapped. -/
def ovf (k : Kind) (checked : Bool) (r : Int) : Res Int :=
  if checked then (if k.lo ≤ r ∧ r ≤ k.hi then .ok r else .fault .overflow) else .ok (k.wrap r)

/-- One binary operation on already evaluated operands.  `guarded = false` is the form the
emitter produces once a guard was proved redundant: the operation is then applied raw. -/
def arith (op : BOp) (k : Kind) (checked guarded : Bool) (a b : Int) : Res Int :=
  match op with
  | .add => ovf k checked (a + b)
  | .sub => ovf k checked (a - b)
  | .mul => ovf k checked (a * b)
  | .div =>
    if guarded then
      (if b = 0 then .fault .divZero
       else if k.signed = true ∧ a = k.lo ∧ b = -1 then .fault .divOverflow
       else .ok (a.tdiv b))
    else .ok (a.tdiv b)
  | .rem =>
    if guarded then
      (if b = 0 then .fault .divZero
       else if k.signed = true ∧ a = k.lo ∧ b = -1 then .fault .divOverflow
       else .ok (a.tmod b))
    else .ok (a.tmod b)
  | .shl =>
    if guarded then
      (if 0 ≤ b ∧ b < k.bits then .ok (k.wrap (a * 2 ^ b.toNat)) else .fault .shiftRange)
    else .ok (k.wrap (a * 2 ^ b.toNat))
  | .shr =>
    if guarded then
      (if 0 ≤ b ∧ b < k.bits then .ok (k.wrap (a / 2 ^ b.toNat)) else .fault .shiftRange)
    else .ok (k.wrap (a / 2 ^ b.toNat))
  | .lt => .ok (if a < b then 1 else 0)
  | .eq => .ok (if a = b then 1 else 0)
  | .band => .ok (if a ≠ 0 ∧ b ≠ 0 then 1 else 0)
  | .bor => .ok (if a ≠ 0 ∨ b ≠ 0 then 1 else 0)

theorem zo_in_range (k : Kind) : ∀ n : Int, (n = 0 ∨ n = 1) → InRange k n := by
  intro n hn
  cases k <;> rcases hn with rfl | rfl <;> simp [InRange, Kind.lo, Kind.hi, Kind.signed, Kind.bits]

/-- Every successful `+ - * << >>` and comparison result is representable in its kind, for all
operands.  (`/` and `%` are exact truncating operations on in-range operands; their narrow-kind
representability is *not* proved here, see `impl-plans/self-semantics.md`.) -/
theorem arith_in_range (op : BOp) (k : Kind) (c g : Bool) (a b v : Int)
    (hop : op ≠ .div ∧ op ≠ .rem) (h : arith op k c g a b = .ok v) : InRange k v := by
  have hw := wrap_in_range k
  have h01 := zo_in_range k
  cases op <;> simp only [arith, ovf] at h
  · split at h
    · split at h
      · cases h; rename_i hc; exact ⟨hc.1, hc.2⟩
      · cases h
    · cases h; exact hw _
  · split at h
    · split at h
      · cases h; rename_i hc; exact ⟨hc.1, hc.2⟩
      · cases h
    · cases h; exact hw _
  · split at h
    · split at h
      · cases h; rename_i hc; exact ⟨hc.1, hc.2⟩
      · cases h
    · cases h; exact hw _
  · exact absurd rfl hop.1
  · exact absurd rfl hop.2
  · split at h
    · split at h
      · cases h; exact hw _
      · cases h
    · cases h; exact hw _
  · split at h
    · split at h
      · cases h; exact hw _
      · cases h
    · cases h; exact hw _
  · cases h; apply h01; split <;> simp
  · cases h; apply h01; split <;> simp
  · cases h; apply h01; split <;> simp
  · cases h; apply h01; split <;> simp

-- ------------------------------------------------------------------ expressions

inductive Expr where
  | lit (n : Int)
  | loc (i : Nat)
  | st (f : Nat)
  | bin (op : BOp) (k : Kind) (checked guarded : Bool) (a b : Expr)
  | cast (k : Kind) (a : Expr)
  | minE (a b : Expr)

structure Frame where
  loc : Nat → Int
  sta : Nat → Int

def upd (f : Nat → Int) (i : Nat) (v : Int) : Nat → Int := fun j => if j = i then v else f j

/-- Big-step evaluation: `&&` and `||` short-circuit; operands left to right; a fault wins. -/
def eval (fr : Frame) : Expr → Res Int
  | .lit n => .ok n
  | .loc i => .ok (fr.loc i)
  | .st f => .ok (fr.sta f)
  | .bin op k c g a b =>
    match eval fr a with
    | .fault f => .fault f
    | .ok x =>
      if op = .band ∧ x = 0 then .ok 0
      else if op = .bor ∧ x ≠ 0 then .ok 1
      else
        match eval fr b with
        | .fault f => .fault f
        | .ok y => arith op k c g x y
  | .cast k a =>
    match eval fr a with
    | .fault f => .fault f
    | .ok x => .ok (k.wrap x)
  | .minE a b =>
    match eval fr a with
    | .fault f => .fault f
    | .ok x =>
      match eval fr b with
      | .fault f => .fault f
      | .ok y => .ok (min x y)

theorem band_short_circuit (fr : Frame) (k : Kind) (c g : Bool) (a b : Expr)
    (h : eval fr a = .ok 0) : eval fr (.bin .band k c g a b) = .ok 0 := by
  simp [eval, h]

theorem bor_short_circuit (fr : Frame) (k : Kind) (c g : Bool) (a b : Expr) (x : Int)
    (h : eval fr a = .ok x) (hx : x ≠ 0) : eval fr (.bin .bor k c g a b) = .ok 1 := by
  simp [eval, h, hx]

/-- The right operand of a short circuit is not evaluated, so its fault is not reached. -/
theorem band_guards_fault (fr : Frame) (k : Kind) (c g : Bool) (a b : Expr) (f : Fault)
    (h : eval fr a = .ok 0) (_hb : eval fr b = .fault f) :
    eval fr (.bin .band k c g a b) = .ok 0 := band_short_circuit fr k c g a b h

/-- Non-vacuity: with a non-short-circuiting left operand the same fault is reached. -/
theorem band_reaches_fault (fr : Frame) (k : Kind) (c g : Bool) (a b : Expr) (x : Int) (f : Fault)
    (h : eval fr a = .ok x) (hx : x ≠ 0) (hb : eval fr b = .fault f) :
    eval fr (.bin .band k c g a b) = .fault f := by
  simp [eval, h, hx, hb]

theorem eval_bin_in_range (fr : Frame) (op : BOp) (k : Kind) (c g : Bool) (a b : Expr) (v : Int)
    (hop : op ≠ .div ∧ op ≠ .rem) (h : eval fr (.bin op k c g a b) = .ok v) : InRange k v := by
  have h01 := zo_in_range k
  simp only [eval] at h
  split at h
  · cases h
  · split at h
    · cases h; exact h01 _ (Or.inl rfl)
    · split at h
      · cases h; exact h01 _ (Or.inr rfl)
      · split at h
        · cases h
        · exact arith_in_range _ _ _ _ _ _ _ hop h

-- ------------------------------------------------------------------ statements

/-- Statements.  Blocks are right-nested `seq`; `callUpd` is a call of an update procedure
whose body is inlined (the call graph is acyclic), sharing the caller's state; the single
argument becomes callee local 0 and a returned value is stored in local `dest`. -/
inductive Stmt where
  | skip
  | setLoc (i : Nat) (e : Expr)
  | setSt (f : Nat) (e : Expr)
  | seq (a b : Stmt)
  | ite (c : Expr) (t e : Stmt)
  | ret (e : Expr)
  | callUpd (body : Stmt) (arg : Expr) (dest : Nat)

inductive Out where
  | normal (fr : Frame)
  | returned (fr : Frame) (v : Int)
  | fault (f : Fault)

def exec : Stmt → Frame → Out
  | .skip, fr => .normal fr
  | .setLoc i e, fr =>
    match eval fr e with
    | .ok v => .normal { fr with loc := upd fr.loc i v }
    | .fault f => .fault f
  | .setSt i e, fr =>
    match eval fr e with
    | .ok v => .normal { fr with sta := upd fr.sta i v }
    | .fault f => .fault f
  | .seq a b, fr =>
    match exec a fr with
    | .normal fr' => exec b fr'
    | o => o
  | .ite c t e, fr =>
    match eval fr c with
    | .ok v => if v ≠ 0 then exec t fr else exec e fr
    | .fault f => .fault f
  | .ret e, fr =>
    match eval fr e with
    | .ok v => .returned fr v
    | .fault f => .fault f
  | .callUpd body arg dest, fr =>
    match eval fr arg with
    | .fault f => .fault f
    | .ok v =>
      match exec body { loc := fun i => if i = 0 then v else 0, sta := fr.sta } with
      | .fault f => .fault f
      | .normal fr' => .normal { fr with sta := fr'.sta }
      | .returned fr' r => .normal { fr with sta := fr'.sta, loc := upd fr.loc dest r }

/-- A call of a State_Update procedure: the new state is committed only if no fault happened. -/
def callProc (body : Stmt) (args : Nat → Int) (s : Nat → Int) : (Nat → Int) × Res Int :=
  match exec body { loc := args, sta := s } with
  | .fault f => (s, .fault f)
  | .normal fr => (fr.sta, .ok 0)
  | .returned fr v => (fr.sta, .ok v)

-- ------------------------------------------------------------------ failure handling

/-- Atomic failure: a faulting call leaves the caller's state untouched, whatever it wrote. -/
theorem callProc_fault_rolls_back (body : Stmt) (args : Nat → Int) (s : Nat → Int) (f : Fault)
    (h : (callProc body args s).2 = .fault f) : (callProc body args s).1 = s := by
  unfold callProc at *
  split at h <;> simp_all

/-- Commit: a call that does not fault returns the new state of its execution. -/
theorem callProc_commits (body : Stmt) (args : Nat → Int) (s : Nat → Int) (v : Int)
    (h : (callProc body args s).2 = .ok v) :
    ∃ fr, ((exec body ⟨args, s⟩ = .normal fr ∧ v = 0) ∨
           exec body ⟨args, s⟩ = .returned fr v) ∧
          (callProc body args s).1 = fr.sta := by
  unfold callProc at *
  generalize exec body ⟨args, s⟩ = E at h ⊢
  cases E with
  | fault f => simp at h
  | normal fr => exact ⟨fr, Or.inl ⟨rfl, by simpa using h.symm⟩, rfl⟩
  | returned fr r =>
    have hr : r = v := by simpa using h
    subst hr
    exact ⟨fr, Or.inr rfl, rfl⟩

/-- Fault absorption: statements after a faulting statement never run. -/
theorem exec_fault_absorbs (a b : Stmt) (fr : Frame) (f : Fault) (h : exec a fr = .fault f) :
    exec (.seq a b) fr = .fault f := by
  simp [exec, h]

/-- Return absorption: statements after a return never run. -/
theorem exec_return_absorbs (a b : Stmt) (fr fr' : Frame) (v : Int)
    (h : exec a fr = .returned fr' v) : exec (.seq a b) fr = .returned fr' v := by
  simp [exec, h]

/-- A fault inside an update call is a fault of the caller (the callee's partial writes are
dropped together with it). -/
theorem callUpd_fault_propagates (body : Stmt) (arg : Expr) (dest : Nat) (fr : Frame) (v : Int)
    (f : Fault) (ha : eval fr arg = .ok v)
    (hb : exec body ⟨fun i => if i = 0 then v else 0, fr.sta⟩ = .fault f) :
    exec (.callUpd body arg dest) fr = .fault f := by
  simp [exec, ha, hb]

/-- Partial writes before a fault are invisible: a body that writes state and then faults
leaves the caller's state exactly as it was. -/
theorem write_then_fault_is_invisible (i : Nat) (e : Expr) (rest : Stmt) (args : Nat → Int)
    (s : Nat → Int) (f : Fault) (he : ∃ v, eval ⟨args, s⟩ e = .ok v)
    (hr : ∀ v : Int, exec rest { loc := args, sta := upd s i v } = .fault f) :
    callProc (.seq (.setSt i e) rest) args s = (s, .fault f) := by
  obtain ⟨v, hv⟩ := he
  simp only [callProc, exec, hv]
  have := hr v
  simp [this]

/-- The whole procedure is a state transformer `State -> Option (State × Result)`, the shape of
the generated Lean (`Option (S × R)`): `none` exactly when the IR faults. -/
def callProcOpt (body : Stmt) (args : Nat → Int) (s : Nat → Int) : Option ((Nat → Int) × Int) :=
  match callProc body args s with
  | (s', .ok v) => some (s', v)
  | (_, .fault _) => none

theorem callProcOpt_none_iff (body : Stmt) (args : Nat → Int) (s : Nat → Int) :
    callProcOpt body args s = none ↔ ∃ f, (callProc body args s).2 = .fault f := by
  unfold callProcOpt
  split <;> rename_i x s' v hx <;> simp [hx]

-- ------------------------------------------------------------------ guard elision

/-- A guard is redundant exactly when the right operand is a literal that satisfies it. -/
def elidable (op : BOp) (k : Kind) : Expr → Bool
  | .lit n =>
    match op with
    | .div | .rem => decide (n ≠ 0) && (!k.signed || decide (n ≠ -1))
    | .shl | .shr => decide (0 ≤ n) && decide (n < k.bits)
    | _ => false
  | _ => false

def elide : Expr → Expr
  | .lit n => .lit n
  | .loc i => .loc i
  | .st f => .st f
  | .bin op k c g a b => .bin op k c (g && !elidable op k b) (elide a) (elide b)
  | .cast k a => .cast k (elide a)
  | .minE a b => .minE (elide a) (elide b)

theorem arith_elide (op : BOp) (k : Kind) (c : Bool) (n a : Int)
    (h : elidable op k (.lit n) = true) : arith op k c false a n = arith op k c true a n := by
  cases op <;> simp only [elidable, Bool.and_eq_true, decide_eq_true_eq, Bool.or_eq_true,
    Bool.not_eq_true', Bool.false_eq_true] at h <;> simp only [arith] <;> try rfl
  · obtain ⟨h1, h2⟩ := h
    have hn : ¬ (n = 0) := h1
    have hm : ¬ (k.signed = true ∧ a = k.lo ∧ n = -1) := by
      intro ⟨hs, _, hn1⟩
      rcases h2 with h2 | h2
      · rw [hs] at h2; cases h2
      · exact h2 hn1
    simp [hn, hm]
  · obtain ⟨h1, h2⟩ := h
    have hn : ¬ (n = 0) := h1
    have hm : ¬ (k.signed = true ∧ a = k.lo ∧ n = -1) := by
      intro ⟨hs, _, hn1⟩
      rcases h2 with h2 | h2
      · rw [hs] at h2; cases h2
      · exact h2 hn1
    simp [hn, hm]
  · simp [h]
  · simp [h]

/-- Semantic preservation of guard elision, for every frame. -/
theorem elide_preserves (e : Expr) (fr : Frame) : eval fr (elide e) = eval fr e := by
  induction e with
  | lit n => rfl
  | loc i => rfl
  | st f => rfl
  | bin op k c g a b iha ihb =>
    simp only [elide, eval, iha, ihb]
    cases hx : eval fr a with
    | fault f => rfl
    | ok x =>
      simp only
      split
      · rfl
      · split
        · rfl
        · cases hy : eval fr b with
          | fault f => rfl
          | ok y =>
            simp only
            cases hel : elidable op k b with
            | false => simp
            | true =>
              cases b with
              | lit n =>
                have hy' : y = n := by simp [eval] at hy; omega
                subst hy'
                cases g
                · rfl
                · simpa using (arith_elide op k c y x hel)
              | _ => simp [elidable] at hel
  | cast k a ih => simp only [elide, eval, ih]
  | minE a b iha ihb => simp only [elide, eval, iha, ihb]

-- ------------------------------------------------------------------ dead code after a return

/-- Static return analysis (`stmt_returns` in `ir/emit_lean.odin`). -/
def returns : Stmt → Bool
  | .ret _ => true
  | .seq a b => returns a || returns b
  | .ite _ t e => returns t && returns e
  | _ => false

/-- A statement the analysis says returns never completes normally: it returns or faults. -/
theorem returns_sound : ∀ (s : Stmt) (fr fr' : Frame), returns s = true → exec s fr ≠ .normal fr' := by
  intro s
  induction s with
  | skip => intro fr fr' h; simp [returns] at h
  | setLoc i e => intro fr fr' h; simp [returns] at h
  | setSt i e => intro fr fr' h; simp [returns] at h
  | seq a b iha ihb =>
    intro fr fr' h hn
    simp only [returns, Bool.or_eq_true] at h
    simp only [exec] at hn
    cases hx : exec a fr with
    | normal fr1 =>
      rw [hx] at hn
      simp only at hn
      rcases h with h | h
      · exact iha fr fr1 h hx
      · exact ihb fr1 fr' h hn
    | returned f v => rw [hx] at hn; simp at hn
    | fault f => rw [hx] at hn; simp at hn
  | ite c t e iht ihe =>
    intro fr fr' h hn
    simp only [returns, Bool.and_eq_true] at h
    simp only [exec] at hn
    cases hc : eval fr c with
    | fault f => rw [hc] at hn; simp at hn
    | ok v =>
      rw [hc] at hn
      simp only at hn
      split at hn
      · exact iht fr fr' h.1 hn
      · exact ihe fr fr' h.2 hn
  | ret e =>
    intro fr fr' h hn
    simp only [exec] at hn
    cases hc : eval fr e with
    | fault f => rw [hc] at hn; simp at hn
    | ok v => rw [hc] at hn; simp at hn
  | callUpd body arg dest ih => intro fr fr' h; simp [returns] at h

/-- Drop everything after a statement that always returns (`emit_lean.odin` omits dead code). -/
def prune : Stmt → Stmt
  | .seq a b => if returns a then prune a else .seq (prune a) (prune b)
  | .ite c t e => .ite c (prune t) (prune e)
  | .callUpd body arg dest => .callUpd (prune body) arg dest
  | s => s

/-- Semantic preservation of dead-code elimination, for every frame. -/
theorem prune_preserves : ∀ (s : Stmt) (fr : Frame), exec (prune s) fr = exec s fr := by
  intro s
  induction s with
  | skip => intro fr; rfl
  | setLoc i e => intro fr; rfl
  | setSt i e => intro fr; rfl
  | ret e => intro fr; rfl
  | seq a b iha ihb =>
    intro fr
    by_cases hr : returns a = true
    · simp only [prune, hr, ite_true]
      rw [iha]
      simp only [exec]
      cases hx : exec a fr with
      | normal fr1 => exact absurd hx (returns_sound a fr fr1 hr)
      | returned f v => rfl
      | fault f => rfl
    · have hr' : returns a = false := by simpa using hr
      simp only [prune, hr', Bool.false_eq_true, ite_false, exec]
      rw [iha]
      cases hx : exec a fr with
      | normal fr1 => exact ihb fr1
      | returned f v => rfl
      | fault f => rfl
  | ite c t e iht ihe =>
    intro fr
    simp only [prune, exec]
    cases hc : eval fr c with
    | fault f => rfl
    | ok v =>
      simp only
      split
      · exact iht fr
      · exact ihe fr
  | callUpd body arg dest ih =>
    intro fr
    simp only [prune, exec]
    cases hc : eval fr arg with
    | fault f => rfl
    | ok v =>
      simp only
      rw [ih]

/-- Non-vacuity: pruning really removes the dead tail. -/
theorem prune_removes_dead_tail (e : Expr) (x : Stmt) : prune (.seq (.ret e) x) = .ret e := by
  simp [prune, returns]

-- ------------------------------------------------------------------ static fault analysis

def opFaults (op : BOp) (c g : Bool) : Bool :=
  match op with
  | .add | .sub | .mul => c
  | .div | .rem | .shl | .shr => g
  | _ => false

/-- Conservative static fault analysis (`faulty` in `ir/emit_lean.odin`). -/
def exprMayFault : Expr → Bool
  | .lit _ | .loc _ | .st _ => false
  | .bin op _ c g a b => opFaults op c g || exprMayFault a || exprMayFault b
  | .cast _ a => exprMayFault a
  | .minE a b => exprMayFault a || exprMayFault b

theorem arith_total (op : BOp) (k : Kind) (c g : Bool) (a b : Int) (h : opFaults op c g = false) :
    ∃ v, arith op k c g a b = .ok v := by
  cases op <;> simp [opFaults] at h <;> simp [arith, ovf, h]

/-- A fault-free classification is sound: such an expression evaluates in every frame. -/
theorem expr_nofault : ∀ (e : Expr) (fr : Frame), exprMayFault e = false → ∃ v, eval fr e = .ok v := by
  intro e
  induction e with
  | lit n => intro fr h; exact ⟨n, rfl⟩
  | loc i => intro fr h; exact ⟨_, rfl⟩
  | st f => intro fr h; exact ⟨_, rfl⟩
  | bin op k c g a b iha ihb =>
    intro fr h
    simp only [exprMayFault, Bool.or_eq_false_iff] at h
    obtain ⟨⟨ho, ha⟩, hb⟩ := h
    obtain ⟨x, hx⟩ := iha fr ha
    obtain ⟨y, hy⟩ := ihb fr hb
    obtain ⟨v, hv⟩ := arith_total op k c g x y ho
    simp only [eval, hx]
    split
    · exact ⟨_, rfl⟩
    · split
      · exact ⟨_, rfl⟩
      · simp only [hy]
        exact ⟨v, hv⟩
  | cast k a ih =>
    intro fr h
    obtain ⟨x, hx⟩ := ih fr h
    exact ⟨k.wrap x, by simp [eval, hx]⟩
  | minE a b iha ihb =>
    intro fr h
    simp only [exprMayFault, Bool.or_eq_false_iff] at h
    obtain ⟨x, hx⟩ := iha fr h.1
    obtain ⟨y, hy⟩ := ihb fr h.2
    exact ⟨min x y, by simp [eval, hx, hy]⟩

def stmtMayFault : Stmt → Bool
  | .skip => false
  | .setLoc _ e | .setSt _ e | .ret e => exprMayFault e
  | .seq a b => stmtMayFault a || stmtMayFault b
  | .ite c t e => exprMayFault c || stmtMayFault t || stmtMayFault e
  | .callUpd body arg _ => stmtMayFault body || exprMayFault arg

theorem stmt_nofault : ∀ (s : Stmt) (fr : Frame) (f : Fault), stmtMayFault s = false →
    exec s fr ≠ .fault f := by
  intro s
  induction s with
  | skip => intro fr f h hn; simp [exec] at hn
  | setLoc i e =>
    intro fr f h hn
    obtain ⟨v, hv⟩ := expr_nofault e fr h
    simp [exec, hv] at hn
  | setSt i e =>
    intro fr f h hn
    obtain ⟨v, hv⟩ := expr_nofault e fr h
    simp [exec, hv] at hn
  | ret e =>
    intro fr f h hn
    obtain ⟨v, hv⟩ := expr_nofault e fr h
    simp [exec, hv] at hn
  | seq a b iha ihb =>
    intro fr f h hn
    simp only [stmtMayFault, Bool.or_eq_false_iff] at h
    simp only [exec] at hn
    cases hx : exec a fr with
    | normal fr1 => rw [hx] at hn; exact ihb fr1 f h.2 hn
    | returned fr1 v => rw [hx] at hn; simp at hn
    | fault f' => exact iha fr f' h.1 hx
  | ite c t e iht ihe =>
    intro fr f h hn
    simp only [stmtMayFault, Bool.or_eq_false_iff] at h
    obtain ⟨⟨hc, ht⟩, he⟩ := h
    obtain ⟨v, hv⟩ := expr_nofault c fr hc
    simp only [exec, hv] at hn
    split at hn
    · exact iht fr f ht hn
    · exact ihe fr f he hn
  | callUpd body arg dest ih =>
    intro fr f h hn
    simp only [stmtMayFault, Bool.or_eq_false_iff] at h
    obtain ⟨v, hv⟩ := expr_nofault arg fr h.2
    simp only [exec, hv] at hn
    cases hx : exec body ⟨fun i => if i = 0 then v else 0, fr.sta⟩ with
    | fault f' => exact ih _ f' h.1 hx
    | normal fr1 => rw [hx] at hn; simp at hn
    | returned fr1 r => rw [hx] at hn; simp at hn

/-- A procedure classified fault-free never faults, so `Id.run do` (no `Option`) is sound. -/
theorem callProc_nofault (body : Stmt) (args : Nat → Int) (s : Nat → Int) (h : stmtMayFault body = false)
    (f : Fault) : (callProc body args s).2 ≠ .fault f := by
  unfold callProc
  cases hx : exec body ⟨args, s⟩ with
  | fault f' => exact absurd hx (stmt_nofault _ _ f' h)
  | normal fr => simp
  | returned fr v => simp

theorem opFaults_mono (op : BOp) (c g x : Bool) (h : opFaults op c (g && x) = true) :
    opFaults op c g = true := by
  cases op <;> simp_all [opFaults]

/-- Guard elision never makes the analysis more pessimistic. -/
theorem elide_mayFault_mono : ∀ e : Expr, exprMayFault (elide e) = true → exprMayFault e = true := by
  intro e
  induction e with
  | lit n => simp [elide, exprMayFault]
  | loc i => simp [elide, exprMayFault]
  | st f => simp [elide, exprMayFault]
  | bin op k c g a b iha ihb =>
    intro h
    simp only [elide, exprMayFault, Bool.or_eq_true] at h ⊢
    rcases h with (h | h) | h
    · exact Or.inl (Or.inl (opFaults_mono op c g _ (by simpa using h)))
    · exact Or.inl (Or.inr (iha h))
    · exact Or.inr (ihb h)
  | cast k a ih => intro h; simpa [elide, exprMayFault] using ih (by simpa [elide, exprMayFault] using h)
  | minE a b iha ihb =>
    intro h
    simp only [elide, exprMayFault, Bool.or_eq_true] at h ⊢
    rcases h with h | h
    · exact Or.inl (iha h)
    · exact Or.inr (ihb h)

-- ------------------------------------------------------------------ the whole pipeline

/-- Guard elision applied to every expression of a statement. -/
def elideStmt : Stmt → Stmt
  | .skip => .skip
  | .setLoc i e => .setLoc i (elide e)
  | .setSt i e => .setSt i (elide e)
  | .seq a b => .seq (elideStmt a) (elideStmt b)
  | .ite c t e => .ite (elide c) (elideStmt t) (elideStmt e)
  | .ret e => .ret (elide e)
  | .callUpd body arg dest => .callUpd (elideStmt body) (elide arg) dest

theorem elideStmt_preserves : ∀ (s : Stmt) (fr : Frame), exec (elideStmt s) fr = exec s fr := by
  intro s
  induction s with
  | skip => intro fr; rfl
  | setLoc i e => intro fr; simp only [elideStmt, exec, elide_preserves]
  | setSt i e => intro fr; simp only [elideStmt, exec, elide_preserves]
  | ret e => intro fr; simp only [elideStmt, exec, elide_preserves]
  | seq a b iha ihb =>
    intro fr
    simp only [elideStmt, exec, iha]
    cases exec a fr with
    | normal fr1 => exact ihb fr1
    | returned f v => rfl
    | fault f => rfl
  | ite c t e iht ihe =>
    intro fr
    simp only [elideStmt, exec, elide_preserves]
    cases eval fr c with
    | fault f => rfl
    | ok v =>
      simp only
      split
      · exact iht fr
      · exact ihe fr
  | callUpd body arg dest ih =>
    intro fr
    simp only [elideStmt, exec, elide_preserves]
    cases eval fr arg with
    | fault f => rfl
    | ok v => simp only [ih]

/-- What the emitter does to a procedure body before printing it. -/
def optimize (s : Stmt) : Stmt := prune (elideStmt s)

/-- Semantic preservation of the whole optimisation pipeline, for every frame. -/
theorem optimize_preserves (s : Stmt) (fr : Frame) : exec (optimize s) fr = exec s fr := by
  unfold optimize
  rw [prune_preserves, elideStmt_preserves]

/-- ... hence a call (result, new state and fault) is unchanged, including atomic rollback. -/
theorem callProc_optimize (body : Stmt) (args s : Nat → Int) :
    callProc (optimize body) args s = callProc body args s := by
  unfold callProc
  rw [optimize_preserves]

-- ------------------------------------------------------------------ non-vacuity witnesses

def fr0 : Frame := ⟨fun _ => 0, fun _ => 0⟩

theorem witness_div_zero :
    eval fr0 (.bin .div .i8 false true (.lit 1) (.lit 0)) = .fault .divZero := by
  simp [eval, arith]

theorem witness_div_overflow :
    eval fr0 (.bin .div .i8 false true (.lit (-128)) (.lit (-1))) = .fault .divOverflow := by
  simp [eval, arith, Kind.lo, Kind.signed, Kind.bits]

theorem witness_shift_range :
    eval fr0 (.bin .shl .u8 false true (.lit 1) (.lit 8)) = .fault .shiftRange := by
  simp [eval, arith, Kind.bits]

theorem witness_checked_overflow :
    eval fr0 (.bin .add .u8 true false (.lit 255) (.lit 1)) = .fault .overflow := by
  simp [eval, arith, ovf, Kind.lo, Kind.hi, Kind.signed, Kind.bits]

theorem witness_wrap :
    eval fr0 (.bin .add .u8 false false (.lit 255) (.lit 1)) = .ok 0 := by
  simp [eval, arith, ovf, Kind.wrap, Kind.signed, Kind.bits]

/-- `x / 2` loses its guard and can no longer fault; `x / d` keeps it. -/
theorem witness_elision :
    exprMayFault (elide (.bin .div .i8 false true (.loc 0) (.lit 2))) = false ∧
    exprMayFault (elide (.bin .div .i8 false true (.loc 0) (.loc 1))) = true ∧
    exprMayFault (elide (.bin .div .i8 false true (.loc 0) (.lit (-1)))) = true := by
  simp [elide, elidable, exprMayFault, opFaults, Kind.signed]

/-- A write followed by a fault is rolled back: the final state is the initial one. -/
theorem witness_rollback (s : Nat → Int) :
    callProc (.seq (.setSt 0 (.lit 5)) (.setSt 1 (.bin .div .i8 false true (.lit 1) (.lit 0)))) (fun _ => 0) s
      = (s, .fault .divZero) := by
  simp [callProc, exec, eval, arith]

/-- ... and without the fault the write is committed. -/
theorem witness_commit (s : Nat → Int) :
    (callProc (.seq (.setSt 0 (.lit 5)) .skip) (fun _ => 0) s).1 0 = 5 := by
  simp [callProc, exec, eval, upd]

end IrSemantics

-- Lean side of the rate-limiter transition contract (see specs/rate_limiter.qnt).
--
-- The same transition semantics are specified in Quint and implemented
-- independently in Odin. Here they are defined over UInt32 and proved over the
-- full UInt32 range; the C ABI exports at the end run the *same* definitions.
--
-- Everything above `-- PROOFS` is the executable semantics (the mutation test
-- in tests/stage5_contract.sh mutates that part).

set_option linter.unusedSimpArgs false

structure State where
  tokens : UInt32
  capacity : UInt32
  consumed : UInt32
  rejected : UInt32

def maxU32 : UInt32 := 0xFFFFFFFF

/-- Saturating addition. -/
def satAdd (a b : UInt32) : UInt32 :=
  if maxU32 - b < a then maxU32 else a + b

def init (cap : UInt32) : State :=
  { tokens := cap, capacity := cap, consumed := 0, rejected := 0 }

def refill (amount : UInt32) (s : State) : State :=
  { s with tokens :=
      if s.capacity ≤ s.tokens then s.capacity
      else if s.capacity - s.tokens ≤ amount then s.capacity
      else s.tokens + amount }

def consume (cost : UInt32) (s : State) : State :=
  if cost ≤ s.tokens then
    { s with tokens := s.tokens - cost, consumed := satAdd s.consumed cost }
  else
    { s with rejected := satAdd s.rejected 1 }

def reset (s : State) : State :=
  { s with tokens := s.capacity, consumed := 0, rejected := 0 }

/-- Operation codes: 0 Init, 1 Refill, 2 Consume, 3 Reset. Unknown codes leave the state alone. -/
def step (op : UInt8) (arg : UInt32) (s : State) : State :=
  if op = 0 then init arg
  else if op = 1 then refill arg s
  else if op = 2 then consume arg s
  else if op = 3 then reset s
  else s

@[export raven_rl_tokens]
def exportTokens (op : UInt8) (arg tokens capacity consumed rejected : UInt32) : UInt32 :=
  (step op arg ⟨tokens, capacity, consumed, rejected⟩).tokens

@[export raven_rl_capacity]
def exportCapacity (op : UInt8) (arg tokens capacity consumed rejected : UInt32) : UInt32 :=
  (step op arg ⟨tokens, capacity, consumed, rejected⟩).capacity

@[export raven_rl_consumed]
def exportConsumed (op : UInt8) (arg tokens capacity consumed rejected : UInt32) : UInt32 :=
  (step op arg ⟨tokens, capacity, consumed, rejected⟩).consumed

@[export raven_rl_rejected]
def exportRejected (op : UInt8) (arg tokens capacity consumed rejected : UInt32) : UInt32 :=
  (step op arg ⟨tokens, capacity, consumed, rejected⟩).rejected

-- PROOFS

/-- The contract invariant. -/
def Invariant (s : State) : Prop := s.tokens ≤ s.capacity

theorem maxU32_toNat : maxU32.toNat = 4294967295 := by decide

theorem satAdd_toNat (a b : UInt32) :
    (satAdd a b).toNat = min (a.toNat + b.toNat) 4294967295 := by
  have ha := UInt32.toNat_lt a
  have hb := UInt32.toNat_lt b
  have hle : b ≤ maxU32 := by
    rw [UInt32.le_iff_toNat_le, maxU32_toNat]; omega
  have hsub := UInt32.toNat_sub_of_le maxU32 b hle
  unfold satAdd
  by_cases h : maxU32 - b < a
  · have h' := UInt32.lt_iff_toNat_lt.1 h
    simp only [h, ↓reduceIte]
    rw [maxU32_toNat] at hsub ⊢
    omega
  · have h' : ¬ ((maxU32 - b).toNat < a.toNat) := fun x => h (UInt32.lt_iff_toNat_lt.2 x)
    simp only [h, ↓reduceIte]
    rw [UInt32.toNat_add, maxU32_toNat] at *
    omega

theorem satAdd_ge_left (a b : UInt32) : a ≤ satAdd a b := by
  rw [UInt32.le_iff_toNat_le, satAdd_toNat]
  have := UInt32.toNat_lt a
  omega

theorem satAdd_ge_right (a b : UInt32) : b ≤ satAdd a b := by
  rw [UInt32.le_iff_toNat_le, satAdd_toNat]
  have := UInt32.toNat_lt b
  omega

theorem init_inv (cap : UInt32) : Invariant (init cap) :=
  UInt32.le_refl cap

theorem refill_capacity (amount : UInt32) (s : State) : (refill amount s).capacity = s.capacity := rfl

theorem refill_inv (amount : UInt32) (s : State) (h : Invariant s) : Invariant (refill amount s) := by
  unfold Invariant refill at *
  simp only
  split
  · exact UInt32.le_refl _
  · split
    · exact UInt32.le_refl _
    · rename_i h1 h2
      have h1' : ¬ (s.capacity.toNat ≤ s.tokens.toNat) := fun x => h1 (UInt32.le_iff_toNat_le.2 x)
      have h2' : ¬ ((s.capacity - s.tokens).toNat ≤ amount.toNat) := fun x => h2 (UInt32.le_iff_toNat_le.2 x)
      have hs := UInt32.toNat_sub_of_le s.capacity s.tokens h
      have hlt := UInt32.toNat_lt s.capacity
      have hadd := UInt32.toNat_add s.tokens amount
      rw [UInt32.le_iff_toNat_le, hadd]
      omega

/-- Refill never removes tokens. -/
theorem refill_monotone (amount : UInt32) (s : State) (h : Invariant s) : s.tokens ≤ (refill amount s).tokens := by
  unfold Invariant refill at *
  simp only
  split
  · exact h
  · split
    · exact h
    · rename_i h1 h2
      have h1' : ¬ (s.capacity.toNat ≤ s.tokens.toNat) := fun x => h1 (UInt32.le_iff_toNat_le.2 x)
      have h2' : ¬ ((s.capacity - s.tokens).toNat ≤ amount.toNat) := fun x => h2 (UInt32.le_iff_toNat_le.2 x)
      have hs := UInt32.toNat_sub_of_le s.capacity s.tokens h
      have hlt := UInt32.toNat_lt s.capacity
      have hadd := UInt32.toNat_add s.tokens amount
      rw [UInt32.le_iff_toNat_le, hadd]
      omega

theorem refill_counters (amount : UInt32) (s : State) :
    (refill amount s).consumed = s.consumed ∧ (refill amount s).rejected = s.rejected :=
  ⟨rfl, rfl⟩

theorem consume_capacity (cost : UInt32) (s : State) : (consume cost s).capacity = s.capacity := by
  unfold consume; split <;> rfl

theorem consume_inv (cost : UInt32) (s : State) (h : Invariant s) : Invariant (consume cost s) := by
  unfold Invariant consume at *
  split
  · rename_i hc
    simp only
    have hc' := UInt32.le_iff_toNat_le.1 hc
    have hh := UInt32.le_iff_toNat_le.1 h
    rw [UInt32.le_iff_toNat_le, UInt32.toNat_sub_of_le _ _ hc]
    omega
  · exact h

/-- A request that fits is granted exactly: tokens drop by `cost`, `consumed`
grows by `cost` (saturating) and `rejected` is untouched. -/
theorem consume_accepts (cost : UInt32) (s : State) (h : cost ≤ s.tokens) :
    (consume cost s).tokens.toNat = s.tokens.toNat - cost.toNat ∧
    (consume cost s).consumed = satAdd s.consumed cost ∧
    (consume cost s).rejected = s.rejected := by
  unfold consume
  split
  · exact ⟨UInt32.toNat_sub_of_le _ _ h, rfl, rfl⟩
  · rename_i hn; exact absurd h hn

/-- A request that does not fit changes nothing except `rejected`, which grows by one (saturating). -/
theorem consume_rejects (cost : UInt32) (s : State) (h : ¬ cost ≤ s.tokens) :
    (consume cost s).tokens = s.tokens ∧ (consume cost s).consumed = s.consumed ∧
    (consume cost s).rejected = satAdd s.rejected 1 := by
  unfold consume
  split
  · rename_i hc; exact absurd hc h
  · exact ⟨rfl, rfl, rfl⟩

/-- `consumed` only increases when the request fit. -/
theorem consumed_increases_only_when_fits (cost : UInt32) (s : State)
    (h : s.consumed < (consume cost s).consumed) : cost ≤ s.tokens := by
  by_cases hc : cost ≤ s.tokens
  · exact hc
  · have := (consume_rejects cost s hc).2.1
    rw [this] at h
    exact absurd h (by rw [UInt32.lt_iff_toNat_lt]; omega)

/-- `rejected` only increases when the request did not fit. -/
theorem rejected_increases_only_when_not_fits (cost : UInt32) (s : State)
    (h : s.rejected < (consume cost s).rejected) : ¬ cost ≤ s.tokens := by
  intro hc
  have := (consume_accepts cost s hc).2.2
  rw [this] at h
  exact absurd h (by rw [UInt32.lt_iff_toNat_lt]; omega)

theorem reset_inv (s : State) : Invariant (reset s) := UInt32.le_refl _

theorem reset_zeroes (s : State) :
    (reset s).consumed = 0 ∧ (reset s).rejected = 0 ∧ (reset s).tokens = s.capacity := ⟨rfl, rfl, rfl⟩

/-- Every operation code, including unknown ones, preserves the contract invariant. -/
theorem step_inv (op : UInt8) (arg : UInt32) (s : State) (h : Invariant s) : Invariant (step op arg s) := by
  unfold step
  by_cases h0 : op = 0
  · simp only [h0, ↓reduceIte]; exact init_inv arg
  · by_cases h1 : op = 1
    · simp only [h0, h1, ↓reduceIte]; exact refill_inv arg s h
    · by_cases h2 : op = 2
      · simp only [h0, h1, h2, ↓reduceIte]; exact consume_inv arg s h
      · by_cases h3 : op = 3
        · simp only [h0, h1, h2, h3, ↓reduceIte]; exact reset_inv s
        · simp only [h0, h1, h2, h3, ↓reduceIte]; exact h

/-- Every operation preserves the capacity except Init, which sets it. -/
theorem step_capacity (op : UInt8) (arg : UInt32) (s : State) :
    (step op arg s).capacity = if op = 0 then arg else s.capacity := by
  unfold step
  by_cases h0 : op = 0
  · simp [h0, init]
  · by_cases h1 : op = 1
    · simp [h0, h1, refill_capacity]
    · by_cases h2 : op = 2
      · simp [h0, h1, h2, consume_capacity]
      · by_cases h3 : op = 3
        · simp [h0, h1, h2, h3, reset]
        · simp [h0, h1, h2, h3]

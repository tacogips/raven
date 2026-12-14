-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: ir/kernel
-- source-file: kernel.odin sha256=866bdad1fe0ee2b5edd4a5f4ad43d1cedefcb24de31f1fd89a43a539c8948b98
-- overflow-default: wrap
-- body-sha256: 99eea008e5888d04a161671b7f857dd023c66d783f42cb0ed7dd946507eb10ed
set_option linter.unusedVariables false
namespace IrKernel

def raven_ofint_i64 (i : Int) : Int64 := Int64.ofInt i
def raven_div_i64 (a b : Int64) : Option Int64 := if b = 0 then none else if a.toInt = (-9223372036854775808) ∧ b.toInt = -1 then none else some (raven_ofint_i64 (Int.tdiv a.toInt b.toInt))
def raven_rem_i64 (a b : Int64) : Option Int64 := if b = 0 then none else if a.toInt = (-9223372036854775808) ∧ b.toInt = -1 then none else some (raven_ofint_i64 (Int.tmod a.toInt b.toInt))
def raven_shl_raw_i64 (a : Int64) (n : Int) : Int64 := raven_ofint_i64 (a.toInt * 2 ^ n.toNat)
def raven_shr_raw_i64 (a : Int64) (n : Int) : Int64 := raven_ofint_i64 (a.toInt / 2 ^ n.toNat)
def raven_shl_i64 (a : Int64) (n : Int) : Option Int64 := if 0 ≤ n ∧ n < 64 then some (raven_shl_raw_i64 a n) else none
def raven_shr_i64 (a : Int64) (n : Int) : Option Int64 := if 0 ≤ n ∧ n < 64 then some (raven_shr_raw_i64 a n) else none
def raven_ofint_u64 (i : Int) : UInt64 := UInt64.ofNat (i % 18446744073709551616).toNat
def raven_div_u64 (a b : UInt64) : Option UInt64 := if b = 0 then none else some (a / b)
def raven_rem_u64 (a b : UInt64) : Option UInt64 := if b = 0 then none else some (a % b)
def raven_shl_raw_u64 (a : UInt64) (n : Int) : UInt64 := raven_ofint_u64 ((a.toNat : Int) * 2 ^ n.toNat)
def raven_shr_raw_u64 (a : UInt64) (n : Int) : UInt64 := raven_ofint_u64 ((a.toNat : Int) / 2 ^ n.toNat)
def raven_shl_u64 (a : UInt64) (n : Int) : Option UInt64 := if 0 ≤ n ∧ n < 64 then some (raven_shl_raw_u64 a n) else none
def raven_shr_u64 (a : UInt64) (n : Int) : Option UInt64 := if 0 ≤ n ∧ n < 64 then some (raven_shr_raw_u64 a n) else none

-- kernel.odin:16:1
inductive Int_Kind where
  | I8
  | I16
  | I32
  | I64
  | U8
  | U16
  | U32
  | U64
  deriving Repr, DecidableEq, Inhabited
def Int_Kind.value : Int_Kind → Int
  | Int_Kind.I8 => 0
  | Int_Kind.I16 => 1
  | Int_Kind.I32 => 2
  | Int_Kind.I64 => 3
  | Int_Kind.U8 => 4
  | Int_Kind.U16 => 5
  | Int_Kind.U32 => 6
  | Int_Kind.U64 => 7

-- kernel.odin:27:1
inductive Overflow_Mode where
  | Wrap
  | Checked
  deriving Repr, DecidableEq, Inhabited
def Overflow_Mode.value : Overflow_Mode → Int
  | Overflow_Mode.Wrap => 0
  | Overflow_Mode.Checked => 1

-- kernel.odin:32:1
inductive Fault_Kind where
  | None
  | Div_By_Zero
  | Div_Overflow
  | Shift_Range
  | Overflow
  deriving Repr, DecidableEq, Inhabited
def Fault_Kind.value : Fault_Kind → Int
  | Fault_Kind.None => 0
  | Fault_Kind.Div_By_Zero => 1
  | Fault_Kind.Div_Overflow => 2
  | Fault_Kind.Shift_Range => 3
  | Fault_Kind.Overflow => 4

-- kernel.odin:40:1
inductive Flow_State where
  | Running
  | Returned
  | Faulted
  deriving Repr, DecidableEq, Inhabited
def Flow_State.value : Flow_State → Int
  | Flow_State.Running => 0
  | Flow_State.Returned => 1
  | Flow_State.Faulted => 2

-- kernel.odin:46:1
structure Signed_Result where
  u_value : Int64
  fault : Fault_Kind
  deriving Repr, DecidableEq, Inhabited

-- kernel.odin:51:1
structure Unsigned_Result where
  u_value : UInt64
  fault : Fault_Kind
  deriving Repr, DecidableEq, Inhabited

-- kernel.odin:322:1
structure Tx_State where
  committed : UInt64
  working : UInt64
  flow : Flow_State
  fault : Fault_Kind
  deriving Repr, DecidableEq, Inhabited

-- kernel.odin:58:1
def int_bits (k : Int_Kind) : UInt8 := Id.run do
  match k with
  | Int_Kind.I8 | Int_Kind.U8 =>
    return (8 : UInt8)
  | Int_Kind.I16 | Int_Kind.U16 =>
    return (16 : UInt8)
  | Int_Kind.I32 | Int_Kind.U32 =>
    return (32 : UInt8)
  | Int_Kind.I64 | Int_Kind.U64 =>
    return (64 : UInt8)

-- kernel.odin:68:1
def int_signed (k : Int_Kind) : Bool := Id.run do
  match k with
  | Int_Kind.I8 | Int_Kind.I16 | Int_Kind.I32 | Int_Kind.I64 =>
    return true
  | Int_Kind.U8 | Int_Kind.U16 | Int_Kind.U32 | Int_Kind.U64 =>
    return false

-- kernel.odin:77:1
def int_mask (k : Int_Kind) : UInt64 := Id.run do
  match k with
  | Int_Kind.I8 | Int_Kind.U8 =>
    return (255 : UInt64)
  | Int_Kind.I16 | Int_Kind.U16 =>
    return (65535 : UInt64)
  | Int_Kind.I32 | Int_Kind.U32 =>
    return (4294967295 : UInt64)
  | Int_Kind.I64 | Int_Kind.U64 =>
    return (18446744073709551615 : UInt64)

-- kernel.odin:88:1
def int_sign_bit (k : Int_Kind) : UInt64 := Id.run do
  match k with
  | Int_Kind.I8 | Int_Kind.U8 =>
    return (128 : UInt64)
  | Int_Kind.I16 | Int_Kind.U16 =>
    return (32768 : UInt64)
  | Int_Kind.I32 | Int_Kind.U32 =>
    return (2147483648 : UInt64)
  | Int_Kind.I64 | Int_Kind.U64 =>
    return (9223372036854775808 : UInt64)

-- kernel.odin:99:1
def int_min_s (k : Int_Kind) : Int64 := Id.run do
  match k with
  | Int_Kind.I8 =>
    return (-128 : Int64)
  | Int_Kind.I16 =>
    return (-32768 : Int64)
  | Int_Kind.I32 =>
    return (-2147483648 : Int64)
  | Int_Kind.I64 =>
    return (-9223372036854775808 : Int64)
  | Int_Kind.U8 | Int_Kind.U16 | Int_Kind.U32 | Int_Kind.U64 =>
    return (0 : Int64)

-- kernel.odin:111:1
def int_max_s (k : Int_Kind) : Int64 := Id.run do
  match k with
  | Int_Kind.I8 =>
    return (127 : Int64)
  | Int_Kind.I16 =>
    return (32767 : Int64)
  | Int_Kind.I32 =>
    return (2147483647 : Int64)
  | Int_Kind.I64 =>
    return (9223372036854775807 : Int64)
  | Int_Kind.U8 | Int_Kind.U16 | Int_Kind.U32 | Int_Kind.U64 =>
    return (0 : Int64)

-- kernel.odin:122:1
def in_range_s (k : Int_Kind) (v : Int64) : Bool := Id.run do
  return (((_root_.IrKernel.int_signed k) && (decide (v ≥ (_root_.IrKernel.int_min_s k)))) && (decide (v ≤ (_root_.IrKernel.int_max_s k))))

-- kernel.odin:126:1
def in_range_u (k : Int_Kind) (v : UInt64) : Bool := Id.run do
  return ((!(_root_.IrKernel.int_signed k)) && (decide (v ≤ (_root_.IrKernel.int_mask k))))

-- kernel.odin:133:1
def wrap_u (k : Int_Kind) (v : UInt64) : UInt64 := Id.run do
  return (v &&& (_root_.IrKernel.int_mask k))

-- kernel.odin:138:1
def wrap_s (k : Int_Kind) (v : Int64) : Int64 := Id.run do
  let mut m : UInt64 := (_root_.IrKernel.int_mask k)
  let mut u : UInt64 := ((raven_ofint_u64 v.toInt) &&& m)
  if (decide (u < (_root_.IrKernel.int_sign_bit k))) then
    return (raven_ofint_i64 (u.toNat : Int))
  return (((raven_ofint_i64 (u.toNat : Int)) - (raven_ofint_i64 (m.toNat : Int))) - (1 : Int64))

-- kernel.odin:149:1
def eval_add_s (k : Int_Kind) (mode : Overflow_Mode) (a : Int64) (b : Int64) : Signed_Result := Id.run do
  if (decide (mode = Overflow_Mode.Checked)) then
    if ((decide (b > (0 : Int64))) && (decide (a > ((_root_.IrKernel.int_max_s k) - b)))) then
      return ({ u_value := (0 : Int64), fault := Fault_Kind.Overflow } : Signed_Result)
    if ((decide (b < (0 : Int64))) && (decide (a < ((_root_.IrKernel.int_min_s k) - b)))) then
      return ({ u_value := (0 : Int64), fault := Fault_Kind.Overflow } : Signed_Result)
    return ({ u_value := (a + b), fault := Fault_Kind.None } : Signed_Result)
  return ({ u_value := (_root_.IrKernel.wrap_s k (a + b)), fault := Fault_Kind.None } : Signed_Result)

-- kernel.odin:162:1
def eval_sub_s (k : Int_Kind) (mode : Overflow_Mode) (a : Int64) (b : Int64) : Signed_Result := Id.run do
  if (decide (mode = Overflow_Mode.Checked)) then
    if ((decide (b > (0 : Int64))) && (decide (a < ((_root_.IrKernel.int_min_s k) + b)))) then
      return ({ u_value := (0 : Int64), fault := Fault_Kind.Overflow } : Signed_Result)
    if ((decide (b < (0 : Int64))) && (decide (a > ((_root_.IrKernel.int_max_s k) + b)))) then
      return ({ u_value := (0 : Int64), fault := Fault_Kind.Overflow } : Signed_Result)
    return ({ u_value := (a - b), fault := Fault_Kind.None } : Signed_Result)
  return ({ u_value := (_root_.IrKernel.wrap_s k (a - b)), fault := Fault_Kind.None } : Signed_Result)

-- kernel.odin:176:1
def magnitude (a : Int64) : UInt64 := Id.run do
  if (decide (a < (0 : Int64))) then
    return ((0 : UInt64) - (raven_ofint_u64 a.toInt))
  return (raven_ofint_u64 a.toInt)

-- kernel.odin:184:1
-- fault site kernel.odin:185:29: Div_Nonzero (u64)
def mul_fits (ua : UInt64) (ub : UInt64) (limit : UInt64) : Option Bool := do
  let t2 ← (if (decide (ub = (0 : UInt64))) then pure true else (do let x1 ← (raven_div_u64 limit ub); pure (decide (ua ≤ x1))))
  return t2
-- proof obligation: a call of mul_fits does not fault
def mul_fits_no_fault (ua : UInt64) (ub : UInt64) (limit : UInt64) : Prop := (IrKernel.mul_fits ua ub limit).isSome = true

-- kernel.odin:188:1
def eval_mul_s (k : Int_Kind) (mode : Overflow_Mode) (a : Int64) (b : Int64) : Option Signed_Result := do
  if (decide (mode = Overflow_Mode.Checked)) then
    let mut negative : Bool := (((decide (a < (0 : Int64))) && (decide (b ≥ (0 : Int64)))) || ((decide (a ≥ (0 : Int64))) && (decide (b < (0 : Int64)))))
    let mut limit : UInt64 := (raven_ofint_u64 (_root_.IrKernel.int_max_s k).toInt)
    if negative then
      limit := (_root_.IrKernel.magnitude (_root_.IrKernel.int_min_s k))
    let t2 ← (do let x1 ← (_root_.IrKernel.mul_fits (_root_.IrKernel.magnitude a) (_root_.IrKernel.magnitude b) limit); pure (!x1))
    if t2 then
      return ({ u_value := (0 : Int64), fault := Fault_Kind.Overflow } : Signed_Result)
    return ({ u_value := (a * b), fault := Fault_Kind.None } : Signed_Result)
  return ({ u_value := (_root_.IrKernel.wrap_s k (a * b)), fault := Fault_Kind.None } : Signed_Result)
-- proof obligation: a call of eval_mul_s does not fault
def eval_mul_s_no_fault (k : Int_Kind) (mode : Overflow_Mode) (a : Int64) (b : Int64) : Prop := (IrKernel.eval_mul_s k mode a b).isSome = true

-- kernel.odin:203:1
def eval_add_u (k : Int_Kind) (mode : Overflow_Mode) (a : UInt64) (b : UInt64) : Unsigned_Result := Id.run do
  if (decide (mode = Overflow_Mode.Checked)) then
    if (decide (b > ((_root_.IrKernel.int_mask k) - a))) then
      return ({ u_value := (0 : UInt64), fault := Fault_Kind.Overflow } : Unsigned_Result)
    return ({ u_value := (a + b), fault := Fault_Kind.None } : Unsigned_Result)
  return ({ u_value := (_root_.IrKernel.wrap_u k (a + b)), fault := Fault_Kind.None } : Unsigned_Result)

-- kernel.odin:213:1
def eval_sub_u (k : Int_Kind) (mode : Overflow_Mode) (a : UInt64) (b : UInt64) : Unsigned_Result := Id.run do
  if (decide (mode = Overflow_Mode.Checked)) then
    if (decide (b > a)) then
      return ({ u_value := (0 : UInt64), fault := Fault_Kind.Overflow } : Unsigned_Result)
    return ({ u_value := (a - b), fault := Fault_Kind.None } : Unsigned_Result)
  return ({ u_value := (_root_.IrKernel.wrap_u k (a - b)), fault := Fault_Kind.None } : Unsigned_Result)

-- kernel.odin:223:1
def eval_mul_u (k : Int_Kind) (mode : Overflow_Mode) (a : UInt64) (b : UInt64) : Option Unsigned_Result := do
  if (decide (mode = Overflow_Mode.Checked)) then
    let t2 ← (do let x1 ← (_root_.IrKernel.mul_fits a b (_root_.IrKernel.int_mask k)); pure (!x1))
    if t2 then
      return ({ u_value := (0 : UInt64), fault := Fault_Kind.Overflow } : Unsigned_Result)
    return ({ u_value := (a * b), fault := Fault_Kind.None } : Unsigned_Result)
  return ({ u_value := (_root_.IrKernel.wrap_u k (a * b)), fault := Fault_Kind.None } : Unsigned_Result)
-- proof obligation: a call of eval_mul_u does not fault
def eval_mul_u_no_fault (k : Int_Kind) (mode : Overflow_Mode) (a : UInt64) (b : UInt64) : Prop := (IrKernel.eval_mul_u k mode a b).isSome = true

-- kernel.odin:235:1
-- fault site kernel.odin:242:34: Div_Nonzero (i64)
-- fault site kernel.odin:242:34: Div_No_Overflow (i64)
def eval_div_s (k : Int_Kind) (a : Int64) (b : Int64) : Option Signed_Result := do
  if (decide (b = (0 : Int64))) then
    return ({ u_value := (0 : Int64), fault := Fault_Kind.Div_By_Zero } : Signed_Result)
  if ((decide (a = (_root_.IrKernel.int_min_s k))) && (decide (b = (-1 : Int64)))) then
    return ({ u_value := (0 : Int64), fault := Fault_Kind.Div_Overflow } : Signed_Result)
  let t2 ← (do let x1 ← (raven_div_i64 a b); pure ({ u_value := x1, fault := Fault_Kind.None } : Signed_Result))
  return t2
-- proof obligation: a call of eval_div_s does not fault
def eval_div_s_no_fault (k : Int_Kind) (a : Int64) (b : Int64) : Prop := (IrKernel.eval_div_s k a b).isSome = true

-- kernel.odin:245:1
-- fault site kernel.odin:252:34: Div_Nonzero (i64)
-- fault site kernel.odin:252:34: Div_No_Overflow (i64)
def eval_rem_s (k : Int_Kind) (a : Int64) (b : Int64) : Option Signed_Result := do
  if (decide (b = (0 : Int64))) then
    return ({ u_value := (0 : Int64), fault := Fault_Kind.Div_By_Zero } : Signed_Result)
  if ((decide (a = (_root_.IrKernel.int_min_s k))) && (decide (b = (-1 : Int64)))) then
    return ({ u_value := (0 : Int64), fault := Fault_Kind.Div_Overflow } : Signed_Result)
  let t2 ← (do let x1 ← (raven_rem_i64 a b); pure ({ u_value := x1, fault := Fault_Kind.None } : Signed_Result))
  return t2
-- proof obligation: a call of eval_rem_s does not fault
def eval_rem_s_no_fault (k : Int_Kind) (a : Int64) (b : Int64) : Prop := (IrKernel.eval_rem_s k a b).isSome = true

-- kernel.odin:255:1
-- fault site kernel.odin:259:36: Div_Nonzero (u64)
def eval_div_u (a : UInt64) (b : UInt64) : Option Unsigned_Result := do
  if (decide (b = (0 : UInt64))) then
    return ({ u_value := (0 : UInt64), fault := Fault_Kind.Div_By_Zero } : Unsigned_Result)
  let t2 ← (do let x1 ← (raven_div_u64 a b); pure ({ u_value := x1, fault := Fault_Kind.None } : Unsigned_Result))
  return t2
-- proof obligation: a call of eval_div_u does not fault
def eval_div_u_no_fault (a : UInt64) (b : UInt64) : Prop := (IrKernel.eval_div_u a b).isSome = true

-- kernel.odin:262:1
-- fault site kernel.odin:266:36: Div_Nonzero (u64)
def eval_rem_u (a : UInt64) (b : UInt64) : Option Unsigned_Result := do
  if (decide (b = (0 : UInt64))) then
    return ({ u_value := (0 : UInt64), fault := Fault_Kind.Div_By_Zero } : Unsigned_Result)
  let t2 ← (do let x1 ← (raven_rem_u64 a b); pure ({ u_value := x1, fault := Fault_Kind.None } : Unsigned_Result))
  return t2
-- proof obligation: a call of eval_rem_u does not fault
def eval_rem_u_no_fault (a : UInt64) (b : UInt64) : Prop := (IrKernel.eval_rem_u a b).isSome = true

-- kernel.odin:269:1
-- fault site kernel.odin:273:44: Shift_In_Range (i64)
def eval_shl_s (k : Int_Kind) (a : Int64) (count : Int64) : Option Signed_Result := do
  if ((decide (count < (0 : Int64))) || (decide (count ≥ (raven_ofint_i64 ((_root_.IrKernel.int_bits k).toNat : Int))))) then
    return ({ u_value := (0 : Int64), fault := Fault_Kind.Shift_Range } : Signed_Result)
  let t3 ← (do let x2 ← (do let x1 ← (raven_shl_i64 a ((raven_ofint_u64 count.toInt).toNat : Int)); pure (_root_.IrKernel.wrap_s k x1)); pure ({ u_value := x2, fault := Fault_Kind.None } : Signed_Result))
  return t3
-- proof obligation: a call of eval_shl_s does not fault
def eval_shl_s_no_fault (k : Int_Kind) (a : Int64) (count : Int64) : Prop := (IrKernel.eval_shl_s k a count).isSome = true

-- kernel.odin:276:1
-- fault site kernel.odin:280:34: Shift_In_Range (i64)
def eval_shr_s (k : Int_Kind) (a : Int64) (count : Int64) : Option Signed_Result := do
  if ((decide (count < (0 : Int64))) || (decide (count ≥ (raven_ofint_i64 ((_root_.IrKernel.int_bits k).toNat : Int))))) then
    return ({ u_value := (0 : Int64), fault := Fault_Kind.Shift_Range } : Signed_Result)
  let t2 ← (do let x1 ← (raven_shr_i64 a ((raven_ofint_u64 count.toInt).toNat : Int)); pure ({ u_value := x1, fault := Fault_Kind.None } : Signed_Result))
  return t2
-- proof obligation: a call of eval_shr_s does not fault
def eval_shr_s_no_fault (k : Int_Kind) (a : Int64) (count : Int64) : Prop := (IrKernel.eval_shr_s k a count).isSome = true

-- kernel.odin:283:1
-- fault site kernel.odin:287:46: Shift_In_Range (u64)
def eval_shl_u (k : Int_Kind) (a : UInt64) (count : UInt64) : Option Unsigned_Result := do
  if (decide (count ≥ (raven_ofint_u64 ((_root_.IrKernel.int_bits k).toNat : Int)))) then
    return ({ u_value := (0 : UInt64), fault := Fault_Kind.Shift_Range } : Unsigned_Result)
  let t3 ← (do let x2 ← (do let x1 ← (raven_shl_u64 a (count.toNat : Int)); pure (_root_.IrKernel.wrap_u k x1)); pure ({ u_value := x2, fault := Fault_Kind.None } : Unsigned_Result))
  return t3
-- proof obligation: a call of eval_shl_u does not fault
def eval_shl_u_no_fault (k : Int_Kind) (a : UInt64) (count : UInt64) : Prop := (IrKernel.eval_shl_u k a count).isSome = true

-- kernel.odin:290:1
-- fault site kernel.odin:294:36: Shift_In_Range (u64)
def eval_shr_u (k : Int_Kind) (a : UInt64) (count : UInt64) : Option Unsigned_Result := do
  if (decide (count ≥ (raven_ofint_u64 ((_root_.IrKernel.int_bits k).toNat : Int)))) then
    return ({ u_value := (0 : UInt64), fault := Fault_Kind.Shift_Range } : Unsigned_Result)
  let t2 ← (do let x1 ← (raven_shr_u64 a (count.toNat : Int)); pure ({ u_value := x1, fault := Fault_Kind.None } : Unsigned_Result))
  return t2
-- proof obligation: a call of eval_shr_u does not fault
def eval_shr_u_no_fault (k : Int_Kind) (a : UInt64) (count : UInt64) : Prop := (IrKernel.eval_shr_u k a count).isSome = true

-- kernel.odin:300:1
def can_elide_div_guard_s (k : Int_Kind) (rhs_is_lit : Bool) (rhs_lit : Int64) : Bool := Id.run do
  return ((rhs_is_lit && (decide (rhs_lit ≠ (0 : Int64)))) && ((!(_root_.IrKernel.int_signed k)) || (decide (rhs_lit ≠ (-1 : Int64)))))

-- kernel.odin:304:1
def can_elide_div_guard_u (rhs_is_lit : Bool) (rhs_lit : UInt64) : Bool := Id.run do
  return (rhs_is_lit && (decide (rhs_lit ≠ (0 : UInt64))))

-- kernel.odin:309:1
def can_elide_shift_guard_s (k : Int_Kind) (rhs_is_lit : Bool) (rhs_lit : Int64) : Bool := Id.run do
  return ((rhs_is_lit && (decide (rhs_lit ≥ (0 : Int64)))) && (decide (rhs_lit < (raven_ofint_i64 ((_root_.IrKernel.int_bits k).toNat : Int)))))

-- kernel.odin:313:1
def can_elide_shift_guard_u (k : Int_Kind) (rhs_is_lit : Bool) (rhs_lit : UInt64) : Bool := Id.run do
  return (rhs_is_lit && (decide (rhs_lit < (raven_ofint_u64 ((_root_.IrKernel.int_bits k).toNat : Int)))))

-- kernel.odin:329:1
def tx_begin (tx : Tx_State) (initial : UInt64) : Tx_State := Id.run do
  let mut tx := tx
  tx := ({ committed := initial, working := initial, flow := Flow_State.Running, fault := Fault_Kind.None } : Tx_State)
  return tx

-- kernel.odin:333:1
def tx_write (tx : Tx_State) (next_state : UInt64) : Tx_State := Id.run do
  let mut tx := tx
  if (decide (tx.flow = Flow_State.Running)) then
    tx := { tx with working := next_state }
  return tx

-- kernel.odin:340:1
def tx_apply_fault (tx : Tx_State) (fk : Fault_Kind) : Tx_State := Id.run do
  let mut tx := tx
  if ((decide (tx.flow = Flow_State.Running)) && (decide (fk ≠ Fault_Kind.None))) then
    tx := { tx with flow := Flow_State.Faulted }
    tx := { tx with fault := fk }
  return tx

-- kernel.odin:347:1
def tx_return (tx : Tx_State) : Tx_State := Id.run do
  let mut tx := tx
  if (decide (tx.flow = Flow_State.Running)) then
    tx := { tx with flow := Flow_State.Returned }
  return tx

-- kernel.odin:353:1
def tx_should_commit (tx : Tx_State) : Bool := Id.run do
  return ((decide (tx.flow ≠ Flow_State.Faulted)) && (decide (tx.fault = Fault_Kind.None)))

-- kernel.odin:357:1
def tx_result_state (tx : Tx_State) : UInt64 := Id.run do
  if (_root_.IrKernel.tx_should_commit tx) then
    return tx.working
  return tx.committed

end IrKernel

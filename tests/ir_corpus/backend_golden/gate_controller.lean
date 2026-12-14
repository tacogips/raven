-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: examples/gate_controller
-- source-file: gate_controller.odin sha256=5f625660c6f2db54859d513c2459a73a06809cdc3e0565a9a862735ad96b4488
-- overflow-default: wrap
-- body-sha256: b2e9c08beb162767ff7a248f44cd892b67aca5ee227c671e23665db892efc4b4
set_option linter.unusedVariables false
namespace GateController

def raven_ofint_i32 (i : Int) : Int32 := Int32.ofInt i
def raven_sub_i32 (a b : Int32) : Option Int32 := if (-2147483648) ≤ a.toInt - b.toInt ∧ a.toInt - b.toInt ≤ 2147483647 then some (a - b) else none
def raven_ofint_u8 (i : Int) : UInt8 := UInt8.ofNat (i % 256).toNat
def raven_add_u8 (a b : UInt8) : Option UInt8 := if a.toNat + b.toNat < 256 then some (a + b) else none
def raven_ofint_u32 (i : Int) : UInt32 := UInt32.ofNat (i % 4294967296).toNat
def raven_add_u32 (a b : UInt32) : Option UInt32 := if a.toNat + b.toNat < 4294967296 then some (a + b) else none
def raven_min {α : Type} [LE α] [DecidableRel (α := α) (· ≤ ·)] (a b : α) : α := if a ≤ b then a else b

-- gate_controller.odin:18:1
inductive Mode where
  | Closed
  | Arming
  | Open
  | Fault
  deriving Repr, DecidableEq, Inhabited
def Mode.value : Mode → Int
  | Mode.Closed => 0
  | Mode.Arming => 1
  | Mode.Open => 2
  | Mode.Fault => 3

-- gate_controller.odin:25:1
inductive Event where
  | Tick
  | Request_Open
  | Request_Close
  | Reset
  deriving Repr, DecidableEq, Inhabited
def Event.value : Event → Int
  | Event.Tick => 0
  | Event.Request_Open => 1
  | Event.Request_Close => 2
  | Event.Reset => 3

-- gate_controller.odin:36:1
structure State where
  mode : Mode
  pressure : UInt16
  threshold : Int32
  arm_ticks : UInt8
  faults : UInt32
  deriving Repr, DecidableEq, Inhabited

def ARM_TICKS : Int := 3
def SENSOR_FAULT : UInt16 := (65000 : UInt16)
def MAX_FAULTS : UInt32 := (4294967295 : UInt32)

-- gate_controller.odin:46:1
def safe_to_open (pressure : UInt16) (threshold : Int32) : Bool := Id.run do
  return (decide ((raven_ofint_i32 (pressure.toNat : Int)) ≤ threshold))

-- gate_controller.odin:52:1
def headroom (pressure : UInt16) (threshold : Int32) : Int32 := Id.run do
  return (threshold - (raven_ofint_i32 (pressure.toNat : Int)))

-- gate_controller.odin:58:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
-- fault site gate_controller.odin:59:12: No_Overflow (i32)
def headroom_checked (pressure : UInt16) (threshold : Int32) : Option Int32 := do
  let t1 ← (raven_sub_i32 threshold (raven_ofint_i32 (pressure.toNat : Int)))
  return t1
-- proof obligation: a call of headroom_checked does not fault
def headroom_checked_no_fault (pressure : UInt16) (threshold : Int32) : Prop := (GateController.headroom_checked pressure threshold).isSome = true

-- gate_controller.odin:63:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
-- fault site gate_controller.odin:64:16: No_Overflow (u8)
def next_arm_ticks (ticks : UInt8) : Option UInt8 := do
  let t2 ← (do let x1 ← (raven_add_u8 ticks (1 : UInt8)); pure (raven_min x1 (3 : UInt8)))
  return t2
-- proof obligation: a call of next_arm_ticks does not fault
def next_arm_ticks_no_fault (ticks : UInt8) : Prop := (GateController.next_arm_ticks ticks).isSome = true

-- gate_controller.odin:68:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
-- fault site gate_controller.odin:72:12: No_Overflow (u32)
def saturating_incr (n : UInt32) : Option UInt32 := do
  if (decide (n = (4294967295 : UInt32))) then
    return n
  let t1 ← (raven_add_u32 n (1 : UInt32))
  return t1
-- proof obligation: a call of saturating_incr does not fault
def saturating_incr_no_fault (n : UInt32) : Prop := (GateController.saturating_incr n).isSome = true

-- gate_controller.odin:77:1
def init (s : State) (threshold : Int32) : State := Id.run do
  let mut s := s
  s := ({ mode := Mode.Closed, pressure := (0 : UInt16), threshold := threshold, arm_ticks := (0 : UInt8), faults := (0 : UInt32) } : State)
  return s

-- gate_controller.odin:82:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
def enter_fault (s : State) : Option State := do
  let mut s := s
  s := { s with mode := Mode.Fault }
  s := { s with arm_ticks := (0 : UInt8) }
  let t1 ← (_root_.GateController.saturating_incr s.faults)
  s := { s with faults := t1 }
  return s
-- proof obligation: a call of enter_fault does not fault
def enter_fault_no_fault (s : State) : Prop := (GateController.enter_fault s).isSome = true

-- gate_controller.odin:91:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
def sense (s : State) (pressure : UInt16) : Option State := do
  let mut s := s
  s := { s with pressure := pressure }
  if (decide (s.mode = Mode.Fault)) then
    return s
  if (decide (pressure ≥ (65000 : UInt16))) then
    let t1 ← (_root_.GateController.enter_fault s)
    s := t1
    return s
  if ((decide (s.mode = Mode.Open)) && (!(_root_.GateController.safe_to_open pressure s.threshold))) then
    let t2 ← (_root_.GateController.enter_fault s)
    s := t2
  return s
-- proof obligation: a call of sense does not fault
def sense_no_fault (s : State) (pressure : UInt16) : Prop := (GateController.sense s pressure).isSome = true

-- gate_controller.odin:107:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
def step (s : State) (ev : Event) : Option (State × Bool) := do
  let mut s := s
  match s.mode with
  | Mode.Fault =>
    if (decide (ev = Event.Reset)) then
      s := { s with mode := Mode.Closed }
      s := { s with arm_ticks := (0 : UInt8) }
      return (s, true)
    return (s, false)
  | Mode.Closed =>
    if (decide (ev = Event.Request_Open)) then
      s := { s with mode := Mode.Arming }
      s := { s with arm_ticks := (0 : UInt8) }
      return (s, true)
    return (s, false)
  | Mode.Arming =>
    match ev with
    | Event.Tick =>
      let t1 ← (_root_.GateController.next_arm_ticks s.arm_ticks)
      s := { s with arm_ticks := t1 }
      if ((decide (s.arm_ticks ≥ (3 : UInt8))) && (_root_.GateController.safe_to_open s.pressure s.threshold)) then
        s := { s with mode := Mode.Open }
      return (s, true)
    | Event.Request_Close =>
      s := { s with mode := Mode.Closed }
      s := { s with arm_ticks := (0 : UInt8) }
      return (s, true)
    | Event.Request_Open | Event.Reset =>
      return (s, false)
  | Mode.Open =>
    match ev with
    | Event.Request_Close =>
      s := { s with mode := Mode.Closed }
      s := { s with arm_ticks := (0 : UInt8) }
      return (s, true)
    | Event.Tick | Event.Request_Open | Event.Reset =>
      return (s, false)
-- proof obligation: a call of step does not fault
def step_no_fault (s : State) (ev : Event) : Prop := (GateController.step s ev).isSome = true

-- gate_controller.odin:153:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
def update (s : State) (ev : Event) (pressure : UInt16) : Option (State × Bool) := do
  let mut s := s
  let t1 ← (_root_.GateController.sense s pressure)
  s := t1
  let t2 ← (_root_.GateController.step s ev)
  s := t2.1
  let mut _ret : Bool := t2.2
  return (s, _ret)
-- proof obligation: a call of update does not fault
def update_no_fault (s : State) (ev : Event) (pressure : UInt16) : Prop := (GateController.update s ev pressure).isSome = true

-- gate_controller.odin:160:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
def margin (s : State) : Option (State × Int32) := do
  let mut s := s
  let t1 ← (_root_.GateController.headroom_checked s.pressure s.threshold)
  return (s, t1)
-- proof obligation: a call of margin does not fault
def margin_no_fault (s : State) : Prop := (GateController.margin s).isSome = true

end GateController

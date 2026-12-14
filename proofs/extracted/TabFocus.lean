-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: examples/tab_focus
-- source-file: tab_focus.odin sha256=43fc7468e28533219955f43f3f6e32e088630875813131b38dca33730acc83ee
-- overflow-default: wrap
-- body-sha256: 71d28b2b348534722826473e6c9fd7a055d09d78a14f378538a5907582b2cdb5
set_option linter.unusedVariables false
namespace TabFocus

def raven_ofint_u32 (i : Int) : UInt32 := UInt32.ofNat (i % 4294967296).toNat
def raven_add_u32 (a b : UInt32) : Option UInt32 := if a.toNat + b.toNat < 4294967296 then some (a + b) else none

-- tab_focus.odin:18:1
inductive Tab_Status where
  | Closed
  | Loading
  | Ready
  deriving Repr, DecidableEq, Inhabited
def Tab_Status.value : Tab_Status → Int
  | Tab_Status.Closed => 0
  | Tab_Status.Loading => 1
  | Tab_Status.Ready => 2

-- tab_focus.odin:24:1
inductive Active_Tab where
  | None
  | Slot0
  | Slot1
  | Slot2
  deriving Repr, DecidableEq, Inhabited
def Active_Tab.value : Active_Tab → Int
  | Active_Tab.None => 0
  | Active_Tab.Slot0 => 1
  | Active_Tab.Slot1 => 2
  | Active_Tab.Slot2 => 3

-- tab_focus.odin:31:1
inductive Slot where
  | Slot0
  | Slot1
  | Slot2
  deriving Repr, DecidableEq, Inhabited
def Slot.value : Slot → Int
  | Slot.Slot0 => 0
  | Slot.Slot1 => 1
  | Slot.Slot2 => 2

-- tab_focus.odin:37:1
structure Tab where
  status : Tab_Status
  epoch : UInt32
  pending_epoch : UInt32
  doc_version : UInt32
  deriving Repr, DecidableEq, Inhabited

-- tab_focus.odin:44:1
structure State where
  tab0 : Tab
  tab1 : Tab
  tab2 : Tab
  active : Active_Tab
  next_epoch : UInt32
  deriving Repr, DecidableEq, Inhabited

-- tab_focus.odin:54:1
def tab_of (s : State) (slot : Slot) : Tab := Id.run do
  match slot with
  | Slot.Slot0 =>
    return s.tab0
  | Slot.Slot1 =>
    return s.tab1
  | Slot.Slot2 =>
    return s.tab2

-- tab_focus.odin:66:1
def active_of (slot : Slot) : Active_Tab := Id.run do
  match slot with
  | Slot.Slot0 =>
    return Active_Tab.Slot0
  | Slot.Slot1 =>
    return Active_Tab.Slot1
  | Slot.Slot2 =>
    return Active_Tab.Slot2

-- tab_focus.odin:78:1
def is_open (t : Tab) : Bool := Id.run do
  return (decide (t.status ≠ Tab_Status.Closed))

-- tab_focus.odin:83:1
def first_open (s : State) : Active_Tab := Id.run do
  if (_root_.TabFocus.is_open s.tab0) then
    return Active_Tab.Slot0
  if (_root_.TabFocus.is_open s.tab1) then
    return Active_Tab.Slot1
  if (_root_.TabFocus.is_open s.tab2) then
    return Active_Tab.Slot2
  return Active_Tab.None

-- tab_focus.odin:97:1
def is_current (t : Tab) (req_epoch : UInt32) : Bool := Id.run do
  return ((decide (t.status = Tab_Status.Loading)) && (decide (t.pending_epoch = req_epoch)))

-- tab_focus.odin:103:1
def init (s : State) : State := Id.run do
  let mut s := s
  s := ({ tab0 := ({ status := Tab_Status.Closed, epoch := (0 : UInt32), pending_epoch := (0 : UInt32), doc_version := (0 : UInt32) } : Tab), tab1 := ({ status := Tab_Status.Closed, epoch := (0 : UInt32), pending_epoch := (0 : UInt32), doc_version := (0 : UInt32) } : Tab), tab2 := ({ status := Tab_Status.Closed, epoch := (0 : UInt32), pending_epoch := (0 : UInt32), doc_version := (0 : UInt32) } : Tab), active := Active_Tab.None, next_epoch := (1 : UInt32) } : State)
  return s

-- tab_focus.odin:107:1
def put_tab (s : State) (slot : Slot) (t : Tab) : State := Id.run do
  let mut s := s
  match slot with
  | Slot.Slot0 =>
    s := { s with tab0 := t }
  | Slot.Slot1 =>
    s := { s with tab1 := t }
  | Slot.Slot2 =>
    s := { s with tab2 := t }
  return s

-- tab_focus.odin:120:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
-- fault site tab_focus.odin:122:5: No_Overflow (u32)
def fresh_epoch (s : State) : Option (State × UInt32) := do
  let mut s := s
  let mut e : UInt32 := s.next_epoch
  let t1 ← (raven_add_u32 s.next_epoch (1 : UInt32))
  s := { s with next_epoch := t1 }
  return (s, e)
-- proof obligation: a call of fresh_epoch does not fault
def fresh_epoch_no_fault (s : State) : Prop := (TabFocus.fresh_epoch s).isSome = true

-- tab_focus.odin:128:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
def open_tab (s : State) (slot : Slot) : Option (State × Bool) := do
  let mut s := s
  let mut cur : Tab := (_root_.TabFocus.tab_of s slot)
  if (_root_.TabFocus.is_open cur) then
    return (s, false)
  let t1 ← (_root_.TabFocus.fresh_epoch s)
  s := t1.1
  let mut e : UInt32 := t1.2
  let t2 := (_root_.TabFocus.put_tab s slot ({ status := Tab_Status.Loading, epoch := (0 : UInt32), pending_epoch := e, doc_version := (0 : UInt32) } : Tab))
  s := t2
  s := { s with active := (_root_.TabFocus.active_of slot) }
  return (s, true)
-- proof obligation: a call of open_tab does not fault
def open_tab_no_fault (s : State) (slot : Slot) : Prop := (TabFocus.open_tab s slot).isSome = true

-- tab_focus.odin:141:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
def close_tab (s : State) (slot : Slot) : (State × Bool) := Id.run do
  let mut s := s
  let mut cur : Tab := (_root_.TabFocus.tab_of s slot)
  if (!(_root_.TabFocus.is_open cur)) then
    return (s, false)
  let t1 := (_root_.TabFocus.put_tab s slot ({ status := Tab_Status.Closed, epoch := (0 : UInt32), pending_epoch := (0 : UInt32), doc_version := (0 : UInt32) } : Tab))
  s := t1
  if (decide (s.active = (_root_.TabFocus.active_of slot))) then
    let mut rest : State := s
    s := { s with active := (_root_.TabFocus.first_open rest) }
  return (s, true)

-- tab_focus.odin:155:1
def focus_tab (s : State) (slot : Slot) : (State × Bool) := Id.run do
  let mut s := s
  let mut cur : Tab := (_root_.TabFocus.tab_of s slot)
  if (!(_root_.TabFocus.is_open cur)) then
    return (s, false)
  s := { s with active := (_root_.TabFocus.active_of slot) }
  return (s, true)

-- tab_focus.odin:166:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
def start_load (s : State) (slot : Slot) : Option (State × Bool) := do
  let mut s := s
  let mut cur : Tab := (_root_.TabFocus.tab_of s slot)
  if (!(_root_.TabFocus.is_open cur)) then
    return (s, false)
  let t1 ← (_root_.TabFocus.fresh_epoch s)
  s := t1.1
  let mut e : UInt32 := t1.2
  cur := { cur with status := Tab_Status.Loading }
  cur := { cur with pending_epoch := e }
  let t2 := (_root_.TabFocus.put_tab s slot cur)
  s := t2
  return (s, true)
-- proof obligation: a call of start_load does not fault
def start_load_no_fault (s : State) (slot : Slot) : Prop := (TabFocus.start_load s slot).isSome = true

-- tab_focus.odin:181:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
def complete_load (s : State) (slot : Slot) (req_epoch : UInt32) (doc_version : UInt32) : (State × Bool) := Id.run do
  let mut s := s
  let mut cur : Tab := (_root_.TabFocus.tab_of s slot)
  if (!(_root_.TabFocus.is_current cur req_epoch)) then
    return (s, false)
  cur := { cur with status := Tab_Status.Ready }
  cur := { cur with epoch := req_epoch }
  cur := { cur with doc_version := doc_version }
  let t1 := (_root_.TabFocus.put_tab s slot cur)
  s := t1
  return (s, true)

end TabFocus

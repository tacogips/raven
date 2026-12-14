-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: examples/bounded_layout
-- source-file: bounded_layout.odin sha256=8c94d0e18d64bd69e05c6c0bfe91602fa3c6a55ae34c52e2b67331508dbc696d
-- overflow-default: wrap
-- body-sha256: 45f849fe570d2e32d7fddc9543c01521fefa8524dc99b6944d4a5f42a2c26887
set_option linter.unusedVariables false
namespace BoundedLayout

def raven_ofint_u32 (i : Int) : UInt32 := UInt32.ofNat (i % 4294967296).toNat
def raven_ofint_u64 (i : Int) : UInt64 := UInt64.ofNat (i % 18446744073709551616).toNat
def raven_sub_u64 (a b : UInt64) : Option UInt64 := if b.toNat ≤ a.toNat then some (a - b) else none
def raven_min {α : Type} [LE α] [DecidableRel (α := α) (· ≤ ·)] (a b : α) : α := if a ≤ b then a else b
def raven_max {α : Type} [LE α] [DecidableRel (α := α) (· ≤ ·)] (a b : α) : α := if a ≤ b then b else a

-- bounded_layout.odin:20:1
inductive Pane_Id where
  | Sidebar
  | Main
  | Inspector
  deriving Repr, DecidableEq, Inhabited
def Pane_Id.value : Pane_Id → Int
  | Pane_Id.Sidebar => 0
  | Pane_Id.Main => 1
  | Pane_Id.Inspector => 2

-- bounded_layout.odin:26:1
structure Viewport where
  width : UInt32
  height : UInt32
  gap : UInt32
  deriving Repr, DecidableEq, Inhabited

-- bounded_layout.odin:32:1
structure Pane where
  visible : Bool
  min_w : UInt32
  max_w : UInt32
  width : UInt32
  deriving Repr, DecidableEq, Inhabited

-- bounded_layout.odin:39:1
structure State where
  viewport : Viewport
  sidebar : Pane
  main : Pane
  inspector : Pane
  focused : Pane_Id
  deriving Repr, DecidableEq, Inhabited

def SIDEBAR_MIN : UInt32 := (100 : UInt32)
def SIDEBAR_MAX : UInt32 := (400 : UInt32)
def INSPECTOR_MIN : UInt32 := (150 : UInt32)
def INSPECTOR_MAX : UInt32 := (500 : UInt32)
def MAIN_MIN : UInt32 := (200 : UInt32)

-- bounded_layout.odin:56:1
def active_gaps (s : State) : UInt64 := Id.run do
  let mut n : UInt64 := (0 : UInt64)
  if s.sidebar.visible then
    n := (n + (1 : UInt64))
  if s.inspector.visible then
    n := (n + (1 : UInt64))
  return n

-- bounded_layout.odin:68:1
def side_total (s : State) : UInt64 := Id.run do
  return (((raven_ofint_u64 (s.sidebar.width.toNat : Int)) + (raven_ofint_u64 (s.inspector.width.toNat : Int))) + ((_root_.BoundedLayout.active_gaps s) * (raven_ofint_u64 (s.viewport.gap.toNat : Int))))

-- bounded_layout.odin:73:1
def need (s : State) : UInt64 := Id.run do
  return ((raven_ofint_u64 (s.main.min_w.toNat : Int)) + (_root_.BoundedLayout.side_total s))

-- bounded_layout.odin:77:1
def pane_visible (s : State) (u_id : Pane_Id) : Bool := Id.run do
  match u_id with
  | Pane_Id.Sidebar =>
    return s.sidebar.visible
  | Pane_Id.Main =>
    return s.main.visible
  | Pane_Id.Inspector =>
    return s.inspector.visible

-- bounded_layout.odin:90:1
def next_focus (s : State) : Pane_Id := Id.run do
  match s.focused with
  | Pane_Id.Sidebar =>
    return Pane_Id.Main
  | Pane_Id.Main =>
    if s.inspector.visible then
      return Pane_Id.Inspector
    if s.sidebar.visible then
      return Pane_Id.Sidebar
    return Pane_Id.Main
  | Pane_Id.Inspector =>
    if s.sidebar.visible then
      return Pane_Id.Sidebar
    return Pane_Id.Main

-- bounded_layout.odin:114:1
def normalize (s : State) : State := Id.run do
  let mut s := s
  if s.sidebar.visible then
    s := { s with sidebar := { s.sidebar with width := (raven_min (raven_max s.sidebar.width s.sidebar.min_w) s.sidebar.max_w) } }
  else
    s := { s with sidebar := { s.sidebar with width := (0 : UInt32) } }
  if s.inspector.visible then
    s := { s with inspector := { s.inspector with width := (raven_min (raven_max s.inspector.width s.inspector.min_w) s.inspector.max_w) } }
  else
    s := { s with inspector := { s.inspector with width := (0 : UInt32) } }
  return s

-- bounded_layout.odin:129:1
def squeeze_inspector (s : State) : State := Id.run do
  let mut s := s
  let mut cur : State := s
  if ((decide ((_root_.BoundedLayout.need cur) > (raven_ofint_u64 (s.viewport.width.toNat : Int)))) && s.inspector.visible) then
    s := { s with inspector := { s.inspector with width := s.inspector.min_w } }
  return s

-- bounded_layout.odin:136:1
def squeeze_sidebar (s : State) : State := Id.run do
  let mut s := s
  let mut cur : State := s
  if ((decide ((_root_.BoundedLayout.need cur) > (raven_ofint_u64 (s.viewport.width.toNat : Int)))) && s.sidebar.visible) then
    s := { s with sidebar := { s.sidebar with width := s.sidebar.min_w } }
  return s

-- bounded_layout.odin:143:1
def hide_inspector (s : State) : State := Id.run do
  let mut s := s
  let mut cur : State := s
  if (decide ((_root_.BoundedLayout.need cur) > (raven_ofint_u64 (s.viewport.width.toNat : Int)))) then
    s := { s with inspector := { s.inspector with visible := false } }
    s := { s with inspector := { s.inspector with width := (0 : UInt32) } }
  return s

-- bounded_layout.odin:151:1
def hide_sidebar (s : State) : State := Id.run do
  let mut s := s
  let mut cur : State := s
  if (decide ((_root_.BoundedLayout.need cur) > (raven_ofint_u64 (s.viewport.width.toNat : Int)))) then
    s := { s with sidebar := { s.sidebar with visible := false } }
    s := { s with sidebar := { s.sidebar with width := (0 : UInt32) } }
  return s

-- bounded_layout.odin:162:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
-- fault site bounded_layout.odin:165:24: No_Overflow (u64)
def place_main (s : State) : Option State := do
  let mut s := s
  let mut cur : State := s
  s := { s with main := { s.main with visible := true } }
  let t2 ← (do let x1 ← (raven_sub_u64 (raven_ofint_u64 (s.viewport.width.toNat : Int)) (_root_.BoundedLayout.side_total cur)); pure (raven_ofint_u32 (x1.toNat : Int)))
  s := { s with main := { s.main with width := t2 } }
  if (!(_root_.BoundedLayout.pane_visible cur s.focused)) then
    s := { s with focused := Pane_Id.Main }
  return s
-- proof obligation: a call of place_main does not fault
def place_main_no_fault (s : State) : Prop := (BoundedLayout.place_main s).isSome = true

-- bounded_layout.odin:173:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
def relayout (s : State) : Option State := do
  let mut s := s
  let t1 := (_root_.BoundedLayout.normalize s)
  s := t1
  let t2 := (_root_.BoundedLayout.squeeze_inspector s)
  s := t2
  let t3 := (_root_.BoundedLayout.squeeze_sidebar s)
  s := t3
  let t4 := (_root_.BoundedLayout.hide_inspector s)
  s := t4
  let t5 := (_root_.BoundedLayout.hide_sidebar s)
  s := t5
  let t6 ← (_root_.BoundedLayout.place_main s)
  s := t6
  return s
-- proof obligation: a call of relayout does not fault
def relayout_no_fault (s : State) : Prop := (BoundedLayout.relayout s).isSome = true

-- bounded_layout.odin:182:1
def init_layout (s : State) (width : UInt32) (height : UInt32) (gap : UInt32) : Option State := do
  let mut s := s
  s := ({ viewport := ({ width := width, height := height, gap := gap } : Viewport), sidebar := ({ visible := true, min_w := (100 : UInt32), max_w := (400 : UInt32), width := (100 : UInt32) } : Pane), main := ({ visible := true, min_w := (200 : UInt32), max_w := (4294967295 : UInt32), width := (0 : UInt32) } : Pane), inspector := ({ visible := false, min_w := (150 : UInt32), max_w := (500 : UInt32), width := (0 : UInt32) } : Pane), focused := Pane_Id.Main } : State)
  let t1 ← (_root_.BoundedLayout.relayout s)
  s := t1
  return s
-- proof obligation: a call of init_layout does not fault
def init_layout_no_fault (s : State) (width : UInt32) (height : UInt32) (gap : UInt32) : Prop := (BoundedLayout.init_layout s width height gap).isSome = true

-- bounded_layout.odin:193:1
def resize_viewport (s : State) (width : UInt32) (height : UInt32) : Option State := do
  let mut s := s
  s := { s with viewport := { s.viewport with width := width } }
  s := { s with viewport := { s.viewport with height := height } }
  let t1 ← (_root_.BoundedLayout.relayout s)
  s := t1
  return s
-- proof obligation: a call of resize_viewport does not fault
def resize_viewport_no_fault (s : State) (width : UInt32) (height : UInt32) : Prop := (BoundedLayout.resize_viewport s width height).isSome = true

-- bounded_layout.odin:200:1
def toggle_pane (s : State) (u_id : Pane_Id) : Option (State × Bool) := do
  let mut s := s
  match u_id with
  | Pane_Id.Sidebar =>
    s := { s with sidebar := { s.sidebar with visible := (!s.sidebar.visible) } }
    if s.sidebar.visible then
      s := { s with sidebar := { s.sidebar with width := s.sidebar.min_w } }
  | Pane_Id.Main =>
    return (s, false)
  | Pane_Id.Inspector =>
    s := { s with inspector := { s.inspector with visible := (!s.inspector.visible) } }
    if s.inspector.visible then
      s := { s with inspector := { s.inspector with width := s.inspector.min_w } }
  let t1 ← (_root_.BoundedLayout.relayout s)
  s := t1
  return (s, true)
-- proof obligation: a call of toggle_pane does not fault
def toggle_pane_no_fault (s : State) (u_id : Pane_Id) : Prop := (BoundedLayout.toggle_pane s u_id).isSome = true

-- bounded_layout.odin:219:1
def drag_sidebar (s : State) (width : UInt32) : Option (State × Bool) := do
  let mut s := s
  if (!s.sidebar.visible) then
    return (s, false)
  s := { s with sidebar := { s.sidebar with width := width } }
  let t1 ← (_root_.BoundedLayout.relayout s)
  s := t1
  return (s, true)
-- proof obligation: a call of drag_sidebar does not fault
def drag_sidebar_no_fault (s : State) (width : UInt32) : Prop := (BoundedLayout.drag_sidebar s width).isSome = true

-- bounded_layout.odin:228:1
def drag_inspector (s : State) (width : UInt32) : Option (State × Bool) := do
  let mut s := s
  if (!s.inspector.visible) then
    return (s, false)
  s := { s with inspector := { s.inspector with width := width } }
  let t1 ← (_root_.BoundedLayout.relayout s)
  s := t1
  return (s, true)
-- proof obligation: a call of drag_inspector does not fault
def drag_inspector_no_fault (s : State) (width : UInt32) : Prop := (BoundedLayout.drag_inspector s width).isSome = true

-- bounded_layout.odin:237:1
def focus_next (s : State) : State := Id.run do
  let mut s := s
  let mut cur : State := s
  s := { s with focused := (_root_.BoundedLayout.next_focus cur) }
  return s

end BoundedLayout

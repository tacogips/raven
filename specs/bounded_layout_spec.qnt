// Independent invariant harness for the bounded layout engine.
//
// The transitions are NOT written here: they are extracted from the Odin source
// (specs/extracted/bounded_layout.qnt, `raven-ir extract-quint examples/bounded_layout`).
// This file only chooses which procedures run and with which inputs, and states
// the properties that must hold, written from what a layout must guarantee:
//
//   fits_viewport        sidebar + main + inspector + the gaps between visible panes <= viewport width
//   collapsed_is_zero    a hidden pane has width zero
//   focused_pane_visible the focused pane is visible
//   main_keeps_minimum   side panes only take room while the main pane keeps its minimum
//   main_always_visible  the main pane cannot be hidden
//   bounds_respected     a visible side pane stays within [min_w, max_w]
//   viewport_tracks      a resize stores exactly the requested size
//   no_underflow         no unsigned subtraction underflows (nothing faults)
//   state_in_range       every field stays inside its Odin type
//
// Viewport widths include 0, widths below the gap, and the u32 maximum; gaps
// include one larger than most viewports, so the squeeze / hide paths of the
// engine are all explored. layoutExhaustiveTest checks every execution to MAX_STEPS.
// The symbolic regression uses the same transition with a fixed starting viewport.
//
//   quint verify specs/bounded_layout_spec.qnt --main bounded_layout_spec --init gapInit --step gapStep --invariant safe --max-steps 2
module bounded_layout_spec {
  import bounded_layout as bl from "./extracted/bounded_layout"

  type Size = { width: int, height: int }

  type Action =
    | Init({ width: int, height: int, gap: int })
    | Resize(Size)
    | Toggle(bl::Pane_Id)
    | DragSidebar(int)
    | DragInspector(int)
    | FocusNext

  type Result =
    | NoResult
    | Applied(bool)

  val WIDTHS = Set(0, 90, 700, 4294967295)
  val HEIGHTS = Set(600)
  val GAPS = Set(0, 300)
  val DRAGS = Set(0, 450)
  val PANES = Set(bl::Pane_Id_Sidebar, bl::Pane_Id_Main, bl::Pane_Id_Inspector)
  val MAX_STEPS = 2
  val NO_PANE: bl::Pane = { visible: false, min_w: 0, max_w: 0, width: 0 }
  val ZERO_STATE: bl::State = {
    viewport: { width: 0, height: 0, gap: 0 },
    sidebar: NO_PANE, main: NO_PANE, inspector: NO_PANE,
    focused: bl::Pane_Id_Main,
  }

  var st: bl::State
  var prev: bl::State
  var last: Action
  var result: Result
  var faulted: bool
  var steps: int

  // Enumerate all choices in the bounded harness, including re-initialisation.
  type Edge = { prior: bl::State, nextState: bl::State, input: Action, outcome: Result, failed: bool }

  def edge(before: bl::State, a: Action): Edge = {
    val r = match a {
      | Init(i) => { val t = bl::init_layout(before, i.width, i.height, i.gap) { st: t.st, fault: t.fault, outcome: NoResult } }
      | Resize(z) => { val t = bl::resize_viewport(before, z.width, z.height) { st: t.st, fault: t.fault, outcome: NoResult } }
      | Toggle(id) => { val t = bl::toggle_pane(before, id) { st: t.st, fault: t.fault, outcome: Applied(t.ret) } }
      | DragSidebar(w) => { val t = bl::drag_sidebar(before, w) { st: t.st, fault: t.fault, outcome: Applied(t.ret) } }
      | DragInspector(w) => { val t = bl::drag_inspector(before, w) { st: t.st, fault: t.fault, outcome: Applied(t.ret) } }
      | FocusNext => { val t = bl::focus_next(before) { st: t.st, fault: t.fault, outcome: NoResult } }
    }
    { prior: before, nextState: if (r.fault) before else r.st, input: a, outcome: r.outcome, failed: r.fault }
  }

  val starts = tuples(WIDTHS, HEIGHTS, GAPS).map(((w, h, g)) => Init({ width: w, height: h, gap: g }))
  val inputs = starts
    .union(tuples(WIDTHS, HEIGHTS).map(((w, h)) => Resize({ width: w, height: h })))
    .union(PANES.map(id => Toggle(id)))
    .union(DRAGS.map(w => DragSidebar(w)))
    .union(DRAGS.map(w => DragInspector(w)))
    .union(Set(FocusNext))

  action beginWith(choice: Action): bool = {
    val e = edge(ZERO_STATE, choice)
    all {
      st' = e.nextState,
      prev' = ZERO_STATE,
      last' = choice,
      result' = e.outcome,
      faulted' = e.failed,
      steps' = 0,
    }
  }

  action applyInput(choice: Action): bool = {
    val e = edge(st, choice)
    all {
      steps < MAX_STEPS,
      st' = e.nextState,
      prev' = st,
      last' = choice,
      result' = e.outcome,
      faulted' = (faulted or e.failed),
      steps' = steps + 1,
    }
  }

  action init = {
    nondet choice = starts.oneOf()
    beginWith(choice)
  }

  action step = {
    nondet choice = inputs.oneOf()
    applyInput(choice)
  }

  // Symbolic regression for the gap budget. The exhaustive test below
  // checks every input pair, including the inspector toggle below.
  action gapInit = beginWith(Init({ width: 700, height: 600, gap: 300 }))
  action gapStep = {
    applyInput(Toggle(bl::Pane_Id_Inspector))
  }

  // ---- independent vocabulary ----

  def gaps_between(s: bl::State): int =
    (if (s.sidebar.visible) 1 else 0) + (if (s.inspector.visible) 1 else 0)

  def used_width(s: bl::State): int =
    s.sidebar.width + s.main.width + s.inspector.width + gaps_between(s) * s.viewport.gap

  def pane_of(s: bl::State, id: bl::Pane_Id): bl::Pane =
    if (id == bl::Pane_Id_Sidebar) s.sidebar else if (id == bl::Pane_Id_Main) s.main else s.inspector

  def side_in_bounds(p: bl::Pane): bool =
    p.visible implies (p.width >= p.min_w and p.width <= p.max_w)

  def pane_in_range(p: bl::Pane): bool =
    p.min_w >= 0 and p.min_w <= 4294967295 and
    p.max_w >= 0 and p.max_w <= 4294967295 and
    p.width >= 0 and p.width <= 4294967295

  // ---- independent properties ----

  def holds_no_underflow(failed: bool): bool = not(failed)
  val no_underflow = holds_no_underflow(faulted)

  def holds_fits_viewport(s: bl::State): bool = used_width(s) <= s.viewport.width
  val fits_viewport = holds_fits_viewport(st)

  def holds_collapsed_is_zero(s: bl::State): bool = and {
    not(s.sidebar.visible) implies s.sidebar.width == 0,
    not(s.main.visible) implies s.main.width == 0,
    not(s.inspector.visible) implies s.inspector.width == 0,
  }
  val collapsed_is_zero = holds_collapsed_is_zero(st)

  def holds_focused_pane_visible(s: bl::State): bool = pane_of(s, s.focused).visible
  val focused_pane_visible = holds_focused_pane_visible(st)

  def holds_main_always_visible(s: bl::State): bool = s.main.visible
  val main_always_visible = holds_main_always_visible(st)

  def holds_main_keeps_minimum(s: bl::State): bool =
    (s.sidebar.visible or s.inspector.visible) implies s.main.width >= s.main.min_w
  val main_keeps_minimum = holds_main_keeps_minimum(st)

  def holds_bounds_respected(s: bl::State): bool = side_in_bounds(s.sidebar) and side_in_bounds(s.inspector)
  val bounds_respected = holds_bounds_respected(st)

  def holds_viewport_tracks(s: bl::State, p: bl::State, act: Action): bool = match act {
    | Resize(z) => s.viewport.width == z.width and s.viewport.height == z.height and s.viewport.gap == p.viewport.gap
    | Init(i) => s.viewport.width == i.width and s.viewport.height == i.height and s.viewport.gap == i.gap
    | _ => s.viewport == p.viewport
  }
  val viewport_tracks = holds_viewport_tracks(st, prev, last)

  def holds_state_in_range(s: bl::State): bool =
    pane_in_range(s.sidebar) and pane_in_range(s.main) and pane_in_range(s.inspector) and
    s.viewport.width >= 0 and s.viewport.width <= 4294967295 and
    s.viewport.height >= 0 and s.viewport.height <= 4294967295 and
    s.viewport.gap >= 0 and s.viewport.gap <= 4294967295
  val state_in_range = holds_state_in_range(st)

  // Reachability witnesses (deliberately violated): the inspector can be shown, a
  // resize can hide a visible side pane, and the main pane can be squeezed below its
  // nominal width by the viewport. `quint run` must find a counterexample for each.
  val never_inspector_visible = not(st.inspector.visible)
  val never_hidden_by_resize = match last {
    | Resize(_) => not(prev.sidebar.visible and not(st.sidebar.visible))
    | _ => true
  }
  val never_squeezed_main = st.main.width >= st.main.min_w

  def edgeSafe(e: Edge): bool = and {
    holds_no_underflow(e.failed),
    holds_fits_viewport(e.nextState),
    holds_collapsed_is_zero(e.nextState),
    holds_focused_pane_visible(e.nextState),
    holds_main_always_visible(e.nextState),
    holds_main_keeps_minimum(e.nextState),
    holds_bounds_respected(e.nextState),
    holds_viewport_tracks(e.nextState, e.prior, e.input),
    holds_state_in_range(e.nextState),
  }

  val safe = edgeSafe({ prior: prev, nextState: st, input: last, outcome: result, failed: faulted })

  // edgeSafe rejects faults at each prefix, so no successful path carries a prior fault.
  run layoutExhaustiveTest = assert(and {
    starts.size() == 8, inputs.size() == 20, MAX_STEPS == 2,
    starts.forall(a => {
      val initial = edge(ZERO_STATE, a)
      edgeSafe(initial) and inputs.forall(b => {
        val first = edge(initial.nextState, b)
        edgeSafe(first) and inputs.forall(c => edgeSafe(edge(first.nextState, c)))
      })
    }),
  })
}

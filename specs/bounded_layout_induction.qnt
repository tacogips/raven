// The viewport is too narrow for two visible side panes and their gaps.
// Every attempt to display the inspector must restore the same layout.
// Reuse the extracted transitions and the independent safety predicate.
module bounded_layout_induction {
  import bounded_layout_spec.* from "./bounded_layout_spec"
  import bounded_layout as model from "./extracted/bounded_layout"

  val gapLayout: model::State = {
    viewport: { width: 700, height: 600, gap: 300 },
    sidebar: { visible: true, min_w: 100, max_w: 400, width: 100 },
    main: { visible: true, min_w: 200, max_w: 4294967295, width: 300 },
    inspector: { visible: false, min_w: 150, max_w: 500, width: 0 },
    focused: model::Pane_Id_Main,
  }

  // This loop has no step limit. The counter is unused by the safety predicate.
  action repeatToggle = {
    val e = edge(st, Toggle(model::Pane_Id_Inspector))
    all {
      st' = e.nextState,
      prev' = st,
      last' = e.input,
      result' = e.outcome,
      faulted' = (faulted or e.failed),
      steps' = 0,
    }
  }

  val gapStable = and {
    st == gapLayout,
    prev.in(Set(ZERO_STATE, gapLayout)),
    last.in(Set(Init({ width: 700, height: 600, gap: 300 }), Toggle(model::Pane_Id_Inspector))),
    result.in(Set(NoResult, Applied(true))),
    faulted == false,
    steps == 0,
    safe,
  }
}

// raven-ir extract-quint (raven-ir/1 quint)
// GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-quint`.
// source: examples/bounded_layout
// source-file: bounded_layout.odin sha256=8c94d0e18d64bd69e05c6c0bfe91602fa3c6a55ae34c52e2b67331508dbc696d
// overflow-default: wrap
// body-sha256: f61975976a95798b80c5977d94f6a68bb71326cdf55e0e2e83ae846fe3cf4ec4
module bounded_layout {
  // ---- fixed-width integer primitives (Quint `int` is unbounded) ----
  pure def wrap_modulo(x: int, modulus: int): int = if (x % modulus < 0) x % modulus + modulus else x % modulus
  pure def wrap_u32(x: int): int = wrap_modulo(x, 4294967296)
  pure def in_u64(x: int): bool = x >= 0 and x <= 18446744073709551615
  pure def wrap_u64(x: int): int = wrap_modulo(x, 18446744073709551616)
  pure def min_int(a: int, b: int): int = if (a < b) a else b
  pure def max_int(a: int, b: int): int = if (a > b) a else b
  pure def enum_value_Pane_Id(x: Pane_Id): int = match x { | Pane_Id_Sidebar => 0 | Pane_Id_Main => 1 | Pane_Id_Inspector => 2 }
  
  // bounded_layout.odin:20:1
  type Pane_Id = Pane_Id_Sidebar | Pane_Id_Main | Pane_Id_Inspector
  // bounded_layout.odin:26:1
  type Viewport = { width: int, height: int, gap: int }
  // bounded_layout.odin:32:1
  type Pane = { visible: bool, min_w: int, max_w: int, width: int }
  // bounded_layout.odin:39:1
  type State = { viewport: Viewport, sidebar: Pane, main: Pane, inspector: Pane, focused: Pane_Id }
  pure val SIDEBAR_MIN = 100
  pure val SIDEBAR_MAX = 400
  pure val INSPECTOR_MIN = 150
  pure val INSPECTOR_MAX = 500
  pure val MAIN_MIN = 200
  
  // bounded_layout.odin:56:1
  pure def active_gaps(s: State): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0, l1_n: 0 }
    val f1 = { ...f0, l1_n: 0 }
    val f2 = if (s.sidebar.visible) {
      val t3 = (f1.l1_n + 1)
      val f4 = { ...f1, l1_n: wrap_u64(t3) }
      f4
    } else {
      f1
    }
    val f5 = if (s.inspector.visible) {
      val t6 = (f2.l1_n + 1)
      val f7 = { ...f2, l1_n: wrap_u64(t6) }
      f7
    } else {
      f2
    }
    val f8 = { ...f5, ret: f5.l1_n, done: true }
    { ret: f8.ret, fault: f8.fault }
  }
  
  // bounded_layout.odin:68:1
  pure def side_total(s: State): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val t2 = (s.sidebar.width + s.inspector.width)
    val t3 = active_gaps(s)
    val t4 = (t3.ret * s.viewport.gap)
    val t5 = (wrap_u64(t2) + wrap_u64(t4))
    val f1 = if (t3.fault) { ...f0, done: true, fault: true } else { ...f0, ret: wrap_u64(t5), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // bounded_layout.odin:73:1
  pure def need(s: State): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val t2 = side_total(s)
    val t3 = (s.main.min_w + t2.ret)
    val f1 = if (t2.fault) { ...f0, done: true, fault: true } else { ...f0, ret: wrap_u64(t3), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // bounded_layout.odin:77:1
  pure def pane_visible(s: State, id: Pane_Id): { ret: bool, fault: bool } = {
    val f0 = { done: false, fault: false, ret: false }
    val t1 = enum_value_Pane_Id(id)
    val f2 = if (t1 == 0) {
      val f3 = { ...f0, ret: s.sidebar.visible, done: true }
      f3
    } else if (t1 == 1) {
      val f4 = { ...f0, ret: s.main.visible, done: true }
      f4
    } else if (t1 == 2) {
      val f5 = { ...f0, ret: s.inspector.visible, done: true }
      f5
    } else {
      f0
    }
    val f6 = if (f2.done) f2 else {
      val f7 = { ...f2, ret: false, done: true }
      f7
    }
    { ret: f6.ret, fault: f6.fault }
  }
  
  // bounded_layout.odin:90:1
  pure def next_focus(s: State): { ret: Pane_Id, fault: bool } = {
    val f0 = { done: false, fault: false, ret: Pane_Id_Sidebar }
    val t1 = enum_value_Pane_Id(s.focused)
    val f2 = if (t1 == 0) {
      val f3 = { ...f0, ret: Pane_Id_Main, done: true }
      f3
    } else if (t1 == 1) {
      val f4 = if (s.inspector.visible) {
        val f5 = { ...f0, ret: Pane_Id_Inspector, done: true }
        f5
      } else {
        f0
      }
      val f6 = if (f4.done) f4 else {
        val f7 = if (s.sidebar.visible) {
          val f8 = { ...f4, ret: Pane_Id_Sidebar, done: true }
          f8
        } else {
          f4
        }
        f7
      }
      val f9 = if (f6.done) f6 else {
        val f10 = { ...f6, ret: Pane_Id_Main, done: true }
        f10
      }
      f9
    } else if (t1 == 2) {
      val f11 = if (s.sidebar.visible) {
        val f12 = { ...f0, ret: Pane_Id_Sidebar, done: true }
        f12
      } else {
        f0
      }
      val f13 = if (f11.done) f11 else {
        val f14 = { ...f11, ret: Pane_Id_Main, done: true }
        f14
      }
      f13
    } else {
      f0
    }
    val f15 = if (f2.done) f2 else {
      val f16 = { ...f2, ret: Pane_Id_Main, done: true }
      f16
    }
    { ret: f15.ret, fault: f15.fault }
  }
  
  // bounded_layout.odin:114:1
  pure def normalize(state_in: State): { st: State, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false }
    val f1 = if (f0.st.sidebar.visible) {
      val f2 = { ...f0, st: { ...f0.st, sidebar: { ...f0.st.sidebar, width: min_int(max_int(f0.st.sidebar.width, f0.st.sidebar.min_w), f0.st.sidebar.max_w) } } }
      f2
    } else {
      val f3 = { ...f0, st: { ...f0.st, sidebar: { ...f0.st.sidebar, width: 0 } } }
      f3
    }
    val f4 = if (f1.st.inspector.visible) {
      val f5 = { ...f1, st: { ...f1.st, inspector: { ...f1.st.inspector, width: min_int(max_int(f1.st.inspector.width, f1.st.inspector.min_w), f1.st.inspector.max_w) } } }
      f5
    } else {
      val f6 = { ...f1, st: { ...f1.st, inspector: { ...f1.st.inspector, width: 0 } } }
      f6
    }
    { st: if (f4.fault) state_in else f4.st, fault: f4.fault }
  }
  
  // bounded_layout.odin:129:1
  pure def squeeze_inspector(state_in: State): { st: State, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, l0_cur: { viewport: { width: 0, height: 0, gap: 0 }, sidebar: { visible: false, min_w: 0, max_w: 0, width: 0 }, main: { visible: false, min_w: 0, max_w: 0, width: 0 }, inspector: { visible: false, min_w: 0, max_w: 0, width: 0 }, focused: Pane_Id_Sidebar } }
    val f1 = { ...f0, l0_cur: f0.st }
    val t2 = need(f1.l0_cur)
    val f3 = if (t2.fault) { ...f1, done: true, fault: true } else if (((t2.ret > f1.st.viewport.width) and f1.st.inspector.visible)) {
      val f4 = { ...f1, st: { ...f1.st, inspector: { ...f1.st.inspector, width: f1.st.inspector.min_w } } }
      f4
    } else {
      f1
    }
    { st: if (f3.fault) state_in else f3.st, fault: f3.fault }
  }
  
  // bounded_layout.odin:136:1
  pure def squeeze_sidebar(state_in: State): { st: State, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, l0_cur: { viewport: { width: 0, height: 0, gap: 0 }, sidebar: { visible: false, min_w: 0, max_w: 0, width: 0 }, main: { visible: false, min_w: 0, max_w: 0, width: 0 }, inspector: { visible: false, min_w: 0, max_w: 0, width: 0 }, focused: Pane_Id_Sidebar } }
    val f1 = { ...f0, l0_cur: f0.st }
    val t2 = need(f1.l0_cur)
    val f3 = if (t2.fault) { ...f1, done: true, fault: true } else if (((t2.ret > f1.st.viewport.width) and f1.st.sidebar.visible)) {
      val f4 = { ...f1, st: { ...f1.st, sidebar: { ...f1.st.sidebar, width: f1.st.sidebar.min_w } } }
      f4
    } else {
      f1
    }
    { st: if (f3.fault) state_in else f3.st, fault: f3.fault }
  }
  
  // bounded_layout.odin:143:1
  pure def hide_inspector(state_in: State): { st: State, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, l0_cur: { viewport: { width: 0, height: 0, gap: 0 }, sidebar: { visible: false, min_w: 0, max_w: 0, width: 0 }, main: { visible: false, min_w: 0, max_w: 0, width: 0 }, inspector: { visible: false, min_w: 0, max_w: 0, width: 0 }, focused: Pane_Id_Sidebar } }
    val f1 = { ...f0, l0_cur: f0.st }
    val t2 = need(f1.l0_cur)
    val f3 = if (t2.fault) { ...f1, done: true, fault: true } else if ((t2.ret > f1.st.viewport.width)) {
      val f4 = { ...f1, st: { ...f1.st, inspector: { ...f1.st.inspector, visible: false } } }
      val f5 = { ...f4, st: { ...f4.st, inspector: { ...f4.st.inspector, width: 0 } } }
      f5
    } else {
      f1
    }
    { st: if (f3.fault) state_in else f3.st, fault: f3.fault }
  }
  
  // bounded_layout.odin:151:1
  pure def hide_sidebar(state_in: State): { st: State, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, l0_cur: { viewport: { width: 0, height: 0, gap: 0 }, sidebar: { visible: false, min_w: 0, max_w: 0, width: 0 }, main: { visible: false, min_w: 0, max_w: 0, width: 0 }, inspector: { visible: false, min_w: 0, max_w: 0, width: 0 }, focused: Pane_Id_Sidebar } }
    val f1 = { ...f0, l0_cur: f0.st }
    val t2 = need(f1.l0_cur)
    val f3 = if (t2.fault) { ...f1, done: true, fault: true } else if ((t2.ret > f1.st.viewport.width)) {
      val f4 = { ...f1, st: { ...f1.st, sidebar: { ...f1.st.sidebar, visible: false } } }
      val f5 = { ...f4, st: { ...f4.st, sidebar: { ...f4.st.sidebar, width: 0 } } }
      f5
    } else {
      f1
    }
    { st: if (f3.fault) state_in else f3.st, fault: f3.fault }
  }
  
  // bounded_layout.odin:162:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def place_main(state_in: State): { st: State, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, l0_cur: { viewport: { width: 0, height: 0, gap: 0 }, sidebar: { visible: false, min_w: 0, max_w: 0, width: 0 }, main: { visible: false, min_w: 0, max_w: 0, width: 0 }, inspector: { visible: false, min_w: 0, max_w: 0, width: 0 }, focused: Pane_Id_Sidebar } }
    val f1 = { ...f0, l0_cur: f0.st }
    val f2 = { ...f1, st: { ...f1.st, main: { ...f1.st.main, visible: true } } }
    val t3 = side_total(f2.l0_cur)
    val t4 = (f2.st.viewport.width - t3.ret)
    val e5 = t3.fault or not(in_u64(t4))
    val f6 = if (e5) { ...f2, done: true, fault: true } else { ...f2, st: { ...f2.st, main: { ...f2.st.main, width: wrap_u32(t4) } } }
    val f7 = if (f6.done) f6 else {
      val t8 = pane_visible(f6.l0_cur, f6.st.focused)
      val f9 = if (t8.fault) { ...f6, done: true, fault: true } else if (not(t8.ret)) {
        val f10 = { ...f6, st: { ...f6.st, focused: Pane_Id_Main } }
        f10
      } else {
        f6
      }
      f9
    }
    { st: if (f7.fault) state_in else f7.st, fault: f7.fault }
  }
  
  // bounded_layout.odin:173:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def relayout(state_in: State): { st: State, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false }
    val t1 = normalize(f0.st)
    val f2 = if (t1.fault) { ...f0, done: true, fault: true } else { ...f0, st: t1.st }
    val f3 = if (f2.done) f2 else {
      val t4 = squeeze_inspector(f2.st)
      val f5 = if (t4.fault) { ...f2, done: true, fault: true } else { ...f2, st: t4.st }
      f5
    }
    val f6 = if (f3.done) f3 else {
      val t7 = squeeze_sidebar(f3.st)
      val f8 = if (t7.fault) { ...f3, done: true, fault: true } else { ...f3, st: t7.st }
      f8
    }
    val f9 = if (f6.done) f6 else {
      val t10 = hide_inspector(f6.st)
      val f11 = if (t10.fault) { ...f6, done: true, fault: true } else { ...f6, st: t10.st }
      f11
    }
    val f12 = if (f9.done) f9 else {
      val t13 = hide_sidebar(f9.st)
      val f14 = if (t13.fault) { ...f9, done: true, fault: true } else { ...f9, st: t13.st }
      f14
    }
    val f15 = if (f12.done) f12 else {
      val t16 = place_main(f12.st)
      val f17 = if (t16.fault) { ...f12, done: true, fault: true } else { ...f12, st: t16.st }
      f17
    }
    { st: if (f15.fault) state_in else f15.st, fault: f15.fault }
  }
  
  // bounded_layout.odin:182:1
  pure def init_layout(state_in: State, width: int, height: int, gap: int): { st: State, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false }
    val f1 = { ...f0, st: { viewport: { width: width, height: height, gap: gap }, sidebar: { visible: true, min_w: SIDEBAR_MIN, max_w: SIDEBAR_MAX, width: SIDEBAR_MIN }, main: { visible: true, min_w: MAIN_MIN, max_w: 4294967295, width: 0 }, inspector: { visible: false, min_w: INSPECTOR_MIN, max_w: INSPECTOR_MAX, width: 0 }, focused: Pane_Id_Main } }
    val t2 = relayout(f1.st)
    val f3 = if (t2.fault) { ...f1, done: true, fault: true } else { ...f1, st: t2.st }
    { st: if (f3.fault) state_in else f3.st, fault: f3.fault }
  }
  
  // bounded_layout.odin:193:1
  pure def resize_viewport(state_in: State, width: int, height: int): { st: State, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false }
    val f1 = { ...f0, st: { ...f0.st, viewport: { ...f0.st.viewport, width: width } } }
    val f2 = { ...f1, st: { ...f1.st, viewport: { ...f1.st.viewport, height: height } } }
    val t3 = relayout(f2.st)
    val f4 = if (t3.fault) { ...f2, done: true, fault: true } else { ...f2, st: t3.st }
    { st: if (f4.fault) state_in else f4.st, fault: f4.fault }
  }
  
  // bounded_layout.odin:200:1
  pure def toggle_pane(state_in: State, id: Pane_Id): { st: State, ret: bool, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: false }
    val t1 = enum_value_Pane_Id(id)
    val f2 = if (t1 == 0) {
      val f3 = { ...f0, st: { ...f0.st, sidebar: { ...f0.st.sidebar, visible: not(f0.st.sidebar.visible) } } }
      val f4 = if (f3.st.sidebar.visible) {
        val f5 = { ...f3, st: { ...f3.st, sidebar: { ...f3.st.sidebar, width: f3.st.sidebar.min_w } } }
        f5
      } else {
        f3
      }
      f4
    } else if (t1 == 1) {
      val f6 = { ...f0, ret: false, done: true }
      f6
    } else if (t1 == 2) {
      val f7 = { ...f0, st: { ...f0.st, inspector: { ...f0.st.inspector, visible: not(f0.st.inspector.visible) } } }
      val f8 = if (f7.st.inspector.visible) {
        val f9 = { ...f7, st: { ...f7.st, inspector: { ...f7.st.inspector, width: f7.st.inspector.min_w } } }
        f9
      } else {
        f7
      }
      f8
    } else {
      f0
    }
    val f10 = if (f2.done) f2 else {
      val t11 = relayout(f2.st)
      val f12 = if (t11.fault) { ...f2, done: true, fault: true } else { ...f2, st: t11.st }
      f12
    }
    val f13 = if (f10.done) f10 else {
      val f14 = { ...f10, ret: true, done: true }
      f14
    }
    { st: if (f13.fault) state_in else f13.st, ret: f13.ret, fault: f13.fault }
  }
  
  // bounded_layout.odin:219:1
  pure def drag_sidebar(state_in: State, width: int): { st: State, ret: bool, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: false }
    val f1 = if (not(f0.st.sidebar.visible)) {
      val f2 = { ...f0, ret: false, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = { ...f1, st: { ...f1.st, sidebar: { ...f1.st.sidebar, width: width } } }
      f4
    }
    val f5 = if (f3.done) f3 else {
      val t6 = relayout(f3.st)
      val f7 = if (t6.fault) { ...f3, done: true, fault: true } else { ...f3, st: t6.st }
      f7
    }
    val f8 = if (f5.done) f5 else {
      val f9 = { ...f5, ret: true, done: true }
      f9
    }
    { st: if (f8.fault) state_in else f8.st, ret: f8.ret, fault: f8.fault }
  }
  
  // bounded_layout.odin:228:1
  pure def drag_inspector(state_in: State, width: int): { st: State, ret: bool, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: false }
    val f1 = if (not(f0.st.inspector.visible)) {
      val f2 = { ...f0, ret: false, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = { ...f1, st: { ...f1.st, inspector: { ...f1.st.inspector, width: width } } }
      f4
    }
    val f5 = if (f3.done) f3 else {
      val t6 = relayout(f3.st)
      val f7 = if (t6.fault) { ...f3, done: true, fault: true } else { ...f3, st: t6.st }
      f7
    }
    val f8 = if (f5.done) f5 else {
      val f9 = { ...f5, ret: true, done: true }
      f9
    }
    { st: if (f8.fault) state_in else f8.st, ret: f8.ret, fault: f8.fault }
  }
  
  // bounded_layout.odin:237:1
  pure def focus_next(state_in: State): { st: State, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, l0_cur: { viewport: { width: 0, height: 0, gap: 0 }, sidebar: { visible: false, min_w: 0, max_w: 0, width: 0 }, main: { visible: false, min_w: 0, max_w: 0, width: 0 }, inspector: { visible: false, min_w: 0, max_w: 0, width: 0 }, focused: Pane_Id_Sidebar } }
    val f1 = { ...f0, l0_cur: f0.st }
    val t2 = next_focus(f1.l0_cur)
    val f3 = if (t2.fault) { ...f1, done: true, fault: true } else { ...f1, st: { ...f1.st, focused: t2.ret } }
    { st: if (f3.fault) state_in else f3.st, fault: f3.fault }
  }
  
}

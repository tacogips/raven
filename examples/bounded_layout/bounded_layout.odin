package bounded_layout

// Bounded three-pane layout engine.
//
// A viewport holds a sidebar, a main pane and an inspector. The side panes can
// be toggled and dragged; the main pane always takes the rest. Every
// transition ends in `relayout`, which squeezes and then hides side panes until
// the panes and the gaps between visible panes fit the viewport, however small
// the viewport becomes. One Odin source of truth for the Quint and Lean
// extractors.
//
// Intended behaviour (checked independently, never inside this file):
//   * the pane widths plus the gaps between visible panes never exceed the viewport
//   * a hidden pane has width zero
//   * the focused pane is visible
//   * no unsigned subtraction underflows (the main width is viewport minus the rest)
//
// Compile natively with `-custom-attribute:raven_checked,raven_wrap`.

Pane_Id :: enum u8 {
    Sidebar,
    Main,
    Inspector,
}

Viewport :: struct {
    width:  u32,
    height: u32,
    gap:    u32, // space between two neighbouring visible panes
}

Pane :: struct {
    visible: bool,
    min_w:   u32,
    max_w:   u32,
    width:   u32,
}

State :: struct {
    viewport:  Viewport,
    sidebar:   Pane,
    main:      Pane,
    inspector: Pane,
    focused:   Pane_Id,
}

SIDEBAR_MIN :: u32(100)
SIDEBAR_MAX :: u32(400)
INSPECTOR_MIN :: u32(150)
INSPECTOR_MAX :: u32(500)
MAIN_MIN :: u32(200)

// ---------------------------------------------------------------- pure helpers

// Number of gaps: one between the main pane and each visible side pane.
active_gaps :: proc(s: State) -> u64 {
    n := u64(0)
    if s.sidebar.visible {
        n += 1
    }
    if s.inspector.visible {
        n += 1
    }
    return n
}

// Room the visible side panes and the gaps take (u64: cannot overflow).
side_total :: proc(s: State) -> u64 {
    return u64(s.sidebar.width) + u64(s.inspector.width) + active_gaps(s) * u64(s.viewport.gap)
}

// What the layout needs at least: the main pane's minimum plus the side panes.
need :: proc(s: State) -> u64 {
    return u64(s.main.min_w) + side_total(s)
}

pane_visible :: proc(s: State, id: Pane_Id) -> bool {
    switch id {
    case .Sidebar:
        return s.sidebar.visible
    case .Main:
        return s.main.visible
    case .Inspector:
        return s.inspector.visible
    }
    return false
}

// Focus order: sidebar, main, inspector, skipping hidden panes.
next_focus :: proc(s: State) -> Pane_Id {
    switch s.focused {
    case .Sidebar:
        return .Main
    case .Main:
        if s.inspector.visible {
            return .Inspector
        }
        if s.sidebar.visible {
            return .Sidebar
        }
        return .Main
    case .Inspector:
        if s.sidebar.visible {
            return .Sidebar
        }
        return .Main
    }
    return .Main
}

// ---------------------------------------------------------------- state updates

// Clamps visible side panes into their bounds and zeroes hidden ones.
normalize :: proc(s: ^State) {
    if s.sidebar.visible {
        s.sidebar.width = clamp(s.sidebar.width, s.sidebar.min_w, s.sidebar.max_w)
    } else {
        s.sidebar.width = 0
    }
    if s.inspector.visible {
        s.inspector.width = clamp(s.inspector.width, s.inspector.min_w, s.inspector.max_w)
    } else {
        s.inspector.width = 0
    }
}

// The four fitting steps. Each acts only while the layout does not fit.

squeeze_inspector :: proc(s: ^State) {
    cur := s^
    if need(cur) > u64(s.viewport.width) && s.inspector.visible {
        s.inspector.width = s.inspector.min_w
    }
}

squeeze_sidebar :: proc(s: ^State) {
    cur := s^
    if need(cur) > u64(s.viewport.width) && s.sidebar.visible {
        s.sidebar.width = s.sidebar.min_w
    }
}

hide_inspector :: proc(s: ^State) {
    cur := s^
    if need(cur) > u64(s.viewport.width) {
        s.inspector.visible = false
        s.inspector.width = 0
    }
}

hide_sidebar :: proc(s: ^State) {
    cur := s^
    if need(cur) > u64(s.viewport.width) {
        s.sidebar.visible = false
        s.sidebar.width = 0
    }
}

// The main pane takes what the side panes and the gaps leave; the focus
// falls back to it when the focused pane is hidden.
@(raven_checked)
place_main :: proc(s: ^State) {
    cur := s^
    s.main.visible = true
    s.main.width = u32(u64(s.viewport.width) - side_total(cur))
    if !pane_visible(cur, s.focused) {
        s.focused = .Main
    }
}

// Squeezes, then hides, side panes until everything fits; the main pane takes the rest.
@(raven_checked)
relayout :: proc(s: ^State) {
    normalize(s)
    squeeze_inspector(s)
    squeeze_sidebar(s)
    hide_inspector(s)
    hide_sidebar(s)
    place_main(s)
}

init_layout :: proc(s: ^State, width: u32, height: u32, gap: u32) {
    s^ = State {
        viewport = Viewport{width = width, height = height, gap = gap},
        sidebar = Pane{visible = true, min_w = SIDEBAR_MIN, max_w = SIDEBAR_MAX, width = SIDEBAR_MIN},
        main = Pane{visible = true, min_w = MAIN_MIN, max_w = 0xFFFF_FFFF},
        inspector = Pane{visible = false, min_w = INSPECTOR_MIN, max_w = INSPECTOR_MAX},
        focused = .Main,
    }
    relayout(s)
}

resize_viewport :: proc(s: ^State, width: u32, height: u32) {
    s.viewport.width = width
    s.viewport.height = height
    relayout(s)
}

// Shows or hides a side pane; the main pane cannot be hidden.
toggle_pane :: proc(s: ^State, id: Pane_Id) -> bool {
    switch id {
    case .Sidebar:
        s.sidebar.visible = !s.sidebar.visible
        if s.sidebar.visible {
            s.sidebar.width = s.sidebar.min_w
        }
    case .Main:
        return false
    case .Inspector:
        s.inspector.visible = !s.inspector.visible
        if s.inspector.visible {
            s.inspector.width = s.inspector.min_w
        }
    }
    relayout(s)
    return true
}

drag_sidebar :: proc(s: ^State, width: u32) -> bool {
    if !s.sidebar.visible {
        return false
    }
    s.sidebar.width = width
    relayout(s)
    return true
}

drag_inspector :: proc(s: ^State, width: u32) -> bool {
    if !s.inspector.visible {
        return false
    }
    s.inspector.width = width
    relayout(s)
    return true
}

focus_next :: proc(s: ^State) {
    cur := s^
    s.focused = next_focus(cur)
}

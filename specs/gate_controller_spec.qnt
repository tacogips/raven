// Independent invariant harness for the gate controller.
//
// The model of the transitions is NOT written here: it is extracted from the
// Odin source (specs/extracted/gate_controller.qnt, `raven-ir extract-quint`).
// This file only chooses which procedures run and with which inputs, and states
// the properties that must hold. Every property is written from the intended
// behaviour of a gate, not by reading the implementation:
//
//   no_fault          no checked operation ever overflows on a reachable state
//   open_is_safe      the gate is never Open while the pressure exceeds the threshold
//   open_is_armed     the gate only opens after a full arming period
//   fault_latches     once in Fault only Reset (or Init) leaves it
//   faults_monotone   the fault counter never decreases (except by Init)
//   arm_bounded       the arming counter never exceeds ARM_TICKS
//   state_in_range    every field stays inside its Odin type
//
// Inputs are drawn from boundary values of each field (thresholds are kept at
// least 65535 above i32::MIN: `margin` is checked and a threshold closer to the
// minimum makes `threshold - pressure` overflow, which `no_fault` would report).
// `steps` bounds the run so the checked state space is finite.
//
// TLC cannot check this module: it has no integers beyond 2^31-1 and the u32
// range check needs 4294967295 ("TLC can't handle a number this big"). The
// Apalache backend (the default of `quint verify`) is used instead, to a depth
// of MAX_STEPS, which covers every execution because the actions refuse to run
// after MAX_STEPS steps.
//
//   quint verify specs/gate_controller_spec.qnt --main gate_controller_spec --invariant safe --max-steps 6
//   quint run    specs/gate_controller_spec.qnt --main gate_controller_spec --invariant safe
module gate_controller_spec {
  import gate_controller as gc from "./extracted/gate_controller"

  type Action =
    | Init(int)
    | Sense(int)
    | Step(gc::Event)
    | Update({ ev: gc::Event, pressure: int })
    | Margin

  type Result =
    | NoResult
    | Accepted(bool)
    | Headroom(int)

  val THRESHOLDS = Set(100, 65000, 2147483647)
  val PRESSURES = Set(0, 100, 101, 65000)
  val EVENTS = Set(gc::Event_Tick, gc::Event_Request_Open, gc::Event_Request_Close, gc::Event_Reset)
  val MAX_STEPS = 6
  val ZERO_STATE: gc::State = { mode: gc::Mode_Closed, pressure: 0, threshold: 0, arm_ticks: 0, faults: 0 }

  var st: gc::State
  var last: Action
  var result: Result
  var prev_mode: gc::Mode
  var prev_faults: int
  var faulted: bool
  var steps: int

  action init = {
    nondet t = THRESHOLDS.oneOf()
    val r = gc::init(ZERO_STATE, t)
    all {
      st' = if (r.fault) ZERO_STATE else r.st,
      last' = Init(t),
      result' = NoResult,
      prev_mode' = gc::Mode_Closed,
      prev_faults' = 0,
      faulted' = r.fault,
      steps' = 0,
    }
  }

  action do_init(t: int): bool = {
    val r = gc::init(st, t)
    all {
      steps < MAX_STEPS,
      st' = if (r.fault) st else r.st,
      last' = Init(t),
      result' = NoResult,
      prev_mode' = st.mode,
      prev_faults' = st.faults,
      faulted' = if (r.fault) true else faulted,
      steps' = steps + 1,
    }
  }

  action do_sense(p: int): bool = {
    val r = gc::sense(st, p)
    all {
      steps < MAX_STEPS,
      st' = if (r.fault) st else r.st,
      last' = Sense(p),
      result' = NoResult,
      prev_mode' = st.mode,
      prev_faults' = st.faults,
      faulted' = if (r.fault) true else faulted,
      steps' = steps + 1,
    }
  }

  action do_step(ev: gc::Event): bool = {
    val r = gc::step(st, ev)
    all {
      steps < MAX_STEPS,
      st' = if (r.fault) st else r.st,
      last' = Step(ev),
      result' = Accepted(r.ret),
      prev_mode' = st.mode,
      prev_faults' = st.faults,
      faulted' = if (r.fault) true else faulted,
      steps' = steps + 1,
    }
  }

  action do_update(ev: gc::Event, p: int): bool = {
    val r = gc::update(st, ev, p)
    all {
      steps < MAX_STEPS,
      st' = if (r.fault) st else r.st,
      last' = Update({ ev: ev, pressure: p }),
      result' = Accepted(r.ret),
      prev_mode' = st.mode,
      prev_faults' = st.faults,
      faulted' = if (r.fault) true else faulted,
      steps' = steps + 1,
    }
  }

  action do_margin: bool = {
    val r = gc::margin(st)
    all {
      steps < MAX_STEPS,
      st' = if (r.fault) st else r.st,
      last' = Margin,
      result' = Headroom(r.ret),
      prev_mode' = st.mode,
      prev_faults' = st.faults,
      faulted' = if (r.fault) true else faulted,
      steps' = steps + 1,
    }
  }

  action step = {
    nondet t = THRESHOLDS.oneOf()
    nondet p = PRESSURES.oneOf()
    nondet ev = EVENTS.oneOf()
    any {
      do_init(t),
      do_sense(p),
      do_step(ev),
      do_update(ev, p),
      do_margin,
    }
  }

  // ---- independent properties ----

  // an explicit release from Fault: a Reset event or a fresh Init
  def releases(a: Action): bool = match a {
    | Init(_) => true
    | Step(e) => e == gc::Event_Reset
    | Update(u) => u.ev == gc::Event_Reset
    | _ => false
  }

  val no_fault = not(faulted)

  val open_is_safe = st.mode == gc::Mode_Open implies st.pressure <= st.threshold

  val open_is_armed = st.mode == gc::Mode_Open implies st.arm_ticks == 3

  val arm_bounded = st.arm_ticks >= 0 and st.arm_ticks <= 3

  val fault_latches = (prev_mode == gc::Mode_Fault and not(releases(last))) implies st.mode == gc::Mode_Fault

  val faults_monotone = match last {
    | Init(_) => true
    | _ => st.faults >= prev_faults
  }

  val state_in_range =
    st.pressure >= 0 and st.pressure <= 65535 and
    st.threshold >= -2147483648 and st.threshold <= 2147483647 and
    st.arm_ticks >= 0 and st.arm_ticks <= 255 and
    st.faults >= 0 and st.faults <= 4294967295

  // Reachability witnesses (deliberately violated): they show the harness is not
  // vacuous, i.e. that the gate really reaches Open and Fault. `quint run` must
  // find a counterexample for each of them.
  val never_open = st.mode != gc::Mode_Open
  val never_fault_mode = st.mode != gc::Mode_Fault
  val never_arming = st.mode != gc::Mode_Arming
  // a full arming period that did not open because the reading is unsafe
  val never_armed_unsafe = not(st.mode == gc::Mode_Arming and st.arm_ticks == 3)

  val safe = and {
    no_fault,
    open_is_safe,
    open_is_armed,
    arm_bounded,
    fault_latches,
    faults_monotone,
    state_in_range,
  }
}

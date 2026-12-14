// Independent invariant harness for the tab focus / late completion example.
//
// The transitions are NOT written here: they are extracted from the Odin source
// (specs/extracted/tab_focus.qnt, `raven-ir extract-quint examples/tab_focus`).
// This file only chooses which procedures run and with which inputs, and states
// the properties that must hold, written from the intended behaviour of a tab
// strip with asynchronous loads rather than from the implementation:
//
//   focus_valid               the focused slot is an open tab
//   closed_tab_never_focused  no closed tab is focused
//   focus_total               a tab is focused whenever one is open
//   stale_completion_ignored  a completion for a request that is no longer the
//                             tab's pending request changes nothing; a current
//                             one is applied
//   epoch_monotone            the epoch counter never decreases
//   epochs_fresh              pending requests are distinct and below next_epoch
//   closed_is_blank           a closed tab carries no data
//   no_overflow               no checked operation overflows
//   state_in_range            every field stays inside its Odin type
//
// Completion requests are drawn from epochs 0..6, i.e. from every epoch handed out
// within MAX_STEPS steps plus values never handed out, so stale, current and
// bogus completions are all explored. Apalache checks the module to depth MAX_STEPS;
// the actions refuse to run after MAX_STEPS steps so that covers every execution.
//
//   quint verify specs/tab_focus_spec.qnt --main tab_focus_spec --invariant safe --max-steps 4
module tab_focus_spec {
  import tab_focus as tf from "./extracted/tab_focus"

  type Completion = { slot: tf::Slot, req: int, version: int }

  type Action =
    | Init
    | Open(tf::Slot)
    | Close(tf::Slot)
    | Focus(tf::Slot)
    | Start(tf::Slot)
    | Complete(Completion)

  type Result =
    | NoResult
    | Applied(bool)

  val SLOTS = Set(tf::Slot_Slot0, tf::Slot_Slot1, tf::Slot_Slot2)
  val REQUESTS = Set(0, 1, 2, 3, 4, 5, 6)
  val VERSIONS = Set(7, 8)
  val MAX_STEPS = 4
  val BLANK: tf::Tab = { status: tf::Tab_Status_Closed, epoch: 0, pending_epoch: 0, doc_version: 0 }
  val ZERO_STATE: tf::State = { tab0: BLANK, tab1: BLANK, tab2: BLANK, active: tf::Active_Tab_None, next_epoch: 0 }

  var st: tf::State
  var prev: tf::State
  var last: Action
  var result: Result
  var faulted: bool
  var steps: int

  action init = {
    val r = tf::init(ZERO_STATE)
    all {
      st' = if (r.fault) ZERO_STATE else r.st,
      prev' = ZERO_STATE,
      last' = Init,
      result' = NoResult,
      faulted' = r.fault,
      steps' = 0,
    }
  }

  action do_init: bool = {
    val r = tf::init(st)
    all {
      steps < MAX_STEPS,
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Init,
      result' = NoResult,
      faulted' = if (r.fault) true else faulted,
      steps' = steps + 1,
    }
  }

  action do_open(slot: tf::Slot): bool = {
    val r = tf::open_tab(st, slot)
    all {
      steps < MAX_STEPS,
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Open(slot),
      result' = Applied(r.ret),
      faulted' = if (r.fault) true else faulted,
      steps' = steps + 1,
    }
  }

  action do_close(slot: tf::Slot): bool = {
    val r = tf::close_tab(st, slot)
    all {
      steps < MAX_STEPS,
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Close(slot),
      result' = Applied(r.ret),
      faulted' = if (r.fault) true else faulted,
      steps' = steps + 1,
    }
  }

  action do_focus(slot: tf::Slot): bool = {
    val r = tf::focus_tab(st, slot)
    all {
      steps < MAX_STEPS,
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Focus(slot),
      result' = Applied(r.ret),
      faulted' = if (r.fault) true else faulted,
      steps' = steps + 1,
    }
  }

  action do_start(slot: tf::Slot): bool = {
    val r = tf::start_load(st, slot)
    all {
      steps < MAX_STEPS,
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Start(slot),
      result' = Applied(r.ret),
      faulted' = if (r.fault) true else faulted,
      steps' = steps + 1,
    }
  }

  action do_complete(c: Completion): bool = {
    val r = tf::complete_load(st, c.slot, c.req, c.version)
    all {
      steps < MAX_STEPS,
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Complete(c),
      result' = Applied(r.ret),
      faulted' = if (r.fault) true else faulted,
      steps' = steps + 1,
    }
  }

  action step = {
    nondet slot = SLOTS.oneOf()
    nondet req = REQUESTS.oneOf()
    nondet version = VERSIONS.oneOf()
    any {
      do_init,
      do_open(slot),
      do_close(slot),
      do_focus(slot),
      do_start(slot),
      do_complete({ slot: slot, req: req, version: version }),
    }
  }

  // ---- independent vocabulary ----

  def tab_in(s: tf::State, slot: tf::Slot): tf::Tab =
    if (slot == tf::Slot_Slot0) s.tab0 else if (slot == tf::Slot_Slot1) s.tab1 else s.tab2

  def is_closed(t: tf::Tab): bool = t.status == tf::Tab_Status_Closed

  def focused_tab_open(s: tf::State): bool = and {
    s.active == tf::Active_Tab_Slot0 implies not(is_closed(s.tab0)),
    s.active == tf::Active_Tab_Slot1 implies not(is_closed(s.tab1)),
    s.active == tf::Active_Tab_Slot2 implies not(is_closed(s.tab2)),
  }

  // A completion is current exactly when its tab is still waiting for this very request.
  def is_stale(s: tf::State, c: Completion): bool = {
    val t = tab_in(s, c.slot)
    t.status != tf::Tab_Status_Loading or t.pending_epoch != c.req
  }

  // ---- independent properties ----

  val no_overflow = not(faulted)

  val focus_valid = focused_tab_open(st)

  val closed_tab_never_focused = and {
    is_closed(st.tab0) implies st.active != tf::Active_Tab_Slot0,
    is_closed(st.tab1) implies st.active != tf::Active_Tab_Slot1,
    is_closed(st.tab2) implies st.active != tf::Active_Tab_Slot2,
  }

  val focus_total =
    (not(is_closed(st.tab0)) or not(is_closed(st.tab1)) or not(is_closed(st.tab2))) implies st.active != tf::Active_Tab_None

  val stale_completion_ignored = match last {
    | Complete(c) =>
      if (is_stale(prev, c))
        st == prev and result == Applied(false)
      else
        and {
          result == Applied(true),
          tab_in(st, c.slot).status == tf::Tab_Status_Ready,
          tab_in(st, c.slot).epoch == c.req,
          tab_in(st, c.slot).doc_version == c.version,
          st.active == prev.active,
          st.next_epoch == prev.next_epoch,
        }
    | _ => true
  }

  val epoch_monotone = match last {
    | Init => st.next_epoch == 1
    | _ => st.next_epoch >= prev.next_epoch
  }

  def pending_ok(s: tf::State, t: tf::Tab): bool =
    t.status == tf::Tab_Status_Loading implies (t.pending_epoch >= 1 and t.pending_epoch < s.next_epoch)

  def distinct_pending(a: tf::Tab, b: tf::Tab): bool =
    (a.status == tf::Tab_Status_Loading and b.status == tf::Tab_Status_Loading) implies a.pending_epoch != b.pending_epoch

  val epochs_fresh = and {
    pending_ok(st, st.tab0), pending_ok(st, st.tab1), pending_ok(st, st.tab2),
    distinct_pending(st.tab0, st.tab1), distinct_pending(st.tab0, st.tab2), distinct_pending(st.tab1, st.tab2),
  }

  val closed_is_blank = and {
    is_closed(st.tab0) implies st.tab0 == BLANK,
    is_closed(st.tab1) implies st.tab1 == BLANK,
    is_closed(st.tab2) implies st.tab2 == BLANK,
  }

  def tab_in_range(t: tf::Tab): bool =
    t.epoch >= 0 and t.epoch <= 4294967295 and
    t.pending_epoch >= 0 and t.pending_epoch <= 4294967295 and
    t.doc_version >= 0 and t.doc_version <= 4294967295

  val state_in_range =
    tab_in_range(st.tab0) and tab_in_range(st.tab1) and tab_in_range(st.tab2) and
    st.next_epoch >= 0 and st.next_epoch <= 4294967295

  // Reachability witnesses (deliberately violated): a ready tab, a stale completion
  // that was dropped, and a closed focused tab's successor focus. `quint run` must
  // find a counterexample for each of them.
  val never_ready = and {
    st.tab0.status != tf::Tab_Status_Ready,
    st.tab1.status != tf::Tab_Status_Ready,
    st.tab2.status != tf::Tab_Status_Ready,
  }
  val never_stale_dropped = match last {
    | Complete(c) => not(is_stale(prev, c) and tab_in(prev, c.slot).status == tf::Tab_Status_Loading)
    | _ => true
  }
  val never_refocused = match last {
    | Close(_) => not(prev.active != tf::Active_Tab_None and st.active != tf::Active_Tab_None and st.active != prev.active)
    | _ => true
  }

  val safe = and {
    no_overflow,
    focus_valid,
    closed_tab_never_focused,
    focus_total,
    stale_completion_ignored,
    epoch_monotone,
    epochs_fresh,
    closed_is_blank,
    state_in_range,
  }
}

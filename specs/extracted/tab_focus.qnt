// raven-ir extract-quint (raven-ir/1 quint)
// GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-quint`.
// source: examples/tab_focus
// source-file: tab_focus.odin sha256=43fc7468e28533219955f43f3f6e32e088630875813131b38dca33730acc83ee
// overflow-default: wrap
// body-sha256: b22c6e8dcae2410f2216409e1d75e07c72b55c8c8399bd9e0553af9c2977f154
module tab_focus {
  // ---- fixed-width integer primitives (Quint `int` is unbounded) ----
  pure def in_u32(x: int): bool = x >= 0 and x <= 4294967295
  pure def enum_value_Slot(x: Slot): int = match x { | Slot_Slot0 => 0 | Slot_Slot1 => 1 | Slot_Slot2 => 2 }
  
  // tab_focus.odin:18:1
  type Tab_Status = Tab_Status_Closed | Tab_Status_Loading | Tab_Status_Ready
  // tab_focus.odin:24:1
  type Active_Tab = Active_Tab_None | Active_Tab_Slot0 | Active_Tab_Slot1 | Active_Tab_Slot2
  // tab_focus.odin:31:1
  type Slot = Slot_Slot0 | Slot_Slot1 | Slot_Slot2
  // tab_focus.odin:37:1
  type Tab = { status: Tab_Status, epoch: int, pending_epoch: int, doc_version: int }
  // tab_focus.odin:44:1
  type State = { tab0: Tab, tab1: Tab, tab2: Tab, active: Active_Tab, next_epoch: int }
  
  // tab_focus.odin:54:1
  pure def tab_of(s: State, slot: Slot): { ret: Tab, fault: bool } = {
    val f0 = { done: false, fault: false, ret: { status: Tab_Status_Closed, epoch: 0, pending_epoch: 0, doc_version: 0 } }
    val t1 = enum_value_Slot(slot)
    val f2 = if (t1 == 0) {
      val f3 = { ...f0, ret: s.tab0, done: true }
      f3
    } else if (t1 == 1) {
      val f4 = { ...f0, ret: s.tab1, done: true }
      f4
    } else if (t1 == 2) {
      val f5 = { ...f0, ret: s.tab2, done: true }
      f5
    } else {
      f0
    }
    val f6 = if (f2.done) f2 else {
      val f7 = { ...f2, ret: { status: Tab_Status_Closed, epoch: 0, pending_epoch: 0, doc_version: 0 }, done: true }
      f7
    }
    { ret: f6.ret, fault: f6.fault }
  }
  
  // tab_focus.odin:66:1
  pure def active_of(slot: Slot): { ret: Active_Tab, fault: bool } = {
    val f0 = { done: false, fault: false, ret: Active_Tab_None }
    val t1 = enum_value_Slot(slot)
    val f2 = if (t1 == 0) {
      val f3 = { ...f0, ret: Active_Tab_Slot0, done: true }
      f3
    } else if (t1 == 1) {
      val f4 = { ...f0, ret: Active_Tab_Slot1, done: true }
      f4
    } else if (t1 == 2) {
      val f5 = { ...f0, ret: Active_Tab_Slot2, done: true }
      f5
    } else {
      f0
    }
    val f6 = if (f2.done) f2 else {
      val f7 = { ...f2, ret: Active_Tab_None, done: true }
      f7
    }
    { ret: f6.ret, fault: f6.fault }
  }
  
  // tab_focus.odin:78:1
  pure def is_open(t: Tab): { ret: bool, fault: bool } = {
    val f0 = { done: false, fault: false, ret: false }
    val f1 = { ...f0, ret: (t.status != Tab_Status_Closed), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // tab_focus.odin:83:1
  pure def first_open(s: State): { ret: Active_Tab, fault: bool } = {
    val f0 = { done: false, fault: false, ret: Active_Tab_None }
    val t1 = is_open(s.tab0)
    val f2 = if (t1.fault) { ...f0, done: true, fault: true } else if (t1.ret) {
      val f3 = { ...f0, ret: Active_Tab_Slot0, done: true }
      f3
    } else {
      f0
    }
    val f4 = if (f2.done) f2 else {
      val t5 = is_open(s.tab1)
      val f6 = if (t5.fault) { ...f2, done: true, fault: true } else if (t5.ret) {
        val f7 = { ...f2, ret: Active_Tab_Slot1, done: true }
        f7
      } else {
        f2
      }
      f6
    }
    val f8 = if (f4.done) f4 else {
      val t9 = is_open(s.tab2)
      val f10 = if (t9.fault) { ...f4, done: true, fault: true } else if (t9.ret) {
        val f11 = { ...f4, ret: Active_Tab_Slot2, done: true }
        f11
      } else {
        f4
      }
      f10
    }
    val f12 = if (f8.done) f8 else {
      val f13 = { ...f8, ret: Active_Tab_None, done: true }
      f13
    }
    { ret: f12.ret, fault: f12.fault }
  }
  
  // tab_focus.odin:97:1
  pure def is_current(t: Tab, req_epoch: int): { ret: bool, fault: bool } = {
    val f0 = { done: false, fault: false, ret: false }
    val f1 = { ...f0, ret: ((t.status == Tab_Status_Loading) and (t.pending_epoch == req_epoch)), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // tab_focus.odin:103:1
  pure def init(state_in: State): { st: State, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false }
    val f1 = { ...f0, st: { tab0: { status: Tab_Status_Closed, epoch: 0, pending_epoch: 0, doc_version: 0 }, tab1: { status: Tab_Status_Closed, epoch: 0, pending_epoch: 0, doc_version: 0 }, tab2: { status: Tab_Status_Closed, epoch: 0, pending_epoch: 0, doc_version: 0 }, active: Active_Tab_None, next_epoch: 1 } }
    { st: if (f1.fault) state_in else f1.st, fault: f1.fault }
  }
  
  // tab_focus.odin:107:1
  pure def put_tab(state_in: State, slot: Slot, t: Tab): { st: State, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false }
    val t1 = enum_value_Slot(slot)
    val f2 = if (t1 == 0) {
      val f3 = { ...f0, st: { ...f0.st, tab0: t } }
      f3
    } else if (t1 == 1) {
      val f4 = { ...f0, st: { ...f0.st, tab1: t } }
      f4
    } else if (t1 == 2) {
      val f5 = { ...f0, st: { ...f0.st, tab2: t } }
      f5
    } else {
      f0
    }
    { st: if (f2.fault) state_in else f2.st, fault: f2.fault }
  }
  
  // tab_focus.odin:120:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def fresh_epoch(state_in: State): { st: State, ret: int, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: 0, l0_e: 0 }
    val f1 = { ...f0, l0_e: f0.st.next_epoch }
    val t2 = (f1.st.next_epoch + 1)
    val e3 = not(in_u32(t2))
    val f4 = if (e3) { ...f1, done: true, fault: true } else { ...f1, st: { ...f1.st, next_epoch: t2 } }
    val f5 = if (f4.done) f4 else {
      val f6 = { ...f4, ret: f4.l0_e, done: true }
      f6
    }
    { st: if (f5.fault) state_in else f5.st, ret: f5.ret, fault: f5.fault }
  }
  
  // tab_focus.odin:128:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def open_tab(state_in: State, slot: Slot): { st: State, ret: bool, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: false, l1_cur: { status: Tab_Status_Closed, epoch: 0, pending_epoch: 0, doc_version: 0 }, l2_e: 0 }
    val t1 = tab_of(f0.st, slot)
    val f2 = if (t1.fault) { ...f0, done: true, fault: true } else { ...f0, l1_cur: t1.ret }
    val f3 = if (f2.done) f2 else {
      val t4 = is_open(f2.l1_cur)
      val f5 = if (t4.fault) { ...f2, done: true, fault: true } else if (t4.ret) {
        val f6 = { ...f2, ret: false, done: true }
        f6
      } else {
        f2
      }
      f5
    }
    val f7 = if (f3.done) f3 else {
      val t8 = fresh_epoch(f3.st)
      val f9 = if (t8.fault) { ...f3, done: true, fault: true } else { ...f3, st: t8.st, l2_e: t8.ret }
      f9
    }
    val f10 = if (f7.done) f7 else {
      val t11 = put_tab(f7.st, slot, { status: Tab_Status_Loading, epoch: 0, pending_epoch: f7.l2_e, doc_version: 0 })
      val f12 = if (t11.fault) { ...f7, done: true, fault: true } else { ...f7, st: t11.st }
      f12
    }
    val f13 = if (f10.done) f10 else {
      val t14 = active_of(slot)
      val f15 = if (t14.fault) { ...f10, done: true, fault: true } else { ...f10, st: { ...f10.st, active: t14.ret } }
      f15
    }
    val f16 = if (f13.done) f13 else {
      val f17 = { ...f13, ret: true, done: true }
      f17
    }
    { st: if (f16.fault) state_in else f16.st, ret: f16.ret, fault: f16.fault }
  }
  
  // tab_focus.odin:141:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def close_tab(state_in: State, slot: Slot): { st: State, ret: bool, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: false, l1_cur: { status: Tab_Status_Closed, epoch: 0, pending_epoch: 0, doc_version: 0 }, l2_rest: { tab0: { status: Tab_Status_Closed, epoch: 0, pending_epoch: 0, doc_version: 0 }, tab1: { status: Tab_Status_Closed, epoch: 0, pending_epoch: 0, doc_version: 0 }, tab2: { status: Tab_Status_Closed, epoch: 0, pending_epoch: 0, doc_version: 0 }, active: Active_Tab_None, next_epoch: 0 } }
    val t1 = tab_of(f0.st, slot)
    val f2 = if (t1.fault) { ...f0, done: true, fault: true } else { ...f0, l1_cur: t1.ret }
    val f3 = if (f2.done) f2 else {
      val t4 = is_open(f2.l1_cur)
      val f5 = if (t4.fault) { ...f2, done: true, fault: true } else if (not(t4.ret)) {
        val f6 = { ...f2, ret: false, done: true }
        f6
      } else {
        f2
      }
      f5
    }
    val f7 = if (f3.done) f3 else {
      val t8 = put_tab(f3.st, slot, { status: Tab_Status_Closed, epoch: 0, pending_epoch: 0, doc_version: 0 })
      val f9 = if (t8.fault) { ...f3, done: true, fault: true } else { ...f3, st: t8.st }
      f9
    }
    val f10 = if (f7.done) f7 else {
      val t11 = active_of(slot)
      val f12 = if (t11.fault) { ...f7, done: true, fault: true } else if ((f7.st.active == t11.ret)) {
        val f13 = { ...f7, l2_rest: f7.st }
        val t14 = first_open(f13.l2_rest)
        val f15 = if (t14.fault) { ...f13, done: true, fault: true } else { ...f13, st: { ...f13.st, active: t14.ret } }
        f15
      } else {
        f7
      }
      f12
    }
    val f16 = if (f10.done) f10 else {
      val f17 = { ...f10, ret: true, done: true }
      f17
    }
    { st: if (f16.fault) state_in else f16.st, ret: f16.ret, fault: f16.fault }
  }
  
  // tab_focus.odin:155:1
  pure def focus_tab(state_in: State, slot: Slot): { st: State, ret: bool, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: false, l1_cur: { status: Tab_Status_Closed, epoch: 0, pending_epoch: 0, doc_version: 0 } }
    val t1 = tab_of(f0.st, slot)
    val f2 = if (t1.fault) { ...f0, done: true, fault: true } else { ...f0, l1_cur: t1.ret }
    val f3 = if (f2.done) f2 else {
      val t4 = is_open(f2.l1_cur)
      val f5 = if (t4.fault) { ...f2, done: true, fault: true } else if (not(t4.ret)) {
        val f6 = { ...f2, ret: false, done: true }
        f6
      } else {
        f2
      }
      f5
    }
    val f7 = if (f3.done) f3 else {
      val t8 = active_of(slot)
      val f9 = if (t8.fault) { ...f3, done: true, fault: true } else { ...f3, st: { ...f3.st, active: t8.ret } }
      f9
    }
    val f10 = if (f7.done) f7 else {
      val f11 = { ...f7, ret: true, done: true }
      f11
    }
    { st: if (f10.fault) state_in else f10.st, ret: f10.ret, fault: f10.fault }
  }
  
  // tab_focus.odin:166:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def start_load(state_in: State, slot: Slot): { st: State, ret: bool, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: false, l1_cur: { status: Tab_Status_Closed, epoch: 0, pending_epoch: 0, doc_version: 0 }, l2_e: 0 }
    val t1 = tab_of(f0.st, slot)
    val f2 = if (t1.fault) { ...f0, done: true, fault: true } else { ...f0, l1_cur: t1.ret }
    val f3 = if (f2.done) f2 else {
      val t4 = is_open(f2.l1_cur)
      val f5 = if (t4.fault) { ...f2, done: true, fault: true } else if (not(t4.ret)) {
        val f6 = { ...f2, ret: false, done: true }
        f6
      } else {
        f2
      }
      f5
    }
    val f7 = if (f3.done) f3 else {
      val t8 = fresh_epoch(f3.st)
      val f9 = if (t8.fault) { ...f3, done: true, fault: true } else { ...f3, st: t8.st, l2_e: t8.ret }
      f9
    }
    val f10 = if (f7.done) f7 else {
      val f11 = { ...f7, l1_cur: { ...f7.l1_cur, status: Tab_Status_Loading } }
      f11
    }
    val f12 = if (f10.done) f10 else {
      val f13 = { ...f10, l1_cur: { ...f10.l1_cur, pending_epoch: f10.l2_e } }
      f13
    }
    val f14 = if (f12.done) f12 else {
      val t15 = put_tab(f12.st, slot, f12.l1_cur)
      val f16 = if (t15.fault) { ...f12, done: true, fault: true } else { ...f12, st: t15.st }
      f16
    }
    val f17 = if (f14.done) f14 else {
      val f18 = { ...f14, ret: true, done: true }
      f18
    }
    { st: if (f17.fault) state_in else f17.st, ret: f17.ret, fault: f17.fault }
  }
  
  // tab_focus.odin:181:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def complete_load(state_in: State, slot: Slot, req_epoch: int, doc_version: int): { st: State, ret: bool, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: false, l3_cur: { status: Tab_Status_Closed, epoch: 0, pending_epoch: 0, doc_version: 0 } }
    val t1 = tab_of(f0.st, slot)
    val f2 = if (t1.fault) { ...f0, done: true, fault: true } else { ...f0, l3_cur: t1.ret }
    val f3 = if (f2.done) f2 else {
      val t4 = is_current(f2.l3_cur, req_epoch)
      val f5 = if (t4.fault) { ...f2, done: true, fault: true } else if (not(t4.ret)) {
        val f6 = { ...f2, ret: false, done: true }
        f6
      } else {
        f2
      }
      f5
    }
    val f7 = if (f3.done) f3 else {
      val f8 = { ...f3, l3_cur: { ...f3.l3_cur, status: Tab_Status_Ready } }
      f8
    }
    val f9 = if (f7.done) f7 else {
      val f10 = { ...f7, l3_cur: { ...f7.l3_cur, epoch: req_epoch } }
      f10
    }
    val f11 = if (f9.done) f9 else {
      val f12 = { ...f9, l3_cur: { ...f9.l3_cur, doc_version: doc_version } }
      f12
    }
    val f13 = if (f11.done) f11 else {
      val t14 = put_tab(f11.st, slot, f11.l3_cur)
      val f15 = if (t14.fault) { ...f11, done: true, fault: true } else { ...f11, st: t14.st }
      f15
    }
    val f16 = if (f13.done) f13 else {
      val f17 = { ...f13, ret: true, done: true }
      f17
    }
    { st: if (f16.fault) state_in else f16.st, ret: f16.ret, fault: f16.fault }
  }
  
}

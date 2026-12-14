// raven-ir extract-quint (raven-ir/1 quint)
// GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-quint`.
// source: examples/gate_controller
// source-file: gate_controller.odin sha256=5f625660c6f2db54859d513c2459a73a06809cdc3e0565a9a862735ad96b4488
// overflow-default: wrap
// body-sha256: 38f83d40da2d1d6214137e5fbe98e46757c30d5d559f10c7d35e78c0a218ee07
module gate_controller {
  // ---- fixed-width integer primitives (Quint `int` is unbounded) ----
  pure def wrap_modulo(x: int, modulus: int): int = if (x % modulus < 0) x % modulus + modulus else x % modulus
  pure def in_i32(x: int): bool = x >= (-2147483648) and x <= 2147483647
  pure def wrap_i32(x: int): int = if (wrap_modulo(x, 4294967296) >= 2147483648) wrap_modulo(x, 4294967296) - 4294967296 else wrap_modulo(x, 4294967296)
  pure def in_u8(x: int): bool = x >= 0 and x <= 255
  pure def in_u32(x: int): bool = x >= 0 and x <= 4294967295
  pure def min_int(a: int, b: int): int = if (a < b) a else b
  pure def enum_value_Mode(x: Mode): int = match x { | Mode_Closed => 0 | Mode_Arming => 1 | Mode_Open => 2 | Mode_Fault => 3 }
  pure def enum_value_Event(x: Event): int = match x { | Event_Tick => 0 | Event_Request_Open => 1 | Event_Request_Close => 2 | Event_Reset => 3 }
  
  // gate_controller.odin:18:1
  type Mode = Mode_Closed | Mode_Arming | Mode_Open | Mode_Fault
  // gate_controller.odin:25:1
  type Event = Event_Tick | Event_Request_Open | Event_Request_Close | Event_Reset
  // gate_controller.odin:36:1
  type State = { mode: Mode, pressure: int, threshold: int, arm_ticks: int, faults: int }
  pure val ARM_TICKS = 3
  pure val SENSOR_FAULT = 65000
  pure val MAX_FAULTS = 4294967295
  
  // gate_controller.odin:46:1
  pure def safe_to_open(pressure: int, threshold: int): { ret: bool, fault: bool } = {
    val f0 = { done: false, fault: false, ret: false }
    val f1 = { ...f0, ret: (pressure <= threshold), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // gate_controller.odin:52:1
  pure def headroom(pressure: int, threshold: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val t2 = (threshold - pressure)
    val f1 = { ...f0, ret: wrap_i32(t2), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // gate_controller.odin:58:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def headroom_checked(pressure: int, threshold: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val t2 = (threshold - pressure)
    val e3 = not(in_i32(t2))
    val f1 = if (e3) { ...f0, done: true, fault: true } else { ...f0, ret: t2, done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // gate_controller.odin:63:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def next_arm_ticks(ticks: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val t2 = (ticks + 1)
    val e3 = not(in_u8(t2))
    val f1 = if (e3) { ...f0, done: true, fault: true } else { ...f0, ret: min_int(t2, ARM_TICKS), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // gate_controller.odin:68:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def saturating_incr(n: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val f1 = if ((n == MAX_FAULTS)) {
      val f2 = { ...f0, ret: n, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val t5 = (n + 1)
      val e6 = not(in_u32(t5))
      val f4 = if (e6) { ...f1, done: true, fault: true } else { ...f1, ret: t5, done: true }
      f4
    }
    { ret: f3.ret, fault: f3.fault }
  }
  
  // gate_controller.odin:77:1
  pure def init(state_in: State, threshold: int): { st: State, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false }
    val f1 = { ...f0, st: { mode: Mode_Closed, pressure: 0, threshold: threshold, arm_ticks: 0, faults: 0 } }
    { st: if (f1.fault) state_in else f1.st, fault: f1.fault }
  }
  
  // gate_controller.odin:82:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def enter_fault(state_in: State): { st: State, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false }
    val f1 = { ...f0, st: { ...f0.st, mode: Mode_Fault } }
    val f2 = { ...f1, st: { ...f1.st, arm_ticks: 0 } }
    val t3 = saturating_incr(f2.st.faults)
    val f4 = if (t3.fault) { ...f2, done: true, fault: true } else { ...f2, st: { ...f2.st, faults: t3.ret } }
    { st: if (f4.fault) state_in else f4.st, fault: f4.fault }
  }
  
  // gate_controller.odin:91:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def sense(state_in: State, pressure: int): { st: State, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false }
    val f1 = { ...f0, st: { ...f0.st, pressure: pressure } }
    val f2 = if ((f1.st.mode == Mode_Fault)) {
      val f3 = { ...f1, done: true }
      f3
    } else {
      f1
    }
    val f4 = if (f2.done) f2 else {
      val f5 = if ((pressure >= SENSOR_FAULT)) {
        val t6 = enter_fault(f2.st)
        val f7 = if (t6.fault) { ...f2, done: true, fault: true } else { ...f2, st: t6.st }
        val f8 = if (f7.done) f7 else {
          val f9 = { ...f7, done: true }
          f9
        }
        f8
      } else {
        f2
      }
      f5
    }
    val f10 = if (f4.done) f4 else {
      val t11 = safe_to_open(pressure, f4.st.threshold)
      val e12 = ((f4.st.mode == Mode_Open) and t11.fault)
      val f13 = if (e12) { ...f4, done: true, fault: true } else if (((f4.st.mode == Mode_Open) and not(t11.ret))) {
        val t14 = enter_fault(f4.st)
        val f15 = if (t14.fault) { ...f4, done: true, fault: true } else { ...f4, st: t14.st }
        f15
      } else {
        f4
      }
      f13
    }
    { st: if (f10.fault) state_in else f10.st, fault: f10.fault }
  }
  
  // gate_controller.odin:107:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def step(state_in: State, ev: Event): { st: State, ret: bool, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: false }
    val t1 = enum_value_Mode(f0.st.mode)
    val f2 = if (t1 == 3) {
      val f3 = if ((ev == Event_Reset)) {
        val f4 = { ...f0, st: { ...f0.st, mode: Mode_Closed } }
        val f5 = { ...f4, st: { ...f4.st, arm_ticks: 0 } }
        val f6 = { ...f5, ret: true, done: true }
        f6
      } else {
        f0
      }
      val f7 = if (f3.done) f3 else {
        val f8 = { ...f3, ret: false, done: true }
        f8
      }
      f7
    } else if (t1 == 0) {
      val f9 = if ((ev == Event_Request_Open)) {
        val f10 = { ...f0, st: { ...f0.st, mode: Mode_Arming } }
        val f11 = { ...f10, st: { ...f10.st, arm_ticks: 0 } }
        val f12 = { ...f11, ret: true, done: true }
        f12
      } else {
        f0
      }
      val f13 = if (f9.done) f9 else {
        val f14 = { ...f9, ret: false, done: true }
        f14
      }
      f13
    } else if (t1 == 1) {
      val t15 = enum_value_Event(ev)
      val f16 = if (t15 == 0) {
        val t17 = next_arm_ticks(f0.st.arm_ticks)
        val f18 = if (t17.fault) { ...f0, done: true, fault: true } else { ...f0, st: { ...f0.st, arm_ticks: t17.ret } }
        val f19 = if (f18.done) f18 else {
          val t20 = safe_to_open(f18.st.pressure, f18.st.threshold)
          val e21 = ((f18.st.arm_ticks >= ARM_TICKS) and t20.fault)
          val f22 = if (e21) { ...f18, done: true, fault: true } else if (((f18.st.arm_ticks >= ARM_TICKS) and t20.ret)) {
            val f23 = { ...f18, st: { ...f18.st, mode: Mode_Open } }
            f23
          } else {
            f18
          }
          f22
        }
        val f24 = if (f19.done) f19 else {
          val f25 = { ...f19, ret: true, done: true }
          f25
        }
        f24
      } else if (t15 == 2) {
        val f26 = { ...f0, st: { ...f0.st, mode: Mode_Closed } }
        val f27 = { ...f26, st: { ...f26.st, arm_ticks: 0 } }
        val f28 = { ...f27, ret: true, done: true }
        f28
      } else if (t15 == 1 or t15 == 3) {
        val f29 = { ...f0, ret: false, done: true }
        f29
      } else {
        f0
      }
      f16
    } else if (t1 == 2) {
      val t30 = enum_value_Event(ev)
      val f31 = if (t30 == 2) {
        val f32 = { ...f0, st: { ...f0.st, mode: Mode_Closed } }
        val f33 = { ...f32, st: { ...f32.st, arm_ticks: 0 } }
        val f34 = { ...f33, ret: true, done: true }
        f34
      } else if (t30 == 0 or t30 == 1 or t30 == 3) {
        val f35 = { ...f0, ret: false, done: true }
        f35
      } else {
        f0
      }
      f31
    } else {
      f0
    }
    val f36 = if (f2.done) f2 else {
      val f37 = { ...f2, ret: false, done: true }
      f37
    }
    { st: if (f36.fault) state_in else f36.st, ret: f36.ret, fault: f36.fault }
  }
  
  // gate_controller.odin:153:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def update(state_in: State, ev: Event, pressure: int): { st: State, ret: bool, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: false, l2__ret: false }
    val t1 = sense(f0.st, pressure)
    val f2 = if (t1.fault) { ...f0, done: true, fault: true } else { ...f0, st: t1.st }
    val f3 = if (f2.done) f2 else {
      val t4 = step(f2.st, ev)
      val f5 = if (t4.fault) { ...f2, done: true, fault: true } else { ...f2, st: t4.st, l2__ret: t4.ret }
      f5
    }
    val f6 = if (f3.done) f3 else {
      val f7 = { ...f3, ret: f3.l2__ret, done: true }
      f7
    }
    { st: if (f6.fault) state_in else f6.st, ret: f6.ret, fault: f6.fault }
  }
  
  // gate_controller.odin:160:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def margin(state_in: State): { st: State, ret: int, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: 0 }
    val t2 = headroom_checked(f0.st.pressure, f0.st.threshold)
    val f1 = if (t2.fault) { ...f0, done: true, fault: true } else { ...f0, ret: t2.ret, done: true }
    { st: if (f1.fault) state_in else f1.st, ret: f1.ret, fault: f1.fault }
  }
  
}

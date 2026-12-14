// raven-ir extract-quint (raven-ir/1 quint)
// GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-quint`.
// source: examples/lamp_timer
// source-file: lamp_timer.odin sha256=05df962ed9120e9219d91eb86d50b48ab605819e05cab9c182a12d00d77c540d
// overflow-default: wrap
// body-sha256: 8220a2dcbfc4321a1841bc6a521797490e0e85e0b5303fe7b4c858741e414cc2
module lamp_timer {
  // ---- fixed-width integer primitives (Quint `int` is unbounded) ----
  pure def in_u8(x: int): bool = x >= 0 and x <= 255
  pure def enum_value_Mode(x: Mode): int = match x { | Mode_Off => 0 | Mode_On => 1 | Mode_Cooling => 2 }
  
  // lamp_timer.odin:15:1
  type Mode = Mode_Off | Mode_On | Mode_Cooling
  // lamp_timer.odin:21:1
  type Button = Button_Press | Button_Tick
  // lamp_timer.odin:30:1
  type State = { mode: Mode, left: int, uses: int }
  pure val LIGHT_TICKS = 3
  pure val COOL_TICKS = 2
  pure val MAX_USES = 5
  
  // lamp_timer.odin:36:1
  pure def init(state_in: State): { st: State, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false }
    val f1 = { ...f0, st: { mode: Mode_Off, left: 0, uses: 0 } }
    { st: if (f1.fault) state_in else f1.st, fault: f1.fault }
  }
  
  // lamp_timer.odin:42:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def step(state_in: State, ev: Button): { st: State, ret: bool, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: false }
    val t1 = enum_value_Mode(f0.st.mode)
    val f2 = if (t1 == 0) {
      val f3 = if ((ev == Button_Press)) {
        val f4 = { ...f0, st: { ...f0.st, mode: Mode_On } }
        val f5 = { ...f4, st: { ...f4.st, left: LIGHT_TICKS } }
        val f6 = if ((f5.st.uses < MAX_USES)) {
          val t7 = (f5.st.uses + 1)
          val e8 = not(in_u8(t7))
          val f9 = if (e8) { ...f5, done: true, fault: true } else { ...f5, st: { ...f5.st, uses: t7 } }
          f9
        } else {
          f5
        }
        val f10 = if (f6.done) f6 else {
          val f11 = { ...f6, ret: true, done: true }
          f11
        }
        f10
      } else {
        f0
      }
      val f12 = if (f3.done) f3 else {
        val f13 = { ...f3, ret: false, done: true }
        f13
      }
      f12
    } else if (t1 == 1) {
      val f14 = if ((ev == Button_Tick)) {
        val t15 = (f0.st.left - 1)
        val e16 = not(in_u8(t15))
        val f17 = if (e16) { ...f0, done: true, fault: true } else { ...f0, st: { ...f0.st, left: t15 } }
        val f18 = if (f17.done) f17 else {
          val f19 = if ((f17.st.left == 0)) {
            val f20 = { ...f17, st: { ...f17.st, mode: Mode_Cooling } }
            val f21 = { ...f20, st: { ...f20.st, left: COOL_TICKS } }
            f21
          } else {
            f17
          }
          f19
        }
        val f22 = if (f18.done) f18 else {
          val f23 = { ...f18, ret: true, done: true }
          f23
        }
        f22
      } else {
        f0
      }
      val f24 = if (f14.done) f14 else {
        val f25 = { ...f14, ret: false, done: true }
        f25
      }
      f24
    } else if (t1 == 2) {
      val f26 = if ((ev == Button_Tick)) {
        val t27 = (f0.st.left - 1)
        val e28 = not(in_u8(t27))
        val f29 = if (e28) { ...f0, done: true, fault: true } else { ...f0, st: { ...f0.st, left: t27 } }
        val f30 = if (f29.done) f29 else {
          val f31 = if ((f29.st.left == 0)) {
            val f32 = { ...f29, st: { ...f29.st, mode: Mode_Off } }
            f32
          } else {
            f29
          }
          f31
        }
        val f33 = if (f30.done) f30 else {
          val f34 = { ...f30, ret: true, done: true }
          f34
        }
        f33
      } else {
        f0
      }
      val f35 = if (f26.done) f26 else {
        val f36 = { ...f26, ret: false, done: true }
        f36
      }
      f35
    } else {
      f0
    }
    val f37 = if (f2.done) f2 else {
      val f38 = { ...f2, ret: false, done: true }
      f38
    }
    { st: if (f37.fault) state_in else f37.st, ret: f37.ret, fault: f37.fault }
  }
  
}

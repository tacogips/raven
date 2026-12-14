// Independent properties of the lamp timer. The transitions are extracted from
// examples/lamp_timer/lamp_timer.odin (specs/extracted/lamp_timer.qnt); only the
// choice of inputs and the properties are written here.
//
// Every integer of the extraction is below 2^31, so TLC can check it exhaustively:
//
//   quint verify specs/lamp_timer_spec.qnt --main lamp_timer_spec --backend tlc --invariant safe
module lamp_timer_spec {
  import lamp_timer as lt from "./extracted/lamp_timer"

  type Action =
    | Init
    | Step(lt::Button)

  val ZERO_STATE: lt::State = { mode: lt::Mode_Off, left: 0, uses: 0 }

  var st: lt::State
  var last: Action
  var faulted: bool

  action init = {
    val r = lt::init(ZERO_STATE)
    all {
      st' = r.st,
      last' = Init,
      faulted' = r.fault,
    }
  }

  action step = {
    nondet ev = Set(lt::Button_Press, lt::Button_Tick).oneOf()
    val r = lt::step(st, ev)
    all {
      st' = if (r.fault) st else r.st,
      last' = Step(ev),
      faulted' = if (r.fault) true else faulted,
    }
  }

  // no checked operation underflows or overflows
  val no_fault = not(faulted)
  // a lit lamp always has time left, and only a lit or cooling lamp counts down
  val on_has_time = st.mode == lt::Mode_On implies (st.left >= 1 and st.left <= 3)
  val cooling_has_time = st.mode == lt::Mode_Cooling implies (st.left >= 1 and st.left <= 2)
  val off_is_idle = st.mode == lt::Mode_Off implies st.left == 0
  // the use counter saturates
  val uses_bounded = st.uses >= 0 and st.uses <= 5

  val safe = and {
    no_fault,
    on_has_time,
    cooling_has_time,
    off_is_idle,
    uses_bounded,
  }
}

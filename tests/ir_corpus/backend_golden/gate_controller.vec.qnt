// raven-ir quint-vectors: expected values computed by the IR reference evaluator
// seed 7, 12 vectors per procedure
module gate_controller_vectors {
  import gate_controller.* from "./gate_controller"
  // safe_to_open: vectors 0..7
  run vec_safe_to_open_0 = { assert(
    safe_to_open(0, (-2147483647)) == { ret: false, fault: false }
    and safe_to_open(1, (-1)) == { ret: false, fault: false }
    and safe_to_open(2, 0) == { ret: false, fault: false }
    and safe_to_open(3, 1) == { ret: false, fault: false }
    and safe_to_open(32767, 2) == { ret: false, fault: false }
    and safe_to_open(65534, 3) == { ret: false, fault: false }
    and safe_to_open(65535, 1073741823) == { ret: true, fault: false }
    and safe_to_open(100, 2147483646) == { ret: true, fault: false }
  ) }
  // safe_to_open: vectors 8..11
  run vec_safe_to_open_1 = { assert(
    safe_to_open(255, 2147483647) == { ret: true, fault: false }
    and safe_to_open(256, 100) == { ret: false, fault: false }
    and safe_to_open(0, 255) == { ret: true, fault: false }
    and safe_to_open(1, 256) == { ret: true, fault: false }
  ) }
  // headroom: vectors 0..7
  run vec_headroom_0 = { assert(
    headroom(0, (-2147483647)) == { ret: (-2147483647), fault: false }
    and headroom(1, (-1)) == { ret: (-2), fault: false }
    and headroom(2, 0) == { ret: (-2), fault: false }
    and headroom(3, 1) == { ret: (-2), fault: false }
    and headroom(32767, 2) == { ret: (-32765), fault: false }
    and headroom(65534, 3) == { ret: (-65531), fault: false }
    and headroom(65535, 1073741823) == { ret: 1073676288, fault: false }
    and headroom(100, 2147483646) == { ret: 2147483546, fault: false }
  ) }
  // headroom: vectors 8..11
  run vec_headroom_1 = { assert(
    headroom(255, 2147483647) == { ret: 2147483392, fault: false }
    and headroom(256, 100) == { ret: (-156), fault: false }
    and headroom(0, 255) == { ret: 255, fault: false }
    and headroom(1, 256) == { ret: 255, fault: false }
  ) }
  // headroom_checked: vectors 0..7
  run vec_headroom_checked_0 = { assert(
    headroom_checked(0, (-2147483647)) == { ret: (-2147483647), fault: false }
    and headroom_checked(1, (-1)) == { ret: (-2), fault: false }
    and headroom_checked(2, 0) == { ret: (-2), fault: false }
    and headroom_checked(3, 1) == { ret: (-2), fault: false }
    and headroom_checked(32767, 2) == { ret: (-32765), fault: false }
    and headroom_checked(65534, 3) == { ret: (-65531), fault: false }
    and headroom_checked(65535, 1073741823) == { ret: 1073676288, fault: false }
    and headroom_checked(100, 2147483646) == { ret: 2147483546, fault: false }
  ) }
  // headroom_checked: vectors 8..11
  run vec_headroom_checked_1 = { assert(
    headroom_checked(255, 2147483647) == { ret: 2147483392, fault: false }
    and headroom_checked(256, 100) == { ret: (-156), fault: false }
    and headroom_checked(0, 255) == { ret: 255, fault: false }
    and headroom_checked(1, 256) == { ret: 255, fault: false }
  ) }
  // next_arm_ticks: vectors 0..7
  run vec_next_arm_ticks_0 = { assert(
    next_arm_ticks(0) == { ret: 1, fault: false }
    and next_arm_ticks(1) == { ret: 2, fault: false }
    and next_arm_ticks(2) == { ret: 3, fault: false }
    and next_arm_ticks(3) == { ret: 3, fault: false }
    and next_arm_ticks(127) == { ret: 3, fault: false }
    and next_arm_ticks(254) == { ret: 3, fault: false }
    and next_arm_ticks(255).fault == true
    and next_arm_ticks(100) == { ret: 3, fault: false }
  ) }
  // next_arm_ticks: vectors 8..11
  run vec_next_arm_ticks_1 = { assert(
    next_arm_ticks(0) == { ret: 1, fault: false }
    and next_arm_ticks(1) == { ret: 2, fault: false }
    and next_arm_ticks(2) == { ret: 3, fault: false }
    and next_arm_ticks(3) == { ret: 3, fault: false }
  ) }
  // saturating_incr: vectors 0..7
  run vec_saturating_incr_0 = { assert(
    saturating_incr(0) == { ret: 1, fault: false }
    and saturating_incr(1) == { ret: 2, fault: false }
    and saturating_incr(2) == { ret: 3, fault: false }
    and saturating_incr(3) == { ret: 4, fault: false }
    and saturating_incr(2147483647) == { ret: 2147483648, fault: false }
    and saturating_incr(4294967294) == { ret: 4294967295, fault: false }
    and saturating_incr(4294967295) == { ret: 4294967295, fault: false }
    and saturating_incr(100) == { ret: 101, fault: false }
  ) }
  // saturating_incr: vectors 8..11
  run vec_saturating_incr_1 = { assert(
    saturating_incr(255) == { ret: 256, fault: false }
    and saturating_incr(256) == { ret: 257, fault: false }
    and saturating_incr(65535) == { ret: 65536, fault: false }
    and saturating_incr(65536) == { ret: 65537, fault: false }
  ) }
  // init: vectors 0..7
  run vec_init_0 = { assert(
    init({ mode: Mode_Open, pressure: 1, threshold: 0, arm_ticks: 1, faults: 255 }, (-2147483648)) == { st: { mode: Mode_Closed, pressure: 0, threshold: (-2147483648), arm_ticks: 0, faults: 0 }, fault: false }
    and init({ mode: Mode_Arming, pressure: 2, threshold: 1, arm_ticks: 2, faults: 256 }, (-2147483647)) == { st: { mode: Mode_Closed, pressure: 0, threshold: (-2147483647), arm_ticks: 0, faults: 0 }, fault: false }
    and init({ mode: Mode_Closed, pressure: 3, threshold: 2, arm_ticks: 3, faults: 65535 }, (-1)) == { st: { mode: Mode_Closed, pressure: 0, threshold: (-1), arm_ticks: 0, faults: 0 }, fault: false }
    and init({ mode: Mode_Arming, pressure: 32767, threshold: 3, arm_ticks: 127, faults: 65536 }, 0) == { st: { mode: Mode_Closed, pressure: 0, threshold: 0, arm_ticks: 0, faults: 0 }, fault: false }
    and init({ mode: Mode_Arming, pressure: 65534, threshold: 1073741823, arm_ticks: 254, faults: 0 }, 1) == { st: { mode: Mode_Closed, pressure: 0, threshold: 1, arm_ticks: 0, faults: 0 }, fault: false }
    and init({ mode: Mode_Open, pressure: 65535, threshold: 2147483646, arm_ticks: 255, faults: 1 }, 2) == { st: { mode: Mode_Closed, pressure: 0, threshold: 2, arm_ticks: 0, faults: 0 }, fault: false }
    and init({ mode: Mode_Closed, pressure: 100, threshold: 2147483647, arm_ticks: 100, faults: 2 }, 3) == { st: { mode: Mode_Closed, pressure: 0, threshold: 3, arm_ticks: 0, faults: 0 }, fault: false }
    and init({ mode: Mode_Closed, pressure: 255, threshold: 100, arm_ticks: 0, faults: 3 }, 1073741823) == { st: { mode: Mode_Closed, pressure: 0, threshold: 1073741823, arm_ticks: 0, faults: 0 }, fault: false }
  ) }
  // init: vectors 8..11
  run vec_init_1 = { assert(
    init({ mode: Mode_Open, pressure: 256, threshold: 255, arm_ticks: 1, faults: 2147483647 }, 2147483646) == { st: { mode: Mode_Closed, pressure: 0, threshold: 2147483646, arm_ticks: 0, faults: 0 }, fault: false }
    and init({ mode: Mode_Open, pressure: 0, threshold: 256, arm_ticks: 2, faults: 4294967294 }, 2147483647) == { st: { mode: Mode_Closed, pressure: 0, threshold: 2147483647, arm_ticks: 0, faults: 0 }, fault: false }
    and init({ mode: Mode_Fault, pressure: 1, threshold: 65535, arm_ticks: 3, faults: 4294967295 }, 100) == { st: { mode: Mode_Closed, pressure: 0, threshold: 100, arm_ticks: 0, faults: 0 }, fault: false }
    and init({ mode: Mode_Arming, pressure: 2, threshold: 65536, arm_ticks: 127, faults: 100 }, 255) == { st: { mode: Mode_Closed, pressure: 0, threshold: 255, arm_ticks: 0, faults: 0 }, fault: false }
  ) }
  // enter_fault: vectors 0..7
  run vec_enter_fault_0 = { assert(
    enter_fault({ mode: Mode_Closed, pressure: 1, threshold: 0, arm_ticks: 1, faults: 255 }) == { st: { mode: Mode_Fault, pressure: 1, threshold: 0, arm_ticks: 0, faults: 256 }, fault: false }
    and enter_fault({ mode: Mode_Open, pressure: 2, threshold: 1, arm_ticks: 2, faults: 256 }) == { st: { mode: Mode_Fault, pressure: 2, threshold: 1, arm_ticks: 0, faults: 257 }, fault: false }
    and enter_fault({ mode: Mode_Open, pressure: 3, threshold: 2, arm_ticks: 3, faults: 65535 }) == { st: { mode: Mode_Fault, pressure: 3, threshold: 2, arm_ticks: 0, faults: 65536 }, fault: false }
    and enter_fault({ mode: Mode_Closed, pressure: 32767, threshold: 3, arm_ticks: 127, faults: 65536 }) == { st: { mode: Mode_Fault, pressure: 32767, threshold: 3, arm_ticks: 0, faults: 65537 }, fault: false }
    and enter_fault({ mode: Mode_Closed, pressure: 65534, threshold: 1073741823, arm_ticks: 254, faults: 0 }) == { st: { mode: Mode_Fault, pressure: 65534, threshold: 1073741823, arm_ticks: 0, faults: 1 }, fault: false }
    and enter_fault({ mode: Mode_Fault, pressure: 65535, threshold: 2147483646, arm_ticks: 255, faults: 1 }) == { st: { mode: Mode_Fault, pressure: 65535, threshold: 2147483646, arm_ticks: 0, faults: 2 }, fault: false }
    and enter_fault({ mode: Mode_Fault, pressure: 100, threshold: 2147483647, arm_ticks: 100, faults: 2 }) == { st: { mode: Mode_Fault, pressure: 100, threshold: 2147483647, arm_ticks: 0, faults: 3 }, fault: false }
    and enter_fault({ mode: Mode_Closed, pressure: 255, threshold: 100, arm_ticks: 0, faults: 3 }) == { st: { mode: Mode_Fault, pressure: 255, threshold: 100, arm_ticks: 0, faults: 4 }, fault: false }
  ) }
  // enter_fault: vectors 8..11
  run vec_enter_fault_1 = { assert(
    enter_fault({ mode: Mode_Arming, pressure: 256, threshold: 255, arm_ticks: 1, faults: 2147483647 }) == { st: { mode: Mode_Fault, pressure: 256, threshold: 255, arm_ticks: 0, faults: 2147483648 }, fault: false }
    and enter_fault({ mode: Mode_Open, pressure: 0, threshold: 256, arm_ticks: 2, faults: 4294967294 }) == { st: { mode: Mode_Fault, pressure: 0, threshold: 256, arm_ticks: 0, faults: 4294967295 }, fault: false }
    and enter_fault({ mode: Mode_Fault, pressure: 1, threshold: 65535, arm_ticks: 3, faults: 4294967295 }) == { st: { mode: Mode_Fault, pressure: 1, threshold: 65535, arm_ticks: 0, faults: 4294967295 }, fault: false }
    and enter_fault({ mode: Mode_Arming, pressure: 2, threshold: 65536, arm_ticks: 127, faults: 100 }) == { st: { mode: Mode_Fault, pressure: 2, threshold: 65536, arm_ticks: 0, faults: 101 }, fault: false }
  ) }
  // sense: vectors 0..7
  run vec_sense_0 = { assert(
    sense({ mode: Mode_Closed, pressure: 1, threshold: 0, arm_ticks: 1, faults: 255 }, 0) == { st: { mode: Mode_Closed, pressure: 0, threshold: 0, arm_ticks: 1, faults: 255 }, fault: false }
    and sense({ mode: Mode_Open, pressure: 2, threshold: 1, arm_ticks: 2, faults: 256 }, 1) == { st: { mode: Mode_Open, pressure: 1, threshold: 1, arm_ticks: 2, faults: 256 }, fault: false }
    and sense({ mode: Mode_Fault, pressure: 3, threshold: 2, arm_ticks: 3, faults: 65535 }, 2) == { st: { mode: Mode_Fault, pressure: 2, threshold: 2, arm_ticks: 3, faults: 65535 }, fault: false }
    and sense({ mode: Mode_Closed, pressure: 32767, threshold: 3, arm_ticks: 127, faults: 65536 }, 3) == { st: { mode: Mode_Closed, pressure: 3, threshold: 3, arm_ticks: 127, faults: 65536 }, fault: false }
    and sense({ mode: Mode_Closed, pressure: 65534, threshold: 1073741823, arm_ticks: 254, faults: 0 }, 32767) == { st: { mode: Mode_Closed, pressure: 32767, threshold: 1073741823, arm_ticks: 254, faults: 0 }, fault: false }
    and sense({ mode: Mode_Fault, pressure: 65535, threshold: 2147483646, arm_ticks: 255, faults: 1 }, 65534) == { st: { mode: Mode_Fault, pressure: 65534, threshold: 2147483646, arm_ticks: 255, faults: 1 }, fault: false }
    and sense({ mode: Mode_Closed, pressure: 100, threshold: 2147483647, arm_ticks: 100, faults: 2 }, 65535) == { st: { mode: Mode_Fault, pressure: 65535, threshold: 2147483647, arm_ticks: 0, faults: 3 }, fault: false }
    and sense({ mode: Mode_Arming, pressure: 255, threshold: 100, arm_ticks: 0, faults: 3 }, 100) == { st: { mode: Mode_Arming, pressure: 100, threshold: 100, arm_ticks: 0, faults: 3 }, fault: false }
  ) }
  // sense: vectors 8..11
  run vec_sense_1 = { assert(
    sense({ mode: Mode_Arming, pressure: 256, threshold: 255, arm_ticks: 1, faults: 2147483647 }, 255) == { st: { mode: Mode_Arming, pressure: 255, threshold: 255, arm_ticks: 1, faults: 2147483647 }, fault: false }
    and sense({ mode: Mode_Arming, pressure: 0, threshold: 256, arm_ticks: 2, faults: 4294967294 }, 256) == { st: { mode: Mode_Arming, pressure: 256, threshold: 256, arm_ticks: 2, faults: 4294967294 }, fault: false }
    and sense({ mode: Mode_Fault, pressure: 1, threshold: 65535, arm_ticks: 3, faults: 4294967295 }, 0) == { st: { mode: Mode_Fault, pressure: 0, threshold: 65535, arm_ticks: 3, faults: 4294967295 }, fault: false }
    and sense({ mode: Mode_Arming, pressure: 2, threshold: 65536, arm_ticks: 127, faults: 100 }, 1) == { st: { mode: Mode_Arming, pressure: 1, threshold: 65536, arm_ticks: 127, faults: 100 }, fault: false }
  ) }
  // step: vectors 0..7
  run vec_step_0 = { assert(
    step({ mode: Mode_Closed, pressure: 1, threshold: 0, arm_ticks: 1, faults: 255 }, Event_Request_Close) == { st: { mode: Mode_Closed, pressure: 1, threshold: 0, arm_ticks: 1, faults: 255 }, ret: false, fault: false }
    and step({ mode: Mode_Fault, pressure: 2, threshold: 1, arm_ticks: 2, faults: 256 }, Event_Reset) == { st: { mode: Mode_Closed, pressure: 2, threshold: 1, arm_ticks: 0, faults: 256 }, ret: true, fault: false }
    and step({ mode: Mode_Fault, pressure: 3, threshold: 2, arm_ticks: 3, faults: 65535 }, Event_Reset) == { st: { mode: Mode_Closed, pressure: 3, threshold: 2, arm_ticks: 0, faults: 65535 }, ret: true, fault: false }
    and step({ mode: Mode_Closed, pressure: 32767, threshold: 3, arm_ticks: 127, faults: 65536 }, Event_Request_Open) == { st: { mode: Mode_Arming, pressure: 32767, threshold: 3, arm_ticks: 0, faults: 65536 }, ret: true, fault: false }
    and step({ mode: Mode_Arming, pressure: 65534, threshold: 1073741823, arm_ticks: 254, faults: 0 }, Event_Request_Close) == { st: { mode: Mode_Closed, pressure: 65534, threshold: 1073741823, arm_ticks: 0, faults: 0 }, ret: true, fault: false }
    and step({ mode: Mode_Fault, pressure: 65535, threshold: 2147483646, arm_ticks: 255, faults: 1 }, Event_Request_Close) == { st: { mode: Mode_Fault, pressure: 65535, threshold: 2147483646, arm_ticks: 255, faults: 1 }, ret: false, fault: false }
    and step({ mode: Mode_Closed, pressure: 100, threshold: 2147483647, arm_ticks: 100, faults: 2 }, Event_Tick) == { st: { mode: Mode_Closed, pressure: 100, threshold: 2147483647, arm_ticks: 100, faults: 2 }, ret: false, fault: false }
    and step({ mode: Mode_Fault, pressure: 255, threshold: 100, arm_ticks: 0, faults: 3 }, Event_Request_Open) == { st: { mode: Mode_Fault, pressure: 255, threshold: 100, arm_ticks: 0, faults: 3 }, ret: false, fault: false }
  ) }
  // step: vectors 8..11
  run vec_step_1 = { assert(
    step({ mode: Mode_Open, pressure: 256, threshold: 255, arm_ticks: 1, faults: 2147483647 }, Event_Request_Close) == { st: { mode: Mode_Closed, pressure: 256, threshold: 255, arm_ticks: 0, faults: 2147483647 }, ret: true, fault: false }
    and step({ mode: Mode_Open, pressure: 0, threshold: 256, arm_ticks: 2, faults: 4294967294 }, Event_Request_Close) == { st: { mode: Mode_Closed, pressure: 0, threshold: 256, arm_ticks: 0, faults: 4294967294 }, ret: true, fault: false }
    and step({ mode: Mode_Fault, pressure: 1, threshold: 65535, arm_ticks: 3, faults: 4294967295 }, Event_Reset) == { st: { mode: Mode_Closed, pressure: 1, threshold: 65535, arm_ticks: 0, faults: 4294967295 }, ret: true, fault: false }
    and step({ mode: Mode_Closed, pressure: 2, threshold: 65536, arm_ticks: 127, faults: 100 }, Event_Request_Open) == { st: { mode: Mode_Arming, pressure: 2, threshold: 65536, arm_ticks: 0, faults: 100 }, ret: true, fault: false }
  ) }
  // update: vectors 0..7
  run vec_update_0 = { assert(
    update({ mode: Mode_Arming, pressure: 1, threshold: 0, arm_ticks: 1, faults: 255 }, Event_Request_Close, 1) == { st: { mode: Mode_Closed, pressure: 1, threshold: 0, arm_ticks: 0, faults: 255 }, ret: true, fault: false }
    and update({ mode: Mode_Arming, pressure: 2, threshold: 1, arm_ticks: 2, faults: 256 }, Event_Reset, 2) == { st: { mode: Mode_Arming, pressure: 2, threshold: 1, arm_ticks: 2, faults: 256 }, ret: false, fault: false }
    and update({ mode: Mode_Fault, pressure: 3, threshold: 2, arm_ticks: 3, faults: 65535 }, Event_Tick, 3) == { st: { mode: Mode_Fault, pressure: 3, threshold: 2, arm_ticks: 3, faults: 65535 }, ret: false, fault: false }
    and update({ mode: Mode_Arming, pressure: 32767, threshold: 3, arm_ticks: 127, faults: 65536 }, Event_Request_Open, 32767) == { st: { mode: Mode_Arming, pressure: 32767, threshold: 3, arm_ticks: 127, faults: 65536 }, ret: false, fault: false }
    and update({ mode: Mode_Arming, pressure: 65534, threshold: 1073741823, arm_ticks: 254, faults: 0 }, Event_Request_Open, 65534) == { st: { mode: Mode_Fault, pressure: 65534, threshold: 1073741823, arm_ticks: 0, faults: 1 }, ret: false, fault: false }
    and update({ mode: Mode_Open, pressure: 65535, threshold: 2147483646, arm_ticks: 255, faults: 1 }, Event_Request_Close, 65535) == { st: { mode: Mode_Fault, pressure: 65535, threshold: 2147483646, arm_ticks: 0, faults: 2 }, ret: false, fault: false }
    and update({ mode: Mode_Fault, pressure: 100, threshold: 2147483647, arm_ticks: 100, faults: 2 }, Event_Tick, 100) == { st: { mode: Mode_Fault, pressure: 100, threshold: 2147483647, arm_ticks: 100, faults: 2 }, ret: false, fault: false }
    and update({ mode: Mode_Arming, pressure: 255, threshold: 100, arm_ticks: 0, faults: 3 }, Event_Tick, 255) == { st: { mode: Mode_Arming, pressure: 255, threshold: 100, arm_ticks: 1, faults: 3 }, ret: true, fault: false }
  ) }
  // update: vectors 8..11
  run vec_update_1 = { assert(
    update({ mode: Mode_Closed, pressure: 256, threshold: 255, arm_ticks: 1, faults: 2147483647 }, Event_Request_Close, 256) == { st: { mode: Mode_Closed, pressure: 256, threshold: 255, arm_ticks: 1, faults: 2147483647 }, ret: false, fault: false }
    and update({ mode: Mode_Arming, pressure: 0, threshold: 256, arm_ticks: 2, faults: 4294967294 }, Event_Request_Open, 0) == { st: { mode: Mode_Arming, pressure: 0, threshold: 256, arm_ticks: 2, faults: 4294967294 }, ret: false, fault: false }
    and update({ mode: Mode_Closed, pressure: 1, threshold: 65535, arm_ticks: 3, faults: 4294967295 }, Event_Tick, 1) == { st: { mode: Mode_Closed, pressure: 1, threshold: 65535, arm_ticks: 3, faults: 4294967295 }, ret: false, fault: false }
    and update({ mode: Mode_Arming, pressure: 2, threshold: 65536, arm_ticks: 127, faults: 100 }, Event_Tick, 2) == { st: { mode: Mode_Open, pressure: 2, threshold: 65536, arm_ticks: 3, faults: 100 }, ret: true, fault: false }
  ) }
  // margin: vectors 0..7
  run vec_margin_0 = { assert(
    margin({ mode: Mode_Open, pressure: 1, threshold: 0, arm_ticks: 1, faults: 255 }) == { st: { mode: Mode_Open, pressure: 1, threshold: 0, arm_ticks: 1, faults: 255 }, ret: (-1), fault: false }
    and margin({ mode: Mode_Open, pressure: 2, threshold: 1, arm_ticks: 2, faults: 256 }) == { st: { mode: Mode_Open, pressure: 2, threshold: 1, arm_ticks: 2, faults: 256 }, ret: (-1), fault: false }
    and margin({ mode: Mode_Closed, pressure: 3, threshold: 2, arm_ticks: 3, faults: 65535 }) == { st: { mode: Mode_Closed, pressure: 3, threshold: 2, arm_ticks: 3, faults: 65535 }, ret: (-1), fault: false }
    and margin({ mode: Mode_Fault, pressure: 32767, threshold: 3, arm_ticks: 127, faults: 65536 }) == { st: { mode: Mode_Fault, pressure: 32767, threshold: 3, arm_ticks: 127, faults: 65536 }, ret: (-32764), fault: false }
    and margin({ mode: Mode_Open, pressure: 65534, threshold: 1073741823, arm_ticks: 254, faults: 0 }) == { st: { mode: Mode_Open, pressure: 65534, threshold: 1073741823, arm_ticks: 254, faults: 0 }, ret: 1073676289, fault: false }
    and margin({ mode: Mode_Open, pressure: 65535, threshold: 2147483646, arm_ticks: 255, faults: 1 }) == { st: { mode: Mode_Open, pressure: 65535, threshold: 2147483646, arm_ticks: 255, faults: 1 }, ret: 2147418111, fault: false }
    and margin({ mode: Mode_Closed, pressure: 100, threshold: 2147483647, arm_ticks: 100, faults: 2 }) == { st: { mode: Mode_Closed, pressure: 100, threshold: 2147483647, arm_ticks: 100, faults: 2 }, ret: 2147483547, fault: false }
    and margin({ mode: Mode_Arming, pressure: 255, threshold: 100, arm_ticks: 0, faults: 3 }) == { st: { mode: Mode_Arming, pressure: 255, threshold: 100, arm_ticks: 0, faults: 3 }, ret: (-155), fault: false }
  ) }
  // margin: vectors 8..11
  run vec_margin_1 = { assert(
    margin({ mode: Mode_Arming, pressure: 256, threshold: 255, arm_ticks: 1, faults: 2147483647 }) == { st: { mode: Mode_Arming, pressure: 256, threshold: 255, arm_ticks: 1, faults: 2147483647 }, ret: (-1), fault: false }
    and margin({ mode: Mode_Open, pressure: 0, threshold: 256, arm_ticks: 2, faults: 4294967294 }) == { st: { mode: Mode_Open, pressure: 0, threshold: 256, arm_ticks: 2, faults: 4294967294 }, ret: 256, fault: false }
    and margin({ mode: Mode_Fault, pressure: 1, threshold: 65535, arm_ticks: 3, faults: 4294967295 }) == { st: { mode: Mode_Fault, pressure: 1, threshold: 65535, arm_ticks: 3, faults: 4294967295 }, ret: 65534, fault: false }
    and margin({ mode: Mode_Closed, pressure: 2, threshold: 65536, arm_ticks: 127, faults: 100 }) == { st: { mode: Mode_Closed, pressure: 2, threshold: 65536, arm_ticks: 127, faults: 100 }, ret: 65534, fault: false }
  ) }
  // 132 vectors, 1 expected faults
}

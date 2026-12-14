// raven-ir quint-vectors: expected values computed by the IR reference evaluator
// seed 7, 12 vectors per procedure
module corpus_vectors {
  import corpus.* from "./corpus"
  // width: vectors 0..7
  run vec_width_0 = { assert(
    width({ min: { x: (-1), y: 2147483647 }, max: { x: 2147483647, y: (-2147483647) }, filled: false }) == { ret: (-2147483648), fault: false }
    and width({ min: { x: 0, y: 100 }, max: { x: 100, y: (-1) }, filled: false }) == { ret: 100, fault: false }
    and width({ min: { x: 1, y: 255 }, max: { x: 255, y: 0 }, filled: true }) == { ret: 254, fault: false }
    and width({ min: { x: 2, y: 256 }, max: { x: 256, y: 1 }, filled: true }) == { ret: 254, fault: false }
    and width({ min: { x: 3, y: 65535 }, max: { x: 65535, y: 2 }, filled: true }) == { ret: 65532, fault: false }
    and width({ min: { x: 1073741823, y: 65536 }, max: { x: 65536, y: 3 }, filled: true }) == { ret: (-1073676287), fault: false }
    and width({ min: { x: 2147483646, y: (-2147483648) }, max: { x: (-2147483648), y: 1073741823 }, filled: false }) == { ret: 2, fault: false }
    and width({ min: { x: 2147483647, y: (-2147483647) }, max: { x: (-2147483647), y: 2147483646 }, filled: true }) == { ret: 2, fault: false }
  ) }
  // width: vectors 8..11
  run vec_width_1 = { assert(
    width({ min: { x: 100, y: (-1) }, max: { x: (-1), y: 2147483647 }, filled: false }) == { ret: (-101), fault: false }
    and width({ min: { x: 255, y: 0 }, max: { x: 0, y: 100 }, filled: true }) == { ret: (-255), fault: false }
    and width({ min: { x: 256, y: 1 }, max: { x: 1, y: 255 }, filled: false }) == { ret: (-255), fault: false }
    and width({ min: { x: 65535, y: 2 }, max: { x: 2, y: 256 }, filled: true }) == { ret: (-65533), fault: false }
  ) }
  // grow: vectors 0..7
  run vec_grow_0 = { assert(
    grow({ min: { x: (-1), y: 2147483647 }, max: { x: 2147483647, y: (-2147483647) }, filled: false }, (-2147483647)) == { ret: { min: { x: 2147483646, y: 2147483647 }, max: { x: 0, y: (-2147483647) }, filled: false }, fault: false }
    and grow({ min: { x: 0, y: 100 }, max: { x: 100, y: (-1) }, filled: false }, (-1)) == { ret: { min: { x: 1, y: 100 }, max: { x: 99, y: (-1) }, filled: false }, fault: false }
    and grow({ min: { x: 1, y: 255 }, max: { x: 255, y: 0 }, filled: true }, 0) == { ret: { min: { x: 1, y: 255 }, max: { x: 255, y: 0 }, filled: true }, fault: false }
    and grow({ min: { x: 2, y: 256 }, max: { x: 256, y: 1 }, filled: true }, 1) == { ret: { min: { x: 1, y: 256 }, max: { x: 257, y: 1 }, filled: true }, fault: false }
    and grow({ min: { x: 3, y: 65535 }, max: { x: 65535, y: 2 }, filled: true }, 2) == { ret: { min: { x: 1, y: 65535 }, max: { x: 65537, y: 2 }, filled: true }, fault: false }
    and grow({ min: { x: 1073741823, y: 65536 }, max: { x: 65536, y: 3 }, filled: true }, 3) == { ret: { min: { x: 1073741820, y: 65536 }, max: { x: 65539, y: 3 }, filled: true }, fault: false }
    and grow({ min: { x: 2147483646, y: (-2147483648) }, max: { x: (-2147483648), y: 1073741823 }, filled: true }, 1073741823) == { ret: { min: { x: 1073741823, y: (-2147483648) }, max: { x: (-1073741825), y: 1073741823 }, filled: true }, fault: false }
    and grow({ min: { x: 2147483647, y: (-2147483647) }, max: { x: (-2147483647), y: 2147483646 }, filled: false }, 2147483646) == { ret: { min: { x: 1, y: (-2147483647) }, max: { x: (-1), y: 2147483646 }, filled: false }, fault: false }
  ) }
  // grow: vectors 8..11
  run vec_grow_1 = { assert(
    grow({ min: { x: 100, y: (-1) }, max: { x: (-1), y: 2147483647 }, filled: false }, 2147483647) == { ret: { min: { x: (-2147483547), y: (-1) }, max: { x: 2147483646, y: 2147483647 }, filled: false }, fault: false }
    and grow({ min: { x: 255, y: 0 }, max: { x: 0, y: 100 }, filled: true }, 100) == { ret: { min: { x: 155, y: 0 }, max: { x: 100, y: 100 }, filled: true }, fault: false }
    and grow({ min: { x: 256, y: 1 }, max: { x: 1, y: 255 }, filled: true }, 255) == { ret: { min: { x: 1, y: 1 }, max: { x: 256, y: 255 }, filled: true }, fault: false }
    and grow({ min: { x: 65535, y: 2 }, max: { x: 2, y: 256 }, filled: false }, 256) == { ret: { min: { x: 65279, y: 2 }, max: { x: 258, y: 256 }, filled: false }, fault: false }
  ) }
  // unit: vectors 0..7
  run vec_unit_0 = { assert(
    unit == { ret: { min: { x: 0, y: 0 }, max: { x: 1, y: 1 }, filled: true }, fault: false }
    and unit == { ret: { min: { x: 0, y: 0 }, max: { x: 1, y: 1 }, filled: true }, fault: false }
    and unit == { ret: { min: { x: 0, y: 0 }, max: { x: 1, y: 1 }, filled: true }, fault: false }
    and unit == { ret: { min: { x: 0, y: 0 }, max: { x: 1, y: 1 }, filled: true }, fault: false }
    and unit == { ret: { min: { x: 0, y: 0 }, max: { x: 1, y: 1 }, filled: true }, fault: false }
    and unit == { ret: { min: { x: 0, y: 0 }, max: { x: 1, y: 1 }, filled: true }, fault: false }
    and unit == { ret: { min: { x: 0, y: 0 }, max: { x: 1, y: 1 }, filled: true }, fault: false }
    and unit == { ret: { min: { x: 0, y: 0 }, max: { x: 1, y: 1 }, filled: true }, fault: false }
  ) }
  // unit: vectors 8..11
  run vec_unit_1 = { assert(
    unit == { ret: { min: { x: 0, y: 0 }, max: { x: 1, y: 1 }, filled: true }, fault: false }
    and unit == { ret: { min: { x: 0, y: 0 }, max: { x: 1, y: 1 }, filled: true }, fault: false }
    and unit == { ret: { min: { x: 0, y: 0 }, max: { x: 1, y: 1 }, filled: true }, fault: false }
    and unit == { ret: { min: { x: 0, y: 0 }, max: { x: 1, y: 1 }, filled: true }, fault: false }
  ) }
  // origin_rect: vectors 0..7
  run vec_origin_rect_0 = { assert(
    origin_rect == { ret: { min: { x: 0, y: 0 }, max: { x: 0, y: 0 }, filled: false }, fault: false }
    and origin_rect == { ret: { min: { x: 0, y: 0 }, max: { x: 0, y: 0 }, filled: false }, fault: false }
    and origin_rect == { ret: { min: { x: 0, y: 0 }, max: { x: 0, y: 0 }, filled: false }, fault: false }
    and origin_rect == { ret: { min: { x: 0, y: 0 }, max: { x: 0, y: 0 }, filled: false }, fault: false }
    and origin_rect == { ret: { min: { x: 0, y: 0 }, max: { x: 0, y: 0 }, filled: false }, fault: false }
    and origin_rect == { ret: { min: { x: 0, y: 0 }, max: { x: 0, y: 0 }, filled: false }, fault: false }
    and origin_rect == { ret: { min: { x: 0, y: 0 }, max: { x: 0, y: 0 }, filled: false }, fault: false }
    and origin_rect == { ret: { min: { x: 0, y: 0 }, max: { x: 0, y: 0 }, filled: false }, fault: false }
  ) }
  // origin_rect: vectors 8..11
  run vec_origin_rect_1 = { assert(
    origin_rect == { ret: { min: { x: 0, y: 0 }, max: { x: 0, y: 0 }, filled: false }, fault: false }
    and origin_rect == { ret: { min: { x: 0, y: 0 }, max: { x: 0, y: 0 }, filled: false }, fault: false }
    and origin_rect == { ret: { min: { x: 0, y: 0 }, max: { x: 0, y: 0 }, filled: false }, fault: false }
    and origin_rect == { ret: { min: { x: 0, y: 0 }, max: { x: 0, y: 0 }, filled: false }, fault: false }
  ) }
  // area: vectors 0..7
  run vec_area_0 = { assert(
    area({ min: { x: (-1), y: 2147483647 }, max: { x: 2147483647, y: (-2147483647) }, filled: false }) == { ret: (-4294967296), fault: false }
    and area({ min: { x: 0, y: 100 }, max: { x: 100, y: (-1) }, filled: false }) == { ret: (-10100), fault: false }
    and area({ min: { x: 1, y: 255 }, max: { x: 255, y: 0 }, filled: true }) == { ret: (-64770), fault: false }
    and area({ min: { x: 2, y: 256 }, max: { x: 256, y: 1 }, filled: true }) == { ret: (-64770), fault: false }
    and area({ min: { x: 3, y: 65535 }, max: { x: 65535, y: 2 }, filled: true }) == { ret: (-4294508556), fault: false }
    and area({ min: { x: 1073741823, y: 65536 }, max: { x: 65536, y: 3 }, filled: true }) == { ret: 70361228115971, fault: false }
    and area({ min: { x: 2147483646, y: (-2147483648) }, max: { x: (-2147483648), y: 1073741823 }, filled: true }) == { ret: (-2147483650), fault: false }
    and area({ min: { x: 2147483647, y: (-2147483647) }, max: { x: (-2147483647), y: 2147483646 }, filled: false }) == { ret: (-6), fault: false }
  ) }
  // area: vectors 8..11
  run vec_area_1 = { assert(
    area({ min: { x: 100, y: (-1) }, max: { x: (-1), y: 2147483647 }, filled: false }) == { ret: 216895848448, fault: false }
    and area({ min: { x: 255, y: 0 }, max: { x: 0, y: 100 }, filled: true }) == { ret: (-25500), fault: false }
    and area({ min: { x: 256, y: 1 }, max: { x: 1, y: 255 }, filled: true }) == { ret: (-64770), fault: false }
    and area({ min: { x: 65535, y: 2 }, max: { x: 2, y: 256 }, filled: false }) == { ret: (-16645382), fault: false }
  ) }
  // swap_axes: vectors 0..7
  run vec_swap_axes_0 = { assert(
    swap_axes({ x: (-2147483647), y: 2147483646 }) == { ret: { x: 2147483646, y: (-2147483647) }, fault: false }
    and swap_axes({ x: (-1), y: 2147483647 }) == { ret: { x: 2147483647, y: (-1) }, fault: false }
    and swap_axes({ x: 0, y: 100 }) == { ret: { x: 100, y: 0 }, fault: false }
    and swap_axes({ x: 1, y: 255 }) == { ret: { x: 255, y: 1 }, fault: false }
    and swap_axes({ x: 2, y: 256 }) == { ret: { x: 256, y: 2 }, fault: false }
    and swap_axes({ x: 3, y: 65535 }) == { ret: { x: 65535, y: 3 }, fault: false }
    and swap_axes({ x: 1073741823, y: 65536 }) == { ret: { x: 65536, y: 1073741823 }, fault: false }
    and swap_axes({ x: 2147483646, y: (-2147483648) }) == { ret: { x: (-2147483648), y: 2147483646 }, fault: false }
  ) }
  // swap_axes: vectors 8..11
  run vec_swap_axes_1 = { assert(
    swap_axes({ x: 2147483647, y: (-2147483647) }) == { ret: { x: (-2147483647), y: 2147483647 }, fault: false }
    and swap_axes({ x: 100, y: (-1) }) == { ret: { x: (-1), y: 100 }, fault: false }
    and swap_axes({ x: 255, y: 0 }) == { ret: { x: 0, y: 255 }, fault: false }
    and swap_axes({ x: 256, y: 1 }) == { ret: { x: 1, y: 256 }, fault: false }
  ) }
  // 72 vectors, 0 expected faults
}

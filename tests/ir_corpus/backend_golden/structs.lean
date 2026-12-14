-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: tests/ir_corpus/valid/structs.odin
-- source-file: structs.odin sha256=533b0e51d1eb51536e0969f423ff19cebae86762be1e14608e99ec448f228b3e
-- overflow-default: wrap
-- body-sha256: 7336f0e7890568b1f9a2221ff47956ec443dbbedc7511291bc94a585b7ff1b34
set_option linter.unusedVariables false
namespace Corpus

def raven_ofint_i64 (i : Int) : Int64 := Int64.ofInt i

-- structs.odin:5:1
structure Vec where
  x : Int32
  y : Int32
  deriving Repr, DecidableEq, Inhabited

-- structs.odin:10:1
structure Rect where
  min : Vec
  max : Vec
  filled : Bool
  deriving Repr, DecidableEq, Inhabited

-- structs.odin:16:1
def width (r : Rect) : Int32 := Id.run do
  return (r.max.x - r.min.x)

-- structs.odin:20:1
def grow (r : Rect) (u_by : Int32) : Rect := Id.run do
  let mut out : Rect := r
  out := { out with min := { out.min with x := (out.min.x - u_by) } }
  out := { out with max := { out.max with x := (out.max.x + u_by) } }
  return out

-- structs.odin:27:1
def unit : Rect := Id.run do
  return ({ min := ({ x := (0 : Int32), y := (0 : Int32) } : Vec), max := ({ x := (1 : Int32), y := (1 : Int32) } : Vec), filled := true } : Rect)

-- structs.odin:31:1
def origin_rect : Rect := Id.run do
  return ({ min := ({ x := (0 : Int32), y := (0 : Int32) } : Vec), max := ({ x := (0 : Int32), y := (0 : Int32) } : Vec), filled := false } : Rect)

-- structs.odin:35:1
def area (r : Rect) : Int64 := Id.run do
  return ((raven_ofint_i64 (_root_.Corpus.width r).toInt) * (raven_ofint_i64 (r.max.y - r.min.y).toInt))

-- structs.odin:39:1
def swap_axes (v : Vec) : Vec := Id.run do
  let mut t : Vec := v
  t := { t with x := v.y }
  t := { t with y := v.x }
  return t

end Corpus

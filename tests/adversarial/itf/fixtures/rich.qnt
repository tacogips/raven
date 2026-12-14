// Schema fixture for the adversarial codegen checks. It is only typechecked;
// the traces are hand-written. It combines constructs the two example models
// do not: tuples, lists, nested maps, int-keyed maps, sets of tuples, sets of
// records, sum payloads that are aliases / named records / tuples / lists,
// a sum nested in a sum, and narrow integer overrides.
module rich {
  type Id = int
  type Point = { x: int, y: int }
  type Shape =
    | Dot
    | Circle({ center: Point, radius: int })
    | Poly(List[Point])
    | Tagged((str, int))
    | Wrapped(Point)
  type Cmd =
    | Start
    | Draw(Shape)
    | Move((int, int))

  var small: int
  var id: Id
  var pts: Set[Point]
  var grid: int -> Set[(int, str)]
  var nested: str -> (str -> List[int])
  var pair: (bool, { a: int, b: str })
  var shapes: List[Shape]
  var last: Cmd

  action init = all {
    small' = 0,
    id' = 0,
    pts' = Set(),
    grid' = Map(),
    nested' = Map(),
    pair' = (false, { a: 0, b: "" }),
    shapes' = List(),
    last' = Start,
  }

  action step = all {
    small' = small,
    id' = id,
    pts' = pts,
    grid' = grid,
    nested' = nested,
    pair' = pair,
    shapes' = shapes,
    last' = Move((1, 2)),
  }
}

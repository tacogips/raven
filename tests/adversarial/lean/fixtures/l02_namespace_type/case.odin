package gate

// The default Lean namespace of package `gate` is `Gate`. The struct `Gate`
// becomes `Gate.Gate`, so inside the namespace the qualified call `Gate.level g`
// names the projection `Gate.Gate.level`, not the procedure `Gate.level`.

Gate :: struct {
    level: i32,
    limit: i32,
}

level :: proc(g: Gate) -> i32 {
    return g.level + 1000
}

limit :: proc(g: Gate) -> i32 {
    return g.limit * 2
}

use_level :: proc(g: Gate) -> i32 {
    return level(g)
}

use_limit :: proc(g: Gate) -> i32 {
    return limit(g) + level(g)
}

// control: no field of that name
other :: proc(g: Gate) -> i32 {
    return g.level - 1
}

use_other :: proc(g: Gate) -> i32 {
    return other(g)
}

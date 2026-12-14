package fx

import "core:fmt"

n :: proc(m: mode) -> string {
    return m == .on ? "T_mode_on" : "T_mode_off"
}

main :: proc() {
    for m in ([]mode{.off, .on}) {
        p := flip(pair{m, 255})
        fmt.printf("flip({{ first: %s, second: 255 }})\t{{ fault: false, ret: {{ first: %s, second: %d }} }}\n", n(m), n(p.first), p.second)
        s := pair{m, 4}
        r := toggle(&s)
        fmt.printf("toggle({{ first: %s, second: 4 }})\t{{ fault: false, ret: %s, st: {{ first: %s, second: %d }} }}\n", n(m), n(r), n(s.first), s.second)
    }
}

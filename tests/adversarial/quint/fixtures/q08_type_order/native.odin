package fx

import "core:fmt"

main :: proc() {
    o := make_outer()
    // a procedure without parameters is extracted as a `pure val`
    fmt.printf("make_outer\t{{ fault: false, ret: {{ inner: {{ only: %d }}, kind: Kind_Pos }} }}\n", o.inner.only)
    fmt.printf("sign(make_outer.ret)\t{{ fault: false, ret: %d }}\n", sign(o))
    fmt.printf("sign({{ inner: {{ only: -5 }}, kind: Kind_Neg }})\t{{ fault: false, ret: %d }}\n", sign(Outer{inner = {only = -5}, kind = .Neg}))
    fmt.printf("later(32767)\t{{ fault: false, ret: {{ only: %d }} }}\n", later(32767).only)
}

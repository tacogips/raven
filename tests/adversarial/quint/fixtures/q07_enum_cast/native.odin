package fx

import "core:fmt"

main :: proc() {
    names := [?]string{"Mode_Closed", "Mode_Open", "Mode_Fault"}
    for x in u8(0) ..< 3 {
        fmt.printf("from_int(%d)\t{{ fault: false, ret: %s }}\n", x, names[u8(from_int(x))])
    }
    fmt.printf("round_trip(Mode_Closed)\t{{ fault: false, ret: %d }}\n", round_trip(.Closed))
    fmt.printf("round_trip(Mode_Fault)\t{{ fault: false, ret: %d }}\n", round_trip(.Fault))
    fmt.printf("no_member()\t{{ fault: false, ret: %d }}\n", no_member())
}

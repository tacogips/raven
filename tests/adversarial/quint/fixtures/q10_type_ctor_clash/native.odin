package fx

import "core:fmt"

main :: proc() {
    fmt.printf("tint(Color_Red, {{ shade: 9 }})\t{{ fault: false, ret: %d }}\n", tint(.Red, Color_Red{9}))
    fmt.printf("tint(Color_Green, {{ shade: 9 }})\t{{ fault: false, ret: %d }}\n", tint(.Green, Color_Red{9}))
}

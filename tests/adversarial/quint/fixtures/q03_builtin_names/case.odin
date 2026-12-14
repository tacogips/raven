package fx

// Odin names that are Quint builtin operators but are missing from the
// extractor's RESERVED list, as procedures, parameters and constants.
// Quint refuses to redefine a builtin (QNT101).
eq :: proc(a, b: i32) -> bool {
    return a == b
}

item :: proc(a: i32) -> i32 {
    return a + 1
}

field :: proc(a: i32) -> i32 {
    return a + 2
}

isFinite :: proc(a: i32) -> bool {
    return a < 100
}

params :: proc(igt: i32, allLists: i32, fieldNames: i32) -> i32 {
    return igt - allLists * fieldNames + getOnlyElement
}

use_all :: proc(a: i32) -> i32 {
    if eq(a, 1) || isFinite(a) {
        return item(a) + field(a) + params(a, 2, 3)
    }
    return 0
}

// candidates, one constant each; the typecheck log names the real builtins
neq :: 1
getOnlyElement :: 4
allListsUpTo :: 1
setToMap :: 1
iadd :: 1
isub :: 1
iuminus :: 1
imul :: 1
idiv :: 1
imod :: 1
ipow :: 1
ilt :: 1
ilte :: 1
igte :: 1
tuples :: 1
assign :: 1
expect :: 1
actionAll :: 1
actionAny :: 1
variant :: 1
matchVariant :: 1
repeated :: 1
generate :: 1
ite :: 1

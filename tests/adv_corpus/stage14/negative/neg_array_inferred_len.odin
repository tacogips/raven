package neg

Missing_Length :: struct {
    values: [?]u32,
}

f :: proc(a: Missing_Length) -> u32 { return a.values[0] }

// odin-check: fails
// expect: E_ARRAY_LEN 4:13

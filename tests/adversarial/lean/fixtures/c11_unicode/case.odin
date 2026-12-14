package fx

// Positive control: non-ASCII identifiers for a type, a field, procedures,
// parameters and a local.

Maß :: struct {
    größe: i32,
}

fläche :: proc(breite: i32, höhe: i32) -> i32 {
    δ := breite * höhe
    return δ + 1
}

lesen :: proc(m: Maß) -> i32 {
    return m.größe * 2
}

package fx

// Odin identifiers may contain Unicode letters; Quint identifiers may not.
S :: struct {
    größe: i32,
}

fläche :: proc(breite: i32, höhe: i32) -> i32 {
    δ := breite * höhe
    return δ
}

feld :: proc(s: S) -> i32 {
    return s.größe
}

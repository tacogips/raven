package main

Veil_Lock :: distinct int
veil_lock :: proc(path: string, exclusive, create, wait: bool) -> (Veil_Lock, bool) {return -1, false}
veil_unlock :: proc(lock: Veil_Lock) {}

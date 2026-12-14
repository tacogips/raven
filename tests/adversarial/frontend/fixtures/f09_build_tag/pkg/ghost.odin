#+build ignore
package fx

// The Odin compiler never compiles this file; `ghost` does not exist natively.
ghost :: proc() -> u8 {
    return 2
}

package ir

// A failed call with owned memory or cleanup may have already staged effects
// that have no native recovery oracle. Run its checked oracle separately.
@(private)
mem_model_only :: proc(p: ^Proc_Decl, f: Fault) -> bool {
    return f.kind >= .Null_Deref || p.calls_cleanup_effect
}

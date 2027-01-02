package ir

import "core:strings"

Contract_Assumption :: struct {
    span: Source_Span,
    path, procedure: string,
    choice: int, // -1 for an import or a deterministic call
    requires: bool,
}

@(private)
contract_read_stub :: proc(c: ^Ctx, node: ^Package_Node) -> bool {
    pkg := node.contract
    a := c.graph.allocator
    sb := strings.builder_make(a)
    if !contract_write(&sb, "package ", pkg.name, "\n") do return false
    for name in pkg.types {
        if !contract_write(&sb, name, " :: struct { value: u8, ok: bool }\n") do return false
    }
    for p in pkg.procs {
        if !contract_write(&sb, p.name, " :: proc(") do return false
        if p.param != "" && !contract_write(&sb, p.param, ": ", p.param_type) do return false
        if !contract_write(&sb, ") -> ", p.result, " {\n") do return false
        switch p.outcome {
        case .Identity:
            if !contract_write(&sb, "return ", p.param, "\n") do return false
        case .Any_Bool:
            if !contract_write(&sb, "return RvnChoice0\n") do return false
        case .Try_Identity:
            if !contract_write(&sb, "if RvnChoice0 { return ", p.result, "{value = ", p.param, ", ok = true} }\n") ||
               !contract_write(&sb, "return ", p.result, "{value = 0, ok = false}\n") {
                return false
            }
        }
        if !contract_write(&sb, "}\n") do return false
    }
    label, joined := package_join(node.label, "raven_contract.odin", a)
    if !joined || c.m.refused do return false
    input := Source_File{label, strings.to_string(sb)}
    parsed := parse_one(c, input, a)
    if parsed == nil || c.m.refused do return false
    node.name = parsed.pkg_name
    if append_package_file(c, node, parsed, .Public) == nil do return false
    contract_assume(c, package_span(c, label), pkg.path, "", -1, false)
    return !c.m.refused
}

@(private)
contract_assume :: proc(c: ^Ctx, span: Source_Span, path, procedure: string, choice: int, requires: bool) {
    row := Contract_Assumption{span, intern(c, path), intern(c, procedure), choice, requires}
    if n, err := append(&c.m.contract_assumptions, row); err != nil || n != 1 {
        c.m.refused = true
    }
}

@(private = "file")
contract_write :: proc(sb: ^strings.Builder, parts: ..string) -> bool {
    for part in parts {
        if n, err := strings.write_string(sb, part); err != nil || n != len(part) do return false
    }
    return true
}

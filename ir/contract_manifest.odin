package ir

import "core:encoding/json"
import "core:fmt"
import "core:odin/tokenizer"
import "core:os"
import "core:strconv"
import "core:slice"
import "core:strings"

@(private)
CONTRACT_CHOICE_PREFIX :: "RvnChoice"

@(private)
Contract_Outcome :: enum { Identity, Any_Bool, Try_Identity }

@(private)
Contract_Requires :: struct {
    equal: bool,
    value: i128,
}

@(private)
Contract_Proc :: struct {
    name, param, param_type, result: string,
    outcome: Contract_Outcome,
    requires: [dynamic]Contract_Requires,
}

@(private)
Contract_Package :: struct {
    path, name: string,
    types: [dynamic]string,
    procs: []Contract_Proc,
}

@(private)
contract_load_manifest :: proc(c: ^Ctx, cwd, raw: string) -> bool {
    a := c.graph.allocator
    // lifetime: the syntax arena owns the policy and parsed byte buffer.
    dir, base := os.split_path(raw)
    parent, valid := contract_directory(dir, cwd, a)
    if !valid || base == "" do return contract_error(c, "$", "unsafe manifest path")
    path, joined := package_join(parent, base, a)
    if !joined do return false
    info, stat_err := os.lstat(path, a)
    if stat_err != nil || info.type != .Regular || info.size <= 0 || info.size > 65536 {
        return contract_error(c, "$", "manifest must be a nonempty regular file of at most 64 KiB")
    }
    data, alloc_err := make([]byte, int(info.size), a)
    if alloc_err != nil do return false
    // lifetime: this call owns the file handle until explicit close.
    file, open_err := os.open(path)
    if open_err != nil || file == nil do return contract_error(c, "$", "cannot open manifest")
    before, before_err := os.fstat(file, a)
    count, read_err := os.read_full(file, data)
    after, after_err := os.fstat(file, a)
    close_err := os.close(file)
    final, final_err := os.lstat(path, a)
    if before_err != nil || after_err != nil || close_err != nil || final_err != nil ||
       read_err != nil || count != len(data) || !os.same_file(info, before) ||
       !os.same_file(info, after) || !os.same_file(info, final) ||
       before.size != info.size || after.size != info.size || final.size != info.size ||
       before.modification_time != info.modification_time || after.modification_time != info.modification_time ||
       final.modification_time != info.modification_time {
        return contract_error(c, "$", "cannot read or close stable manifest")
    }
    source := string(data)
    if strings.contains(source, "\x00") do return contract_error(c, "$", "invalid JSON byte")
    p := json.make_parser(source, .JSON, true, a)
    value, ok := contract_json(c, &p, "$", 0)
    if !ok do return false
    if p.curr_token.kind != .EOF || p.curr_token.offset != len(source) {
        return contract_error(c, "$", "trailing JSON data")
    }
    if !contract_manifest(c, value) || c.m.refused do return false
    hash_source(c, {"raven:contract-manifest.json", source})
    if c.m.refused do return false
    c.m.contract_manifest_hash = c.m.files[len(c.m.files) - 1].sha256
    return !c.m.refused
}

@(private)
contract_error :: proc(c: ^Ctx, field, message: string) -> bool {
    diag(c, .E_CONTRACT, package_span(c, "raven:contract-manifest.json"), "%s: %s", field, message)
    return false
}

// Use the core JSON lexer and scalar decoder. The object parser checks decoded
// keys before insertion, and applies the depth limit before descending.
@(private = "file")
contract_json :: proc(c: ^Ctx, p: ^json.Parser, field: string, depth: int) -> (json.Value, bool) {
    if depth > 16 do return nil, contract_error(c, field, "JSON depth exceeds 16")
    if p.curr_token_err != nil do return nil, contract_error(c, field, "invalid JSON token")
    a := p.allocator
    #partial switch p.curr_token.kind {
    case .Open_Brace:
        obj := make(json.Object, a)
        json.advance_token(p)
        if json.allow_token(p, .Close_Brace) do return obj, true
        for {
            if p.curr_token.kind != .String do return nil, contract_error(c, field, "expected JSON object key")
            value, key_err := json.parse_value(p)
            key, is_string := value.(json.String)
            if key_err != nil || !is_string || json.expect_token(p, .Colon) != nil {
                return nil, contract_error(c, field, "invalid JSON object key")
            }
            child := fmt.aprintf("%s.%s", field, key, allocator = a)
            if key in obj do return nil, contract_error(c, child, "duplicate JSON key")
            item, ok := contract_json(c, p, child, depth + 1)
            if !ok do return nil, false
            obj[key] = item
            if key not_in obj {
                c.m.refused = true
                return nil, false
            }
            if json.allow_token(p, .Close_Brace) do return obj, true
            if !json.allow_token(p, .Comma) do return nil, contract_error(c, field, "expected comma or closing brace")
        }
    case .Open_Bracket:
        items: json.Array
        items.allocator = a
        json.advance_token(p)
        if json.allow_token(p, .Close_Bracket) do return json.Array(nil), true
        for {
            child := fmt.aprintf("%s[%d]", field, len(items), allocator = a)
            item, ok := contract_json(c, p, child, depth + 1)
            if !ok do return nil, false
            if n, err := append(&items, item); n != 1 || err != nil do return nil, false
            if json.allow_token(p, .Close_Bracket) do return items, true
            if !json.allow_token(p, .Comma) do return nil, contract_error(c, field, "expected comma or closing bracket")
        }
    case .Integer:
        // The only numbers in v1 are small nonnegative integers.
        text := p.curr_token.text
        value, ok := strconv.parse_u64(text)
        if !ok || value > 255 do return nil, contract_error(c, field, "integer must be in 0..255")
        json.advance_token(p)
        return json.Integer(value), true
    case:
        value, err := json.parse_value(p)
        if err != nil do return nil, contract_error(c, field, "invalid JSON value")
        return value, true
    }
}

@(private = "file")
contract_keys :: proc(c: ^Ctx, obj: json.Object, field: string, required, optional: []json.String) -> bool {
    for key in required {
        if key not_in obj {
            return contract_error(c, fmt.tprintf("%s.%s", field, key), "required key")
        }
    }
    for key in obj {
        if !slice.contains(required, key) && !slice.contains(optional, key) {
            return contract_error(c, fmt.tprintf("%s.%s", field, key), "unknown key")
        }
    }
    return true
}

@(private = "file")
contract_name :: proc(name: string) -> bool {
    if name == "" || name == "_" || is_reserved_name(name) || strings.has_prefix(name, "Rvn") do return false
    for b, i in transmute([]byte)name {
        if !(b >= 'a' && b <= 'z' || b >= 'A' && b <= 'Z' || b == '_' ||
             i > 0 && b >= '0' && b <= '9') {
            return false
        }
    }
    t: tokenizer.Tokenizer
    tokenizer.init(&t, name, "")
    return tokenizer.scan(&t).kind == .Ident
}

@(private = "file")
contract_manifest :: proc(c: ^Ctx, value: json.Value) -> bool {
    obj, ok := value.(json.Object)
    if !ok do return contract_error(c, "$", "expected object")
    if !contract_keys(c, obj, "$", {"version", "packages", "choices"}, nil) do return false
    version, ver_ok := obj["version"].(json.Integer)
    if !ver_ok || version != 1 do return contract_error(c, "$.version", "expected integer 1")
    packages, pkgs_ok := obj["packages"].(json.Array)
    if !pkgs_ok || len(packages) == 0 do return contract_error(c, "$.packages", "expected nonempty array")
    choices, choices_ok := obj["choices"].(json.Object)
    if !choices_ok do return contract_error(c, "$.choices", "expected object")
    a := c.graph.allocator
    c.graph.policy.packages = make(map[string]^Contract_Package, a)
    c.graph.policy.choices = make(map[string]int, a)
    for name, count in choices {
        n, int_ok := count.(json.Integer)
        if !contract_name(string(name)) || !int_ok || n < 1 || n > 16 {
            return contract_error(c, fmt.tprintf("$.choices.%s", name), "expected a valid entry and choice count in 1..16")
        }
        c.graph.policy.choices[string(name)] = int(n)
        if string(name) not_in c.graph.policy.choices {
            c.m.refused = true
            return false
        }
    }
    for pk, i in packages {
        if !contract_package(c, pk, fmt.tprintf("$.packages[%d]", i)) do return false
    }
    return true
}

@(private = "file")
contract_package :: proc(c: ^Ctx, value: json.Value, field: string) -> bool {
    obj, ok := value.(json.Object)
    if !ok do return contract_error(c, field, "expected package object")
    if !contract_keys(c, obj, field, {"path", "name", "types", "procs"}, nil) do return false
    path, path_ok := obj["path"].(json.String)
    name, name_ok := obj["name"].(json.String)
    collection, _, valid := contract_path_parts(string(path))
    root, listed := contract_root(c, collection)
    if !path_ok || !valid || !listed || !root.opaque || string(path) in c.graph.policy.packages {
        return contract_error(c, fmt.tprintf("%s.path", field), "expected a unique path in a mapped contract root")
    }
    if !name_ok || !contract_name(string(name)) do return contract_error(c, fmt.tprintf("%s.name", field), "invalid package name")
    types, types_ok := obj["types"].(json.Array)
    procs, procs_ok := obj["procs"].(json.Array)
    if !types_ok do return contract_error(c, fmt.tprintf("%s.types", field), "expected array")
    if !procs_ok || len(procs) == 0 do return contract_error(c, fmt.tprintf("%s.procs", field), "expected nonempty array")
    a := c.graph.allocator
    // lifetime: package and ordered declarations belong to the syntax arena.
    pkg, err := new(Contract_Package, a)
    if err != nil do return false
    pkg.name, pkg.path = string(name), string(path)
    pkg.types.allocator = a
    for typ, i in types {
        at := fmt.tprintf("%s.types[%d]", field, i)
        decl, decl_ok := typ.(json.Object)
        if !decl_ok do return contract_error(c, at, "expected type object")
        if !contract_keys(c, decl, at, {"name", "fields"}, nil) do return false
        id, id_ok := decl["name"].(json.String)
        if !id_ok || !contract_name(string(id)) || slice.contains(pkg.types[:], string(id)) {
            return contract_error(c, fmt.tprintf("%s.name", at), "invalid or duplicate type name")
        }
        fields, fields_ok := decl["fields"].(json.Array)
        if !fields_ok || len(fields) != 2 || !contract_pair(fields[0], "value", "u8") || !contract_pair(fields[1], "ok", "bool") {
            return contract_error(c, fmt.tprintf("%s.fields", at), "expected ordered value:u8 and ok:bool fields")
        }
        if n, append_err := append(&pkg.types, string(id)); n != 1 || append_err != nil do return false
    }
    pkg.procs, err = make([]Contract_Proc, len(procs), a)
    if err != nil do return false
    for proc_value, i in procs {
        at := fmt.tprintf("%s.procs[%d]", field, i)
        if !contract_procedure(c, pkg, &pkg.procs[i], proc_value, at) do return false
        for previous in pkg.procs[:i] {
            if previous.name == pkg.procs[i].name do return contract_error(c, fmt.tprintf("%s.name", at), "duplicate procedure name")
        }
    }
    c.graph.policy.packages[pkg.path] = pkg
    if c.graph.policy.packages[pkg.path] != pkg {
        c.m.refused = true
        return false
    }
    return true
}

@(private = "file")
contract_pair :: proc(value: json.Value, first, second: json.String) -> bool {
    pair, ok := value.(json.Array)
    return ok && len(pair) == 2 && contract_json_string(pair[0], first) && contract_json_string(pair[1], second)
}

@(private = "file")
contract_procedure :: proc(c: ^Ctx, pkg: ^Contract_Package, p: ^Contract_Proc, value: json.Value, field: string) -> bool {
    obj, ok := value.(json.Object)
    if !ok do return contract_error(c, field, "expected procedure object")
    if !contract_keys(c, obj, field, {"name", "params", "returns", "outcome", "reads", "writes"}, {"requires"}) do return false
    name, name_ok := obj["name"].(json.String)
    if !name_ok || !contract_name(string(name)) || slice.contains(pkg.types[:], string(name)) {
        return contract_error(c, fmt.tprintf("%s.name", field), "invalid or duplicate procedure name")
    }
    p.name = string(name)
    for effect in ([2]json.String{"reads", "writes"}) {
        values, arr_ok := obj[effect].(json.Array)
        if !arr_ok || len(values) != 0 do return contract_error(c, fmt.tprintf("%s.%s", field, effect), "only empty effects are supported")
    }
    params, params_ok := obj["params"].(json.Array)
    if !params_ok || len(params) > 1 do return contract_error(c, fmt.tprintf("%s.params", field), "expected zero or one value parameter")
    if len(params) == 1 {
        pair, pair_ok := params[0].(json.Array)
        if !pair_ok || len(pair) != 2 do return contract_error(c, fmt.tprintf("%s.params[0]", field), "expected [name,type]")
        id, id_ok := pair[0].(json.String)
        typ, typ_ok := pair[1].(json.String)
        if !id_ok || !contract_name(string(id)) || !typ_ok || typ != "u8" && typ != "bool" ||
           slice.contains(pkg.types[:], string(id)) {
            return contract_error(c, fmt.tprintf("%s.params[0]", field), "invalid parameter name or value type")
        }
        p.param, p.param_type = string(id), string(typ)
    }
    returns, returns_ok := obj["returns"].(json.String)
    if !returns_ok do return contract_error(c, fmt.tprintf("%s.returns", field), "expected result type name")
    p.result = string(returns)
    outcome, outcome_ok := obj["outcome"].(json.String)
    if !outcome_ok do return contract_error(c, fmt.tprintf("%s.outcome", field), "expected outcome name")
    shape := false
    switch outcome {
    case "identity":
        p.outcome = .Identity
        shape = p.param != "" && p.result == p.param_type
    case "any_bool":
        p.outcome = .Any_Bool
        shape = p.param == "" && p.result == "bool"
    case "try_identity":
        p.outcome = .Try_Identity
        shape = p.param_type == "u8" && slice.contains(pkg.types[:], p.result)
    }
    if !shape do return contract_error(c, fmt.tprintf("%s.outcome", field), "unknown outcome or incompatible signature")
    if "requires" not_in obj do return true
    clauses, clauses_ok := obj["requires"].(json.Array)
    if !clauses_ok do return contract_error(c, fmt.tprintf("%s.requires", field), "expected array")
    p.requires.allocator = c.graph.allocator
    for clause, i in clauses {
        at := fmt.tprintf("%s.requires[%d]", field, i)
        parts, parts_ok := clause.(json.Array)
        if !parts_ok || len(parts) != 3 || p.param == "" || !contract_json_string(parts[0], json.String(p.param)) ||
           !contract_json_string(parts[1], "==") && !contract_json_string(parts[1], "!=") {
            return contract_error(c, at, "expected [parameter, comparison, literal]")
        }
        requirement := Contract_Requires{equal = contract_json_string(parts[1], "==")}
        if p.param_type == "u8" {
            literal, literal_ok := parts[2].(json.Integer)
            if !literal_ok do return contract_error(c, at, "expected u8 literal")
            requirement.value = i128(literal)
        } else {
            literal, literal_ok := parts[2].(json.Boolean)
            if !literal_ok do return contract_error(c, at, "expected bool literal")
            requirement.value = 1 if bool(literal) else 0
        }
        if n, err := append(&p.requires, requirement); n != 1 || err != nil do return false
    }
    return true
}

@(private = "file")
contract_json_string :: proc(value: json.Value, expected: json.String) -> bool {
    text, ok := value.(json.String)
    return ok && text == expected
}

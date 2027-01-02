package args

import "core:strings"

root_parts :: proc(value: string) -> (name, directory: string, ok: bool) {
    eq := strings.index_byte(value, '=')
    if eq <= 0 || eq == len(value) - 1 || value[eq + 1] == '-' ||
       strings.contains(value, "\x00") {
        return "", "", false
    }
    name, directory = value[:eq], value[eq + 1:]
    switch name {
    case "_", "core", "base", "shared", "raven":
        return "", "", false
    }
    for b, i in transmute([]byte)name {
        if !(b >= 'a' && b <= 'z' || b >= 'A' && b <= 'Z' || b == '_' ||
             i > 0 && b >= '0' && b <= '9') {
            return "", "", false
        }
    }
    return name, directory, true
}

policy_error :: proc(advanced: bool, allow, roots: []string, manifest: string) -> string {
    if len(allow) == 0 && len(roots) == 0 && manifest == "" do return ""
    if !advanced do return "library policy requires --fragment=advanced"
    if (manifest != "") != (len(roots) != 0) do return "--contracts and --contract-root must be supplied together"
    if strings.has_prefix(manifest, "-") || strings.contains(manifest, "\x00") do return "invalid --contracts path"
    for mappings, mode in ([2][]string{allow, roots}) {
        for mapping, i in mappings {
            name, _, ok := root_parts(mapping)
            if !ok do return "collection mapping requires a valid NAME=DIR"
            for prior in mappings[:i] {
                if prior_name, _, _ := root_parts(prior); prior_name == name do return "duplicate collection name"
            }
            if mode == 1 {
                for prior in allow {
                    if prior_name, _, _ := root_parts(prior); prior_name == name do return "duplicate collection name"
                }
            }
        }
    }
    return ""
}

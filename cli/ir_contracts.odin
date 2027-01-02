package main

import irargs "../ir/args"
import "core:fmt"
import "core:os"
import "core:strings"

ir_policy_flags :: proc(cmd: string, options: irargs.Options) -> ([dynamic]string, int) {
    if len(options.allow_odin) == 0 && len(options.contract_roots) == 0 do return nil, 0
    for operand in ir_check_operands(cmd, options) {
        if !os.is_directory(operand) do return nil, fail(EXIT_USAGE, "library policy requires an advanced directory operand")
    }
    environment := ir_collection_flags("")
    flags: [dynamic]string
    for mappings in ([2][]string{options.allow_odin[:], options.contract_roots[:]}) {
        for mapping in mappings {
            name, directory, _ := irargs.root_parts(mapping)
            prefix := fmt.tprintf("-collection:%s=", name)
            for flag in environment {
                if strings.has_prefix(flag, prefix) {
                    return nil, fail(EXIT_USAGE, "competing collection override for %s in RAVEN_ODIN_FLAGS", name)
                }
            }
            if name == "vendor" {
                root, code := run_capture({"odin", "root"})
                if code != 0 do return nil, code
                vendor := fmt.tprintf("%s/vendor", strings.trim_right(strings.trim_space(root), "/\\"))
                expected, expected_err := os.get_absolute_path(vendor, context.temp_allocator)
                actual, actual_err := os.get_absolute_path(directory, context.temp_allocator)
                if expected_err != nil || actual_err != nil || actual != expected {
                    return nil, fail(EXIT_USAGE, "vendor mapping must identify the active Odin vendor directory")
                }
                continue
            }
            if count, err := append(&flags, fmt.aprintf("-collection:%s", mapping)); err != nil || count != 1 {
                return nil, fail(EXIT_FAILURE, "cannot retain Odin collection flags")
            }
        }
    }
    return flags, 0
}

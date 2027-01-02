package main

import "base:runtime"
import "core:compress"
import "core:compress/deflate"
import "core:encoding/json"
import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"
import regex_common "core:text/regex/common"
import "../formal"
import "../support"

when ODIN_OS == .Darwin {
	foreign import system_digest "system:System"

	foreign system_digest {
		CC_SHA256 :: proc "c"(data: rawptr, len: u32, digest: ^byte) -> ^byte ---
	}
}

Raven_Source_Directory :: struct {
	prefix: string,
	files:  []runtime.Load_Directory_File,
}

// Called once for a verify plan or a shared-program request. The command arena owns
// the file list and paths; the file contents live in the binary for the process lifetime.
raven_source_files :: proc() -> []support.File {
	// Keep explicit entries here because cli/ can also hold the bootstrap executable.
	// tests/reuse_identity.py audits the manifest against Odin's dependency export.
	singles := [?]support.File{
		{"cli/alloc.odin", #load("alloc.odin")},
		{"cli/apple_tools.odin", #load("apple_tools.odin")},
		{"cli/apple_tools_test.odin", #load("apple_tools_test.odin")},
		{"cli/audit.odin", #load("audit.odin")},
		{"cli/audit_program.odin", #load("audit_program.odin")},
		{"cli/audit_results.odin", #load("audit_results.odin")},
		{"cli/bindings.odin", #load("bindings.odin")},
		{"cli/build_migrate.odin", #load("build_migrate.odin")},
		{"cli/build_migrate_windows.odin", #load("build_migrate_windows.odin")},
		{"cli/build_paths.odin", #load("build_paths.odin")},
		{"cli/build_paths_test.odin", #load("build_paths_test.odin")},
		{"cli/builds_odin.odin", #load("builds_odin.odin")},
		{"cli/builds_odin_inputs.odin", #load("builds_odin_inputs.odin")},
		{"cli/builds_odin_posix.odin", #load("builds_odin_posix.odin")},
		{"cli/builds_odin_test.odin", #load("builds_odin_test.odin")},
		{"cli/builds_odin_windows.odin", #load("builds_odin_windows.odin")},
		{"cli/builds_tests.odin", #load("builds_tests.odin")},
		{"cli/check.odin", #load("check.odin")},
		{"cli/cli_test.odin", #load("cli_test.odin")},
		{"cli/codegen.odin", #load("codegen.odin")},
		{"cli/codegen_types.odin", #load("codegen_types.odin")},
		{"cli/compat_errno_posix.odin", #load("compat_errno_posix.odin")},
		{"cli/compat_errno_windows.odin", #load("compat_errno_windows.odin")},
		{"cli/compat_fs.odin", #load("compat_fs.odin")},
		{"cli/compat_fs_posix.odin", #load("compat_fs_posix.odin")},
		{"cli/compat_fs_windows.odin", #load("compat_fs_windows.odin")},
		{"cli/compat_json.odin", #load("compat_json.odin")},
		{"cli/compat_path.odin", #load("compat_path.odin")},
		{"cli/compat_printable.gen.odin", #load("compat_printable.gen.odin")},
		{"cli/compat_test.odin", #load("compat_test.odin")},
		{"cli/compat_text.odin", #load("compat_text.odin")},
		{"cli/compat_toml.odin", #load("compat_toml.odin")},
		{"cli/formal_cmd.odin", #load("formal_cmd.odin")},
		{"cli/fs_copy_darwin.odin", #load("fs_copy_darwin.odin")},
		{"cli/fs_copy_linux.odin", #load("fs_copy_linux.odin")},
		{"cli/fs_copy_other.odin", #load("fs_copy_other.odin")},
		{"cli/fs_ops_posix.odin", #load("fs_ops_posix.odin")},
		{"cli/helpers_test.odin", #load("helpers_test.odin")},
		{"cli/init.odin", #load("init.odin")},
		{"cli/keep_self.odin", #load("keep_self.odin")},
		{"cli/init_posix.odin", #load("init_posix.odin")},
		{"cli/init_windows.odin", #load("init_windows.odin")},
		{"cli/ir.odin", #load("ir.odin")},
		{"cli/ir_contracts.odin", #load("ir_contracts.odin")},
		{"cli/ir_link_posix.odin", #load("ir_link_posix.odin")},
		{"cli/lean.odin", #load("lean.odin")},
		{"cli/lean_once_test.odin", #load("lean_once_test.odin")},
		{"cli/lean_share.odin", #load("lean_share.odin")},
		{"cli/lean_verified.odin", #load("lean_verified.odin")},
		{"cli/main.odin", #load("main.odin")},
		{"cli/odin_runner.odin", #load("odin_runner.odin")},
		{"cli/output.odin", #load("output.odin")},
		{"cli/output_test.odin", #load("output_test.odin")},
		{"cli/publish.odin", #load("publish.odin")},
		{"cli/publish_darwin.odin", #load("publish_darwin.odin")},
		{"cli/publish_linux.odin", #load("publish_linux.odin")},
		{"cli/publish_other.odin", #load("publish_other.odin")},
		{"cli/process_limit_posix.odin", #load("process_limit_posix.odin")},
		{"cli/publish_posix.odin", #load("publish_posix.odin")},
		{"cli/publish_windows.odin", #load("publish_windows.odin")},
		{"cli/quint.odin", #load("quint.odin")},
		{"cli/raven-builds.md", #load("raven-builds.md")},
		{"cli/refute_together.odin", #load("refute_together.odin")},
		{"cli/renew.odin", #load("renew.odin")},
		{"cli/reuse_identity.odin", #load("reuse_identity.odin")},
		{"cli/run_dir.odin", #load("run_dir.odin")},
		{"cli/run_dir_posix.odin", #load("run_dir_posix.odin")},
		{"cli/scratch.odin", #load("scratch.odin")},
		{"cli/shrink.odin", #load("shrink.odin")},
		{"cli/spawn.odin", #load("spawn.odin")},
		{"cli/spawn_posix.odin", #load("spawn_posix.odin")},
		{"cli/spawn_windows.odin", #load("spawn_windows.odin")},
		{"cli/sys_posix.odin", #load("sys_posix.odin")},
		{"cli/sys_windows.odin", #load("sys_windows.odin")},
		{"cli/util.odin", #load("util.odin")},
		{"cli/veil.odin", #load("veil.odin")},
		{"cli/veil_cache.odin", #load("veil_cache.odin")},
		{"cli/veil_posix.odin", #load("veil_posix.odin")},
		{"cli/veil_source.odin", #load("veil_source.odin")},
		{"cli/veil_test.odin", #load("veil_test.odin")},
		{"cli/veil_windows.odin", #load("veil_windows.odin")},
		{"cli/verify.odin", #load("verify.odin")},
		{"cli/verify_budget.odin", #load("verify_budget.odin")},
		{"cli/verify_config.odin", #load("verify_config.odin")},
		{"cli/verify_environment.odin", #load("verify_environment.odin")},
		{"cli/verify_models.odin", #load("verify_models.odin")},
		{"cli/verify_products.odin", #load("verify_products.odin")},
		{"cli/verify_reuse.odin", #load("verify_reuse.odin")},
		{"cli/verify_reuse_list.odin", #load("verify_reuse_list.odin")},
		{"cli/verify_reuse_test.odin", #load("verify_reuse_test.odin")},
		{"cli/verify_run_posix.odin", #load("verify_run_posix.odin")},
		{"cli/verify_run_windows.odin", #load("verify_run_windows.odin")},
		{"cli/verify_shared.odin", #load("verify_shared.odin")},
		{"cli/verify_shared_test.odin", #load("verify_shared_test.odin")},
		{"cli/verify_slots_posix.odin", #load("verify_slots_posix.odin")},
		{"cli/verify_sources.odin", #load("verify_sources.odin")},
		{"cli/verify_steps.odin", #load("verify_steps.odin")},
		{"cli/verify_times.odin", #load("verify_times.odin")},
	}
	dirs := [?]Raven_Source_Directory{
		{"formal/", #load_directory("../formal")},
		{"formal/veil_testdata/", #load_directory("../formal/veil_testdata")},
		{"ir/", #load_directory("../ir")},
		{"ir/args/", #load_directory("../ir/args")},
		{"ir/cmd/", #load_directory("../ir/cmd")},
		{"ir/kernel/", #load_directory("../ir/kernel")},
		{"lean-odin/", #load_directory("../lean-odin")},
		{"quint-odin/", #load_directory("../quint-odin")},
		{"reuse/", #load_directory("../reuse")},
		{"reuse/rule/", #load_directory("../reuse/rule")},
		{"support/", #load_directory("../support")},
		{"tests/parity_native/spec/", #load_directory("../tests/parity_native/spec")},

		// The union of the pinned compiler's CLI source packages on macOS, Linux and Windows.
		{"odin/base/runtime/", #load_directory("base:runtime")},
		{"odin/base/sanitizer/", #load_directory("base:sanitizer")},
		{"odin/core/bufio/", #load_directory("core:bufio")},
		{"odin/core/bytes/", #load_directory("core:bytes")},
		{"odin/core/c/", #load_directory("core:c")},
		{"odin/core/c/libc/", #load_directory("core:c/libc")},
		{"odin/core/compress/", #load_directory("core:compress")},
		{"odin/core/compress/deflate/", #load_directory("core:compress/deflate")},
		{"odin/core/container/queue/", #load_directory("core:container/queue")},
		{"odin/core/crypto/", #load_directory("core:crypto")},
		{"odin/core/crypto/_subtle/", #load_directory("core:crypto/_subtle")},
		{"odin/core/crypto/sha2/", #load_directory("core:crypto/sha2")},
		{"odin/core/encoding/base64/", #load_directory("core:encoding/base64")},
		{"odin/core/encoding/endian/", #load_directory("core:encoding/endian")},
		{"odin/core/encoding/hex/", #load_directory("core:encoding/hex")},
		{"odin/core/encoding/json/", #load_directory("core:encoding/json")},
		{"odin/core/fmt/", #load_directory("core:fmt")},
		{"odin/core/hash/", #load_directory("core:hash")},
		{"odin/core/io/", #load_directory("core:io")},
		{"odin/core/log/", #load_directory("core:log")},
		{"odin/core/math/", #load_directory("core:math")},
		{"odin/core/math/bits/", #load_directory("core:math/bits")},
		{"odin/core/math/rand/", #load_directory("core:math/rand")},
		{"odin/core/mem/", #load_directory("core:mem")},
		{"odin/core/mem/virtual/", #load_directory("core:mem/virtual")},
		{"odin/core/net/", #load_directory("core:net")},
		{"odin/core/os/", #load_directory("core:os")},
		{"odin/core/path/filepath/", #load_directory("core:path/filepath")},
		{"odin/core/path/slashpath/", #load_directory("core:path/slashpath")},
		{"odin/core/reflect/", #load_directory("core:reflect")},
		{"odin/core/simd/", #load_directory("core:simd")},
		{"odin/core/simd/arm/", #load_directory("core:simd/arm")},
		{"odin/core/simd/x86/", #load_directory("core:simd/x86")},
		{"odin/core/slice/", #load_directory("core:slice")},
		{"odin/core/strconv/", #load_directory("core:strconv")},
		{"odin/core/strconv/decimal/", #load_directory("core:strconv/decimal")},
		{"odin/core/strings/", #load_directory("core:strings")},
		{"odin/core/sync/", #load_directory("core:sync")},
		{"odin/core/sync/chan/", #load_directory("core:sync/chan")},
		{"odin/core/sys/darwin/", #load_directory("core:sys/darwin")},
		{"odin/core/sys/info/", #load_directory("core:sys/info")},
		{"odin/core/sys/kqueue/", #load_directory("core:sys/kqueue")},
		{"odin/core/sys/linux/", #load_directory("core:sys/linux")},
		{"odin/core/sys/posix/", #load_directory("core:sys/posix")},
		{"odin/core/sys/unix/", #load_directory("core:sys/unix")},
		{"odin/core/sys/valgrind/", #load_directory("core:sys/valgrind")},
		{"odin/core/sys/windows/", #load_directory("core:sys/windows")},
		{"odin/core/terminal/", #load_directory("core:terminal")},
		{"odin/core/terminal/ansi/", #load_directory("core:terminal/ansi")},
		{"odin/core/testing/", #load_directory("core:testing")},
		{"odin/core/text/regex/", #load_directory("core:text/regex")},
		{"odin/core/text/regex/common/", #load_directory("core:text/regex/common")},
		{"odin/core/text/regex/compiler/", #load_directory("core:text/regex/compiler")},
		{"odin/core/text/regex/optimizer/", #load_directory("core:text/regex/optimizer")},
		{"odin/core/text/regex/parser/", #load_directory("core:text/regex/parser")},
		{"odin/core/text/regex/tokenizer/", #load_directory("core:text/regex/tokenizer")},
		{"odin/core/text/regex/virtual_machine/", #load_directory("core:text/regex/virtual_machine")},
		{"odin/core/thread/", #load_directory("core:thread")},
		{"odin/core/time/", #load_directory("core:time")},
		{"odin/core/time/datetime/", #load_directory("core:time/datetime")},
		{"odin/core/unicode/", #load_directory("core:unicode")},
		{"odin/core/unicode/utf16/", #load_directory("core:unicode/utf16")},
		{"odin/core/unicode/utf8/", #load_directory("core:unicode/utf8")},
	}
	count := len(singles) + 3
	for dir in dirs {count += len(dir.files)}
	files, list_err := make([dynamic]support.File, 0, count, context.allocator)
	if list_err != nil {out_of_memory()}
	if _, err := append(&files, ..singles[:]); err != nil {out_of_memory()}
	for dir in dirs {
		for f in dir.files {
			path, path_err := strings.concatenate({dir.prefix, f.name}, context.allocator)
			if path_err != nil {out_of_memory()}
			if _, err := append(&files, support.File{path, f.data}); err != nil {out_of_memory()}
		}
	}

	// These settings can change runtime behavior. The optimization and module
	// emission modes change code generation without changing defined behavior.
	options := fmt.aprintf("%v", [?]any{
		ODIN_VENDOR, ODIN_OS, ODIN_ARCH, ODIN_ENDIAN, ODIN_PLATFORM_SUBTARGET,
		ODIN_MICROARCH_STRING, ODIN_MINIMUM_OS_VERSION, ODIN_WINDOWS_SUBSYSTEM,
		ODIN_BUILD_MODE, ODIN_DEBUG, ODIN_TEST, ODIN_SANITIZER_FLAGS,
		ODIN_NO_BOUNDS_CHECK, ODIN_NO_TYPE_ASSERT, ODIN_DISABLE_ASSERT, ODIN_NO_RTTI,
		ODIN_NO_CRT, ODIN_NO_ENTRY_POINT, ODIN_FOREIGN_ERROR_PROCEDURES,
		ODIN_DEFAULT_TO_NIL_ALLOCATOR, ODIN_DEFAULT_TO_PANIC_ALLOCATOR, ODIN_VALGRIND_SUPPORT,
		RAVEN_TEST_FAULTS, VEIL_CACHE_TICK, json.MAX_DEPTH, strconv.FAST_FLOAT,
		runtime.ODIN_CODEPAGE_MAGIC, runtime.DEFAULT_TEMP_ALLOCATOR_BACKING_SIZE,
		#config(ODIN_NET_TCP_NODELAY_DEFAULT, true),
		#config(POSIX_FD_SETSIZE, 256 when ODIN_OS == .NetBSD else 1024),
		#config(ODIN_CRYPTO_COMPACT, false),
		compress.COMPRESS_OUTPUT_ALLOCATE_MAX, compress.COMPRESS_MEMORY_MAX, deflate.SMALL_INPUT_OPTIMIZATION,
		regex_common.MAX_CAPTURE_GROUPS, regex_common.ODIN_DEBUG_REGEX,
		formal.TIME_LIMIT_SECONDS,
	})
	if _, err := append(&files,
		support.File{"@compiler/options", transmute([]byte)options},
		support.File{"@compiler/revision", transmute([]byte)string(ODIN_VERSION_HASH)},
		support.File{"@compiler/version", transmute([]byte)string(ODIN_VERSION)},
	); err != nil {out_of_memory()}
	slice.sort_by(files[:], proc(a, b: support.File) -> bool {return a.path < b.path})
	return files[:] // safety: the command arena releases the list at command exit
}

raven_source_file_hash :: proc(data: []byte) -> support.Hash {
	when ODIN_OS == .Darwin {
		if len(data) > 0 && u64(len(data)) <= u64(max(u32)) {
			digest: support.Hash
			// lifetime: data borrows the embedded file and digest belongs to
			// this call. CommonCrypto holds neither pointer after returning.
			if CC_SHA256(raw_data(data), u32(len(data)), &digest[0]) != nil {
				return digest
			}
		}
	}
	return support.hash_bytes(data)
}

// Hash the contents first so the tree framing uses the same portable SHA-256
// on every target, while the large inputs can use the platform implementation.
raven_source_tree_hash :: proc(files: []support.File) -> support.Hash {
	digests, err := make([]support.Hash, len(files), context.allocator)
	if err != nil {out_of_memory()}
	// lifetime: the command arena owns files and digests through dispatch.
	for &f, i in files {
		digests[i] = raven_source_file_hash(f.data)
		f.data = digests[i][:]
	}
	return support.tree_hash(files)
}

raven_source_identity :: proc() -> support.Hash {
	return raven_source_tree_hash(raven_source_files())
}

package mln_tools_bench

// A scenario's process, laid out at the same addresses in every run.
//
// Where the system places a process's code, stack and heap at random, the
// instructions that copies, comparisons and searches take change with the
// addresses they work on, so a scenario's instruction count shifts from
// one process to the next while each repeats exactly within a process.
// A scenario's process therefore runs its binary again, once, with the
// randomization off, where the system lets it: macOS through
// `posix_spawn`'s flag for it. Elsewhere, or where the system refuses, it
// runs as it is.

@(require) import "base:runtime"

@(require) import "core:os"
@(require) import "core:strings"
@(require) import "core:sys/posix"

@(require) import "mln:sys/darwin"

// Set in the environment of the process that runs again, so that it
// doesn't run again itself.
@(private = "file")
AGAIN :: "MLN_BENCH_FIXED_LAYOUT"

// Replaces this process with its binary run again with the same arguments
// and the randomization off, unless it already runs that way. Returns
// where it doesn't replace it.
@(private)
fix :: proc() {
	when ODIN_OS == .Darwin {
		macos_fix()
	}
}

when ODIN_OS == .Darwin {
	// `_POSIX_SPAWN_DISABLE_ASLR` of `<spawn.h>`, private to Apple's
	// headers, which debuggers use: a `c_short`, as `posix_spawnattr_setflags`
	// takes.
	@(private = "file")
	MACOS_DISABLE_ASLR :: i16(0x0100)

	@(private = "file")
	macos_fix :: proc() {
		if _, again := os.lookup_env(AGAIN, context.temp_allocator); again {
			return
		}
		binary, binary_err := os.get_executable_path(context.temp_allocator)
		if binary_err != nil {
			return
		}
		path := strings.clone_to_cstring(binary, context.temp_allocator)
		// The C strings the process was given, which outlive the call.
		args, _ := runtime.args__.([]cstring)
		argv := make([dynamic]cstring, 0, len(args) + 1, context.temp_allocator)
		append(&argv, ..args)
		append(&argv, nil)
		envp := make([dynamic]cstring, context.temp_allocator)
		for entry := posix.environ; entry[0] != nil; entry = entry[1:] {
			append(&envp, entry[0])
		}
		append(&envp, AGAIN + "=1")
		append(&envp, nil)

		attributes: darwin.posix_spawnattr_t
		if darwin.posix_spawnattr_init(&attributes) != .NONE {
			return
		}
		flags := darwin.POSIX_SPAWN_SETEXEC | MACOS_DISABLE_ASLR
		if darwin.posix_spawnattr_setflags(&attributes, flags) == .NONE {
			// With POSIX_SPAWN_SETEXEC, a `posix_spawn` that succeeds replaces this
			// process and doesn't return.
			pid: posix.pid_t
			posix.posix_spawn(&pid, path, nil, &attributes, raw_data(argv), raw_data(envp))
		}
		darwin.posix_spawnattr_destroy(&attributes)
	}
}

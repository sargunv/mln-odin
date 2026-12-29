// Package mln_tools_render_test is the render-test runner: it renders the tests
// of a manifest's suites and compares them with their expected images, or a
// query test's features with its expected features.
//
// The tests are in the format of the MapLibre Style Spec's shared render suite
// (tools/render-test/testdata/style-spec/README.md). `run` runs the tests of a
// manifest (manifest.odin says how it finds them and what it expects of them)
// as its `Arguments` say, each on a `Test_Map` that a `Map_Factory` makes, and
// gives a `Run_Result`; `factory` makes the maps that draw through
// `mln:engine`. `main_` is the whole program, and `crate_tests_pass` a test of
// a package that brings render tests of its own.
package mln_tools_render_test

import "core:strings"

import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_debug_overlays "mln:plugins/debug_overlays"
import mln_style "mln:style"
import "mln:support"
import "mln:sys/platform"

// The target of this file's events.
@(private = "file")
LOG_TARGET_RENDER_TEST :: "render_test"

// The registrations that the render tests' maps use: the built-ins; EPSG:27700,
// the British National Grid, which the `projection/national-grid` tests draw in;
// and the debug overlays, which the tests that ask for them draw over their
// styles.
//
// A new strong reference from `allocator`, which must allow frees from any
// thread; release it with `support.arc_release`.
@(require_results)
registry :: proc(allocator := context.allocator) -> ^mln_engine.Registry {
	context.allocator = allocator
	builder := mln_engine.registry_builder_make(allocator)
	mln_engine.registry_builder_enable_experimental_style(&builder)
	registered := mln_builtins.register_builtins(&builder)
	if registered == nil {
		registered = mln_engine.registry_builder_add_projection(&builder, national_grid("EPSG:27700", allocator))
	}
	assert(registered == nil, "the built-ins and the National Grid register into an empty builder")
	overlays := mln_engine.registry_builder_add_layer_plugin(
		&builder,
		mln_debug_overlays.Collision_Boxes_Plugin{},
		&mln_debug_overlays.collision_boxes_plugin_type,
	)
	if overlays == nil {
		overlays = mln_engine.registry_builder_add_layer_plugin(
			&builder,
			mln_debug_overlays.Tile_Boundaries_Plugin{},
			&mln_debug_overlays.tile_boundaries_plugin_type,
		)
	}
	assert(overlays == nil, "the debug overlays register beside the built-ins")
	return mln_engine.registry_builder_build(builder)
}

// Whether the render tests of a package's own types pass: the tests of its
// `render-tests/manifest.json`, on maps of the built-ins and the types that
// `register` adds, with the tile workers in `tile_worker_codec` workers behind
// the worker codec (0: on the map's thread pool). `built` and `target_tmpdir`
// are the directories that the test was built with, its package's and the one
// for its output (`package_dir`, `test_output_dir`), and the report and each
// test's images go in `name` in the test output directory.
//
// `register` is borrowed and called once. It returns the text of its error, in
// temp memory, or nil. Where it fails or the manifest doesn't load, the error
// is logged, or printed to stderr when no subscriber takes it, and the result
// is false.
@(require_results)
crate_tests_pass :: proc(
	built, target_tmpdir, name: string,
	tile_worker_codec: int,
	register: support.Closure(proc(env: rawptr, builder: ^mln_engine.Registry_Builder) -> Maybe(string)),
) -> bool {
	fail :: proc(message, error: string) -> bool {
		if support.log_enabled(.Error, LOG_TARGET_RENDER_TEST) {
			support.log_event(.Error, LOG_TARGET_RENDER_TEST, message, {"error", error})
		} else {
			print_stderr(message, ": ", error, "\n")
		}
		return false
	}

	manifest := support.path_join(
		package_dir(built, context.temp_allocator),
		"render-tests/manifest.json",
		context.temp_allocator,
	)
	output := support.path_join(test_output_dir(target_tmpdir, context.temp_allocator), name, context.temp_allocator)
	arguments := arguments_make(manifest, output)
	defer arguments_destroy(&arguments)
	arguments.tile_worker_codec = tile_worker_codec
	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	if err := mln_builtins.register_builtins(&builder); err != nil {
		b := strings.builder_make(context.temp_allocator)
		mln_style.register_error_format(&b, err)
		return fail("Failed to register the built-ins", strings.to_string(b))
	}
	if error, failed := register.call(register.env, &builder).?; failed {
		return fail("Failed to register the crate's types", error)
	}
	maps := factory(mln_engine.registry_builder_build(builder))
	builder = {}
	result, err := run(&arguments, maps)
	defer run_result_destroy(&result)
	if error, failed := err.?; failed {
		return fail("Failed to run the render tests", error)
	}
	return run_result_passed(&result)
}

// Runs the command line `args`, without the program name, and returns the
// process's exit code: 0 when the run succeeds, 1 when a test fails, and 2 for
// a usage error or a manifest that doesn't load. Takes ownership of `factory`
// on every path.
@(require_results)
main_ :: proc(args: []string, factory: Maybe(Map_Factory)) -> i32 {
	factory := factory
	defer if owned, ok := &factory.?; ok {
		support.closure_destroy(owned)
	}
	if len(args) == 2 && args[0] == WORKER_FLAG {
		moved := factory
		factory = nil
		return run_worker(args[1], moved)
	}
	command, parse_err := parse_arguments(args)
	defer command_destroy(&command)
	if error, failed := parse_err.?; failed {
		print_stderr(error, "\n\n", USAGE, "\n")
		return 2
	}
	switch &c in command {
	case Command_Help:
		print_stdout(USAGE)
	case Arguments:
		moved := factory
		factory = nil
		result, err := run(&c, moved)
		defer run_result_destroy(&result)
		if error, failed := err.?; failed {
			print_stderr(error, "\n")
			return 2
		}
		return i32(!run_result_passed(&result))
	}
	return 0
}

// The subscriber that `log_to_stderr` installs for the rest of the process.
@(private = "file")
stderr_subscriber := support.Subscriber {
	enabled = stderr_enabled,
	event   = stderr_event,
}

// The filter of `log_to_stderr`: warnings and errors, and events at INFO of the
// runner and of the engine's debug dump, all that the engine logs at INFO under
// its two targets.
@(private = "file")
stderr_enabled :: proc(data: rawptr, level: support.Level, target: string) -> bool {
	info :=
		strings.has_prefix(target, "render_test") || target == "mln_engine::general" || target == "mln_engine::timing"
	floor := support.Level.Info if info else support.Level.Warn
	return level >= floor
}

// Prints an event to stderr: its level, target, message and fields on a line.
@(private = "file")
stderr_event :: proc(data: rawptr, event: ^support.Event) {
	// Not temp memory, which the caller that logs may hold on to.
	line := strings.builder_make(support.process_allocator())
	defer strings.builder_destroy(&line)
	support.event_write_full(&line, event^)
	print_stderr(strings.to_string(line))
}

// Prints the runner's own events, the map's debug dump that a timed-out test
// logs, and the warnings and errors of the library and of the crates it uses, to
// stderr, unless the program has a subscriber already.
log_to_stderr :: proc() {
	_ = support.log_set_global(&stderr_subscriber)
}

// The directory that a test writes its images to: the one that
// `MLN_TEST_OUTPUT` names, or else `target_tmpdir`, the one that the test was
// built with, which is on the machine that built it. Returns memory from
// `allocator`; free it with `delete`.
@(require_results)
test_output_dir :: proc(target_tmpdir: string, allocator := context.allocator) -> string {
	if dir, found := platform.environment_lookup("MLN_TEST_OUTPUT", allocator); found {
		return dir
	}
	return strings.clone(target_tmpdir, allocator)
}

// The package's directory: the one that `CARGO_MANIFEST_DIR` names when the
// test runs, as where a device has a copy of the package, or `built`, the
// package's directory where the test was built. Returns memory from
// `allocator`; free it with `delete`.
@(require_results)
package_dir :: proc(built: string, allocator := context.allocator) -> string {
	if dir, found := platform.environment_lookup("CARGO_MANIFEST_DIR", allocator); found {
		return dir
	}
	return strings.clone(built, allocator)
}

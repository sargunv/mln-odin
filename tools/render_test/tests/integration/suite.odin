#+test
package mln_tools_render_test_tests_integration

// Runs the suites with the manifest for the OS and backend, with the HTML
// report and each test's images in <name> in the test output directory
// (`render_test.test_output_dir`).
//
// The Metal backend draws a few tests differently (ignores/metal.json).
// OpenGL's manifest allows a few tests more pixels than the others
// (allowed-opengl.json). The Vulkan backend on macOS runs on MoltenVK, whose
// manifest on CI (where `CI` is set) leaves out what it fails to draw on CI's
// virtual machines (ignores/moltenvk.json); a Mac's own GPU draws it all, with
// WebGPU's.
//
// The tests run in worker processes of the package's render-test binary
// (`--jobs`, jobs.odin of tools/render_test): one per CPU, or
// $MLN_RENDER_TEST_JOBS (1: in the test's process), which the target
// environments whose devices run a test from a copy of its package set to 1,
// since the copy lacks that binary.
//
// A proc of this file ends the test where a file or a variable isn't as it
// should be.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"
import "mln:sys/platform"
import render_test "mln:tools/render_test"

@(private = "file")
METAL_MANIFEST :: "macos-metal" when ODIN_PLATFORM_SUBTARGET == .Default else "ios-metal"
when ODIN_OS == .Darwin {
	@(private = "file")
	VULKAN_MANIFEST :: "macos-wgpu"
	@(private = "file")
	VULKAN_CI_MANIFEST :: "macos-vulkan"
	@(private = "file")
	D3D12_MANIFEST :: "macos-wgpu"
	@(private = "file")
	WGPU_MANIFEST :: "macos-wgpu"
} else {
	@(private = "file")
	VULKAN_MANIFEST :: "android-vulkan" when ODIN_PLATFORM_SUBTARGET == .Android else "linux-vulkan"
	@(private = "file")
	VULKAN_CI_MANIFEST :: VULKAN_MANIFEST
	@(private = "file")
	D3D12_MANIFEST :: "windows-d3d12"
	@(private = "file")
	WGPU_MANIFEST :: "linux-wgpu"
}
@(private = "file")
GL_MANIFEST :: "android-opengl" when ODIN_PLATFORM_SUBTARGET == .Android else "linux-opengl"

// The manifest for the OS and the backend that `MLN_RENDER_BACKEND` names, and for
// Vulkan on macOS whether it runs on CI. Returns memory from `allocator`.
@(private, require_results)
manifest :: proc(allocator := context.temp_allocator) -> string {
	backend := support.to_ascii_lowercase(
		os.get_env("MLN_RENDER_BACKEND", context.temp_allocator),
		context.temp_allocator,
	)
	name: string
	switch backend {
	case "metal":
		name = METAL_MANIFEST
	case "gl", "gl-desktop":
		name = GL_MANIFEST
	case "vulkan":
		_, on_ci := platform.environment_lookup("CI", context.temp_allocator)
		name = VULKAN_CI_MANIFEST if on_ci else VULKAN_MANIFEST
	case "d3d12":
		name = D3D12_MANIFEST
	case:
		name = WGPU_MANIFEST
	}
	package_ := render_test.package_dir(testkit.crate_file("tools/render-test", ""), context.temp_allocator)
	file := strings.concatenate({name, ".json"}, context.temp_allocator)
	return support.path_join(support.path_join(package_, "manifests", context.temp_allocator), file, allocator)
}

// The arguments of a run of the suites named `name`. Its output directory goes
// when the test ends; `MLN_TEST_OUTPUT` names one that stays. Returns memory
// from `allocator`; free it with `render_test.arguments_destroy`.
@(private, require_results)
arguments :: proc(
	t: ^testing.T,
	name: string,
	allocator := context.allocator,
	loc := #caller_location,
) -> render_test.Arguments {
	directory := render_test.test_output_dir(testkit.temp_dir(t), context.temp_allocator)
	output := support.path_join(directory, name, context.temp_allocator)
	args := render_test.arguments_make(manifest(), output, allocator)
	args.jobs = 0
	// A text that isn't UTF-8 counts as unset.
	jobs, set := platform.environment_lookup("MLN_RENDER_TEST_JOBS", context.temp_allocator)
	if _, valid := support.utf8_validate(transmute([]u8)jobs); set && valid {
		// A number past the largest `int` is that `int`: a run starts no more
		// workers than it has tests.
		parsed, ok := support.parse_int(uint, jobs)
		if !ok {
			testing.fail_now(t, fmt.tprintf("a number of jobs: %q", jobs), loc)
		}
		args.jobs = int(min(parsed, uint(max(int))))
	}
	worker, found := testkit.bin_exe("render-test", args.allocator)
	if !found {
		testing.fail_now(t, "MLN_BIN_EXE_RENDER_TEST names no render-test program", loc)
	}
	args.worker_program = worker
	return args
}

// Runs the suites; a run that fails to start ends the test. Takes ownership of
// `factory`. Returns memory from `allocator`; free it with
// `render_test.run_result_destroy`.
@(private, require_results)
run :: proc(
	t: ^testing.T,
	args: ^render_test.Arguments,
	factory: Maybe(render_test.Map_Factory),
	allocator := context.allocator,
	loc := #caller_location,
) -> render_test.Run_Result {
	result, err := render_test.run(args, factory, allocator)
	if message, failed := err.?; failed {
		testing.fail_now(t, message, loc)
	}
	return result
}

// The manifest and the number of jobs come from the environment. The other tests
// run on one manifest, and pass with any number of jobs.
@(test)
port__suite__arguments_follow_the_environment :: proc(t: ^testing.T) {
	testkit.begin(t)
	if testkit.in_child_run() {
		args := arguments(t, "environment")
		defer render_test.arguments_destroy(&args)
		expected := os.get_env("EXPECTED_ARGUMENTS", context.temp_allocator)
		name, _ := support.path_file_name(args.manifest)
		testing.expect_value(t, fmt.tprintf("%s %d", name, args.jobs), expected)
		testing.expectf(t, os.exists(args.manifest), "%s is missing", args.manifest)
		testing.expect_value(t, args.output, "/output/environment")
		return
	}
	expect_arguments :: proc(t: ^testing.T, expected: string, env: ..string, loc := #caller_location) {
		full := make([dynamic]string, context.temp_allocator)
		append(&full, "MLN_TEST_OUTPUT=/output", fmt.tprintf("EXPECTED_ARGUMENTS=%s", expected))
		append(&full, ..env)
		run, ok := testkit.child_run(t, {"port__suite__arguments_follow_the_environment"}, full[:], loc)
		if !ok do return
		testing.expectf(t, run.exited && run.exit_code == 0, "%s", run.output, loc = loc)
	}
	expect_arguments(t, METAL_MANIFEST + ".json 0", "MLN_RENDER_BACKEND=metal", "MLN_RENDER_TEST_JOBS=0")
	expect_arguments(t, METAL_MANIFEST + ".json 1", "MLN_RENDER_BACKEND=METAL", "MLN_RENDER_TEST_JOBS=1")
	expect_arguments(t, GL_MANIFEST + ".json 3", "MLN_RENDER_BACKEND=gl", "MLN_RENDER_TEST_JOBS=+3")
	// Windows' variables are UTF-16.
	when ODIN_OS != .Windows {
		expect_arguments(t, GL_MANIFEST + ".json 0", "MLN_RENDER_BACKEND=gl-desktop", "MLN_RENDER_TEST_JOBS=\xff")
	}
	expect_arguments(t, VULKAN_CI_MANIFEST + ".json 0", "MLN_RENDER_BACKEND=vulkan", "CI=", "MLN_RENDER_TEST_JOBS=0")
	if _, on_ci := platform.environment_lookup("CI", context.temp_allocator); !on_ci {
		expect_arguments(t, VULKAN_MANIFEST + ".json 0", "MLN_RENDER_BACKEND=vulkan", "MLN_RENDER_TEST_JOBS=0")
	}
	expect_arguments(t, D3D12_MANIFEST + ".json 0", "MLN_RENDER_BACKEND=d3d12", "CI=", "MLN_RENDER_TEST_JOBS=0")
	expect_arguments(t, WGPU_MANIFEST + ".json 0", "MLN_RENDER_BACKEND=other", "MLN_RENDER_TEST_JOBS=0")

	// No number of jobs.
	if !testkit.require_service(t, testkit.HAS_THREAD_END, "the message of a panic") {
		return
	}
	run, ok := testkit.child_run(
		t,
		{"port__suite__arguments_follow_the_environment"},
		{"MLN_TEST_OUTPUT=/output", "MLN_RENDER_TEST_JOBS=many"},
	)
	if !ok do return
	testing.expect(t, !run.exited || run.exit_code != 0)
	testing.expectf(t, strings.contains(run.output, "a number of jobs"), "%s", run.output)
}

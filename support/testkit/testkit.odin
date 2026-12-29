// Package mln_support_testkit is what every package's tests share beside
// core:testing:
//
// - `begin`, the first line of every `@(test)` proc: the hang timeout.
// - `require_ignored`: a test that needs more than the repository runs only
//   when asked to.
// - `require_metal`, `require_device`, `device_missing`: skip a GPU test where the machine
//   has no device.
// - `vulkan_environment`, `require_vulkan`: Vulkan's driver and validation layer for
//   the tests that draw with it, which skip where there is none (vulkan.odin).
// - `require_service`: skips a test of a system service that the library has
//   not on every system.
// - `bin_exe`: the path of a program that a test runs.
// - `child_run`, `in_child_run`: a test reruns itself in a fresh process with
//   its own environment (child_run.odin).
// - `expect_abs_diff_eq`, `expect_relative_eq`, `expect_ulps_eq`: comparisons
//   of floats within a tolerance (approx.odin).
// - `maybe`: a `(value, ok)` result as one value, for an assertion.
// - `crate_file`, `package_file`, `read_crate_file`, `read_package_file`:
//   fixtures read in place from the repository (fixtures.odin).
// - `golden_float`, `golden_text`, `golden_hash`: comparisons with golden files,
//   whose floats have the bits of macOS's C library (golden.odin).
// - `threads_exhaust`: a process that can start no thread (threads_unix.odin).
// - `temp_dir`, `Temp_Dir`: temporary directories (tempfile.odin).
// - `proptest`, `Sample_Index`: a seeded property loop (proptest.odin).
//
// It imports no package of the library, so every package's tests can import it.
// Log capture is support's `Capture`.
//
// A `testing.cleanup` proc must not log through core:log: after a panic or
// `fail_now` the runner calls it on its own thread, and the test's logger can
// then crash the whole run (observed with this compiler under load).
package mln_support_testkit

import "core:log"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

// How long a test may run before it fails as hung.
// `-define:MLN_TEST_HANG_SECONDS=<n>` changes it for a whole build.
HANG_TIMEOUT :: time.Duration(#config(MLN_TEST_HANG_SECONDS, 600)) * time.Second

// Whether the runner can end a test's thread, and go on after a test that hangs or ends with
// `fail_now`. Bionic, Android's C library, ends no thread but the calling one, so there the
// run ends with that test, without what the test logged.
HAS_THREAD_END :: ODIN_PLATFORM_SUBTARGET != .Android

// Starts a test; the first line of every `@(test)` proc (linted). It arms the
// test's hang timeout, which core:testing does not have by default: a test
// still running after `timeout` fails with "Test timed out", its thread is
// stopped without running its `defer`s, its `testing.cleanup`s run, and the run
// goes on with the next test. A test that may take longer passes its own
// `timeout`.
begin :: proc(t: ^testing.T, timeout := HANG_TIMEOUT, loc := #caller_location) {
	testing.set_fail_timeout(t, timeout, loc)
}

// The environment variable that makes `require_metal` fail a test instead of
// skipping it, for machines that must have a GPU.
REQUIRE_METAL_ENV :: "MLN_REQUIRE_METAL"

// Whether a GPU test should go on: true when `has_device`. Without a device it
// logs "skipped: no Metal device", and the test ends early and passes; with
// `MLN_REQUIRE_METAL` set to anything but "" or "0" it fails the test instead
// (and the test still ends early). Use as the test's second line:
// `if !testkit.require_metal(t, has_device) do return`.
//
// No system but Apple's has Metal, so elsewhere it is `require_service` for it.
require_metal :: proc(t: ^testing.T, has_device: bool, loc := #caller_location) -> bool {
	when ODIN_OS == .Darwin {
		if has_device {
			return true
		}
		required := os.get_env(REQUIRE_METAL_ENV, context.temp_allocator)
		if required != "" && required != "0" {
			testing.expect(t, false, "no Metal device, and " + REQUIRE_METAL_ENV + " is set", loc = loc)
		} else {
			log.info("skipped: no Metal device", location = loc)
		}
		return false
	} else {
		return require_service(t, false, "the Metal backend", loc)
	}
}

// As `require_metal`, for a test that draws with the backend that the system's sessions
// draw with by default, or that `MLN_RENDER_BACKEND` names: off macOS too, the test goes
// on when `has_device`.
require_device :: proc(t: ^testing.T, has_device: bool, loc := #caller_location) -> bool {
	when ODIN_OS == .Darwin {
		return require_metal(t, has_device, loc)
	} else {
		return require_service(t, has_device, "a graphics device", loc)
	}
}

// Whether `text`, the error with which a backend failed to make a device or the output
// of a program that prints it, says that this machine has none. Any other error is one to
// fail a test for, one of a build without the backend among them.
device_missing :: proc(text: string) -> bool {
	@(static, rodata)
	errors := [?]string {
		"No Metal device",
		"No Vulkan library: ",
		"No Vulkan compatible GPU found",
		"Failed to create a Vulkan instance: Unable to find a Vulkan driver",
	}
	for error in errors {
		if strings.contains(text, error) {
			return true
		}
	}
	return false
}

// Whether a test of what the library takes from the system, such as its locale
// data or its fonts, should go on: true when the library `has` it on this
// system, by a constant beside its code. Otherwise it logs "not on this system:
// <service>", which the test runner counts as a skipped test with that reason,
// and the test ends early. Use as the test's second line:
// `if !testkit.require_service(t, HAS_LOCALE_SERVICES, "locale services") do return`.
require_service :: proc(t: ^testing.T, has: bool, service: string, loc := #caller_location) -> bool {
	if !has {
		log.infof("not on this system: %s", service, location = loc)
	}
	return has
}

// Whether the tests that `require_ignored` skips run:
// `-define:MLN_RUN_IGNORED=true`.
RUN_IGNORED :: #config(MLN_RUN_IGNORED, false)

// Whether a test that doesn't run by default should go on: true when the build
// sets `RUN_IGNORED`. Otherwise it logs "ignored: <reason>" and the test ends
// early and passes. Use as the test's second line:
// `if !testkit.require_ignored(t, "needs network access") do return`.
require_ignored :: proc(t: ^testing.T, reason: string, loc := #caller_location) -> bool {
	if RUN_IGNORED {
		return true
	}
	log.infof("ignored: %s", reason, location = loc)
	return false
}

// The results of a proc that returns `(value, ok)` as one value, nil without a
// value, for an assertion that compares both:
// `testing.expect_value(t, testkit.maybe(find(x)), nil)`.
@(require_results)
maybe :: proc(value: $T, ok: bool) -> Maybe(T) {
	return value if ok else nil
}

// The prefix of the environment variables that hold the paths of the programs
// that tests run: `MLN_BIN_EXE_<NAME>`, set for each program before the tests
// run.
BIN_EXE_ENV_PREFIX :: "MLN_BIN_EXE_"

// The path of the program `name` ("render-test"), from `MLN_BIN_EXE_<NAME>`,
// `NAME` being `name` in upper case with each `-` as `_`
// (`MLN_BIN_EXE_RENDER_TEST`). Not ok when the variable is unset or empty.
// Returns memory from `allocator`.
bin_exe :: proc(name: string, allocator := context.temp_allocator) -> (path: string, ok: bool) {
	key := strings.builder_make(context.temp_allocator)
	strings.write_string(&key, BIN_EXE_ENV_PREFIX)
	for i in 0 ..< len(name) {
		c := name[i]
		switch c {
		case 'a' ..= 'z':
			c -= 'a' - 'A'
		case '-':
			c = '_'
		}
		strings.write_byte(&key, c)
	}
	path = os.get_env(strings.to_string(key), allocator)
	if path == "" {
		delete(path, allocator)
		return "", false
	}
	return path, true
}

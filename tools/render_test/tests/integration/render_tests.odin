#+test
#+private file
package mln_tools_render_test_tests_integration

// Every render and query test of the suites. The manifest's ignores list what
// is expected to fail.

import "base:runtime"
import "core:testing"
import "core:time"

import "mln:support"
import "mln:support/testkit"
import render_test "mln:tools/render_test"

// How long a run of the suites may take: nextest's override for these two tests
// (.config/nextest.toml).
RENDER_TIMEOUT :: 15 * time.Minute

// The text of the error with which the Metal backend's device fails on a
// machine that has none (backends/metal/device.odin).
NO_METAL_DEVICE :: "No Metal device"

// Whether this machine has a Metal device: the tests render nothing without
// one, and only that skips them. A map that fails otherwise, such as for a
// `MLN_RENDER_BACKEND` that this build lacks, fails the tests, as the runner
// reports it.
//
// It asks `factory` for a map, which the factory makes a device for and keeps
// it for the run: this package names no backend.
has_metal_device :: proc(factory: ^render_test.Map_Factory) -> bool {
	config := render_test.Map_Config {
		map_mode    = .Static,
		size        = {64, 64},
		pixel_ratio = 1,
		assets      = make([dynamic]string),
	}
	defer render_test.map_config_destroy(&config)
	map_, err := factory.call(factory.env, &config, context.allocator)
	if message, failed := err.?; failed {
		return message != NO_METAL_DEVICE
	}
	render_test.test_map_destroy(map_)
	return true
}

@(test)
render_tests__render_tests :: proc(t: ^testing.T) {
	testkit.begin(t, RENDER_TIMEOUT)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	factory := render_test.factory(render_test.registry())
	if !testkit.require_metal(t, has_metal_device(&factory)) {
		support.closure_destroy(&factory)
		return
	}
	args := arguments(t, "render_tests")
	defer render_test.arguments_destroy(&args)
	result := run(t, &args, factory)
	defer render_test.run_result_destroy(&result)
	testing.expect(t, render_test.run_result_passed(&result))
}

// The same tests with the tile workers in two worker instances that the map
// reaches only through the worker codec, as in the browser build: every message,
// bucket and tile crosses as bytes.
@(test)
render_tests__render_tests_through_the_codec :: proc(t: ^testing.T) {
	testkit.begin(t, RENDER_TIMEOUT)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	args := arguments(t, "render_tests_through_the_codec")
	defer render_test.arguments_destroy(&args)
	args.tile_worker_codec = 2
	factory := render_test.factory(render_test.registry())
	if !testkit.require_metal(t, has_metal_device(&factory)) {
		support.closure_destroy(&factory)
		return
	}
	result := run(t, &args, factory)
	defer render_test.run_result_destroy(&result)
	testing.expect(t, render_test.run_result_passed(&result))
}

// Only the missing device skips the render tests: a factory that fails otherwise
// has one, and its run fails.
@(test)
port__render_tests__only_a_missing_device_skips :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		message:    string,
		has_device: bool,
	}
	cases := [?]Case{{NO_METAL_DEVICE, false}, {"Metal backend unavailable", true}, {"", true}}
	for &c in cases {
		factory := support.closure_create(
			c.message,
			proc(
				env: rawptr,
				_: ^render_test.Map_Config,
				_: runtime.Allocator,
			) -> (
				map_: ^render_test.Test_Map,
				err: Maybe(string),
			) {
				return nil, (^string)(env)^
			},
		)
		defer support.closure_destroy(&factory)
		testing.expectf(t, has_metal_device(&factory) == c.has_device, "%q", c.message)
	}
}

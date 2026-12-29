#+test
#+private file
package mln_examples_desktop

import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import mln_bench_workload "mln:tools/bench/workload"

expect_error :: proc(t: ^testing.T, arguments: []string, expected: string, loc := #caller_location) {
	args, err := parse_args(arguments)
	testing.expect_value(t, err, expected, loc)
	testing.expect(t, args == Args{}, "an error comes without arguments", loc = loc)
}

@(test)
port__main__long_flags_take_their_value_inline_or_from_the_next_argument :: proc(t: ^testing.T) {
	testkit.begin(t)
	args, err := parse_args(
		{
			"--fullscreen",
			"--benchmark=globe",
			"--laps=0",
			"--offline",
			"--disable-cache",
			"--style=first",
			"--style=https://example.com/?a=b",
			"--probe",
			"live-location",
			"--cache",
			"--odd",
			"--lon=1.5",
			"--lat",
			"-2.25",
			"--alt=3e2",
			"--fov=4",
			"--zoom=5",
			"--bearing=6",
			"--pitch=7",
			"--roll=8",
			"--maxPitch=9",
			"--readback=",
			"--quit-after=.5",
			"--gesture-test",
			"--free-bearing",
			"--no-system-fonts",
		},
	)
	testing.expect_value(t, err, nil)
	testing.expect(t, args.fullscreen)
	testing.expect_value(t, args.benchmark, mln_bench_workload.Path.Globe)
	testing.expect_value(t, args.laps, 0)
	testing.expect_value(t, args.network, Network.Offline)
	testing.expect(t, args.disable_cache)
	testing.expect_value(t, args.style, "https://example.com/?a=b")
	testing.expect_value(t, args.probe, "live-location")
	testing.expect_value(t, args.cache, "--odd") // Whatever comes next is the value.
	testing.expect_value(t, args.lon, 1.5)
	testing.expect_value(t, args.lat, -2.25)
	testing.expect_value(t, args.alt, 300.0)
	testing.expect_value(t, args.fov, 4.0)
	testing.expect_value(t, args.zoom, 5.0)
	testing.expect_value(t, args.bearing, 6.0)
	testing.expect_value(t, args.pitch, 7.0)
	testing.expect_value(t, args.roll, 8.0)
	testing.expect_value(t, args.max_pitch, 9.0)
	testing.expect_value(t, args.readback, "")
	testing.expect_value(t, args.quit_after, 0.5)
	testing.expect(t, args.gesture_test)
	testing.expect(t, args.free_bearing)
	testing.expect(t, args.no_system_fonts)
	testing.expect_value(t, args.backend, nil)
}

@(test)
port__main__short_flags_take_the_rest_of_their_argument_or_the_next :: proc(t: ^testing.T) {
	testkit.begin(t)
	args, err := parse_args(
		{"-f", "-b", "-o", "-sdark", "-c", "db", "-x-1", "-y", "2", "-a3", "-z4", "-p5", "-r6", "-P", "7"},
	)
	testing.expect_value(t, err, nil)
	testing.expect(t, args.fullscreen)
	testing.expect_value(t, args.benchmark, mln_bench_workload.Path.Street)
	testing.expect_value(t, args.laps, nil)
	testing.expect_value(t, args.network, Network.Offline)
	testing.expect_value(t, args.style, "dark")
	testing.expect_value(t, args.probe, nil)
	testing.expect_value(t, args.cache, "db")
	testing.expect_value(t, args.lon, -1.0)
	testing.expect_value(t, args.lat, 2.0)
	testing.expect_value(t, args.alt, 3.0)
	testing.expect_value(t, args.fov, nil)
	testing.expect_value(t, args.zoom, 4.0)
	testing.expect_value(t, args.bearing, nil)
	testing.expect_value(t, args.pitch, 5.0)
	testing.expect_value(t, args.roll, 6.0)
	testing.expect_value(t, args.max_pitch, 7.0)
	testing.expect_value(t, args.readback, nil)
	testing.expect_value(t, args.quit_after, nil)
	testing.expect(t, !args.disable_cache && !args.gesture_test && !args.free_bearing && !args.no_system_fonts)
}

@(test)
port__main__flags_name_the_network_and_the_backend :: proc(t: ^testing.T) {
	testkit.begin(t)
	kinds := KIND_ALL
	args, err := parse_args({"--network=3g", "--backend", "metal" when ODIN_OS == .Darwin else "vulkan"})
	testing.expect_value(t, err, nil)
	testing.expect_value(t, args.network, Network.Three_G)
	testing.expect_value(t, args.backend, kinds[0])
}

@(test)
port__main__a_bad_command_line_says_what_is_wrong :: proc(t: ^testing.T) {
	testkit.begin(t)
	NO_POSITIONAL :: "Passed in argument, but no positional arguments were ready to receive it: "
	expect_error(t, {"-f", "map.json"}, NO_POSITIONAL + "map.json")
	expect_error(t, {"-"}, NO_POSITIONAL + "-")
	expect_error(t, {""}, NO_POSITIONAL)
	expect_error(t, {"--"}, "Flag could not be matched: ")
	expect_error(t, {"--Fullscreen"}, "Flag could not be matched: Fullscreen")
	expect_error(t, {"-q1"}, "Flag could not be matched: q")
	expect_error(t, {"--style=kept", "--probe"}, "Flag 'probe' requires an argument")
	expect_error(t, {"-x"}, "Flag 'x' requires an argument")
	expect_error(t, {"--zoom=1_0"}, "Argument 'zoom' received invalid value type '1_0'")
	expect_error(t, {"-p="}, "Argument 'p' received invalid value type '='")
	expect_error(t, {"--laps", "-1"}, "Argument 'laps' received invalid value type '-1'")
	expect_error(t, {"--laps=1.5"}, "Argument 'laps' received invalid value type '1.5'")
}

@(test)
port__main__a_camera_flag_places_the_camera :: proc(t: ^testing.T) {
	testkit.begin(t)
	for flag in ([]string{"--lon=0", "--lat=0", "--alt=0", "--zoom=0", "--bearing=0", "--pitch=0", "--roll=0"}) {
		args, err := parse_args({flag})
		testing.expect_value(t, err, nil)
		testing.expectf(t, args_places_camera(&args), "%s places the camera", flag)
	}
	args, err := parse_args({"--fov=1", "--maxPitch=2", "--quit-after=3", "--style=x"})
	testing.expect_value(t, err, nil)
	testing.expect(t, !args_places_camera(&args), "none of these places the camera")
}

@(test)
port__main__the_log_shows_our_events_from_info_and_others_from_warn :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, !stderr_subscriber_enabled(nil, .Debug, "mln_engine::storage"))
	testing.expect(t, stderr_subscriber_enabled(nil, .Info, "mln_engine::storage"))
	testing.expect(t, stderr_subscriber_enabled(nil, .Error, "mln_desktop::view"))
	testing.expect(t, !stderr_subscriber_enabled(nil, .Info, "winit"))
	testing.expect(t, stderr_subscriber_enabled(nil, .Warn, "winit"))

	line := strings.builder_make()
	defer strings.builder_destroy(&line)
	event := support.Event {
		level   = .Warn,
		target  = "mln_engine::storage",
		message = "tile request failed",
		fields  = {{"status", i64(404)}},
	}
	stderr_line_format(&line, &event)
	event.level, event.fields = .Error, nil
	stderr_line_format(&line, &event)
	testing.expect_value(
		t,
		strings.to_string(line),
		" WARN mln_engine::storage: tile request failed status=404\nERROR mln_engine::storage: tile request failed\n",
	)
}

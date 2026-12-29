// Package mln_examples_desktop is the desktop example app: a map in a window of
// macOS or of X11 on Linux (OpenFreeMap Liberty, or `--style`, or MLN_STYLE_URL), with the web
// demo's controls over it in vendor:microui.
//
// - host.odin: the window and its event loop on the main thread, which only
//   turns window events into messages for the render thread.
// - view.odin: the render thread, which owns the map (mln_engine) and presents
//   it to the window (backend.odin), applies the messages and draws.
// - ui.odin: the controls, which view.odin lays out and an overlay of the
//   window's backend paints over the map (overlay.odin,
//   metal_overlay_darwin.odin, vulkan_overlay.odin, gl_overlay.odin,
//   d3d12_overlay_windows.odin).
// - benchmark.odin: the benchmark mode, a camera path of the benchmarks drawn
//   in the window, timed.
//
// Command line: -h/--help, -f/--fullscreen, -b/--benchmark[=PATH], --laps,
// -o/--offline, --network NETWORK, --disable-cache,
// -s/--style URL, -c/--cache FILE, -x/--lon, -y/--lat, -a/--alt, --fov,
// -z/--zoom, --bearing, -p/--pitch, -r/--roll,
// -P/--maxPitch, --backend (metal on macOS, vulkan elsewhere, opengl on Linux,
// d3d12 on Windows; by default the library's pick, see backend.odin), and for checking
// the app:
// --readback FILE.png (write the map once it is idle, without the controls,
// see view.odin), --quit-after SECONDS, --gesture-test (scripted input through
// the view's handlers) and --no-system-fonts: without it, the map falls back
// to system fonts for the scripts that its glyph PBFs can't shape, for the
// glyphs its PBFs lack, and for CJK (engine's text_system_fonts.odin).
package mln_examples_desktop

import "core:fmt"
import "core:os"
import "core:strings"

import "mln:support"
import mln_bench_workload "mln:tools/bench/workload"

@(private = "file")
USAGE :: `  mln-desktop {OPTIONS}

    The mln-rs desktop example

  OPTIONS:

      -h, --help                        Display this help menu
      -f, --fullscreen                  Toggle fullscreen
      -b, --benchmark[=path]            Draw a benchmark camera path (street, the
                                        default, overzoom, globe, antimeridian,
                                        earthquakes, terrain, terrain-3d or labels) as
                                        fast as the window takes frames, print their
                                        times, quit
      --laps=[number]                   Laps of the benchmark's path (10; 0: until
                                        the window closes)
      -o, --offline                     Toggle offline
      --network=[network]               Throttle the network: online, fast-4g, slow-4g,
                                        3g or offline
      --disable-cache                   Don't keep what the map loads in the cache
      -s[STYLE], --style=[STYLE]        Map stylesheet (catalog key, URL, or file)
      --probe=[ID]                      Open directly on a showcase (e.g. live-location)
      -c[file], --cache=[file]          Cache database file name
      -x[degrees], --lon=[degrees]      Longitude
      -y[degrees], --lat=[degrees]      Latitude
      -a[degrees], --alt=[degrees]      Altitude
      --fov=[degrees]                   FOV
      -z[number], --zoom=[number]       Zoom level
      --bearing=[degrees]               Bearing
      -p[degrees], --pitch=[degrees]    Pitch
      -r[degrees], --roll=[degrees]     Roll
      -P[degrees], --maxPitch=[degrees] Max Pitch
      --backend=[backend]               Rendering backend: metal (macOS), vulkan
                                        (not macOS), d3d12 (Windows), opengl
                                        (Linux) or webgpu; by default the
                                        library's pick
      --readback=[file.png]             Write the map once it is idle
      --quit-after=[seconds]            Close the window after this time
      --gesture-test                    Replay scripted input, log the camera, quit
      --free-bearing                    Let drags and zooms on the globe turn the bearing
      --no-system-fonts                Don't fall back to system fonts for complex scripts and CJK
`

// The command line.
//
// Its strings are borrowed from the process's arguments. Crosses threads: `main`
// parses it and the render thread reads it.
@(private)
Args :: struct {
	fullscreen:      bool,
	// The benchmark mode's camera path.
	benchmark:       Maybe(mln_bench_workload.Path),
	// The benchmark's laps, or nil for its default.
	laps:            Maybe(int),
	network:         Network,
	disable_cache:   bool,
	style:           Maybe(string),
	probe:           Maybe(string),
	cache:           Maybe(string),
	lon:             Maybe(f64),
	lat:             Maybe(f64),
	alt:             Maybe(f64),
	fov:             Maybe(f64),
	zoom:            Maybe(f64),
	bearing:         Maybe(f64),
	pitch:           Maybe(f64),
	roll:            Maybe(f64),
	max_pitch:       Maybe(f64),
	readback:        Maybe(string),
	quit_after:      Maybe(f64),
	gesture_test:    bool,
	free_bearing:    bool,
	no_system_fonts: bool,
	// Nil renders on the device that the library picks.
	backend:         Maybe(Kind),
}

// Whether the command line places the camera: its position, altitude,
// zoom or orientation.
@(private, require_results)
args_places_camera :: proc(self: ^Args) -> bool {
	for value in ([?]Maybe(f64){self.lon, self.lat, self.alt, self.zoom, self.bearing, self.pitch, self.roll}) {
		if value != nil {
			return true
		}
	}
	return false
}

// Parses `arguments`, the process's without its name; `--help` prints `USAGE` to
// standard output and exits with status 0.
//
// `args` borrows from `arguments`. The error text lives in temp memory, and with
// one `args` is the zero value.
@(private, require_results)
parse_args :: proc(arguments: []string) -> (args: Args, err: Maybe(string)) {
	parsed: Args
	it := arguments
	for arg in next_arg(&it) {
		// --name=value, --name value, -xvalue, -x value
		name: string
		inline: Maybe(string)
		if long, is_long := support.strip_prefix(arg, "--"); is_long {
			before, after, has_value := support.split_once(long, "=")
			name = before
			if has_value {
				inline = after
			}
		} else if short, is_short := support.strip_prefix(arg, "-"); is_short && short != "" {
			// A short flag is one byte long, so it must be ASCII.
			if !support.is_char_boundary(short, 1) {
				fmt.eprintfln("mln-desktop: a flag is not ASCII: %s", arg)
				os.exit(1)
			}
			name = short[:1]
			if len(short) > 1 {
				inline = short[1:]
			}
		} else {
			return {}, fmt.tprintf("Passed in argument, but no positional arguments were ready to receive it: %s", arg)
		}
		switch name {
		case "h", "help":
			fmt.print(USAGE)
			os.exit(0)
		case "f", "fullscreen":
			parsed.fullscreen = true
		case "b", "benchmark":
			path := mln_bench_workload.Path.Street
			if text, ok := inline.?; ok {
				path = mln_bench_workload.path_parse(text) or_return
			}
			parsed.benchmark = path
		case "laps":
			text := flag_value(inline, &it, name) or_return
			laps, valid := support.parse_int(uint, text)
			if !valid {
				return {}, invalid_value(name, text)
			}
			parsed.laps = int(min(laps, uint(max(int))))
		case "o", "offline":
			parsed.network = .Offline
		case "network":
			parsed.network = network_parse(flag_value(inline, &it, name) or_return) or_return
		case "disable-cache":
			parsed.disable_cache = true
		case "s", "style":
			parsed.style = flag_value(inline, &it, name) or_return
		case "probe":
			parsed.probe = flag_value(inline, &it, name) or_return
		case "c", "cache":
			parsed.cache = flag_value(inline, &it, name) or_return
		case "x", "lon":
			parsed.lon = flag_number(flag_value(inline, &it, name) or_return, name) or_return
		case "y", "lat":
			parsed.lat = flag_number(flag_value(inline, &it, name) or_return, name) or_return
		case "a", "alt":
			parsed.alt = flag_number(flag_value(inline, &it, name) or_return, name) or_return
		case "fov":
			parsed.fov = flag_number(flag_value(inline, &it, name) or_return, name) or_return
		case "z", "zoom":
			parsed.zoom = flag_number(flag_value(inline, &it, name) or_return, name) or_return
		case "bearing":
			parsed.bearing = flag_number(flag_value(inline, &it, name) or_return, name) or_return
		case "p", "pitch":
			parsed.pitch = flag_number(flag_value(inline, &it, name) or_return, name) or_return
		case "r", "roll":
			parsed.roll = flag_number(flag_value(inline, &it, name) or_return, name) or_return
		case "P", "maxPitch":
			parsed.max_pitch = flag_number(flag_value(inline, &it, name) or_return, name) or_return
		case "readback":
			parsed.readback = flag_value(inline, &it, name) or_return
		case "quit-after":
			parsed.quit_after = flag_number(flag_value(inline, &it, name) or_return, name) or_return
		case "gesture-test":
			parsed.gesture_test = true
		case "free-bearing":
			parsed.free_bearing = true
		case "no-system-fonts":
			parsed.no_system_fonts = true
		case "backend":
			parsed.backend = kind_parse(flag_value(inline, &it, name) or_return) or_return
		case:
			return {}, fmt.tprintf("Flag could not be matched: %s", name)
		}
	}
	return parsed, nil
}

// Takes the first of `args`, not ok when none is left. Exits with status 1 for an
// argument that is not UTF-8. The text lives as long as the process.
@(private = "file", require_results)
next_arg :: proc(args: ^[]string) -> (text: string, ok: bool) {
	if len(args) == 0 {
		return "", false
	}
	arg := args[0]
	args^ = args[1:]
	if _, valid := support.utf8_validate(transmute([]u8)arg); !valid {
		fmt.eprintfln(
			"mln-desktop: an argument is not valid UTF-8: %s",
			support.string_from_utf8_lossy(transmute([]u8)arg),
		)
		os.exit(1)
	}
	return arg, true
}

// The value of the flag `name`: the one given with it, `inline`, or else the
// next argument. The text lives as long as the process.
@(private = "file", require_results)
flag_value :: proc(inline: Maybe(string), it: ^[]string, name: string) -> (value: string, err: Maybe(string)) {
	if text, ok := inline.?; ok {
		return text, nil
	}
	if text, ok := next_arg(it); ok {
		return text, nil
	}
	return "", fmt.tprintf("Flag '%s' requires an argument", name)
}

// `s`, the value of the flag `name`, as a number.
@(private = "file", require_results)
flag_number :: proc(s: string, name: string) -> (value: f64, err: Maybe(string)) {
	number, valid := support.parse_f64(s)
	if !valid {
		return 0, invalid_value(name, s)
	}
	return number, nil
}

// The error of the flag `name` for a value `s` of another type, in temp memory.
@(private = "file", require_results)
invalid_value :: proc(name, s: string) -> string {
	return fmt.tprintf("Argument '%s' received invalid value type '%s'", name, s)
}

// The subscriber `main` installs, which writes each event as a line of standard
// error.
@(private = "file", rodata)
stderr_subscriber := support.Subscriber {
	enabled = stderr_subscriber_enabled,
	event   = stderr_subscriber_event,
}

// Lets the library's and this program's events (the targets that start with
// `mln_`) through from `.Info` up, and other packages' warnings and errors.
@(private)
stderr_subscriber_enabled :: proc(data: rawptr, level: support.Level, target: string) -> bool {
	floor := support.Level.Info if strings.has_prefix(target, "mln_") else support.Level.Warn
	return level >= floor
}

@(private = "file")
stderr_subscriber_event :: proc(data: rawptr, event: ^support.Event) {
	// Not temp memory, which the logging thread's caller may hold on to.
	line := strings.builder_make(support.process_allocator())
	defer strings.builder_destroy(&line)
	stderr_line_format(&line, event)
	// One write, so lines of several threads don't mix. A line that can't be
	// written is lost.
	_, _ = os.write_string(os.stderr, strings.to_string(line))
}

// Writes `event` as one line, without a time or colors: the level right-aligned
// in five columns, the target, the message and the fields,
// ` WARN mln_engine::storage: tile request failed status=404`.
@(private)
stderr_line_format :: proc(b: ^strings.Builder, event: ^support.Event) {
	support.event_write_full(b, event^)
}

// Runs the app over the process's arguments, with `support.process_allocator`
// as its allocator. A command line that `parse_args` refuses prints the error
// and `USAGE` to standard error, and an app that couldn't open the map its
// error; both exit with status 1.
@(private)
main :: proc() {
	context.allocator = support.process_allocator()
	// The library's and this program's events, and other packages' warnings and
	// errors. Fails only if the process has a subscriber already.
	_ = support.log_set_global(&stderr_subscriber)
	args, parse_err := parse_args(os.args[min(1, len(os.args)):])
	if message, failed := parse_err.?; failed {
		fmt.eprintln(message)
		fmt.eprint(USAGE)
		os.exit(1)
	}

	settings := settings_default()
	settings.network = args.network
	settings.cache_disabled = args.disable_cache
	settings.free_bearing = args.free_bearing
	settings.longitude = args.lon.? or_else settings.longitude
	settings.latitude = args.lat.? or_else settings.latitude
	settings.altitude = args.alt.? or_else settings.altitude
	settings.fov = args.fov.? or_else settings.fov
	settings.max_pitch = args.max_pitch.? or_else settings.max_pitch
	settings.zoom = args.zoom.? or_else settings.zoom
	settings.bearing = args.bearing.? or_else settings.bearing
	settings.pitch = args.pitch.? or_else settings.pitch
	settings.roll = args.roll.? or_else settings.roll

	if message, failed := host_run(args, settings).?; failed {
		fmt.eprintln(message)
		os.exit(1)
	}
}

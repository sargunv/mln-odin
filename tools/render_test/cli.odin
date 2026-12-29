package mln_tools_render_test

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"

import "mln:support"

// The command line's help.
USAGE :: `Usage: render-test --manifest <path> --output <dir> [options]

Runs the render and query tests of a manifest's suites.

Options:
  --manifest <path>          The manifest: its suites, ignores and expectations
  --output <dir>             Where the HTML report and failing tests' images go
  --filter <regex>           Run only the tests whose id the regex matches
  --jobs <n>                 Run the tests in n worker processes
                             (default 1: in this process; 0: one per CPU)
  --timeout <seconds>        Error a test that runs longer (default 60 times
                             $MLN_TEST_TIMEOUT_SCALE, or 60; 0: no limit)
  --tile-worker-codec <n>    Run each map's tile workers in n workers behind the
                             worker codec, as the browser build does (default 0)
  --self-check               Compare each test's expected image with itself
                             instead of rendering
  -h, --help                 Print this help
`

// How a run runs its tests.
//
// It owns its strings, from its `allocator`: a caller that sets one frees the
// one before and sets a string of that allocator. Free it with
// `arguments_destroy`.
// derive(Json)
Arguments :: struct {
	// The manifest of the run's suites.
	manifest:          string `json:",path"`, // Owned.
	// Where the HTML report and failing tests' images go.
	output:            string `json:",path"`, // Owned.
	// A regex that the id of each test to run matches.
	filter:            Maybe(string), // Owned.
	// The number of worker processes that run the tests: 1 runs them in this
	// process, 0 in one worker per CPU.
	jobs:              int,
	// How long a test may run before it errors.
	timeout:           Maybe(time.Duration) `json:",with=duration"`,
	// The number of workers behind the worker codec that run each map's tile
	// workers; 0 runs them on the map's thread pool.
	tile_worker_codec: int,
	// Whether each test's first expected image stands in for its render, so the
	// run checks the suites, the comparison and the report without a map.
	self_check:        bool,
	// The program the workers of `jobs` run, or this program.
	worker_program:    Maybe(string) `json:",path"`, // Owned.
	allocator:         runtime.Allocator, // Of the strings above.
}

// A run of `manifest`'s tests that writes its report to `output`, with the
// default options. Copies both paths. Returns memory from `allocator`; free it
// with `arguments_destroy`.
@(require_results)
arguments_make :: proc(manifest, output: string, allocator := context.allocator) -> Arguments {
	scale, found := os.lookup_env("MLN_TEST_TIMEOUT_SCALE", context.temp_allocator)
	return {
		manifest = strings.clone(manifest, allocator),
		output = strings.clone(output, allocator),
		jobs = 1,
		timeout = default_timeout(scale if found else nil),
		allocator = allocator,
	}
}

// Returns memory from `allocator`; free it with `arguments_destroy`.
@(require_results)
arguments_clone :: proc(self: ^Arguments, allocator := context.allocator) -> Arguments {
	copied := self^
	copied.manifest = strings.clone(self.manifest, allocator)
	copied.output = strings.clone(self.output, allocator)
	copied.filter = maybe_string_clone(self.filter, allocator)
	copied.worker_program = maybe_string_clone(self.worker_program, allocator)
	copied.allocator = allocator
	return copied
}

arguments_destroy :: proc(self: ^Arguments) {
	delete(self.manifest, self.allocator)
	delete(self.output, self.allocator)
	maybe_string_destroy(&self.filter, self.allocator)
	maybe_string_destroy(&self.worker_program, self.allocator)
	self^ = {}
}

// A test's limit without `--timeout`: 60 s times `scale`, the value of
// `MLN_TEST_TIMEOUT_SCALE`, which CI sets where the target is slow, such as a
// software renderer, as the C ABI suite reads it: a whole number from 1 to 100,
// or else 1.
@(private, require_results)
default_timeout :: proc(scale: Maybe(string)) -> time.Duration {
	factor := support.parse_int(u64, scale.? or_else "") or_else 1
	if factor < 1 || factor > 100 {
		factor = 1
	}
	return time.Duration(60 * factor) * time.Second
}

// What the command line asks for. Free it with `command_destroy`.
Command :: union #no_nil {
	Arguments,
	Command_Help,
}
Command_Help :: struct {}

command_destroy :: proc(self: ^Command) {
	switch &c in self {
	case Arguments:
		arguments_destroy(&c)
	case Command_Help:
	}
	self^ = {}
}

// Parses the command line, `args` without the program name.
//
// Fails with a message for an unknown option, a missing value or a value that
// doesn't parse, and when `--manifest` or `--output` is missing; the text lives
// in temp memory. Returns memory from `allocator`; free it with
// `command_destroy`.
@(require_results)
parse_arguments :: proc(args: []string, allocator := context.allocator) -> (command: Command, err: Maybe(string)) {
	// The value of the option `name`: what follows its `=`, else the next
	// argument.
	option_value :: proc(name: string, inline: Maybe(string), rest: ^[]string) -> (value: string, err: Maybe(string)) {
		if text, ok := inline.?; ok {
			return text, nil
		}
		if len(rest) == 0 {
			return "", fmt.tprintf("%s needs a value", name)
		}
		value = rest[0]
		rest^ = rest[1:]
		return value, nil
	}

	manifest, output: Maybe(string)
	arguments := arguments_make("", "", allocator)
	kept := false
	defer if !kept {
		arguments_destroy(&arguments)
	}
	rest := args
	for len(rest) > 0 {
		name := rest[0]
		rest = rest[1:]
		inline: Maybe(string)
		if before, after, ok := support.split_once(name, "="); ok && strings.has_prefix(before, "--") {
			name, inline = before, after
		}
		switch name {
		case "-h", "--help":
			return Command_Help{}, nil
		case "--self-check":
			arguments.self_check = true
		case "--manifest":
			manifest = option_value(name, inline, &rest) or_return
		case "--output":
			output = option_value(name, inline, &rest) or_return
		case "--filter":
			value := option_value(name, inline, &rest) or_return
			maybe_string_destroy(&arguments.filter, allocator)
			arguments.filter = strings.clone(value, allocator)
		case "--jobs":
			arguments.jobs = number(name, option_value(name, inline, &rest) or_return) or_return
		case "--tile-worker-codec":
			arguments.tile_worker_codec = number(name, option_value(name, inline, &rest) or_return) or_return
		case "--timeout":
			value := option_value(name, inline, &rest) or_return
			seconds, parsed := support.parse_f64(value)
			timeout, fits := support.duration_try_from_secs_f64(seconds)
			if !parsed || !fits {
				return {}, fmt.tprintf("%s takes a number of seconds, not %s", name, quoted(value))
			}
			arguments.timeout = timeout if seconds > 0.0 else nil
		case:
			return {}, fmt.tprintf("unknown option %s", quoted(name))
		}
	}
	manifest_, has_manifest := manifest.?
	if !has_manifest {
		return {}, "--manifest is required"
	}
	output_, has_output := output.?
	if !has_output {
		return {}, "--output is required"
	}
	delete(arguments.manifest, allocator)
	arguments.manifest = strings.clone(manifest_, allocator)
	delete(arguments.output, allocator)
	arguments.output = strings.clone(output_, allocator)
	kept = true
	return arguments, nil
}

@(private = "file", require_results)
number :: proc(name, value: string) -> (n: int, err: Maybe(string)) {
	parsed, ok := support.parse_int(uint, value)
	if !ok {
		return 0, fmt.tprintf("%s takes a whole number, not %s", name, quoted(value))
	}
	// A count past `int` is as many as there can be.
	return support.try_int_cast(int, parsed) or_else max(int), nil
}

// `text` in double quotes, with its control characters and quotes escaped, in
// temp memory.
@(private = "file", require_results)
quoted :: proc(text: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	support.write_rust_debug_str(&b, text)
	return strings.to_string(b)
}

#+test
#+private file
package mln_tools_bench

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"
@(require) import common "mln:tools/common"

@(test)
port__main__parse_reads_every_option :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	options, err := parse(
	{
		"compare",
		"--filter",
		"micro/",
		"--json",
		"--rounds",
		"+12",
		"HEAD",
		"--max-load",
		".5",
		"--own-harness",
		"--base-samples",
		"first",
		"--out",
		"out.json",
		"--from",
		"dir",
		"--images",
		"images",
		"--image",
		"image.png",
		"",
		// A value may look like an option, and the last one of an option counts.
		"--filter",
		"--json",
		"--base-samples",
		"second",
	},
	)
	testing.expect_value(t, err, nil)
	testing.expect(t, slice.equal(options.positional[:], []string{"compare", "HEAD", ""}))
	testing.expect(t, slice.equal(options.filters[:], []string{"micro/", "--json"}))
	testing.expect_value(t, options.json, true)
	testing.expect_value(t, options.rounds, 12)
	testing.expect_value(t, options.max_load, 0.5)
	testing.expect_value(t, options.own_harness, true)
	testing.expect_value(t, options.base_samples, "second")
	testing.expect_value(t, options.out, "out.json")
	testing.expect_value(t, options.from, "dir")
	testing.expect_value(t, options.images, "images")
	testing.expect_value(t, options.image, "image.png")

	// A `usize` that `int` can't hold.
	most, most_err := parse({"--rounds", "18446744073709551615"})
	testing.expect_value(t, most_err, nil)
	testing.expect_value(t, most.rounds, max(int))

	none, none_err := parse(nil)
	testing.expect_value(t, none_err, nil)
	testing.expect_value(t, len(none.positional), 0)
	testing.expect_value(t, len(none.filters), 0)
	testing.expect_value(t, none.json, false)
	testing.expect_value(t, none.rounds, nil)
	testing.expect_value(t, none.max_load, nil)
	testing.expect_value(t, none.own_harness, false)
	testing.expect_value(t, none.base_samples, nil)
	testing.expect_value(t, none.out, nil)
	testing.expect_value(t, none.from, nil)
	testing.expect_value(t, none.images, nil)
	testing.expect_value(t, none.image, nil)
}

// Arguments, and the error that they end with.
Case :: struct {
	args:  []string,
	error: string,
}

// The errors are the oracle's. `USAGE` stands for its text, and `UNKNOWN` for
// the error that ends with it.
@(test)
port__main__errors_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	cases := [?]Case {
		{{}, USAGE},
		{{"-h"}, USAGE},
		{{"list", "--help"}, USAGE},
		{{"list", "a"}, USAGE},
		{{"", "list"}, USAGE},
		{{"LIST"}, USAGE},
		{{"run", "x"}, USAGE},
		{{"baseline", "y", "--out", "x"}, USAGE},
		{{"compare"}, USAGE},
		{{"compare", "a", "b"}, USAGE},
		{{"fixtures", "a"}, USAGE},
		{{"exec"}, USAGE},
		{{"exec", "nope"}, USAGE},
		{{"exec", "a", "b", "c"}, USAGE},
		{{"-"}, "unknown option -\n\n" + USAGE},
		{{"--"}, "unknown option --\n\n" + USAGE},
		{{"--filter=a"}, "unknown option --filter=a\n\n" + USAGE},
		{{"list", "-{}%s"}, "unknown option -{}%s\n\n" + USAGE},
		{{"--filter"}, "--filter needs a value"},
		{{"--rounds"}, "--rounds needs a value"},
		{{"--max-load"}, "--max-load needs a value"},
		{{"--base-samples"}, "--base-samples needs a value"},
		{{"--out"}, "--out needs a value"},
		{{"--from"}, "--from needs a value"},
		{{"--images"}, "--images needs a value"},
		{{"--image"}, "--image needs a value"},
		{{"--rounds", ""}, "--rounds needs a number"},
		{{"--rounds", "-1"}, "--rounds needs a number"},
		{{"--rounds", "1_0"}, "--rounds needs a number"},
		{{"--rounds", "1.0"}, "--rounds needs a number"},
		{{"--rounds", "18446744073709551616"}, "--rounds needs a number"},
		{{"--rounds", "18446744073709551615"}, USAGE},
		{{"--max-load", ""}, "--max-load needs a number"},
		{{"--max-load", "1e"}, "--max-load needs a number"},
		{{"--max-load", "0x1p3"}, "--max-load needs a number"},
		{{"--max-load", "+Infinity"}, USAGE},
		// The first mistake ends the reading.
		{{"--nope", "--rounds"}, "unknown option --nope\n\n" + USAGE},
		{{"run", "--filter", "zzz"}, "no scenario matches the filters"},
		{{"baseline"}, "baseline needs --out <path>"},
		{{"baseline", "--out", "x", "--filter", "zzz"}, "no scenario matches the filters"},
		{{"compare", "HEAD", "--filter", "zzz"}, "no scenario matches the filters"},
		{
			{"compare", "HEAD", "--rounds", "1", "--filter", "micro/queue/timers/"},
			"--rounds 1 can't tell a time's change from noise among 2 scenarios: that takes at least 5 rounds, or " +
			"fewer scenarios (--filter)",
		},
		{{"exec", "nope{}%s", "x", "--image", "y"}, "no scenario nope{}%s"},
	}
	for c in cases {
		err := run(c.args)
		testing.expectf(t, err == c.error, "%q: %v", c.args, err)
	}
}

// Runs the calling test, `name`, again in a process of its own, whose home and
// working directory's repository are its own, and returns what it printed.
rerun :: proc(t: ^testing.T, name: string, loc := #caller_location) -> string {
	// Windows has the user's caches elsewhere than in the home directory.
	VARIABLE :: "LOCALAPPDATA=" when ODIN_OS == .Windows else "HOME="
	home := strings.concatenate({VARIABLE, testkit.temp_dir(t)}, context.temp_allocator)
	child, ok := testkit.child_run(t, {name}, {home, "MLN_ODIN_OUT="}, loc = loc)
	if !ok do return ""
	testing.expectf(t, child.exited && child.exit_code == 0, "%s", child.output, loc = loc)
	return child.output
}

expect_output :: proc(t: ^testing.T, output, expected: string, loc := #caller_location) {
	testing.expectf(t, strings.contains(output, expected), "%s\nis not in\n%s", expected, output, loc = loc)
}

@(test)
port__main__list_prints_the_selected_scenarios :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	if testkit.in_child_run() {
		testing.expect_value(t, run({"list", "--filter", "queue/timers"}), nil)
		testing.expect_value(t, run({"list", "--json", "--filter", "timers/small", "--filter", "timers/large"}), nil)
		testing.expect_value(t, run({"list", "--json", "--filter", "zzz"}), nil)
		return
	}
	SMALL :: "What do the deadlines of 64 requests in flight cost a thread's queue?"
	LARGE :: "What do the deadlines of 4,096 requests in flight cost a thread's queue?"
	expect_output(
		t,
		rerun(t, #procedure),
		"micro/queue/timers/small\n  " +
		SMALL +
		"\nmicro/queue/timers/large\n  " +
		LARGE +
		"\n" +
		`[{"name":"micro/queue/timers/small","kind":"micro","question":"` +
		SMALL +
		`"},{"name":"micro/queue/timers/large","kind":"micro","question":"` +
		LARGE +
		"\"}]\n[]\n",
	)
}

// Warnings and errors of every target reach stderr, and nothing less.
@(test)
port__main__the_log_goes_to_stderr_as_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	if testkit.in_child_run() {
		log_to_stderr()
		support.log_event(.Info, "mln_engine::general", "not shown")
		support.log_event(.Warn, "mln_engine::storage", "tile request failed", {"status", i64(404)}, {"none", nil})
		support.log_event(.Error, "a", "b", {"ratio", f64(2)})
		return
	}
	// The test runner's own log is on another thread: the first line of these may
	// come before it, at the output's start.
	output := strings.concatenate({"\n", rerun(t, #procedure)}, context.temp_allocator)
	expect_output(t, output, "\n WARN mln_engine::storage: tile request failed status=404\n")
	expect_output(t, output, "\nERROR a: b ratio=2.0\n")
	testing.expect(t, !strings.contains(output, "not shown"))
}

// A run refuses a build whose hash maps are seeded at random, as this one's are,
// before it makes the images' directory; so does a scenario's process.
@(test)
port__main__run_and_exec_refuse_a_build_that_is_not_the_drivers :: proc(t: ^testing.T) {
	testkit.begin(t)
	refusal, refused := check_build().?
	if !testing.expect(t, refused) do return
	dir := testkit.temp_dir(t)
	context.allocator = context.temp_allocator
	images, out := join(dir, "images"), join(dir, "out")
	testing.expect_value(t, run({"run", "--filter", "queue/timers/small", "--images", images}), refusal)
	testing.expect(t, !os.exists(images))
	testing.expect_value(t, run({"exec", "micro/queue/timers/small", out, "--image", images}), refusal)
	testing.expect(t, !os.exists(out))
}

@(test)
port__main__fixtures_install_from_the_directory_that_from_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	if testkit.in_child_run() {
		dir := testkit.temp_dir(t)
		missing := fmt.tprintf("%s: %s", join(dir, "fonts/NotoSans-LICENSE.txt"), testkit.MISSING_FILE_TEXT)
		testing.expect_value(t, run({"fixtures", "--from", dir}), missing)
		return
	}
	rerun(t, #procedure)
}

// A build driver whose harness is a shell script that prints the side it is of
// when it runs a scenario, and that knows one scenario.
FAKE_DRIVER :: `#!/bin/sh
RELEASE_FLAGS="-o:speed"
out=${MLN_ODIN_OUT:-$PWD/target}/release
mkdir -p "$out"
cat >"$out/bench" <<'HARNESS'
#!/bin/sh
if [ "$1" = list ]; then
	echo '[{"name":"micro/queue/timers/small"}]'
	exit
fi
echo "ran $2"
cat >"$3" <<JSON
{"scenario":"$2","kind":"micro","harness":"same","environment":{"os":"macos 26.0","arch":"$(uname -m | sed s/arm64/aarch64/)",
"cpu":"c","instruction_counter":null,"gpu":null,"fixtures":null},"metrics":[
{"name":"allocations","kind":"count","unit":"count","value":1000}]}
JSON
HARNESS
chmod +x "$out/bench"
cp "$out/bench" "$out/bench-layout-probe"
for argument; do
	if [ "$argument" = --layout-probe ]; then echo "$out/bench-layout-probe"; exit; fi
done
echo "$out/bench"
`

// Each option of `baseline` and `compare` reaches them, and each prints what it
// found: in a repository of its own, with the shell script above for the harness.
// The harness is a shell script, which Windows doesn't run by its name.
when ODIN_OS != .Windows {
	@(test)
	port__main__baseline_and_compare_take_their_options :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.in_child_run() {
			output := rerun(t, #procedure)
			// Without an option: both scenarios, in text.
			expect_output(t, output, "-- text\n")
			text_, _, _ := support.split_once(output, "-- json\n")
			_, text_, _ = support.split_once(text_, "-- text\n")
			expect_output(t, text_, "micro/queue/timers/small")
			expect_output(t, text_, "micro/queue/timers/large")
			testing.expect(t, !strings.contains(text_, `"base"`))
			// `--json` and `--own-harness`.
			_, json, _ := support.split_once(output, "-- json\n")
			json, _, _ = support.split_once(json, "-- end\n")
			testing.expectf(t, strings.has_prefix(json, "{\n  \"base\": \"HEAD\",\n"), "%s", json)
			expect_output(t, json, "\"only_this\": [\n    \"micro/queue/timers/large\"\n  ]")
			testing.expect(t, strings.has_suffix(json, "\n}\n"))
			// `--base-samples`.
			expect_output(
				t,
				output,
				"/target/baseline.json invalid (expected value at line 1 column 1); building HEAD\n",
			)
			return
		}
		root := testkit.temp_dir(t)
		context.allocator = context.temp_allocator
		git_in :: proc(t: ^testing.T, root: string, args: ..string) {
			command := make([dynamic]string, context.temp_allocator)
			append(&command, "git", "-C", root, "-c", "user.name=mln-bench", "-c", "user.email=mln-bench@localhost")
			append(&command, "-c", "commit.gpgsign=false")
			append(&command, ..args)
			state, _, stderr, err := os.process_exec({command = command[:]}, context.temp_allocator)
			testing.expect(t, err == nil && state.exit_code == 0, string(stderr))
		}
		write :: proc(t: ^testing.T, path, contents: string) {
			testing.expect_value(t, common.make_parent_directory(path), nil)
			testing.expect_value(t, os.write_entire_file(path, contents), nil)
		}
		git_in(t, root, "init", "-q")
		write(t, join(root, ".gitignore"), "/target\n")
		write(t, join(root, "build.sh"), FAKE_DRIVER)
		write(t, join(root, "tools/bench/config.odin"), "// MLN_BENCH_LAYOUT_PROBE")
		git_in(t, root, "add", "-A")
		git_in(t, root, "commit", "-q", "-m", "the ref")
		previous, previous_err := os.get_working_directory(context.temp_allocator)
		testing.expect_value(t, previous_err, nil)
		if !testing.expect_value(t, os.set_working_directory(root), nil) do return
		// The test runner writes its report there.
		defer testing.expect_value(t, os.set_working_directory(previous), nil)

		FILTER :: "micro/queue/timers/"
		fmt.println("-- text")
		testing.expect_value(t, run({"compare", "HEAD", "--filter", FILTER}), nil)
		fmt.println("-- json")
		testing.expect_value(t, run({"compare", "HEAD", "--filter", FILTER, "--own-harness", "--json"}), nil)
		fmt.println("-- end")

		error, failed := run({"compare", "HEAD", "--filter", FILTER, "--rounds", "5", "--max-load", "-1"}).?
		testing.expect(t, failed && strings.contains(error, ", over --max-load -1.0: "), error)
		error, failed = run({"compare", "nope", "--filter", FILTER}).?
		testing.expect(t, failed)

		baseline := join(root, "target/baseline.json")
		testing.expect_value(t, run({"baseline", "--out", baseline, "--filter", FILTER}), nil)
		testing.expect(t, os.exists(baseline))
		// It stands in for the base, if it can be read.
		testing.expect_value(t, os.write_entire_file(baseline, "?"), nil)
		testing.expect_value(t, run({"compare", "HEAD", "--filter", FILTER, "--base-samples", baseline}), nil)
	}
}

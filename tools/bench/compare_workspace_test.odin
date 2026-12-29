#+test
#+private file
package mln_tools_bench

import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"
import common "mln:tools/common"

// Runs `git args` in `dir`, as a committer of its own. Its output is in temp
// memory.
git_in :: proc(t: ^testing.T, dir: string, args: []string, loc := #caller_location) -> string {
	identity := []string {
		"-c",
		"user.name=mln-bench",
		"-c",
		"user.email=mln-bench@localhost",
		"-c",
		"commit.gpgsign=false",
	}
	command := slice.concatenate([][]string{{"git", "-C", dir}, identity, args}, context.temp_allocator)
	state, stdout, stderr, err := os.process_exec({command = command}, context.temp_allocator)
	testing.expect_value(t, err, nil, loc = loc)
	testing.expectf(t, state.exit_code == 0, "git %v: %s", args, string(stderr), loc = loc)
	return support.trim(string(stdout))
}

// The file at `path` in `dir`, in temp memory.
at :: proc(dir, path: string) -> string {
	return support.path_join(dir, path, context.temp_allocator)
}

write :: proc(t: ^testing.T, path: string, contents: string, loc := #caller_location) {
	testing.expect_value(t, common.make_parent_directory(path), nil, loc = loc)
	testing.expect_value(t, os.write_entire_file(path, contents), nil, loc = loc)
}

// In temp memory.
contents :: proc(t: ^testing.T, path: string, loc := #caller_location) -> string {
	data, err := os.read_entire_file(path, context.temp_allocator)
	testing.expect_value(t, err, nil, loc = loc)
	return string(data)
}

@(test)
compare__workspace__tests__prepares_the_refs_tree_with_this_checkouts_harness_or_its_own :: proc(t: ^testing.T) {
	testkit.begin(t)
	root, work := testkit.temp_dir(t), testkit.temp_dir(t)
	context.allocator = context.temp_allocator
	tree := at(work, "tree")
	git_in(t, root, {"init", "-q"})
	write(t, at(root, "Cargo.toml"), "[workspace]\nmembers = [\n  \"crates/*\",\n]\n")
	write(t, at(root, "lib/bench.odin"), "the ref's")
	write(t, at(root, "tools/bench/main.odin"), "the ref's")
	git_in(t, root, {"add", "-A"})
	git_in(t, root, {"commit", "-q", "-m", "the ref"})
	commit := git_in(t, root, {"rev-parse", "HEAD"})
	write(t, at(root, "lib/bench.odin"), "this checkout's")
	write(t, at(root, "tools/bench/main.odin"), "this checkout's")
	write(t, at(root, "tools/bench/new.odin"), "this checkout's")

	module := at(tree, "lib/bench.odin")
	harness := at(tree, "tools/bench/main.odin")
	new_ := at(tree, "tools/bench/new.odin")
	testing.expect_value(t, prepare_tree(root, tree, commit, false), nil)
	testing.expect_value(t, contents(t, module), "the ref's")
	testing.expect_value(t, contents(t, harness), "the ref's")
	testing.expect(t, !os.exists(new_))

	testing.expect_value(t, prepare_tree(root, tree, commit, true), nil)
	testing.expect_value(t, contents(t, module), "this checkout's")
	testing.expect_value(t, contents(t, harness), "this checkout's")
	testing.expect(t, os.exists(new_))

	// The tree of the same commit, used again without the overlay, goes
	// back to the ref's harness.
	testing.expect_value(t, prepare_tree(root, tree, commit, false), nil)
	testing.expect_value(t, contents(t, module), "the ref's")
	testing.expect_value(t, contents(t, harness), "the ref's")
	testing.expect(t, !os.exists(new_))
}

@(test)
compare__workspace__tests__the_overlay_of_a_module_whose_crate_the_ref_lacks_points_to_the_refs_own_harness :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	root, work := testkit.temp_dir(t), testkit.temp_dir(t)
	context.allocator = context.temp_allocator
	tree := at(work, "tree")
	git_in(t, root, {"init", "-q"})
	write(t, at(root, "Cargo.toml"), "[workspace]\nmembers = [\n  \"crates/*\",\n]\n")
	write(t, at(root, "lib/bench.odin"), "the ref's")
	write(t, at(root, "tools/bench/main.odin"), "the ref's")
	git_in(t, root, {"add", "-A"})
	git_in(t, root, {"commit", "-q", "-m", "the ref"})
	commit := git_in(t, root, {"rev-parse", "HEAD"})
	write(t, at(root, "new/bench.odin"), "this checkout's")

	error, failed := prepare_tree(root, tree, commit, true).?
	testing.expect(t, failed)
	testing.expect(t, strings.contains(error, "--own-harness"), error)
	testing.expect_value(t, prepare_tree(root, tree, commit, false), nil)
}

@(test)
compare__workspace__tests__keeps_the_bases_runs_by_commit_and_profile :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	name := samples_name("abc", "codegen-units = 1")
	testing.expect_value(t, name, samples_name("abc", "codegen-units = 1"))
	testing.expect(t, name != samples_name("abc", "codegen-units = 16"))
	testing.expect(t, name != samples_name("abd", "codegen-units = 1"))
}

@(test)
compare__workspace__tests__adds_the_harness_to_the_workspace_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	manifest := "[workspace]\nmembers = [\n  \"crates/*\",\n]\n"
	with, err := with_member(manifest)
	testing.expect_value(t, err, nil)
	testing.expect(t, strings.contains(with, "\"tools/bench\""))
	again, again_err := with_member(with)
	testing.expect_value(t, again_err, nil)
	testing.expect_value(t, again, with)
}

// The harness also embeds the fixture manifest of `upstream/tools/bench`, and a
// library may have several `bench` files.
@(test)
port__compare_workspace__the_overlay_takes_the_fixture_manifest_and_every_bench_file :: proc(t: ^testing.T) {
	testkit.begin(t)
	root, work := testkit.temp_dir(t), testkit.temp_dir(t)
	context.allocator = context.temp_allocator
	tree := at(work, "tree")
	MODULES :: [5]string {
		"a/b/bench_darwin.odin",
		"a/b/bench_stub.odin",
		"lib/bench.odin",
		"lib/bench_2.odin",
		"lib/bench_test.odin",
	}
	OTHERS :: [7]string {
		".cache/x/lib/bench.odin",
		"lib/bench_generated.odin",
		"lib/testdata/bench.odin",
		"tools/bench/bench.odin",
		"tools/bench_snapshot/main.odin",
		"target/lib/bench.odin",
		"upstream/lib/bench.odin",
	}
	git_in(t, root, {"init", "-q"})
	modules, others := MODULES, OTHERS
	for path in modules {
		write(t, at(root, path), "the ref's")
	}
	for path in others {
		write(t, at(root, path), "the ref's")
	}
	write(t, at(root, "lib/bench_3.odin"), "the ref's")
	write(t, at(root, "old/bench.odin"), "the ref's")
	write(t, at(root, FIXTURES), "the ref's")
	git_in(t, root, {"add", "-A"})
	git_in(t, root, {"commit", "-q", "-m", "the ref"})
	commit := git_in(t, root, {"rev-parse", "HEAD"})
	for path in modules {
		write(t, at(root, path), "this checkout's")
	}
	for path in others {
		write(t, at(root, path), "this checkout's")
	}
	write(t, at(root, FIXTURES), "this checkout's")
	testing.expect_value(t, os.remove(at(root, "lib/bench_3.odin")), nil)
	testing.expect_value(t, os.remove(at(root, "old/bench.odin")), nil)

	found, err := bench_modules(root)
	testing.expect_value(t, err, nil)
	testing.expectf(t, slice.equal(found, modules[:]), "%v", found)

	testing.expect_value(t, prepare_tree(root, tree, commit, true), nil)
	for path in modules {
		testing.expect_value(t, contents(t, at(tree, path)), "this checkout's")
	}
	testing.expect_value(t, contents(t, at(tree, FIXTURES)), "this checkout's")
	// `lib`'s files are one module, which would hold declarations of both
	// sides with the commit's third file; a module that only the commit has stays
	// the commit's.
	testing.expect(t, !os.exists(at(tree, "lib/bench_3.odin")))
	testing.expect_value(t, contents(t, at(tree, "old/bench.odin")), "the ref's")
	// The harness's own files are laid over; the libraries' others are not.
	for path in others {
		expected := path == "tools/bench/bench.odin" ? "this checkout's" : "the ref's"
		testing.expect_value(t, contents(t, at(tree, path)), expected)
	}
}

// A build driver that sets no flags is an error.
@(test)
port__compare_workspace__the_release_flags_are_the_build_drivers :: proc(t: ^testing.T) {
	testkit.begin(t)
	root := testkit.temp_dir(t)
	context.allocator = context.temp_allocator
	write(t, at(root, "build.sh"), "#!/bin/sh\nRELEASE_FLAGS=\"-o:speed -disable-assert\"\nbuild() {\n\t:\n}\n")
	flags, err := release_flags(root)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, flags, "-o:speed -disable-assert")

	write(t, at(root, "build.sh"), "#!/bin/sh\n")
	_, none_err := release_flags(root)
	testing.expect(t, none_err != nil)
}

@(test)
port__compare_workspace__a_kept_binary_is_a_copy_that_runs :: proc(t: ^testing.T) {
	testkit.begin(t)
	work := testkit.temp_dir(t)
	context.allocator = context.temp_allocator
	built, kept := at(work, "built"), at(work, "bin/kept")
	executable := os.Permissions_Read_All + os.Permissions_Execute_All + {.Write_User}
	testing.expect_value(t, os.write_entire_file(built, "one", executable), nil)
	path, err := keep_binary(built, kept)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, path, kept)
	testing.expect_value(t, contents(t, kept), "one")
	info, info_err := os.stat(kept, context.temp_allocator)
	testing.expect_value(t, info_err, nil)
	// On Windows its name says that it is a program.
	testing.expect(t, .Execute_User in info.mode || ODIN_OS == .Windows)

	testing.expect_value(t, os.write_entire_file(built, "two", executable), nil)
	_, again_err := keep_binary(built, kept)
	testing.expect_value(t, again_err, nil)
	testing.expect_value(t, contents(t, kept), "two")
}

// Files that an earlier comparison's harness left out of a module that this
// checkout no longer has come back with it.
@(test)
port__compare_workspace__a_module_only_the_ref_has_gets_all_its_files_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	root, work := testkit.temp_dir(t), testkit.temp_dir(t)
	context.allocator = context.temp_allocator
	tree := at(work, "tree")
	MODULES :: [2]string{"lib/bench.odin", "lib/bench_2.odin"}
	git_in(t, root, {"init", "-q"})
	for path in MODULES {
		write(t, at(root, path), "the ref's")
	}
	write(t, at(root, "tools/bench/main.odin"), "the ref's")
	git_in(t, root, {"add", "-A"})
	git_in(t, root, {"commit", "-q", "-m", "the ref"})
	commit := git_in(t, root, {"rev-parse", "HEAD"})

	write(t, at(root, "lib/bench.odin"), "this checkout's")
	testing.expect_value(t, os.remove(at(root, "lib/bench_2.odin")), nil)
	testing.expect_value(t, prepare_tree(root, tree, commit, true), nil)
	testing.expect_value(t, contents(t, at(tree, "lib/bench.odin")), "this checkout's")
	testing.expect(t, !os.exists(at(tree, "lib/bench_2.odin")))

	testing.expect_value(t, os.remove(at(root, "lib/bench.odin")), nil)
	testing.expect_value(t, prepare_tree(root, tree, commit, true), nil)
	for path in MODULES {
		testing.expect_value(t, contents(t, at(tree, path)), "the ref's")
	}
}

// `build` runs the build driver of the checkout that compares, for the
// collection of the tree it builds.
@(test)
port__compare_workspace__the_checkouts_build_driver_builds_a_tree :: proc(t: ^testing.T) {
	testkit.begin(t)
	root, work := testkit.temp_dir(t), testkit.temp_dir(t)
	context.allocator = context.temp_allocator
	driver := at(root, "build.sh")
	write(
		t,
		driver,
		"echo \"$*, out ${MLN_ODIN_OUT}\" >arguments\n" +
		"echo compiling\n" +
		"echo \"$MLN_ODIN_OUT/release/bench\"\n",
	)
	collection := at(work, "tree")
	binary, err := build(root, collection, at(work, "target"), "layout-probe")
	testing.expect_value(t, err, nil)
	testing.expect_value(t, binary, at(work, "target/release/bench"))
	// The driver runs in the checkout.
	expected := strings.concatenate(
		{"--root ", collection, " bench --build --layout-probe, out ", at(work, "target"), "\n"},
		context.temp_allocator,
	)
	testing.expect_value(t, contents(t, at(root, "arguments")), expected)

	write(t, driver, "true\n")
	_, silent_err := build(root, collection, at(work, "target"), nil)
	gave_no := strings.concatenate({"building ", collection, " gave no mln-bench binary"}, context.temp_allocator)
	testing.expect_value(t, silent_err, gave_no)

	write(t, driver, "echo broken\nexit 3\n")
	_, broken_err := build(root, collection, at(work, "target"), nil)
	failed := strings.concatenate({"building ", collection, " failed"}, context.temp_allocator)
	testing.expect_value(t, broken_err, failed)
}

// A build driver whose harness is a shell script. The copy of it that is this
// checkout's (`bench`) counts 10% more allocations than
// the base's (`base`), a longer wall time, and 1.5% more instructions, where the
// layout probe (`probe`) has 1% more. Each run adds a line to runs.log in the
// checkout, the comparison's working directory.
FAKE_DRIVER :: `#!/bin/sh
RELEASE_FLAGS="-o:speed"
out=${MLN_ODIN_OUT:-$PWD/target}/release
mkdir -p "$out"
bin=$out/bench
for argument; do
	if [ "$argument" = --layout-probe ]; then bin=$out/bench-layout-probe; fi
done
cat >"$bin" <<'HARNESS'
#!/bin/sh
side=${0##*/}
if [ "$1" = list ]; then
	echo "list $*" >>runs.log
	echo '[{"name":"micro/queue/timers/old"},{"name":"micro/queue/timers/small"}]'
	exit
fi
echo "$side ${2##*/}" >>runs.log
harness=same instructions=1000 allocations=1000 wall=10
case $side in
probe | baseline-probe) instructions=1010 ;;
bench) instructions=1015 allocations=1100 wall=11 ;;
esac
cat >"$3" <<JSON
{"scenario":"$2","kind":"micro","harness":"$harness","environment":{"os":"macos 26.0","arch":"$(uname -m | sed s/arm64/aarch64/)",
"cpu":"c","instruction_counter":"i","gpu":null,"fixtures":null},"metrics":[
{"name":"instructions","kind":"count","unit":"count","value":$instructions},
{"name":"allocations","kind":"count","unit":"count","value":$allocations},
{"name":"wall","kind":"time","unit":"ms","value":$wall}]}
JSON
HARNESS
chmod +x "$bin"
echo "$bin"
`

// Runs `compare` with `options`, and expects of each scenario it compared that its
// counts come from `base_runs` and `candidate_runs` runs and that its metrics
// `moved` went up, no others; and that `log_` is all that ran. The caller frees the
// comparison.
expect_comparison :: proc(
	t: ^testing.T,
	options: Compare_Options,
	base_runs, candidate_runs: int,
	moved: []string,
	log_: string,
	loc := #caller_location,
) -> (
	comparison: Comparison,
	ok: bool,
) {
	options := options
	testing.expect_value(t, os.write_entire_file("runs.log", ""), nil, loc = loc)
	err: Maybe(string)
	comparison, err = compare(&options)
	if !testing.expect_value(t, err, nil, loc = loc) {
		return comparison, false
	}
	for scenario in comparison.scenarios {
		testing.expect_value(t, scenario.not_comparable, nil, loc = loc)
		testing.expect_value(t, scenario.base_runs, base_runs, loc = loc)
		testing.expect_value(t, scenario.candidate_runs, candidate_runs, loc = loc)
		names := make([dynamic]string, context.temp_allocator)
		for metric in scenario.metrics {
			if metric.moved != nil {
				testing.expect_value(t, metric.moved, Moved.More, loc = loc)
				append(&names, metric.name)
			}
		}
		testing.expectf(t, slice.equal(names[:], moved), "%s: %v", scenario.scenario, names, loc = loc)
	}
	testing.expect_value(t, contents(t, "runs.log"), log_, loc = loc)
	return comparison, true
}

// `compare` and `record_baseline` from end to end, in a repository of its own and
// with the shell script above for the harness: what runs, in what order, and what
// the kept runs save.
@(test)
port__compare_workspace__a_comparison_builds_and_runs_both_sides :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The layout probe is only for a system that counts instructions.
	_, counted := instruction_counter()
	if !testkit.require_service(t, counted, "an instruction counter") {
		return
	}
	if !testkit.in_child_run() {
		// Its working directory is the repository, and its machine-wide lock is in
		// a home of its own.
		home := strings.concatenate({"HOME=", testkit.temp_dir(t)}, context.temp_allocator)
		run, ok := testkit.child_run(t, {#procedure}, {home, "MLN_ODIN_OUT="})
		if !ok do return
		testing.expectf(t, run.exited && run.exit_code == 0, "%s", run.output)
		return
	}
	root := testkit.temp_dir(t)
	context.allocator = context.temp_allocator
	git_in(t, root, {"init", "-q"})
	write(t, at(root, ".gitignore"), "/target\n/runs.log\n")
	write(t, at(root, "build.sh"), FAKE_DRIVER)
	write(t, at(root, "tools/bench/config.odin"), "// MLN_BENCH_LAYOUT_PROBE")
	git_in(t, root, {"add", "-A"})
	git_in(t, root, {"commit", "-q", "-m", "the ref"})
	commit := git_in(t, root, {"rev-parse", "HEAD"})
	previous, previous_err := os.get_working_directory(context.temp_allocator)
	testing.expect_value(t, previous_err, nil)
	if !testing.expect_value(t, os.set_working_directory(root), nil) do return
	// The test runner writes its report there.
	defer testing.expect_value(t, os.set_working_directory(previous), nil)

	filters := make([dynamic]string)
	append(&filters, "micro/queue/timers/")
	options := Compare_Options {
		base     = "HEAD",
		filters  = filters,
		max_load = 1e9,
	}

	// The side that goes first alternates; the base runs until its noise is
	// known, and this checkout again as its allocations changed.
	first, first_ok := expect_comparison(
		t,
		options,
		3,
		3,
		{"allocations"},
		"base small\nbench small\nprobe small\nbase small\nbase small\nbench small\nbench small\n" +
		"bench large\nbase large\nprobe large\nbase large\nbase large\nbench large\nbench large\n",
	)
	if !first_ok do return
	testing.expect_value(t, first.base, "HEAD")
	testing.expect_value(t, first.base_commit, commit)
	testing.expect_value(t, first.harness, "same")
	testing.expect_value(t, first.base_harness, "same")
	testing.expect_value(t, first.rounds, nil)
	testing.expect_value(t, first.load, nil)
	if testing.expect_value(t, len(first.scenarios), 2) {
		testing.expect_value(t, first.scenarios[0].scenario, "micro/queue/timers/small")
		testing.expect_value(t, first.scenarios[1].scenario, "micro/queue/timers/large")
		testkit.expect_abs_diff_eq(t, first.scenarios[0].metrics[0].noise.? or_else 0.0, 0.01, epsilon = 1e-9)
	}

	// The base's kept runs and its probe's save all but one, and the scenarios are
	// those that both harnesses have.
	options.own_harness = true
	second, second_ok := expect_comparison(
		t,
		options,
		4,
		3,
		{"allocations"},
		"list list --json --filter micro/queue/timers/\n" + "base small\nbench small\nbench small\nbench small\n",
	)
	if !second_ok do return
	testing.expect_value(t, len(second.scenarios), 1)
	testing.expect(t, slice.equal(second.only_base[:], []string{"micro/queue/timers/old"}))
	testing.expect(t, slice.equal(second.only_this[:], []string{"micro/queue/timers/large"}))

	// Rounds of the one scenario both have, in ABBA order after the warm-up; the
	// base keeps its eight latest runs.
	options.rounds = 5
	third, third_ok := expect_comparison(
		t,
		options,
		9,
		5,
		{"allocations", "wall"},
		"list list --json --filter micro/queue/timers/\n" +
		"base small\nbench small\n" +
		"base small\nbench small\nbench small\nbase small\nbench small\nbase small\nbase small\nbench small\n" +
		"base small\nbench small\n",
	)
	if !third_ok do return
	testing.expect_value(t, third.rounds, 5)
	testing.expect(t, third.load != nil)
	kept_path := at(root, "target/bench-compare/samples")
	kept := read_samples(at(kept_path, samples_name(commit, "-o:speed")))
	testing.expect_value(t, len(samples_entry(&kept, "micro/queue/timers/small")), 8)

	options.rounds, options.own_harness = 3, false
	_, few_err := compare(&options)
	testing.expect_value(
		t,
		few_err,
		"--rounds 3 can't tell a time's change from noise among 2 scenarios: that takes at least 5 rounds, or fewer " +
		"scenarios (--filter)",
	)

	// A recorded baseline stands in for the base.
	options.rounds = nil
	testing.expect_value(t, os.write_entire_file("runs.log", ""), nil)
	path := at(root, "target/out/baseline.json")
	testing.expect_value(t, record_baseline(options.filters[:], path), nil)
	testing.expect_value(
		t,
		contents(t, "runs.log"),
		"baseline small\nbaseline small\nbaseline small\nbaseline large\nbaseline large\nbaseline large\n" +
		"baseline-probe small\nbaseline-probe large\n",
	)
	options.base_samples = path
	fourth, _ := expect_comparison(
		t,
		options,
		3,
		3,
		{"allocations"},
		"bench small\nbench small\nbench small\nbench large\nbench large\nbench large\n",
	)
	testing.expect_value(t, fourth.base_commit, commit)
	testing.expect_value(t, len(fourth.scenarios), 2)
}

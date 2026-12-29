// Runs expression tests: each an expression, the inputs it evaluates for, and
// what it parses, serializes and evaluates to, in the format of the MapLibre
// Style Spec's expression tests.
//
// The tests come in suites, each a directory of tests in `tests/`, each test a
// directory with a `test.json`: `testdata/style-spec`, the style spec's, and
// `testdata/mln-rs`, mln-rs's own. A test's id is its directory's path under
// `tests/`.
//
// A file that isn't as it should be is an error, whose text says what is
// missing.
package mln_tools_expression_test

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

import mln_style "mln:style"
import "mln:support"
import common "mln:tools/common"

// mln-rs's `tools/expression-test` in the repository that `MLN_TEST_REPO_ROOT`
// names, as `support/testkit` finds a crate's files, else in the one this was
// compiled from. Returns memory from `allocator`.
@(private = "file")
package_directory :: proc(allocator: runtime.Allocator) -> string {
	root := os.get_env("MLN_TEST_REPO_ROOT", context.temp_allocator)
	if root == "" {
		// <repo>/tools/expression_test
		root = os.dir(os.dir(strings.trim_right(#directory, "/")))
	}
	return support.path_join(root, "upstream/tools/expression-test", allocator)
}

// The suites of the package: the style spec's, which `mise run deps:style-spec`
// downloads, and mln-rs's own, checked in.
//
// Returns memory from `allocator`: free each path, then the array, with
// `delete`.
@(require_results)
suites :: proc(allocator := context.allocator) -> []string {
	directory := package_directory(context.temp_allocator)
	testdata := support.path_join(directory, "testdata", context.temp_allocator)
	result := make([dynamic]string, 0, 2, allocator)
	for suite in ([?]string{"style-spec", "mln-rs"}) {
		append(&result, support.path_join(testdata, suite, allocator))
	}
	return result[:]
}

// The `test.json` files under `dir`, sorted. Each path added to `found` is
// from the allocator of `found`.
@(private = "file")
find_tests :: proc(dir: string, found: ^[dynamic]string) {
	entries, err := os.read_directory_by_path(dir, -1, context.temp_allocator)
	if err != nil {
		return
	}
	paths := make([dynamic]string, 0, len(entries), context.temp_allocator)
	for entry in entries {
		append(&paths, support.path_join(dir, entry.name, context.temp_allocator))
	}
	// The paths of one directory order as their file names do.
	slice.sort(paths[:])
	for path in paths {
		if os.is_directory(path) {
			find_tests(path, found)
		} else if strings.has_suffix(path, "/test.json") {
			append(found, strings.clone(path, found.allocator))
		}
	}
}

// Runs the tests of `suites_` whose ids contain `filter`. `verbose` prints each
// test's result. The tests expect `en-US` of an expression that names no
// locale, so that becomes the process's default locale.
//
// Fails when a suite has no tests, or the process's default locale was set to
// another before; the error text lives in temp memory. Returns memory from
// `allocator`; free it with `test_stats_destroy`.
@(require_results)
run :: proc(
	suites_: []string,
	filter: Maybe(string),
	verbose: bool,
	allocator := context.allocator,
) -> (
	stats: Test_Stats,
	err: Maybe(string),
) {
	if message, failed := mln_style.set_default_locale("en-US").?; failed {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "the default locale: ")
		support.write_rust_debug_str(&b, message)
		return {}, strings.to_string(b)
	}
	stats = Test_Stats {
		passed  = make([dynamic]Test_Run_Output, allocator),
		failed  = make([dynamic]Test_Run_Output, allocator),
		errored = make([dynamic]Test_Run_Output, allocator),
	}
	for suite in suites_ {
		root := support.path_join(suite, "tests", context.temp_allocator)
		paths := make([dynamic]string, context.temp_allocator)
		find_tests(root, &paths)
		// The style spec's suite is downloaded, not checked in.
		if len(paths) == 0 {
			test_stats_destroy(&stats)
			return {}, fmt.tprintf("no tests in %s: `mise deps install --force style-spec` downloads the style spec's tests", root)
		}
		for path in paths {
			// What one test leaves in temp memory goes with it.
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(allocator == context.temp_allocator)
			dir := strings.trim_suffix(path, "/test.json")
			relative := strings.trim_prefix(strings.trim_prefix(dir, root), "/")
			id := support.string_from_utf8_lossy(transmute([]u8)relative)
			if substring, ok := filter.?; ok && !strings.contains(id, substring) {
				continue
			}
			output: Test_Run_Output
			data, error := parse_test_data(path, allocator)
			if error == nil {
				panic_: Maybe(string)
				output, panic_ = run_expression_test(&data, id, allocator)
				if message, panicked := panic_.?; panicked {
					error = fmt.tprintf("The test panicked: %s", message)
				}
				test_data_destroy(&data)
			}
			message, errored := error.?
			switch {
			case errored:
				if verbose {
					fmt.printfln("* errored %s\n%s", id, message) // lint: stderr (tool output)
				}
				output = test_run_output_default(allocator)
				output.id = strings.clone(id, allocator)
				output.text = strings.clone(message, allocator)
				append(&stats.errored, output)
			case output.passed:
				if verbose {
					fmt.printfln("* passed %s", id) // lint: stderr (tool output)
				}
				append(&stats.passed, output)
			case:
				if verbose {
					fmt.printf("* failed %s\n%s", id, output.text) // lint: stderr (tool output)
				}
				append(&stats.failed, output)
			}
		}
	}
	return stats, nil
}

// Whether the target formats numbers and compares strings with ICU4X, which lacks
// some units, rather than the platform's own locale support. None does.
@(private = "file")
ICU4X :: false

// The entries of the package's `expected_failures.txt` for this target: a
// test's id, or one of its inputs as `<id>#<index>`, the 0-based index into its
// `inputs`. An entry that ends in `[icu4x]` fails only on targets that use
// ICU4X. Sorted, each entry once.
//
// Fails when the file doesn't read; the error text lives in temp memory.
// Returns memory from `allocator`: free each entry, then the array, with
// `delete`.
@(require_results)
expected_failures :: proc(allocator := context.allocator) -> (entries: []string, err: Maybe(string)) {
	directory := package_directory(context.temp_allocator)
	path := support.path_join(directory, "expected_failures.txt", context.temp_allocator)
	text, read_err := common.read_text(path, context.temp_allocator)
	if message, failed := read_err.?; failed {
		return nil, fmt.tprintf("expected_failures.txt: %s", message)
	}
	list := make([dynamic]string, allocator)
	for line in strings.split(text, "\n", context.temp_allocator) {
		trimmed := support.trim(line)
		if trimmed == "" || strings.has_prefix(trimmed, "#") {
			continue
		}
		entry := strings.trim_suffix(trimmed, "[icu4x]")
		if len(entry) < len(trimmed) {
			if !ICU4X {
				continue
			}
			entry = support.trim(entry)
		}
		i, found := slice.binary_search(list[:], entry)
		if !found {
			inject_at(&list, i, strings.clone(entry, allocator))
		}
	}
	return list[:], nil
}

// The entries of an expected failures list that `test` fails: the whole
// test, or the inputs it evaluates differently when only inputs differ.
//
// Returns memory from `allocator`: free each entry, then the array, with
// `delete`.
@(require_results)
failures :: proc(test: ^Test_Run_Output, allocator := context.allocator) -> []string {
	result := make([dynamic]string, 0, max(len(test.failed_inputs), 1), allocator)
	if len(test.failed_inputs) == 0 {
		append(&result, strings.clone(test.id, allocator))
	} else {
		for input in test.failed_inputs {
			append(&result, fmt.aprintf("%s#%d", test.id, input, allocator = allocator))
		}
	}
	return result[:]
}

// Whether `expected`, sorted as `expected_failures` returns it, lists every
// failure of `test`.
@(require_results)
failed_as_expected :: proc(test: ^Test_Run_Output, expected: []string) -> bool {
	if _, listed := slice.binary_search(expected, test.id); listed {
		return true
	}
	for failure in failures(test, context.temp_allocator) {
		if _, listed := slice.binary_search(expected, failure); !listed {
			return false
		}
	}
	return true
}

print_stats :: proc(stats: ^Test_Stats) {
	count := test_stats_test_count(stats)
	percent :: proc(n, count: int) -> f64 {
		return 0.0 if count == 0 else 100.0 * f64(n) / f64(count)
	}
	Outcome :: struct {
		tests: []Test_Run_Output, // Borrowed: valid until `stats` changes.
		what:  string,
	}
	for outcome in ([?]Outcome{{stats.passed[:], "passed"}, {stats.failed[:], "failed"}, {stats.errored[:], "errored"}}) {
		n := len(outcome.tests)
		if n != 0 {
			fmt.printfln("%d %s (%.1f%%)", n, outcome.what, percent(n, count)) // lint: stderr, fmt-verb (tool output)
		}
	}
}

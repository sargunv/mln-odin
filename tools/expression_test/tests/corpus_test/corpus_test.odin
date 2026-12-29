#+test
#+private file
// Runs every expression test of the suites. The test fails on a test that fails
// but isn't listed in expected_failures.txt, which names a whole test
// (`to-color/oklch`) or one of its inputs by index (`to-color/oklch#3`), and on
// a listed one that passes.
package mln_tools_expression_test_tests_corpus_test

import "core:fmt"
import "core:log"
import "core:slice"
import "core:strings"
import "core:testing"

import mln_style "mln:style"
import "mln:support/testkit"
import expression_test "mln:tools/expression_test"

@(test)
expression_corpus :: proc(t: ^testing.T) {
	testkit.begin(t)
	suites := expression_test.suites()
	defer delete_strings(suites)
	stats, run_err := expression_test.run(suites[:], nil, false)
	defer expression_test.test_stats_destroy(&stats)
	if message, failed := run_err.?; failed {
		testing.expectf(t, false, "%s", message)
		return
	}
	expression_test.print_stats(&stats)

	// Sorted.
	expected, expected_err := expression_test.expected_failures()
	defer delete_strings(expected)
	if message, failed := expected_err.?; failed {
		testing.expectf(t, false, "%s", message)
		return
	}

	check := corpus_check(&stats, expected)
	if !testing.expectf(
		t,
		len(check.typed_mismatches) == 0,
		"typed evaluation disagrees:\n%s",
		strings.join(check.typed_mismatches[:], "\n", context.temp_allocator),
	) {
		return
	}

	fmt.printfln(
		"expression corpus: %d of %d passed (%d failed, %d errored); %d expected failures",
		len(stats.passed),
		expression_test.test_stats_test_count(&stats),
		len(stats.failed),
		len(stats.errored),
		len(expected),
	)
	for id in check.newly_passing {
		fmt.printfln("now passing (remove from expected_failures.txt): %s", id)
	}
	if !mln_style.HAS_LOCALE_SERVICES {
		// Those that need the system's locale data, which the library has none of.
		kept := 0
		for regression in check.regressions {
			if strings.contains(regression.test.text, "locale services are unsupported") {
				log.infof("skipping %s: no locale services on this system", regression.test.id)
			} else {
				check.regressions[kept] = regression
				kept += 1
			}
		}
		resize(&check.regressions, kept)
	}
	for regression in check.regressions {
		unexpected := strings.join(regression.unexpected[:], ", ", context.temp_allocator)
		fmt.printfln("* REGRESSION %s\n%s", unexpected, regression.test.text)
	}
	if !testing.expectf(t, len(check.regressions) == 0, "%d expression tests regressed", len(check.regressions)) {
		return
	}
	testing.expectf(t, len(check.newly_passing) == 0, "%d expected failures pass", len(check.newly_passing))
}

// The suites' own lists reach neither an entry for one input nor a typed
// mismatch nor a test that errors on macOS, so the tests below check how
// `corpus_check` treats them.

@(test)
port__corpus_test__reports_each_failure_the_list_lacks :: proc(t: ^testing.T) {
	testkit.begin(t)
	stats: expression_test.Test_Stats
	stats.passed = outputs({id = "passes"})
	stats.failed = outputs(
	{id = "listed"},
	{id = "listed-whole", failed_inputs = indices(1, 4)},
	{id = "listed-in-part", failed_inputs = indices(0, 2, 10)},
	{id = "listed-by-input", failed_inputs = indices(3)},
	// An entry for an input doesn't cover the whole test.
	{id = "input-listed"},
	)
	stats.errored = outputs({id = "errors"}, {id = "errors-as-listed"})
	expected := []string {
		"errors-as-listed",
		"input-listed#0",
		"listed",
		"listed-by-input#3",
		"listed-in-part#2",
		"listed-whole",
	}

	check := corpus_check(&stats, expected)
	if !testing.expect_value(t, len(check.regressions), 3) {
		return
	}
	expect_strings(t, check.regressions[0].unexpected[:], {"listed-in-part#0", "listed-in-part#10"})
	testing.expect(t, check.regressions[0].test == &stats.failed[2])
	expect_strings(t, check.regressions[1].unexpected[:], {"input-listed"})
	testing.expect(t, check.regressions[1].test == &stats.failed[4])
	expect_strings(t, check.regressions[2].unexpected[:], {"errors"})
	testing.expect(t, check.regressions[2].test == &stats.errored[0])
	expect_strings(t, check.newly_passing[:], {"input-listed#0"})
	expect_strings(t, check.typed_mismatches[:], {})
}

@(test)
port__corpus_test__reports_each_listed_entry_that_passes :: proc(t: ^testing.T) {
	testkit.begin(t)
	stats: expression_test.Test_Stats
	stats.passed = outputs({id = "passes"}, {id = "passes-by-input"})
	stats.failed = outputs(
		{id = "fails"},
		{id = "fails-inputs", failed_inputs = indices(1)},
		{id = "fails-inputs-whole", failed_inputs = indices(0)},
	)
	stats.errored = outputs({id = "errors"}, {id = "errors-by-input"})
	expected := []string {
		"errors",
		"errors-by-input",
		"errors-by-input#0",
		"fails",
		"fails-inputs#0",
		"fails-inputs#1",
		"fails-inputs-whole",
		// A test that didn't run, as with a suite that isn't there.
		"not-run",
		"not-run#1",
		"passes",
		"passes-by-input#0#1",
	}

	check := corpus_check(&stats, expected)
	expect_strings(t, check.newly_passing[:], {"errors-by-input#0", "fails-inputs#0", "passes", "passes-by-input#0#1"})
	testing.expect_value(t, len(check.regressions), 0)
}

@(test)
port__corpus_test__reports_the_typed_mismatches_of_every_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	stats: expression_test.Test_Stats
	stats.passed = outputs({id = "passes", typed_mismatches = strings_of("input 0: a", "input 1: b")}, {id = "agrees"})
	stats.failed = outputs({id = "fails", typed_mismatches = strings_of("input 2: 100%d")})
	stats.errored = outputs({id = "errors", typed_mismatches = strings_of("input 3: c")})

	check := corpus_check(&stats, {"errors", "fails"})
	expect_strings(
		t,
		check.typed_mismatches[:],
		{"passes: input 0: a", "passes: input 1: b", "fails: input 2: 100%d", "errors: input 3: c"},
	)
	testing.expect_value(t, len(check.regressions), 0)
	testing.expect_value(t, len(check.newly_passing), 0)
}

// What a run gets wrong.
Corpus_Check :: struct {
	regressions:      [dynamic]Regression,
	typed_mismatches: [dynamic]string,
	newly_passing:    [dynamic]string,
}

Regression :: struct {
	unexpected: [dynamic]string,
	test:       ^expression_test.Test_Run_Output, // Borrowed: valid until `stats` is destroyed.
}

// Compares the tests of `stats` with the sorted entries `expected`. The result
// lives in temp memory, and borrows from `stats` and `expected`.
corpus_check :: proc(stats: ^expression_test.Test_Stats, expected: []string) -> Corpus_Check {
	regressions := make([dynamic]Regression, context.temp_allocator)
	failing := make(map[string]struct{}, context.temp_allocator)
	for tests in ([?][]expression_test.Test_Run_Output{stats.failed[:], stats.errored[:]}) {
		for &test in tests {
			failures := expression_test.failures(&test, context.temp_allocator)
			unexpected := make([dynamic]string, context.temp_allocator)
			for failure in failures {
				if !contains(expected, test.id) && !contains(expected, failure) {
					append(&unexpected, failure)
				}
			}
			if len(unexpected) > 0 {
				append(&regressions, Regression{unexpected, &test})
			}
			failing[test.id] = {}
			for failure in failures {
				failing[failure] = {}
			}
		}
	}

	checked := make(map[string]struct{}, context.temp_allocator)
	typed_mismatches := make([dynamic]string, context.temp_allocator)
	for tests in ([?][]expression_test.Test_Run_Output{stats.passed[:], stats.failed[:], stats.errored[:]}) {
		for test in tests {
			for mismatch in test.typed_mismatches {
				append(&typed_mismatches, fmt.tprintf("%s: %s", test.id, mismatch))
			}
			checked[test.id] = {}
		}
	}

	newly_passing := make([dynamic]string, context.temp_allocator)
	for entry in expected {
		hash := strings.index_byte(entry, '#')
		id := entry if hash < 0 else entry[:hash]
		if id in checked && entry not_in failing {
			append(&newly_passing, entry)
		}
	}
	return Corpus_Check{regressions, typed_mismatches, newly_passing}
}

// Outputs of a made-up run, in temp memory.
outputs :: proc(tests: ..expression_test.Test_Run_Output) -> [dynamic]expression_test.Test_Run_Output {
	return slice.clone_to_dynamic(tests, context.temp_allocator)
}

indices :: proc(inputs: ..int) -> [dynamic]int {
	return slice.clone_to_dynamic(inputs, context.temp_allocator)
}

strings_of :: proc(texts: ..string) -> [dynamic]string {
	return slice.clone_to_dynamic(texts, context.temp_allocator)
}

expect_strings :: proc(t: ^testing.T, actual, expected: []string, loc := #caller_location) {
	testing.expectf(t, slice.equal(actual, expected), "expected %v, got %v", expected, actual, loc = loc)
}

// Whether the sorted `entries` have `entry`.
contains :: proc(entries: []string, entry: string) -> bool {
	_, found := slice.binary_search(entries, entry)
	return found
}

// Frees each string, then the array.
delete_strings :: proc(strings_: []string) {
	for s in strings_ {
		delete(s, context.allocator)
	}
	delete(strings_, context.allocator)
}

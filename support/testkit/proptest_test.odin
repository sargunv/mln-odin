#+test
#+private file
package mln_support_testkit

import "core:log"
import "core:math/rand"
import "core:strings"
import "core:testing"

@(private = "file")
Draws :: struct {
	first: [dynamic]u64,
}

// Draws one value per case.
@(private = "file")
record_cases :: proc(t: ^testing.T, cases: int, draws: ^Draws) {
	proptest(t, cases, proc(t: ^testing.T, draws: ^Draws) {
			append(&draws.first, rand.uint64())
		}, draws)
}

// Every case runs, each with its own generator; the same test draws the same
// cases again under the same runner seed.
@(test)
port__testkit__proptest_runs_each_case_with_its_own_seed :: proc(t: ^testing.T) {
	begin(t)
	a, b: Draws
	defer delete(a.first)
	defer delete(b.first)
	record_cases(t, 64, &a)
	record_cases(t, 64, &b)
	testing.expect_value(t, len(a.first), 64)
	distinct_draws := make(map[u64]struct{}, context.temp_allocator)
	for draw, i in a.first {
		distinct_draws[draw] = {}
		testing.expectf(t, draw == b.first[i], "case %d drew %v, then %v", i, draw, b.first[i])
	}
	testing.expect_value(t, len(distinct_draws), 64)
	testing.expect(t, !testing.failed(t))
}

// A body without captures.
@(test)
port__testkit__proptest_runs_a_plain_body :: proc(t: ^testing.T) {
	begin(t)
	proptest(t, 16, proc(t: ^testing.T) {
		n := rand.int_range(1, 8)
		testing.expect(t, n >= 1 && n < 8)
	})
}

// The first failing case stops the loop and is reported with its seed; that
// seed in `MLN_PROPTEST_SEED` replays exactly that case, alone.
@(test)
port__testkit__proptest_reports_and_replays_the_failing_case :: proc(t: ^testing.T) {
	begin(t)
	run, ok := child_run(t, {"port__testkit__fixture__property_fails_sometimes"})
	if !ok {
		return
	}
	testing.expectf(t, run.exited && run.exit_code == 1, "the child exited with %d:\n%s", run.exit_code, run.output)
	expect_output(t, run, "of 256 failed (seed 0x")
	_, _, after := strings.partition(run.output, "rerun it alone with MLN_PROPTEST_SEED=")
	seed, _, _ := strings.partition(after, "\n")
	seed = strings.trim_space(seed)
	if !testing.expectf(t, strings.has_prefix(seed, "0x"), "no seed reported:\n%s", run.output) {
		return
	}
	// The fixture logs each case it runs: the loop stopped at the first 3.
	testing.expect_value(t, strings.count(run.output, "fixture case drew 3"), 1)

	replay, replay_ok := child_run(
		t,
		{"port__testkit__fixture__property_fails_sometimes"},
		{strings.concatenate({PROPTEST_SEED_ENV + "=", seed}, context.temp_allocator)},
	)
	if !replay_ok {
		return
	}
	testing.expectf(
		t,
		replay.exited && replay.exit_code == 1,
		"the replay exited with %d:\n%s",
		replay.exit_code,
		replay.output,
	)
	expect_output(t, replay, strings.concatenate({"case 1 of 1 failed (seed ", seed, ")"}, context.temp_allocator))
	testing.expect_value(t, strings.count(replay.output, "fixture case drew"), 1)
	expect_output(t, replay, "fixture case drew 3")
}

// Fails on the cases that draw 3, a quarter of them.
@(test)
port__testkit__fixture__property_fails_sometimes :: proc(t: ^testing.T) {
	begin(t)
	if !in_child_run() {
		return
	}
	proptest(t, 256, proc(t: ^testing.T) {
		n := rand.int_max(4)
		log.infof("fixture case drew %d", n)
		testing.expect(t, n != 3)
	})
}

// A case that never returns (here it ends the test with `fail_now`) is
// reported from the test's cleanup.
@(test)
port__testkit__proptest_reports_a_case_that_does_not_finish :: proc(t: ^testing.T) {
	begin(t)
	if !require_service(t, HAS_THREAD_END, "the end of another thread") {
		return
	}
	run, ok := child_run(t, {"port__testkit__fixture__property_case_ends_the_test"})
	if !ok {
		return
	}
	testing.expectf(t, run.exited && run.exit_code == 1, "the child exited with %d:\n%s", run.exit_code, run.output)
	expect_output(t, run, "proptest: case 1 of 8 did not finish (seed 0x")
}

@(test)
port__testkit__fixture__property_case_ends_the_test :: proc(t: ^testing.T) {
	begin(t)
	if !in_child_run() {
		return
	}
	proptest(t, 8, proc(t: ^testing.T) {
		testing.fail_now(t, "the case ended the test")
	})
}

// `Index::index` scales the drawn value onto the collection.
@(test)
port__testkit__sample_index_scales_onto_the_size :: proc(t: ^testing.T) {
	begin(t)
	testing.expect_value(t, sample_index_index(0, 10), 0)
	testing.expect_value(t, sample_index_index(Sample_Index(max(u64)), 10), 9)
	testing.expect_value(t, sample_index_index(Sample_Index(1 << 63), 10), 5)
	testing.expect_value(t, sample_index_index(Sample_Index(max(u64)), 1), 0)
	proptest(t, 64, proc(t: ^testing.T) {
		size := rand.int_range(1, 1000)
		index := sample_index_index(sample_index_any(), size)
		testing.expect(t, index >= 0 && index < size)
	})
}

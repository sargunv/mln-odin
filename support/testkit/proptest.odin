package mln_support_testkit

import "base:runtime"
import "core:fmt"
import "core:hash"
import "core:log"
import "core:math/rand"
import "core:os"
import "core:strconv"
import "core:testing"

// The environment variable that replays one case: set to the seed a failure
// reported, `proptest` runs that case alone instead of `cases` cases. Select
// the test with `-tests:<pkg>.<test>` so other properties don't replay it too.
PROPTEST_SEED_ENV :: "MLN_PROPTEST_SEED"

// Checks a property, as the proptest crate 1.12.0 does: runs `body` `cases`
// times, each with `context.random_generator` seeded for that case, so the body
// draws its inputs with core:math/rand (`rand.int_max(n)`, `rand.uint32()`,
// ...). Each case's seed comes from the runner's seed (`t.seed`, which
// `-define:ODIN_TEST_RANDOM_SEED` fixes) and the calling procedure's name.
//
// The body checks with `testing.expect*`. The loop stops at the first case that
// fails a check, and logs its number and seed and how to rerun it alone
// (`MLN_PROPTEST_SEED`); a case that panics, calls `fail_now` or hangs past the
// test's timeout is reported the same way, on stderr, from the test's cleanup.
// There is no shrinking: the reported case is the generated one.
proptest_plain :: proc(t: ^testing.T, cases: int, body: proc(t: ^testing.T), loc := #caller_location) {
	proptest_with(t, cases, proc(t: ^testing.T, body: proc(t: ^testing.T)) {body(t)}, body, loc)
}

// `proptest` with data: `body` gets `data` on every case. Pass a pointer
// for state the cases share.
proptest_with :: proc(
	t: ^testing.T,
	cases: int,
	body: proc(t: ^testing.T, data: $D),
	data: D,
	loc := #caller_location,
) {
	Property :: struct {
		body: proc(t: ^testing.T, data: D),
		data: D,
	}
	property := Property{body, data}
	proptest_loop(t, cases, proc(t: ^testing.T, data: rawptr) {
			property := (^Property)(data)
			property.body(t, property.data)
		}, &property, loc)
}

proptest :: proc {
	proptest_plain,
	proptest_with,
}

// The case a property is running, for its cleanup to report if the case never
// returns.
@(private = "file")
Proptest_Run :: struct {
	index:   int,
	cases:   int,
	seed:    u64,
	running: bool,
	loc:     runtime.Source_Code_Location,
}

@(private = "file")
proptest_loop :: proc(
	t: ^testing.T,
	cases: int,
	call: proc(t: ^testing.T, data: rawptr),
	data: rawptr,
	loc: runtime.Source_Code_Location,
) {
	run := new(Proptest_Run)
	testing.cleanup(t, proptest_cleanup, run)
	run.loc = loc

	replay, replaying := proptest_replay_seed()
	count := 1 if replaying else cases
	base := t.seed ~ hash.fnv64a(transmute([]byte)loc.procedure)
	state: rand.Default_Random_State
	for index in 0 ..< count {
		seed := replay if replaying else proptest_case_seed(base, u64(index))
		state = rand.create(seed)
		run.index, run.cases, run.seed, run.running = index, count, seed, true
		errors := t.error_count
		{
			context.random_generator = runtime.default_random_generator(&state)
			call(t, data)
		}
		run.running = false
		if t.error_count != errors {
			log.errorf(
				"proptest: case %d of %d failed (seed %#x); rerun it alone with %s=%#x",
				index + 1,
				count,
				seed,
				PROPTEST_SEED_ENV,
				seed,
				location = loc,
			)
			return
		}
	}
}

// Runs on the runner's thread when the case ended the test (a panic,
// `fail_now`, a timeout). It writes to stderr: core:testing's test logger can
// crash the runner when a cleanup logs after a panic or `fail_now`.
@(private = "file")
proptest_cleanup :: proc(data: rawptr) {
	run := (^Proptest_Run)(data)
	if run.running {
		fmt.eprintfln(
			"[ERROR] --- [%s:%d:%s()] proptest: case %d of %d did not finish (seed %#x); rerun it alone with %s=%#x",
			os.base(run.loc.file_path),
			run.loc.line,
			run.loc.procedure,
			run.index + 1,
			run.cases,
			run.seed,
			PROPTEST_SEED_ENV,
			run.seed,
		)
	}
	free(run)
}

// `MLN_PROPTEST_SEED`, decimal or `0x` hexadecimal.
@(private = "file")
proptest_replay_seed :: proc() -> (seed: u64, ok: bool) {
	text := os.get_env(PROPTEST_SEED_ENV, context.temp_allocator)
	if text == "" {
		return
	}
	return strconv.parse_u64(text)
}

// splitmix64 over the base seed and the case index: distinct, well-mixed
// seeds for consecutive cases. Wraps.
@(private = "file")
proptest_case_seed :: proc "contextless" (base, index: u64) -> u64 {
	z := base + (index + 1) * 0x9e3779b97f4a7c15
	z = (z ~ (z >> 30)) * 0xbf58476d1ce4e5b9
	z = (z ~ (z >> 27)) * 0x94d049bb133111eb
	return z ~ (z >> 31)
}

// An index into a collection whose size is only known later, drawn uniformly.
Sample_Index :: distinct u64

sample_index_any :: proc(gen := context.random_generator) -> Sample_Index {
	return Sample_Index(rand.uint64(gen))
}

// The index into a collection of `size` elements, which must be positive.
sample_index_index :: proc(index: Sample_Index, size: int) -> int {
	assert(size > 0, "Attempt to use `Index` with 0-size collection")
	return int((u128(size) * u128(index)) >> 64)
}

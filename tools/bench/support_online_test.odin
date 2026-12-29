#+test
#+private file
package mln_tools_bench

// feature: bench
@(require) import "core:fmt"
// feature: bench
@(require) import "core:strings"
// feature: bench
@(require) import "core:testing"

import mln_engine "mln:engine"
// feature: bench
@(require) import "mln:support/testkit"

when mln_engine.HAS_CACHE_DATABASE && mln_engine.FEATURE_BENCH {
	coverage :: proc(ideal, stand_in, blank: f64) -> mln_engine.Coverage {
		return {ideal = ideal, stand_in = stand_in, blank = blank}
	}

	@(test)
	support__online__tests__sight_sums_what_the_frames_left_blank_and_stood_in :: proc(t: ^testing.T) {
		testkit.begin(t)
		sight: Sight
		sight_observe(&sight, false, nil)
		sight_observe(&sight, false, coverage(0.0, 0.0, 0.9))
		sight_observe(&sight, false, coverage(0.25, 0.5, 0.25))
		// Loaded, but a failed tile's parent stands in for it.
		sight_observe(&sight, true, coverage(0.9, 0.1, 0.0))
		// A stand-in too small to count in the sums still isn't complete.
		sight_observe(&sight, true, coverage(0.9996, 0.0004, 0.0))
		sight_observe(&sight, true, coverage(1.0, 0.0, 0.0))
		testing.expect_value(t, sight.blank, 1000 + 900 + 250)
		testing.expect_value(t, sight.stand_in, 500 + 100)
		testing.expect_value(t, sight.first_paint, 3)
		testing.expect_value(t, sight.complete, 6)

		sight_rest(&sight)
		testing.expect(t, !sight_is_complete(&sight))
		sight_observe(&sight, false, coverage(1.0, 0.0, 0.0))
		sight_observe(&sight, true, coverage(1.0, 0.0, 0.0))
		testing.expectf(t, sight.complete == 2, "counted from the rest: %v", sight.complete)
	}

	// The oracle's `online::sight`: observes drawn frames, and writes what the
	// sight declares.
	write_sight :: proc(out: ^strings.Builder, random: ^Random) {
		sight: Sight
		never := random_below(random, 4) == 0
		frames := 1 + random_below(random, 30)
		for _ in 0 ..< frames {
			if random_below(random, 8) == 0 {
				sight_rest(&sight)
			}
			full := random_below(random, 2) == 0
			coverage: Maybe(mln_engine.Coverage)
			switch 0 if never else random_below(random, 4) {
			case 0:
			case 1:
				coverage = mln_engine.Coverage {
					blank = 1.0,
				}
			case 2:
				coverage = mln_engine.Coverage {
					ideal = 1.0,
				}
			case:
				ideal := random_range(random, 0.0, 1.0)
				stand_in := random_range(random, 0.0, 1.0 - ideal)
				coverage = mln_engine.Coverage {
					ideal    = ideal,
					stand_in = stand_in,
					blank    = 1.0 - ideal - stand_in,
				}
			}
			sight_observe(&sight, full, coverage)
		}
		bench := bench_make()
		first_paint := random_below(random, 3) != 0
		sight_declare(&sight, &bench, first_paint, random_below(random, 3) != 0)
		defer bench_destroy(&bench)
		kinds := [Metric_Kind]string {
			.Count   = "Count",
			.Time    = "Time",
			.Context = "Context",
		}
		units := [Unit]string {
			.Count = "Count",
			.Bytes = "Bytes",
			.Ms    = "Ms",
		}
		strings.write_string(out, "sight\n")
		for metric in bench.own {
			fmt.sbprintfln(
				out,
				"%s %s %s %016x",
				metric.name,
				kinds[metric.kind],
				units[metric.unit],
				transmute(u64)metric.value,
			)
		}
	}

	@(test)
	port__support__online__sight_golden :: proc(t: ^testing.T) {
		testkit.begin(t)
		out := strings.builder_make(context.temp_allocator)
		random := Random(23)
		for _ in 0 ..< 120 {
			write_sight(&out, &random)
		}
		expect_golden(t, strings.to_string(out), "support-01/sight.txt")
	}
}

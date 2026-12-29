#+test
#+private file
package mln_third_party_mlt_core

import "core:fmt"
import "core:strconv"
import "core:testing"

import "mln:support/testkit"

assert_profile_flags :: proc(
	t: ^testing.T,
	profile: ^Data_Profile,
	delta: bool,
	rle: bool,
	delta_rle: bool,
	loc := #caller_location,
) {
	testing.expect_value(t, data_profile_delta_is_beneficial(profile), delta, loc) // delta
	testing.expect_value(t, data_profile_rle_is_viable(profile), rle, loc) // rle
	testing.expect_value(t, data_profile_delta_rle_is_viable(profile), delta_rle, loc) // delta_rle
}

@(test)
port__encoder__stream__optimizer__tests__profile_sequential_u32_uses_delta_rle_without_raw_rle :: proc(t: ^testing.T) {
	testkit.begin(t)
	// All-distinct stream -> avg_run_length == 1 -> no raw-RLE candidate.
	// But sequential data has constant deltas -> delta-RLE is viable.
	data := make([]u32, 100)
	defer delete(data)
	for &v, i in data {
		v = u32(i)
	}
	profile := data_profile_profile(i32, data_profile_take_sample(data))
	testing.expect(t, profile.is_sorted)
	assert_profile_flags(t, &profile, true, false, true)
}

@(test)
port__encoder__stream__optimizer__tests__profile_constant_u32_uses_raw_and_delta_rle :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := make([]u32, 500)
	defer delete(data)
	for &v in data {
		v = 1234
	}
	profile := data_profile_profile(i32, data_profile_take_sample(data))
	testing.expect(t, profile.is_sorted)
	assert_profile_flags(t, &profile, true, true, true)
}

@(test)
port__encoder__stream__optimizer__tests__profile_sequential_u64_uses_delta_rle_without_raw_rle :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := make([]u64, 500)
	defer delete(data)
	for &v, i in data {
		v = u64(i)
	}
	profile := data_profile_profile(i64, data_profile_take_sample(data))
	testing.expect(t, profile.is_sorted)
	assert_profile_flags(t, &profile, true, false, true)
}

@(test)
port__encoder__stream__optimizer__tests__profile_empty_has_no_optimizing_flags :: proc(t: ^testing.T) {
	testkit.begin(t)
	values: []u32 = {}
	profile := data_profile_profile(i32, data_profile_take_sample(values))
	testing.expect(t, !profile.is_sorted)
	assert_profile_flags(t, &profile, false, false, false)
}

// ---------------------------------------------------------------------------
// The golden comparison (testdata/encoder02_README.md).

golden_profile_line :: proc(t: ^testing.T, op: string, args: string) -> string {
	switch op {
	case "profile":
		ty := args[:3]
		values := encoder02_golden_values(args[4:])
		profile: Data_Profile
		if ty == "u32" {
			words := make([]u32, len(values))
			for v, i in values {
				words[i] = u32(v)
			}
			profile = data_profile_profile(i32, words)
		} else {
			words := make([]u64, len(values))
			for v, i in values {
				words[i] = u64(v)
			}
			profile = data_profile_profile(i64, words)
		}
		return fmt.aprintf(
			"%016x %016x %d %d %d %d %d %d",
			transmute(u64)profile.avg_run_length,
			transmute(u64)profile.delta_avg_run_length,
			int(profile.is_sorted),
			profile.total_bits,
			profile.delta_total_bits,
			int(data_profile_delta_is_beneficial(&profile)),
			int(data_profile_rle_is_viable(&profile)),
			int(data_profile_delta_rle_is_viable(&profile)),
		)
	case "sample":
		n, _ := strconv.parse_int(args)
		values := make([]u8, n)
		sample := data_profile_take_sample(values)
		start := 0
		if len(sample) != 0 {
			start = int(uintptr(raw_data(sample)) - uintptr(raw_data(values)))
		}
		return fmt.aprintf("%d %d", start, len(sample))
	}
	return "?"
}

// Profiles of edge cases and generated words, and where the sample of each
// length starts and how long it is, match mlt-core's.
@(test)
port__encoder__stream__optimizer__profiles_match_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines := encoder02_golden_run(t, {"profile", "sample"}, golden_profile_line)
	testing.expect_value(t, lines, 34 + 13)
}

package mln_third_party_mlt_core

import "base:intrinsics"

// Minimum number of values to profile / compete on.
//
// Below this threshold the full slice is used regardless of its length.
@(private = "file")
MIN_SAMPLE :: 512

// Hard upper bound on competition sample size.
@(private = "file")
MAX_SAMPLE :: 16_384

// RLE is only worthwhile when runs are on average at least this long.
@(private = "file")
RLE_MIN_AVG_RUN_LENGTH :: f64(2.0)

// What a sample of a stream's values says about the encodings worth trying.
@(private)
Data_Profile :: struct {
	// Average run length in the sample.
	//
	// A run is a maximal sequence of identical consecutive values.
	// `avg_run_length = sample_len / num_runs`.
	avg_run_length:       f64,

	// Average run length of the zigzag-encoded delta stream.
	//
	// This is computed over the deltas between consecutive sample values,
	// excluding the initial/base value, so the effective stream length is
	// `sample_len - 1`.
	//
	// For sequential data like `[1, 2, 3, ...]` the raw values are all
	// distinct (`avg_run_length == 1`) but the delta stream is constant, so
	// `delta_avg_run_length == N - 1`, making `Delta_Rle` extremely effective.
	delta_avg_run_length: f64,

	// `true` if the sample values are sorted in ascending or descending order.
	is_sorted:            bool,

	// Sum of per-value bit widths across the sample.
	//
	// Aggregate bit count captures the *typical* benefit of delta encoding,
	// unlike max bit width which can be pinned by a single outlier.
	total_bits:           u32,

	// Sum of per-value bit widths of the zigzag-delta stream.
	delta_total_bits:     u32,
}

// Profile a sample of unsigned words in a single pass.
//
// `T` is the signed integer (`i32` or `i64`) whose zigzag code `U` is.
@(private, require_results)
data_profile_profile :: proc($T: typeid, sample: []$U) -> Data_Profile where intrinsics.type_is_integer(T),
	!intrinsics.type_is_unsigned(T),
	U == intrinsics.type_integer_to_unsigned(T) {
	if len(sample) == 0 {
		return {}
	}

	type_bits := u32(size_of(T) * 8)
	runs := 1
	delta_runs := 1
	is_sorted_rising := true
	is_sorted_falling := true
	total_bits := type_bits - u32(intrinsics.count_leading_zeros(sample[0]))
	delta_total_bits := u32(0)
	prev := sample[0]
	prev_zz := U(0)

	for v, i in sample[1:] {
		if v != prev {
			runs += 1
		}
		if v < prev {
			is_sorted_rising = false
		} else if prev < v {
			is_sorted_falling = false
		}
		delta_bits := v - prev // Wraps: the difference's bits, whatever the sign.
		delta_signed := T(delta_bits)
		zz := zig_zag_encode(delta_signed)
		if i == 0 {
			prev_zz = zz
		} else if zz != prev_zz {
			delta_runs += 1
			prev_zz = zz
		}
		total_bits += type_bits - u32(intrinsics.count_leading_zeros(v))
		delta_total_bits += type_bits - u32(intrinsics.count_leading_zeros(zz))
		prev = v
	}

	delta_len := max(len(sample) - 1, 1)
	return {
		avg_run_length = f64(len(sample)) / f64(runs),
		delta_avg_run_length = f64(delta_len) / f64(delta_runs),
		is_sorted = is_sorted_rising || is_sorted_falling,
		total_bits = total_bits,
		delta_total_bits = delta_total_bits,
	}
}

// The middle part of `values` a profile and a competition look at: all of
// it when short, else about 1% of it, from `MIN_SAMPLE` to `MAX_SAMPLE`
// values. Borrowed: a view of `values`.
@(private)
data_profile_take_sample :: proc(values: []$T) -> []T {
	len_ := clamp(len(values) / 100, MIN_SAMPLE, MAX_SAMPLE)
	if len(values) <= len_ {
		return values
	}
	start := max(len(values) / 2 - len_ / 2, 0)
	return values[start:start + len_]
}

// Returns `true` if RLE is a sensible candidate based on this profile.
//
// An average run length above the threshold means values repeat frequently
// enough that the run-length and unique-value arrays will be compact.
@(private, require_results)
data_profile_rle_is_viable :: proc(self: ^Data_Profile) -> bool {
	return self.avg_run_length >= RLE_MIN_AVG_RUN_LENGTH
}

// Returns `true` if RLE on the delta-transformed stream is viable.
//
// For sequential or constant-delta data the raw values are all distinct
// but the zigzag-delta values are identical, making `Delta_Rle` optimal.
@(private, require_results)
data_profile_delta_rle_is_viable :: proc(self: ^Data_Profile) -> bool {
	return self.delta_avg_run_length >= RLE_MIN_AVG_RUN_LENGTH
}

// Returns `true` if Delta encoding is expected to be beneficial.
@(private, require_results)
data_profile_delta_is_beneficial :: proc(self: ^Data_Profile) -> bool {
	return self.is_sorted || self.delta_total_bits < self.total_bits
}

package mln_third_party_fastpfor

// Finds the greatest multiple of `factor` that is less than or equal to `value`.
@(private)
greatest_multiple :: proc(value: u32, factor: u32) -> u32 {
	return value - value % factor
}

// `Decoded_Count_Mismatch` unless `actual` equals `expected`.
@(private)
check_decoded_count :: proc(actual: int, expected: int) -> Fast_PFor_Error {
	if actual != expected {
		return Fast_PFor_Error_Decoded_Count_Mismatch{actual = actual, expected = expected}
	}
	return nil
}

// `Expected_Count_Exceeds_Max` when `compressed_words` words cannot hold
// `expected` values.
@(private)
check_expected_count :: proc(expected: int, compressed_words: int) -> Fast_PFor_Error {
	max_ := max_decompressed_len(compressed_words)
	if expected > max_ {
		return Fast_PFor_Error_Expected_Count_Exceeds_Max{expected = expected, max = max_}
	}
	return nil
}

// The element at `pos`, or `Not_Enough_Data` past the end.
@(private)
get_val :: proc(s: []$T, pos: int) -> (value: T, err: Fast_PFor_Error) {
	if pos < 0 || pos >= len(s) {
		return {}, Fast_PFor_Error_Not_Enough_Data{}
	}
	return s[pos], nil
}

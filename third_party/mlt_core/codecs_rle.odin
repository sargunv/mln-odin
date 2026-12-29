package mln_third_party_mlt_core

// Run-length encode: the length and the value of each run. A run's length stops
// counting at `max(T)`.
//
// Returns memory from `allocator`; free both with `delete` and it.
@(require_results)
encode_rle :: proc(data: []$T, allocator := context.allocator) -> (runs: []T, values: []T) {
	if len(data) == 0 {
		return nil, nil
	}

	run_list := make([dynamic]T, allocator)
	value_list := make([dynamic]T, allocator)

	current_val := data[0]
	current_run := T(1)

	for val in data[1:] {
		if val == current_val {
			if current_run < max(T) {
				current_run += 1 // saturating
			}
		} else {
			append(&run_list, current_run)
			append(&value_list, current_val)
			current_val = val
			current_run = T(1)
		}
	}
	append(&run_list, current_run)
	append(&value_list, current_val)

	return run_list[:], value_list[:]
}

// Encode byte-level RLE as used in ORC for boolean and present streams.
//
// Format: control byte determines the run type:
// - `control >= 128`: literal run of `(256 - control)` bytes follow
// - `control < 128`: repeating run of `(control + 3)` copies of the next byte
//
// `target` is cleared first; returns its contents.
encode_byte_rle :: proc(data: []u8, target: ^[dynamic]u8) -> []u8 {
	clear(target)
	pos := 0

	for pos < len(data) {
		// Look ahead for repeating run
		repeat_count := 1
		for pos + repeat_count < len(data) && data[pos + repeat_count] == data[pos] && repeat_count < 130 {
			repeat_count += 1
		}

		if repeat_count >= 3 {
			// Encode repeating run
			// 3 <= repeat_count < 130
			control := u8(repeat_count - 3)
			append(target, control)
			append(target, data[pos])
			pos += repeat_count
		} else {
			// Encode literal run
			literal_count := 0
			// Scan ahead to see where the next repeating run starts
			for pos + literal_count < len(data) && literal_count < 128 {
				next := pos + literal_count
				inner_repeat := 1
				for inner_repeat < 3 && next + inner_repeat < len(data) && data[next + inner_repeat] == data[next] {
					inner_repeat += 1
				}

				if inner_repeat >= 3 {
					break
				}
				literal_count += 1
			}

			// literal_count is always smaller than 128
			control := u8(256 - literal_count)
			append(target, control)
			append(target, ..data[pos:pos + literal_count])
			pos += literal_count
		}
	}
	return target[:]
}

// Decode byte-level RLE as used in ORC for boolean and present streams.
//
// Format: control byte determines the run type:
// - `control >= 128`: literal run of `(256 - control)` bytes follow
// - `control < 128`: repeating run of `(control + 3)` copies of the next byte
//
// Returns memory from `allocator`; free with `delete`.
decode_byte_rle :: proc(
	input: []u8,
	num_bytes: int,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	output: [dynamic]u8,
	err: Mlt_Error,
) {
	out := decoder_alloc(u8, dec, num_bytes, allocator) or_return
	defer if err != nil {
		delete(out)
	}
	pos := 0
	for len(out) < num_bytes && pos < len(input) {
		control := input[pos]
		pos += 1
		if control >= 128 {
			count := u32(control ~ 0xFF) + 1
			end := pos + int(count)
			if end > len(input) {
				return nil, Mlt_Error_Buffer_Underflow{count, len(input) - pos if len(input) > pos else 0}
			}
			append(&out, ..input[pos:end])
			pos = end
		} else {
			count := int(control) + 3
			if pos >= len(input) {
				return nil, Mlt_Error_Buffer_Underflow{1, 0}
			}
			value := input[pos]
			pos += 1
			for _ in 0 ..< count {
				append(&out, value)
			}
		}
	}
	decoder_adjust_alloc(dec, out[:], num_bytes) or_return
	return out, nil
}

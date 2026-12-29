#+test
#+private file
package mln_third_party_mlt_core

import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

// Helper: directly extend `enc.data` with raw bytes (simulates a stream write).
push :: proc(enc: ^Encoder, bytes_: string) {
	append(&enc.data, bytes_)
}

native_cellular4g :: proc() -> Encoder {
	return encoder_make(encoder_config_from_profile(Profile_Native(.Cellular4_G)))
}

// ── basic single-level behavior ──────────────────────────────────────

// The shortest candidate wins.
@(test)
port__encoder__writer__tests__alternatives_keeps_shortest :: proc(t: ^testing.T) {
	testkit.begin(t)
	enc := native_cellular4g()
	defer encoder_destroy(&enc)
	push(&enc, "prefix")

	{
		alt := encoder_try_alternatives(&enc)
		testing.expect_value(t, alt_session_with(&alt, proc(enc: ^Encoder) -> Mlt_Error {
				push(enc, "longer")
				return nil
			}), nil) // 6 bytes
		testing.expect_value(t, alt_session_with(&alt, proc(enc: ^Encoder) -> Mlt_Error {
				push(enc, "ab")
				return nil
			}), nil) // 2 bytes - shortest
		testing.expect_value(t, alt_session_with(&alt, proc(enc: ^Encoder) -> Mlt_Error {
				push(enc, "xyz")
				return nil
			}), nil) // 3 bytes
	}

	testing.expect_value(t, string(enc.data[:]), "prefixab")
}

// On a tie the first candidate is kept (strict `<`, not `<=`).
@(test)
port__encoder__writer__tests__alternatives_tie_keeps_first :: proc(t: ^testing.T) {
	testkit.begin(t)
	enc := native_cellular4g()
	defer encoder_destroy(&enc)

	{
		alt := encoder_try_alternatives(&enc)
		testing.expect_value(t, alt_session_with(&alt, proc(enc: ^Encoder) -> Mlt_Error {
				push(enc, "aaa")
				return nil
			}), nil) // 3 bytes
		testing.expect_value(t, alt_session_with(&alt, proc(enc: ^Encoder) -> Mlt_Error {
				push(enc, "bbb")
				return nil
			}), nil) // 3 bytes - equal
	}

	testing.expect_value(t, string(enc.data[:]), "aaa")
}

// A single candidate is unconditionally the winner.
@(test)
port__encoder__writer__tests__alternatives_single_candidate :: proc(t: ^testing.T) {
	testkit.begin(t)
	enc := native_cellular4g()
	defer encoder_destroy(&enc)

	{
		alt := encoder_try_alternatives(&enc)
		testing.expect_value(t, alt_session_with(&alt, proc(enc: ^Encoder) -> Mlt_Error {
				push(enc, "only")
				return nil
			}), nil)
	}

	testing.expect_value(t, string(enc.data[:]), "only")
}

// Bytes written before `encoder_try_alternatives` are left intact throughout.
@(test)
port__encoder__writer__tests__prefix_bytes_are_preserved :: proc(t: ^testing.T) {
	testkit.begin(t)
	enc := native_cellular4g()
	defer encoder_destroy(&enc)
	push(&enc, "HDR")

	{
		alt := encoder_try_alternatives(&enc)
		testing.expect_value(t, alt_session_with(&alt, proc(enc: ^Encoder) -> Mlt_Error {
				push(enc, "long_encoding")
				return nil
			}), nil) // 13 bytes
		testing.expect_value(t, alt_session_with(&alt, proc(enc: ^Encoder) -> Mlt_Error {
				push(enc, "short")
				return nil
			}), nil) // 5 bytes - winner
	}

	testing.expect_value(t, string(enc.data[:3]), "HDR")
	testing.expect_value(t, string(enc.data[3:]), "short")
}

// Ending the session after all candidates are committed is a cheap stack-pop.
@(test)
port__encoder__writer__tests__drop_after_all_committed_is_noop :: proc(t: ^testing.T) {
	testkit.begin(t)
	enc := native_cellular4g()
	defer encoder_destroy(&enc)

	{
		alt := encoder_try_alternatives(&enc)
		testing.expect_value(t, alt_session_with(&alt, proc(enc: ^Encoder) -> Mlt_Error {
				push(enc, "best")
				return nil
			}), nil)
	} // all candidates committed; the session's end just pops the stack

	testing.expectf(t, len(enc.alt_stack) == 0, "stack empty after drop")
	testing.expect_value(t, string(enc.data[:]), "best")
}

// ── nesting ───────────────────────────────────────────────────────────

// An inner competition is resolved before the outer candidate is committed.
@(test)
port__encoder__writer__tests__nested_alternatives :: proc(t: ^testing.T) {
	testkit.begin(t)
	enc := native_cellular4g()
	defer encoder_destroy(&enc)

	{
		outer := encoder_try_alternatives(&enc)

		// Outer candidate A: header bytes + inner competition.
		testing.expect_value(
			t,
			alt_session_with(
				&outer,
				proc(enc: ^Encoder) -> Mlt_Error {
					push(enc, "A:")
					{
						inner := encoder_try_alternatives(enc) // inner level pushed
						alt_session_with(&inner, proc(enc: ^Encoder) -> Mlt_Error {
							push(enc, "long_inner")
							return nil
						}) or_return // 10 bytes
						alt_session_with(&inner, proc(enc: ^Encoder) -> Mlt_Error {
							push(enc, "in")
							return nil
						}) or_return // 2 bytes - inner winner
					} // inner done; enc = "A:in"
					push(enc, "!")
					return nil
				},
			),
			nil,
		) // outer candidate A = "A:in!" (5 bytes)

		// Outer candidate B: shorter overall.
		testing.expect_value(t, alt_session_with(&outer, proc(enc: ^Encoder) -> Mlt_Error {
				push(enc, "B")
				return nil
			}), nil) // 1 byte - winner
	}

	testing.expect_value(t, string(enc.data[:]), "B")
}

// Stack depth tracks nesting level; the inner session ends before the outer candidate returns.
@(test)
port__encoder__writer__tests__nesting_depth_reflected_in_stack :: proc(t: ^testing.T) {
	testkit.begin(t)
	enc := native_cellular4g()
	defer encoder_destroy(&enc)

	testing.expect_value(t, len(enc.alt_stack), 0)
	{
		outer := encoder_try_alternatives(&enc)

		testing.expect_value(
			t,
			alt_session_with(
				&outer,
				proc(enc: ^Encoder, t: ^testing.T) -> Mlt_Error {
					testing.expect_value(t, len(enc.alt_stack), 1) // outer level on stack
					{
						inner := encoder_try_alternatives(enc)
						alt_session_with(
							&inner,
							proc(enc: ^Encoder, t: ^testing.T) -> Mlt_Error {
								testing.expect_value(t, len(enc.alt_stack), 2) // both levels on stack
								push(enc, "x")
								return nil
							},
							t,
						) or_return
					} // inner popped
					testing.expect_value(t, len(enc.alt_stack), 1)
					push(enc, "y")
					return nil
				},
				t,
			),
			nil,
		)
	} // outer popped
	testing.expect_value(t, len(enc.alt_stack), 0)
}

// ── meta buffer tracking ──────────────────────────────────────────────

// Writes to both `data` and `meta` are rolled back for the losing
// candidate and kept for the winner, measured by total bytes.
@(test)
port__encoder__writer__tests__alternatives_tracks_meta_and_data :: proc(t: ^testing.T) {
	testkit.begin(t)
	enc := native_cellular4g()
	defer encoder_destroy(&enc)
	append(&enc.data, "D")
	append(&enc.meta, "M")

	{
		alt := encoder_try_alternatives(&enc)
		// Candidate A: 4 data + 2 meta = 6 total
		testing.expect_value(t, alt_session_with(&alt, proc(enc: ^Encoder) -> Mlt_Error {
				push(enc, "DDDD")
				append(&enc.meta, "mm")
				return nil
			}), nil)
		// Candidate B: 1 data + 1 meta = 2 total - winner
		testing.expect_value(t, alt_session_with(&alt, proc(enc: ^Encoder) -> Mlt_Error {
				push(enc, "d")
				append(&enc.meta, "n")
				return nil
			}), nil)
	}

	testing.expect_value(t, string(enc.data[:]), "Dd")
	testing.expect_value(t, string(enc.meta[:]), "Mn")
}

// ── error rollback ────────────────────────────────────────────────────

// A failing candidate is rolled back; prior best is preserved.
@(test)
port__encoder__writer__tests__error_candidate_is_rolled_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	enc := native_cellular4g()
	defer encoder_destroy(&enc)

	{
		alt := encoder_try_alternatives(&enc)
		testing.expect_value(t, alt_session_with(&alt, proc(enc: ^Encoder) -> Mlt_Error {
				push(enc, "ok")
				return nil
			}), nil)
		_ = alt_session_with(
		&alt,
		proc(enc: ^Encoder) -> Mlt_Error {
			push(enc, "partial")
			return Mlt_Error_Integer_Overflow{} // simulated failure
		},
		)
	}

	testing.expect_value(t, string(enc.data[:]), "ok") // "partial" was rolled back; "ok" kept
}

// ---------------------------------------------------------------------------
// The golden comparison (testdata/encoder02_README.md).

golden_frame_line :: proc(t: ^testing.T, op: string, args: string) -> string {
	enc := native_cellular4g()
	if args == "raw-data-only" {
		append(&enc.data, 1, 2, 3)
		bytes := encoder_into_raw_bytes(enc)
		return encoder02_golden_bytes(bytes[:])
	}
	fields := strings.fields(args)
	form, name_text, extent_text, count_text, meta, data :=
		fields[0], fields[1], fields[2], fields[3], fields[4], fields[5]
	name := "" if name_text == "~" else string(encoder02_golden_unhex(name_text))
	extent, _ := strconv.parse_u64(extent_text)
	count, _ := strconv.parse_int(count_text)

	err: Mlt_Error
	if meta != "." {
		for meta_op in strings.split(meta, ",") {
			parts := strings.split(meta_op, ":")
			code, _ := strconv.parse_u64(parts[1])
			column_type, ok := column_type_try_from_u8(u8(code))
			testing.expectf(t, ok, "bad column type %s", parts[1])
			if parts[0] == "T" {
				err = encoder_write_column_type(&enc, column_type)
			} else {
				err = encoder_write_column_header(&enc, column_type, string(encoder02_golden_unhex(parts[2])))
			}
			if err != nil {
				encoder_destroy(&enc)
				return encoder02_golden_error(err)
			}
		}
	}
	if strings.has_prefix(data, "data:") {
		n, _ := strconv.parse_int(data[len("data:"):])
		for i in 0 ..< n {
			append(&enc.data, u8(i * 7))
		}
	} else if data != "~" {
		append(&enc.data, ..encoder02_golden_unhex(data))
	}
	if err = encoder_write_header01(&enc, name, u32(extent), count); err != nil {
		encoder_destroy(&enc)
		return encoder02_golden_error(err)
	}
	if form == "layer" {
		bytes, layer_err := encoder_into_layer_bytes(enc)
		if layer_err != nil {
			return encoder02_golden_error(layer_err)
		}
		return encoder02_golden_bytes(bytes[:])
	}
	bytes := encoder_into_raw_bytes(enc)
	return encoder02_golden_bytes(bytes[:])
}

// Layers framed from column metadata, data and a header, as layer and raw
// bytes, match mlt-core's.
@(test)
port__encoder__writer__frames_match_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines := encoder02_golden_run(t, {"frame"}, golden_frame_line)
	testing.expect_value(t, lines, 17)
}

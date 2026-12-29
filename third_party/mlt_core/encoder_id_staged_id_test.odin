#+test
#+private file
package mln_third_party_mlt_core

import "core:fmt"
import "core:math/rand"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"

// The later part of this file checks the encoder's vocabulary against the
// oracle (testdata/encoder01.txt, encoder01_README.md):
// `staged_id_from_optional` and `staged_id_write_to`,
// `curve_params_from_vertices`, `encoder_config_from_profile`,
// `staged_layer_make` and `encoded_unknown_make`.

// How many random cases a property test draws.
PROPTEST_CASES :: 256

// `ids` as the ID column of a layer of as many points at the origin.
point_layer :: proc(name: string, ids: ^Staged_Id) -> (layer: Staged_Layer, err: Mlt_Error) {
	geometry: Geometry_Values
	point := geo_types.Geometry(i32)(geo_types.point_make(i32(0), i32(0)))
	for _ in 0 ..< feature_count(ids) {
		geometry_values_push_geom(&geometry, &point)
	}
	return staged_layer_make(name, 4096, staged_id_clone(ids), geometry, nil)
}

// `ids` as the layer record of a `point_layer`, encoded by `enc`, which it
// takes ownership of. Free the bytes with `delete`.
point_layer_bytes :: proc(name: string, ids: ^Staged_Id, enc: Encoder) -> (buf: [dynamic]u8, err: Mlt_Error) {
	enc := enc
	staged, staged_err := point_layer(name, ids)
	if staged_err != nil {
		encoder_destroy(&enc)
		return nil, staged_err
	}
	codecs := codecs_default()
	defer codecs_destroy(&codecs)
	enc = staged_layer_encode_into(staged, enc, &codecs) or_return
	return encoder_into_layer_bytes(enc)
}

// Decodes `layer`'s ID column, and frees the layer. `ok` is false when it
// has none.
decode_ids :: proc(layer: Layer01, d: ^Decoder) -> (ids: Staged_Id, ok: bool, err: Mlt_Error) {
	layer := layer
	defer layer01_destroy(&layer)
	id, has_id := layer.id.?
	if !has_id {
		return
	}
	layer.id = nil
	parsed := lazy_parsed_into_parsed(id, d) or_return
	defer parsed_id_destroy(&parsed)
	values := present_values_materialize(&parsed)
	defer delete(values, context.allocator)
	return staged_id_from_optional(values), true, nil
}

// Round-trip `Staged_Id` via full layer bytes using an explicit encoder.
id_roundtrip_via_layer :: proc(
	t: ^testing.T,
	decoded: ^Staged_Id,
	int_enc: Int_Encoder,
	loc := #caller_location,
) -> Staged_Id {
	if _, none := decoded.(Staged_Id_None); none {
		return staged_id_from_optional(nil)
	}
	buf, encode_err := point_layer_bytes("id_roundtrip", decoded, encoder_explicit(explicit_encoder_for_id(int_enc)))
	defer delete(buf)
	testing.expectf(t, encode_err == nil, "encode failed: %v", encode_err, loc = loc)
	p := parser_default()
	_, layer, parse_err := layer_from_bytes(buf[:], &p)
	testing.expectf(t, parse_err == nil, "parse failed: %v", parse_err, loc = loc)

	d := decoder_default()
	defer decoder_destroy(&d)
	ids, some, decode_err := decode_ids(into_layer01(t, layer, loc), &d)
	testing.expectf(t, decode_err == nil, "decode failed: %v", decode_err, loc = loc)
	testing.expect(t, some, "expected id column", loc = loc)
	return ids
}

id_roundtrip_auto :: proc(t: ^testing.T, decoded: ^Staged_Id, loc := #caller_location) -> Staged_Id {
	if _, none := decoded.(Staged_Id_None); none {
		return staged_id_from_optional(nil)
	}
	buf, encode_err := point_layer_bytes("id_roundtrip", decoded, native_encoder())
	defer delete(buf)
	testing.expectf(t, encode_err == nil, "encode failed: %v", encode_err, loc = loc)
	p := parser_default()
	d := decoder_default()
	defer decoder_destroy(&d)
	_, layer, parse_err := layer_from_bytes(buf[:], &p)
	testing.expectf(t, parse_err == nil, "parse failed: %v", parse_err, loc = loc)
	testing.expect(t, p.budget.bytes_used > 0, "parser should reserve bytes after parse", loc = loc)
	layer01 := into_layer01(t, layer, loc)

	result, some, decode_err := decode_ids(layer01, &d)
	testing.expectf(t, decode_err == nil, "decode failed: %v", decode_err, loc = loc)
	testing.expect(t, some, "expected id column", loc = loc)
	testing.expect(t, d.budget.bytes_used > 0, "decoder should consume bytes after decode", loc = loc)
	return result
}

native_encoder :: proc() -> Encoder {
	return encoder_make(encoder_config_from_profile(Profile_Native(.Cellular4_G)))
}

// The ids `base + i * step` for each `i` below `n`, in temp memory.
range_ids :: proc(base: u64, n: int, step := u64(1)) -> []Maybe(u64) {
	ids := make([]Maybe(u64), n, context.temp_allocator)
	for &id, i in ids {
		id = base + u64(i) * step
	}
	return ids
}

create_u32_range_ids :: proc() -> Staged_Id {
	return staged_id_from_optional(range_ids(1, 100))
}

create_u64_range_ids :: proc() -> Staged_Id {
	base := u64(max(u32)) + 1
	return staged_id_from_optional(range_ids(base, 50))
}

create_ids_with_nulls :: proc() -> Staged_Id {
	return staged_id_from_optional({10, nil, 20, nil, 30})
}

create_constant_ids :: proc() -> Staged_Id {
	return staged_id_from_optional({42, 42, 42, 42, 42})
}

feature_count :: proc(ids: ^Staged_Id) -> int {
	switch &v in ids {
	case Staged_Id_None:
		return 0
	case Staged_Scalar(u32):
		return len(v.values)
	case Staged_Opt_Scalar(u32):
		return len(v.presence)
	case Staged_Scalar(u64):
		return len(v.values)
	case Staged_Opt_Scalar(u64):
		return len(v.presence)
	}
	return 0
}

// One id per feature, in temp memory.
id_values :: proc(ids: ^Staged_Id) -> []Maybe(u64) {
	dense :: proc(values: []$T) -> []Maybe(u64) {
		out := make([]Maybe(u64), len(values), context.temp_allocator)
		for v, i in values {
			out[i] = u64(v)
		}
		return out
	}
	sparse :: proc(presence: []bool, values: []$T) -> []Maybe(u64) {
		out := make([]Maybe(u64), len(presence), context.temp_allocator)
		next := 0
		for present, i in presence {
			if present && next < len(values) {
				out[i] = u64(values[next])
				next += 1
			}
		}
		return out
	}
	switch &v in ids {
	case Staged_Id_None:
		return nil
	case Staged_Scalar(u32):
		return dense(v.values[:])
	case Staged_Opt_Scalar(u32):
		return sparse(v.presence[:], v.values[:])
	case Staged_Scalar(u64):
		return dense(v.values[:])
	case Staged_Opt_Scalar(u64):
		return sparse(v.presence[:], v.values[:])
	}
	return nil
}

// Verify that automatic encoding produces no column for empty or all-null ID lists.
//
// Takes ownership of `input`.
test_automatic_encoding_skipped :: proc(t: ^testing.T, input: Staged_Id) {
	enc := native_encoder()
	defer encoder_destroy(&enc)
	codecs := codecs_default()
	defer codecs_destroy(&codecs)
	testing.expect_value(t, staged_id_write_to(input, &enc, &codecs), nil)
	testing.expectf(t, len(enc.meta) == 0, "empty or all-null ID list should write no column")
}

// Verify that automatic encoding produces a column for non-trivial inputs.
//
// Takes ownership of `input`.
test_automatic_encoding_produces_output :: proc(t: ^testing.T, input: Staged_Id) {
	enc := native_encoder()
	defer encoder_destroy(&enc)
	codecs := codecs_default()
	defer codecs_destroy(&codecs)
	testing.expect_value(t, staged_id_write_to(input, &enc, &codecs), nil)
	testing.expect(t, len(enc.meta) != 0, "non-trivial ID list should write a column")
}

@(test)
port__encoder__id__staged_id__tests__test_automatic_encoding_skipped__case_1_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_automatic_encoding_skipped(t, staged_id_from_optional(nil))
}

@(test)
port__encoder__id__staged_id__tests__test_automatic_encoding_skipped__case_2_all_nulls :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_automatic_encoding_skipped(t, staged_id_from_optional({nil, nil}))
}

@(test)
port__encoder__id__staged_id__tests__test_automatic_encoding_produces_output__case_1_short_sequence :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	test_automatic_encoding_produces_output(t, staged_id_from_optional({1, 2}))
}

@(test)
port__encoder__id__staged_id__tests__test_automatic_encoding_produces_output__case_2_sequential_u32 :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	test_automatic_encoding_produces_output(t, create_u32_range_ids())
}

@(test)
port__encoder__id__staged_id__tests__test_automatic_encoding_produces_output__case_3_sequential_u64 :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	test_automatic_encoding_produces_output(t, create_u64_range_ids())
}

@(test)
port__encoder__id__staged_id__tests__test_automatic_encoding_produces_output__case_4_constant :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_automatic_encoding_produces_output(t, create_constant_ids())
}

@(test)
port__encoder__id__staged_id__tests__test_automatic_encoding_produces_output__case_5_with_nulls :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	test_automatic_encoding_produces_output(t, create_ids_with_nulls())
}

@(test)
port__encoder__id__staged_id__tests__test_automatic_optimization_roundtrip_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	decoded := staged_id_from_optional(nil)
	enc := native_encoder()
	defer encoder_destroy(&enc)
	codecs := codecs_default()
	defer codecs_destroy(&codecs)
	testing.expect_value(t, staged_id_write_to(decoded, &enc, &codecs), nil)
	testing.expectf(t, len(enc.meta) == 0, "empty ID list should write no column")
}

// Takes ownership of `decoded`.
test_automatic_optimization_roundtrip :: proc(t: ^testing.T, decoded: Staged_Id) {
	decoded := decoded
	defer staged_id_destroy(&decoded)
	decoded_back := id_roundtrip_auto(t, &decoded)
	defer staged_id_destroy(&decoded_back)
	testing.expectf(t, staged_id_equal(&decoded_back, &decoded), "%v != %v", decoded_back, decoded)
}

@(test)
port__encoder__id__staged_id__tests__test_automatic_optimization_roundtrip__case_1_sequential_u32 :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	test_automatic_optimization_roundtrip(t, create_u32_range_ids())
}

@(test)
port__encoder__id__staged_id__tests__test_automatic_optimization_roundtrip__case_2_sequential_u64 :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	test_automatic_optimization_roundtrip(t, create_u64_range_ids())
}

@(test)
port__encoder__id__staged_id__tests__test_automatic_optimization_roundtrip__case_3_constant :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_automatic_optimization_roundtrip(t, create_constant_ids())
}

@(test)
port__encoder__id__staged_id__tests__test_automatic_optimization_roundtrip__case_4_with_nulls :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_automatic_optimization_roundtrip(t, create_ids_with_nulls())
}

@(test)
port__encoder__id__staged_id__tests__test_manual_optimization_applies_encoder :: proc(t: ^testing.T) {
	testkit.begin(t)
	decoded := staged_id_u64(sequence(u64, 1, 100))
	defer staged_id_destroy(&decoded)
	decoded_back := id_roundtrip_via_layer(t, &decoded, int_encoder_varint_with(.None))
	defer staged_id_destroy(&decoded_back)
	testing.expect(t, maybe_slices_equal(id_values(&decoded_back), id_values(&decoded)))
}

@(test)
port__encoder__id__staged_id__tests__test_manual_u32_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	ids := staged_id_u32(vec(u32, {41}))
	defer staged_id_destroy(&ids)
	decoded_back := id_roundtrip_via_layer(t, &ids, int_encoder_varint_with(.None))
	defer staged_id_destroy(&decoded_back)
	testing.expect(t, maybe_slices_equal(id_values(&decoded_back), []Maybe(u64){41}))
}

@(test)
port__encoder__id__staged_id__tests__test_manual_fastpfor_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	ids := staged_id_u32(sequence(u32, 3, 200, 7))
	defer staged_id_destroy(&ids)
	decoded_back := id_roundtrip_via_layer(t, &ids, INT_ENCODER_FASTPFOR)
	defer staged_id_destroy(&decoded_back)
	testing.expectf(t, staged_id_equal(&decoded_back, &ids), "%v != %v", decoded_back, ids)
}

// Verify that large sequential u32 IDs produce a smaller encoding than plain varint
// (confirming that delta+FastPFOR is being selected automatically).
@(test)
port__encoder__id__staged_id__tests__test_auto_fastpfor_beats_varint_for_large_u32_ids :: proc(t: ^testing.T) {
	testkit.begin(t)
	ids := staged_id_from_optional(range_ids(5, 1000, 13))

	auto_enc := native_encoder()
	defer encoder_destroy(&auto_enc)
	codecs := codecs_default()
	defer codecs_destroy(&codecs)
	testing.expect_value(t, staged_id_write_to(staged_id_clone(&ids), &auto_enc, &codecs), nil)

	plain_enc := encoder_explicit(explicit_encoder_for_id(INT_ENCODER_VARINT))
	defer encoder_destroy(&plain_enc)
	testing.expect_value(t, staged_id_write_to(ids, &plain_enc, &codecs), nil)

	testing.expectf(
		t,
		encoder_total_len(&auto_enc) <= encoder_total_len(&plain_enc),
		"auto (%d bytes) should not be worse than plain varint (%d bytes)",
		encoder_total_len(&auto_enc),
		encoder_total_len(&plain_enc),
	)
}

// Verify that large u64 IDs round-trip correctly under automatic encoding.
@(test)
port__encoder__id__staged_id__tests__test_auto_roundtrip_large_u64_ids :: proc(t: ^testing.T) {
	testkit.begin(t)
	base := u64(max(u32)) + 1
	ids := staged_id_from_optional(range_ids(base, 1000, 13))
	defer staged_id_destroy(&ids)
	decoded_back := id_roundtrip_auto(t, &ids)
	defer staged_id_destroy(&decoded_back)
	testing.expectf(t, staged_id_equal(&decoded_back, &ids), "%v != %v", decoded_back, ids)
}

// Free it with `delete`.
vec :: proc($T: typeid, values: []T) -> [dynamic]T {
	return slice.clone_to_dynamic(values)
}

// The `n` values `base + i * step`. Free them with `delete`.
sequence :: proc($T: typeid, base: T, n: int, step := T(1)) -> [dynamic]T {
	out := make([dynamic]T, 0, n)
	for i in 0 ..< n {
		append(&out, base + T(i) * step)
	}
	return out
}

// Test that each config produces the correct variant and optional stream presence
//
// Takes ownership of `input`.
test_config_produces_correct_variant :: proc(t: ^testing.T, column_type: Column_Type, input: Staged_Id) {
	input := input
	defer staged_id_destroy(&input)
	int_enc := int_encoder_varint_with(.None)
	with_encoded_raw_id(
		t,
		&input,
		int_enc,
		column_type,
		proc(t: ^testing.T, raw_id: ^Raw_Id, column_type: Column_Type) {
			#partial switch column_type {
			case .Opt_Id, .Id:
				_, ok := raw_id.value.(Raw_Id_Value_Id32)
				testing.expect(t, ok)
			case .Long_Id, .Opt_Long_Id:
				_, ok := raw_id.value.(Raw_Id_Value_Id64)
				testing.expect(t, ok)
			case:
				testing.fail(t)
			}
			#partial switch column_type {
			case .Opt_Id, .Opt_Long_Id:
				testing.expect(t, raw_presence_is_optional(&raw_id.presence))
			case .Id, .Long_Id:
				testing.expect(t, !raw_presence_is_optional(&raw_id.presence))
			case:
				testing.fail(t)
			}
		},
	)
}

@(test)
port__encoder__id__staged_id__tests__test_config_produces_correct_variant__case_1_id32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_config_produces_correct_variant(t, .Id, staged_id_u32(vec(u32, {1, 2, 3})))
}

@(test)
port__encoder__id__staged_id__tests__test_config_produces_correct_variant__case_2_empty_id32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_config_produces_correct_variant(t, .Id, staged_id_u32(vec(u32, {})))
}

@(test)
port__encoder__id__staged_id__tests__test_config_produces_correct_variant__case_3_opt_id32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_config_produces_correct_variant(t, .Opt_Id, staged_id_opt_u32({1, nil, 3}))
}

@(test)
port__encoder__id__staged_id__tests__test_config_produces_correct_variant__case_4_id64 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_config_produces_correct_variant(t, .Long_Id, staged_id_u64(vec(u64, {1, 2, 3})))
}

@(test)
port__encoder__id__staged_id__tests__test_config_produces_correct_variant__case_5_opt_id64 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_config_produces_correct_variant(t, .Opt_Long_Id, staged_id_opt_u64({1, nil, 3}))
}

// Takes ownership of `ids`.
test_roundtrip :: proc(t: ^testing.T, ids: Staged_Id) {
	ids := ids
	defer staged_id_destroy(&ids)
	int_enc := int_encoder_varint_with(.None)
	assert_roundtrip(t, &ids, int_enc)
}

@(test)
port__encoder__id__staged_id__tests__test_roundtrip__case_01_id32_basic :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_roundtrip(t, staged_id_u32(vec(u32, {1, 2, 100, 1000})))
}

@(test)
port__encoder__id__staged_id__tests__test_roundtrip__case_02_id32_single :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_roundtrip(t, staged_id_u32(vec(u32, {42})))
}

@(test)
port__encoder__id__staged_id__tests__test_roundtrip__case_03_id32_boundaries :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_roundtrip(t, staged_id_u32(vec(u32, {0, max(u32)})))
}

@(test)
port__encoder__id__staged_id__tests__test_roundtrip__case_04_id64_basic :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_roundtrip(t, staged_id_u64(vec(u64, {1, 2, 100, 1000})))
}

@(test)
port__encoder__id__staged_id__tests__test_roundtrip__case_05_id64_single :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_roundtrip(t, staged_id_u64(vec(u64, {max(u64)})))
}

@(test)
port__encoder__id__staged_id__tests__test_roundtrip__case_06_id64_boundaries :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_roundtrip(t, staged_id_u64(vec(u64, {0, max(u64)})))
}

@(test)
port__encoder__id__staged_id__tests__test_roundtrip__case_07_id64_large_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_roundtrip(t, staged_id_u64(vec(u64, {0, u64(max(u32)), u64(max(u32)) + 1, max(u64)})))
}

@(test)
port__encoder__id__staged_id__tests__test_roundtrip__case_08_opt_id32_with_nulls :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_roundtrip(t, staged_id_opt_u32({1, nil, 100, nil, 1000}))
}

@(test)
port__encoder__id__staged_id__tests__test_roundtrip__case_09_opt_id32_no_nulls :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_roundtrip(t, staged_id_opt_u32({1, 2, 3}))
}

@(test)
port__encoder__id__staged_id__tests__test_roundtrip__case_10_opt_id32_single_null :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_roundtrip(t, staged_id_opt_u32({nil}))
}

@(test)
port__encoder__id__staged_id__tests__test_roundtrip__case_11_opt_id64_with_nulls :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_roundtrip(t, staged_id_opt_u64({1, nil, u64(max(u32)) + 1, nil, max(u64)}))
}

@(test)
port__encoder__id__staged_id__tests__test_roundtrip__case_12_opt_id64_all_nulls :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_roundtrip(t, staged_id_opt_u64({nil, nil, nil}))
}

@(test)
port__encoder__id__staged_id__tests__test_roundtrip__case_13_none :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_roundtrip(t, Staged_Id_None{})
}

@(test)
port__encoder__id__staged_id__tests__test_roundtrip__case_14_empty_id32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_roundtrip(t, staged_id_u32(vec(u32, {})))
}

test_sequential_ids :: proc(t: ^testing.T, logical: Logical_Encoder, column_type: Column_Type) {
	input: Staged_Id
	#partial switch column_type {
	case .Id:
		input = staged_id_u32(sequence(u32, 1, 100))
	case .Opt_Id:
		ids: [100]Maybe(u32)
		for &id, i in ids {
			id = u32(i) + 1
		}
		input = staged_id_opt_u32(ids[:])
	case .Long_Id:
		input = staged_id_u64(sequence(u64, 1, 100))
	case .Opt_Long_Id:
		input = staged_id_opt_u64(range_ids(1, 100))
	case:
		testing.fail(t)
	}
	defer staged_id_destroy(&input)
	int_enc := int_encoder_varint_with(logical)
	assert_roundtrip(t, &input, int_enc)
}

@(test)
port__encoder__id__staged_id__tests__test_sequential_ids__logical_1_LogicalEncoder__None__column_type_1_CT__Id :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	test_sequential_ids(t, .None, .Id)
}

@(test)
port__encoder__id__staged_id__tests__test_sequential_ids__logical_1_LogicalEncoder__None__column_type_2_CT__OptId :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	test_sequential_ids(t, .None, .Opt_Id)
}

@(test)
port__encoder__id__staged_id__tests__test_sequential_ids__logical_1_LogicalEncoder__None__column_type_3_CT__LongId :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	test_sequential_ids(t, .None, .Long_Id)
}

@(test)
port__encoder__id__staged_id__tests__test_sequential_ids__logical_1_LogicalEncoder__None__column_type_4_CT__OptLongId :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	test_sequential_ids(t, .None, .Opt_Long_Id)
}

// At least one and fewer than `hi` random IDs. Free it with `delete`.
arb_ids :: proc($T: typeid, hi: int) -> [dynamic]T {
	ids := make([dynamic]T, rand.int_range(1, hi))
	for &id in ids {
		id = T(rand.uint64())
	}
	return ids
}

// 1 to 99 IDs, about half of them nil, in temp memory.
arb_opt_ids :: proc($T: typeid) -> []Maybe(T) {
	ids := make([]Maybe(T), rand.int_range(1, 100), context.temp_allocator)
	for &id in ids {
		if rand.int_max(2) == 1 {
			id = T(rand.uint64())
		}
	}
	return ids
}

// An encoder of varints with a random logical encoder.
arb_varint_encoder :: proc() -> Int_Encoder {
	return int_encoder_varint_with(rand.choice_enum(Logical_Encoder))
}

@(test)
port__encoder__id__staged_id__tests__test_roundtrip_opt_id32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		ids := staged_id_opt_u32(arb_opt_ids(u32))
		defer staged_id_destroy(&ids)
		assert_roundtrip(t, &ids, arb_varint_encoder())
	})
}

@(test)
port__encoder__id__staged_id__tests__test_roundtrip_id64 :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		ids := staged_id_u64(arb_ids(u64, 100))
		defer staged_id_destroy(&ids)
		assert_roundtrip(t, &ids, arb_varint_encoder())
	})
}

@(test)
port__encoder__id__staged_id__tests__test_roundtrip_id32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		ids := staged_id_u32(arb_ids(u32, 100))
		defer staged_id_destroy(&ids)
		assert_roundtrip(t, &ids, arb_varint_encoder())
	})
}

@(test)
port__encoder__id__staged_id__tests__test_roundtrip_opt_id64 :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		ids := staged_id_opt_u64(arb_opt_ids(u64))
		defer staged_id_destroy(&ids)
		assert_roundtrip(t, &ids, arb_varint_encoder())
	})
}

@(test)
port__encoder__id__staged_id__tests__test_correct_variant_produced_id32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		values := make([dynamic]u32, rand.int_range(1, 50))
		for &v in values {
			v = u32(rand.int_range(1, 1000))
		}
		ids := staged_id_u32(values)
		defer staged_id_destroy(&ids)
		assert_produces_correct_variant(t, &ids, .Id, arb_varint_encoder())
	})
}

@(test)
port__encoder__id__staged_id__tests__test_correct_variant_produced_id64 :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		ids := staged_id_u64(arb_ids(u64, 50))
		defer staged_id_destroy(&ids)
		assert_produces_correct_variant(t, &ids, .Long_Id, arb_varint_encoder())
	})
}

// Round-trip `Staged_Id` via full layer bytes (encode -> bytes -> parse ->
// decode).
assert_roundtrip :: proc(t: ^testing.T, ids: ^Staged_Id, int_enc: Int_Encoder, loc := #caller_location) {
	res, err := roundtrip_id_values(ids, int_enc)
	defer staged_id_destroy(&res)
	testing.expectf(t, err == nil, "Roundtrip failed: %v", err, loc = loc)
	expected := staged_id_from_optional(id_values(ids))
	defer staged_id_destroy(&expected)
	got_values, expected_values := id_values(&res), id_values(&expected)
	testing.expectf(
		t,
		maybe_slices_equal(got_values, expected_values),
		"%v != %v",
		got_values,
		expected_values,
		loc = loc,
	)
}

roundtrip_id_values :: proc(decoded: ^Staged_Id, int_enc: Int_Encoder) -> (ids: Staged_Id, err: Mlt_Error) {
	if _, none := decoded.(Staged_Id_None); none {
		return staged_id_from_optional(nil), nil
	}
	n := feature_count(decoded)
	enc := encoder_explicit(explicit_encoder_for_id(int_enc))
	buf := point_layer_bytes("id_roundtrip", decoded, enc) or_return
	defer delete(buf)
	p := parser_default()
	_, layer := layer_from_bytes(buf[:], &p) or_return
	layer01, is_layer01 := layer.(Layer01)
	if !is_layer01 {
		return {}, Mlt_Error_Not_Decoded("expected Tag01 layer")
	}
	d := decoder_default()
	defer decoder_destroy(&d)
	// When all source IDs were null, the encoder skips the ID column entirely.
	// On decode, the absent column is semantically identical to all-null IDs.
	present, ok := decode_ids(layer01, &d) or_return
	if !ok {
		return staged_id_from_optional(make([]Maybe(u64), n, context.temp_allocator)), nil
	}
	return present, nil
}

// Encode `ids` into a full layer, parse the raw ID, and pass it to `f`, with
// `column_type`.
with_encoded_raw_id :: proc(
	t: ^testing.T,
	ids: ^Staged_Id,
	int_enc: Int_Encoder,
	column_type: Column_Type,
	f: proc(t: ^testing.T, raw_id: ^Raw_Id, column_type: Column_Type),
	loc := #caller_location,
) {
	// Encode a full `Staged_Layer`, parse the layer back out, and inspect the raw ID field.
	// This exercises the ID encoding as it appears in a real layer payload.
	enc := encoder_explicit(explicit_encoder_for_id(int_enc))
	buf, encode_err := point_layer_bytes("id_test", ids, enc)
	defer delete(buf)
	testing.expectf(t, encode_err == nil, "encode failed: %v", encode_err, loc = loc)
	p := parser_default()
	_, layer, parse_err := layer_from_bytes(buf[:], &p)
	testing.expectf(t, parse_err == nil, "parse failed: %v", parse_err, loc = loc)
	layer01 := into_layer01(t, layer, loc)
	defer layer01_destroy(&layer01)
	if id, has_id := &layer01.id.?; has_id {
		if raw_id := lazy_parsed_as_raw(id); raw_id != nil {
			f(t, raw_id, column_type)
			return
		}
	}
	testing.expect(t, false, "expected raw id", loc = loc)
}

assert_produces_correct_variant :: proc(
	t: ^testing.T,
	input: ^Staged_Id,
	column_type: Column_Type,
	int_enc: Int_Encoder,
) {
	with_encoded_raw_id(
		t,
		input,
		int_enc,
		column_type,
		proc(t: ^testing.T, raw_id: ^Raw_Id, column_type: Column_Type) {
			if column_type == .Id || column_type == .Opt_Id {
				_, ok := raw_id.value.(Raw_Id_Value_Id32)
				testing.expect(t, ok, "Expected Id32 variant")
			} else {
				_, ok := raw_id.value.(Raw_Id_Value_Id64)
				testing.expect(t, ok, "Expected Id64 variant")
			}

			if column_type == .Opt_Id || column_type == .Opt_Long_Id {
				testing.expect(t, raw_presence_is_optional(&raw_id.presence), "Expected optional stream to be present")
			} else {
				testing.expect(t, !raw_presence_is_optional(&raw_id.presence), "Expected no optional stream")
			}
		},
	)
}

// The `<call> => <result>` lines of testdata/encoder01.txt whose call starts
// with `op`. Returns the file's bytes, which the lines borrow; free them with
// `delete`.
Golden_Line :: struct {
	args:     string,
	expected: string,
}

read_golden :: proc(t: ^testing.T, op: string) -> (data: []u8, lines: []Golden_Line, ok: bool) {
	path := testkit.package_file("testdata/encoder01.txt")
	read_err: os.Error
	data, read_err = os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, read_err == nil, "could not read %s: %v", path, read_err) {
		return nil, nil, false
	}
	list := make([dynamic]Golden_Line, context.temp_allocator)
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		if line == "" || line[0] == '#' {
			continue
		}
		call, _, expected := strings.partition(line, " => ")
		name, _, args := strings.partition(call, " ")
		if name == op {
			append(&list, Golden_Line{args = args, expected = expected})
		}
	}
	return data, list[:], true
}

// `0`/`1` per presence bit, in temp memory.
bits_text :: proc(presence: []bool) -> string {
	b := strings.builder_make(context.temp_allocator)
	for p in presence {
		strings.write_byte(&b, '1' if p else '0')
	}
	return strings.to_string(b)
}

// Comma-separated values, in temp memory.
list_text :: proc(values: []$T) -> string {
	b := strings.builder_make(context.temp_allocator)
	for v, i in values {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		fmt.sbprintf(&b, "%d", v)
	}
	return strings.to_string(b)
}

// The variant of `id`, its presence bits and its values, in temp memory.
staged_id_text :: proc(id: ^Staged_Id) -> string {
	switch &s in id {
	case Staged_Id_None:
		return "none"
	case Staged_Scalar(u32):
		return fmt.tprintf("u32 [%s]", list_text(s.values[:]))
	case Staged_Opt_Scalar(u32):
		return fmt.tprintf("opt_u32 [%s] [%s]", bits_text(s.presence[:]), list_text(s.values[:]))
	case Staged_Scalar(u64):
		return fmt.tprintf("u64 [%s]", list_text(s.values[:]))
	case Staged_Opt_Scalar(u64):
		return fmt.tprintf("opt_u64 [%s] [%s]", bits_text(s.presence[:]), list_text(s.values[:]))
	}
	return ""
}

// `StagedId::from_optional` of empty, null, dense, sparse, u32 and u64 ids.
@(test)
port__encoder__id__staged_id__from_optional_matches_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, lines, ok := read_golden(t, "staged_id")
	defer delete(data)
	if !ok {
		return
	}
	for line in lines {
		ids := make([dynamic]Maybe(u64), context.temp_allocator)
		if line.args != "." {
			text := line.args
			for id in strings.split_iterator(&text, ",") {
				if id == "-" {
					append(&ids, nil)
					continue
				}
				v, v_ok := strconv.parse_u64(id)
				testing.expectf(t, v_ok, "bad golden line: staged_id %s", line.args)
				append(&ids, v)
			}
		}
		staged := staged_id_from_optional(ids[:])
		got := staged_id_text(&staged)
		staged_id_destroy(&staged)
		testing.expectf(
			t,
			got == line.expected,
			"staged_id %s\n  got      %s\n  expected %s",
			line.args,
			got,
			line.expected,
		)
	}
	testing.expect_value(t, len(lines), 14)
}

// `CurveParams::from_vertices` of empty, flat, negative and full-range vertices.
@(test)
port__encoder__model__curve_params_match_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, lines, ok := read_golden(t, "curve")
	defer delete(data)
	if !ok {
		return
	}
	for line in lines {
		vertices := make([dynamic]i32, context.temp_allocator)
		if line.args != "." {
			text := line.args
			for v in strings.split_iterator(&text, ",") {
				n, n_ok := strconv.parse_i64(v)
				testing.expectf(t, n_ok, "bad golden line: curve %s", line.args)
				append(&vertices, i32(n))
			}
		}
		params := curve_params_from_vertices(vertices[:])
		got := fmt.tprintf("%d %d", params.shift, params.bits)
		testing.expectf(
			t,
			got == line.expected,
			"curve %s\n  got      %s\n  expected %s",
			line.args,
			got,
			line.expected,
		)
	}
	testing.expect_value(t, len(lines), 8)
}

network_from_name :: proc(name: string) -> (network: Network, ok: bool) {
	switch name {
	case "offline":
		return .Offline, true
	case "cellular3g":
		return .Cellular3_G, true
	case "cellular4g":
		return .Cellular4_G, true
	case "cellular5g":
		return .Cellular5_G, true
	}
	return {}, false
}

network_name :: proc(network: Network) -> string {
	switch network {
	case .Offline:
		return "offline"
	case .Cellular3_G:
		return "cellular3g"
	case .Cellular4_G:
		return "cellular4g"
	case .Cellular5_G:
		return "cellular5g"
	}
	return ""
}

// Every getter of `config`, as the golden writes them, in temp memory.
config_text :: proc(config: Encoder_Config) -> string {
	tessellation_text :: proc(tessellation: Tessellation) -> string {
		switch v in tessellation {
		case Tessellation_Off:
			return "off"
		case Tessellation_Always:
			return "always"
		case Tessellation_Auto:
			return fmt.tprintf("auto:%s:%s", "gljs" if v.client == .Gl_Js else "native", network_name(v.network))
		}
		return ""
	}
	b :: proc(v: bool) -> u8 {
		return 1 if v else 0
	}
	return fmt.tprintf(
		"tess=%s morton=%d hilbert=%d id=%d chain=%d vertex=%d fsst=%d fastpfor=%d shared_dict=%d 8bit=%d",
		tessellation_text(config.tessellation),
		b(config.attempt_spatial_morton_sort),
		b(config.attempt_spatial_hilbert_sort),
		b(config.attempt_id_sort),
		b(config.attempt_chain_sort),
		b(config.vertex_sort),
		b(config.allow_fsst),
		b(config.allow_fastpfor),
		b(config.allow_shared_dict),
		b(encoder_config_allow_8bit_ints(config)),
	)
}

// `EncoderConfig::from_profile` of every profile, and a config every `with_*` changed.
@(test)
port__encoder__model__profiles_match_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, lines, ok := read_golden(t, "profile")
	defer delete(data)
	if !ok {
		return
	}
	for line in lines {
		config: Encoder_Config
		family, _, network_arg := strings.partition(line.args, ":")
		switch family {
		case "native", "web":
			network, network_ok := network_from_name(network_arg)
			if !testing.expectf(t, network_ok, "bad golden line: profile %s", line.args) {
				continue
			}
			profile := Profile(Profile_Native(network)) if family == "native" else Profile(Profile_Web(network))
			config = encoder_config_from_profile(profile)
		case "min_size":
			config = encoder_config_from_profile(Profile_Min_Size{})
		case "diffable":
			config = encoder_config_from_profile(Profile_Diffable{})
		case "fast_encoding":
			config = encoder_config_from_profile(Profile_Fast_Encoding{})
		case "default":
			config = encoder_config_from_profile(profile_default())
		case "custom":
			config = encoder_config_from_profile(Profile_Native(.Offline))
			config = encoder_config_with_tessellation(config, Tessellation_Always{})
			config = encoder_config_with_fastpfor(config, false)
			config = encoder_config_with_spatial_morton_sort(config, true)
			config = encoder_config_with_chain_sort(config, true)
			config = encoder_config_with_vertex_sort(config, true)
			config = encoder_config_with_fsst(config, false)
			config = encoder_config_with_shared_dict(config, false)
			config = encoder_config_with_spatial_hilbert_sort(config, true)
			config = encoder_config_with_id_sort(config, true)
		case:
			testing.expectf(t, false, "bad golden line: profile %s", line.args)
			continue
		}
		got := config_text(config)
		testing.expectf(
			t,
			got == line.expected,
			"profile %s\n  got      %s\n  expected %s",
			line.args,
			got,
			line.expected,
		)
	}
	testing.expect_value(t, len(lines), 13)
}

// `EncodedUnknown::new` of every tag kind: the reserved tag 1 is refused.
@(test)
port__encoder__model__encoded_unknown_new_matches_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, lines, ok := read_golden(t, "unknown")
	defer delete(data)
	if !ok {
		return
	}
	for line in lines {
		tag, tag_ok := strconv.parse_u64(line.args)
		if !testing.expectf(t, tag_ok && tag <= 255, "bad golden line: unknown %s", line.args) {
			continue
		}
		value := make([dynamic]u8)
		append(&value, 1, 2)
		unknown, err := encoded_unknown_make(u8(tag), value)
		got := "ok"
		if err != nil {
			b := strings.builder_make(context.temp_allocator)
			strings.write_byte(&b, '!')
			mlt_error_format(&b, err)
			got = strings.to_string(b)
		} else {
			testing.expect_value(t, u32(unknown.tag), u32(tag))
			testing.expect_value(t, len(unknown.value), 2)
		}
		encoded_unknown_destroy(&unknown)
		testing.expectf(
			t,
			got == line.expected,
			"unknown %s\n  got      %s\n  expected %s",
			line.args,
			got,
			line.expected,
		)
	}
	testing.expect_value(t, len(lines), 4)
}

// `EncodedUnknown::write_to` of values of `n` bytes, `7 * i` each.
@(test)
port__encoder__unknown__write_to_matches_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, lines, ok := read_golden(t, "unknown_bytes")
	defer delete(data)
	if !ok {
		return
	}
	for line in lines {
		tag_text, _, len_text := strings.partition(line.args, ":")
		tag, tag_ok := strconv.parse_u64(tag_text)
		n, n_ok := strconv.parse_int(len_text)
		if !testing.expectf(t, tag_ok && tag <= 255 && n_ok, "bad golden line: unknown_bytes %s", line.args) {
			continue
		}
		value := make([dynamic]u8, n)
		for &b, i in value {
			b = u8(i * 7)
		}
		unknown, err := encoded_unknown_make(u8(tag), value)
		defer encoded_unknown_destroy(&unknown)
		testing.expect_value(t, err, nil)
		enc, write_err := encoded_unknown_write_to(
			&unknown,
			encoder_make(encoder_config_from_profile(profile_default())),
		)
		defer encoder_destroy(&enc)
		testing.expect_value(t, write_err, nil)
		testing.expect_value(t, bytes_text(enc.data[:]), line.expected)
	}
	testing.expect_value(t, len(lines), 6)
}

// Lowercase hex, `.` for no bytes, in temp memory.
bytes_text :: proc(bytes_: []u8) -> string {
	if len(bytes_) == 0 {
		return "."
	}
	b := strings.builder_make(context.temp_allocator)
	for x in bytes_ {
		fmt.sbprintf(&b, "%02x", x)
	}
	return strings.to_string(b)
}

// `!` and `err`'s text, in temp memory.
error_text :: proc(err: Mlt_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '!')
	mlt_error_format(&b, err)
	return strings.to_string(b)
}

// A name of a `staged_layer` line: `~` is the empty string.
spec_name :: proc(s: string) -> string {
	return "" if s == "~" else s
}

// A column of a `staged_layer` line: `<name>:<kind>:<features>`, or
// `<prefix>:dict:<suffix>|<suffix>:<features>`. Every second value of an
// optional column is null.
spec_property :: proc(s: string) -> (prop: Staged_Property, ok: bool) {
	fill :: proc(n: int, v: $T) -> [dynamic]T {
		out := make([dynamic]T, n)
		slice.fill(out[:], v)
		return out
	}
	opt :: proc(n: int, v: $T) -> []Maybe(T) {
		out := make([]Maybe(T), n, context.temp_allocator)
		for &x, i in out {
			if i % 2 == 0 {
				x = v
			}
		}
		return out
	}
	parts := strings.split(s, ":", context.temp_allocator)
	name := spec_name(parts[0])
	n := strconv.parse_int(parts[len(parts) - 1]) or_return
	switch parts[1] {
	case "bool":
		return staged_property_bool(name, fill(n, true)), true
	case "i8":
		return staged_property_i8(name, fill(n, i8(1))), true
	case "u8":
		return staged_property_u8(name, fill(n, u8(1))), true
	case "i32":
		return staged_property_i32(name, fill(n, i32(1))), true
	case "u32":
		return staged_property_u32(name, fill(n, u32(1))), true
	case "i64":
		return staged_property_i64(name, fill(n, i64(1))), true
	case "u64":
		return staged_property_u64(name, fill(n, u64(1))), true
	case "f32":
		return staged_property_f32(name, fill(n, f32(1))), true
	case "f64":
		return staged_property_f64(name, fill(n, f64(1))), true
	case "str":
		values := make([]string, n, context.temp_allocator)
		slice.fill(values, "v")
		str, err := staged_property_str(name, values)
		return str, err == nil
	case "opt_bool":
		return staged_property_opt_bool(name, opt(n, true)), true
	case "opt_i8":
		return staged_property_opt_i8(name, opt(n, i8(1))), true
	case "opt_u8":
		return staged_property_opt_u8(name, opt(n, u8(1))), true
	case "opt_i32":
		return staged_property_opt_i32(name, opt(n, i32(1))), true
	case "opt_u32":
		return staged_property_opt_u32(name, opt(n, u32(1))), true
	case "opt_i64":
		return staged_property_opt_i64(name, opt(n, i64(1))), true
	case "opt_u64":
		return staged_property_opt_u64(name, opt(n, u64(1))), true
	case "opt_f32":
		return staged_property_opt_f32(name, opt(n, f32(1))), true
	case "opt_f64":
		return staged_property_opt_f64(name, opt(n, f64(1))), true
	case "opt_str":
		opt_str, err := staged_property_opt_str(name, opt(n, "v"))
		return opt_str, err == nil
	case "dict":
		suffixes := strings.split(parts[2], "|", context.temp_allocator)
		columns := make([]Staged_Shared_Dict_Column, len(suffixes), context.temp_allocator)
		for suffix, i in suffixes {
			columns[i] = {
				suffix   = spec_name(suffix),
				values   = opt(n, "v"),
				presence = Presence_Mixed{},
			}
		}
		dict, err := staged_shared_dict_make(name, columns)
		return dict, err == nil
	}
	return {}, false
}

// `StagedLayer::new` of `<name> <extent> <features> <ids> <column>,...`: every
// check of the name, extent, feature counts and column names.
@(test)
port__encoder__model__staged_layer_new_matches_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, lines, ok := read_golden(t, "staged_layer")
	defer delete(data)
	if !ok {
		return
	}
	for line in lines {
		f := strings.split(line.args, " ", context.temp_allocator)
		if !testing.expectf(t, len(f) == 5, "bad golden line: staged_layer %s", line.args) {
			continue
		}
		extent, extent_ok := strconv.parse_u64(f[1])
		features, features_ok := strconv.parse_int(f[2])
		testing.expectf(t, extent_ok && features_ok, "bad golden line: staged_layer %s", line.args)
		geometry: Geometry_Values
		point := geo_types.Geometry(i32)(geo_types.point_make(i32(0), i32(0)))
		for _ in 0 ..< features {
			geometry_values_push_geom(&geometry, &point)
		}
		id := Staged_Id(Staged_Id_None{})
		if f[3] != "." {
			n, n_ok := strconv.parse_int(f[3])
			testing.expectf(t, n_ok, "bad golden line: staged_layer %s", line.args)
			id = staged_id_u32(sequence(u32, 1, n))
		}
		properties := make([dynamic]Staged_Property)
		if f[4] != "." {
			for column in strings.split(f[4], ",", context.temp_allocator) {
				prop, prop_ok := spec_property(column)
				testing.expectf(t, prop_ok, "bad golden line: staged_layer %s", line.args)
				append(&properties, prop)
			}
		}
		layer, err := staged_layer_make(spec_name(f[0]), u32(extent), id, geometry, properties)
		defer staged_layer_destroy(&layer)
		got := "ok" if err == nil else error_text(err)
		testing.expectf(
			t,
			got == line.expected,
			"staged_layer %s\n  got      %s\n  expected %s",
			line.args,
			got,
			line.expected,
		)
		if err == nil {
			testing.expect_value(t, layer.name, spec_name(f[0]))
			testing.expect_value(t, u32(layer.extent), u32(extent))
			testing.expect_value(t, geometry_values_feature_count(&layer.geometry), features)
		}
	}
	testing.expect_value(t, len(lines), 58)
}

// `StagedId::write_to` of `from_optional`'s ids, with the encodings picked
// automatically and by an explicit encoder.
@(test)
port__encoder__id__staged_id__write_to_matches_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, lines, ok := read_golden(t, "id_bytes")
	defer delete(data)
	if !ok {
		return
	}
	codecs := codecs_default()
	defer codecs_destroy(&codecs)
	for line in lines {
		enc_text, _, ids_text := strings.partition(line.args, " ")
		ids := make([dynamic]Maybe(u64), context.temp_allocator)
		if ids_text != "." {
			for id in strings.split(ids_text, ",", context.temp_allocator) {
				if id == "-" {
					append(&ids, nil)
					continue
				}
				v, v_ok := strconv.parse_u64(id)
				testing.expectf(t, v_ok, "bad golden line: id_bytes %s", line.args)
				append(&ids, v)
			}
		}
		enc: Encoder
		if enc_text == "auto" {
			enc = native_encoder()
		} else {
			int_enc, int_enc_ok := int_encoder_from_name(enc_text)
			testing.expectf(t, int_enc_ok, "bad golden line: id_bytes %s", line.args)
			enc = encoder_explicit(explicit_encoder_for_id(int_enc))
		}
		defer encoder_destroy(&enc)
		err := staged_id_write_to(staged_id_from_optional(ids[:]), &enc, &codecs)
		got := error_text(err)
		if err == nil {
			got = fmt.tprintf("%s %s", bytes_text(enc.meta[:]), bytes_text(enc.data[:]))
		}
		testing.expectf(
			t,
			got == line.expected,
			"id_bytes %s\n  got      %s\n  expected %s",
			line.args,
			got,
			line.expected,
		)
	}
	testing.expect_value(t, len(lines), 99)
}

// `<logical>:<physical>`, as the golden names an `IntEncoder`.
int_encoder_from_name :: proc(name: string) -> (enc: Int_Encoder, ok: bool) {
	logical_name, _, physical_name := strings.partition(name, ":")
	switch logical_name {
	case "none":
		enc.logical = .None
	case "delta":
		enc.logical = .Delta
	case "delta_rle":
		enc.logical = .Delta_Rle
	case "rle":
		enc.logical = .Rle
	case:
		return {}, false
	}
	switch physical_name {
	case "none":
		enc.physical = .None
	case "varint":
		enc.physical = .Var_Int
	case "fastpfor":
		enc.physical = .Fast_PFOR
	case:
		return {}, false
	}
	return enc, true
}

// `staged_id_from_optional_with_presence` stages what `staged_id_from_optional`
// does, given the presence and the width a layer's analysis finds.
@(test)
port__encoder__id__staged_id__from_optional_with_presence_agrees_with_from_optional :: proc(t: ^testing.T) {
	testkit.begin(t)
	check :: proc(t: ^testing.T, ids: []Maybe(u64), presence: Presence, max_: u64, loc := #caller_location) {
		analysis := Property_Stats {
			presence = presence,
			stats = Property_Typed_Stats_Unsigned{min = 0, max = max_},
		}
		got := staged_id_from_optional_with_presence(ids, &analysis)
		defer staged_id_destroy(&got)
		expected := staged_id_from_optional(ids)
		defer staged_id_destroy(&expected)
		testing.expectf(t, staged_id_equal(&got, &expected), "%v != %v", got, expected, loc = loc)
	}
	big := u64(max(u32))
	none := staged_id_from_optional_with_presence({1, 2}, nil)
	testing.expect(t, testkit.maybe(staged_id_feature_count(&none)) == nil)
	check(t, {nil, nil}, Presence_All_Null{}, 0)
	check(t, {1, big}, Presence_All_Present{}, big)
	check(t, {1, big + 1}, Presence_All_Present{}, big + 1)
	check(t, {nil, 1, nil, big}, Presence_Mixed{}, big)
	check(t, {nil, 1, nil, big + 1}, Presence_Mixed{}, big + 1)
	check(t, {3, nil}, 0, 3)
	check(t, {max(u64), nil}, 0, max(u64))
}

// ---------------------------------------------------------------------------
// Clones and equality of the staged types, one case per variant.

// Three features' values as every variant of `Staged_Property`. The dense
// values are the same with `sparse` or without, but features 1 and 2 swap
// which of them is null.
staged_properties :: proc(
	t: ^testing.T,
	name: string,
	seed: i8,
	sparse: bool,
	loc := #caller_location,
) -> [STAGED_PROPERTY_COUNT]Staged_Property {
	full :: proc($T: typeid, seed: i8) -> [dynamic]T {
		out := make([dynamic]T)
		append(&out, T(seed), T(3), T(4))
		return out
	}
	opt :: proc($T: typeid, seed: i8, sparse: bool) -> [3]Maybe(T) {
		return {T(seed), nil, T(3)} if sparse else {T(seed), T(3), nil}
	}
	bools := make([dynamic]bool)
	append(&bools, seed == 1, true, false)
	opt_bools := [3]Maybe(bool){seed == 1, nil, true} if sparse else [3]Maybe(bool){seed == 1, true, nil}
	text := "one" if seed == 1 else "two"
	opt_text := [3]Maybe(string){text, nil, "b"} if sparse else [3]Maybe(string){text, "b", nil}
	str, str_err := staged_property_str(name, {text, "b", "c"})
	testing.expect_value(t, str_err, nil, loc = loc)
	opt_str, opt_str_err := staged_property_opt_str(name, opt_text[:])
	testing.expect_value(t, opt_str_err, nil, loc = loc)
	columns := [1]Staged_Shared_Dict_Column{{suffix = ":en", values = opt_text[:], presence = Presence_Mixed{}}}
	dict, dict_err := staged_shared_dict_make(name, columns[:])
	testing.expect_value(t, dict_err, nil, loc = loc)

	opt_i8, opt_u8 := opt(i8, seed, sparse), opt(u8, seed, sparse)
	opt_i32, opt_u32 := opt(i32, seed, sparse), opt(u32, seed, sparse)
	opt_i64, opt_u64 := opt(i64, seed, sparse), opt(u64, seed, sparse)
	opt_f32, opt_f64 := opt(f32, seed, sparse), opt(f64, seed, sparse)
	return {
		staged_property_bool(name, bools),
		staged_property_i8(name, full(i8, seed)),
		staged_property_u8(name, full(u8, seed)),
		staged_property_i32(name, full(i32, seed)),
		staged_property_u32(name, full(u32, seed)),
		staged_property_i64(name, full(i64, seed)),
		staged_property_u64(name, full(u64, seed)),
		staged_property_f32(name, full(f32, seed)),
		staged_property_f64(name, full(f64, seed)),
		str,
		staged_property_opt_bool(name, opt_bools[:]),
		staged_property_opt_i8(name, opt_i8[:]),
		staged_property_opt_u8(name, opt_u8[:]),
		staged_property_opt_i32(name, opt_i32[:]),
		staged_property_opt_u32(name, opt_u32[:]),
		staged_property_opt_i64(name, opt_i64[:]),
		staged_property_opt_u64(name, opt_u64[:]),
		staged_property_opt_f32(name, opt_f32[:]),
		staged_property_opt_f64(name, opt_f64[:]),
		opt_str,
		dict,
	}
}

@(test)
port__encoder__property__model__staged_properties_equal_only_their_copies :: proc(t: ^testing.T) {
	testkit.begin(t)
	// strum's snake_case names, in the order of the variants.
	names := [STAGED_PROPERTY_COUNT]string {
		"bool",
		"i8",
		"u8",
		"i32",
		"u32",
		"i64",
		"u64",
		"f32",
		"f64",
		"str",
		"opt_bool",
		"opt_i8",
		"opt_u8",
		"opt_i32",
		"opt_u32",
		"opt_i64",
		"opt_u64",
		"opt_f32",
		"opt_f64",
		"opt_str",
		"shared_dict",
	}
	base := staged_properties(t, "p", 1, false)
	others := [3][STAGED_PROPERTY_COUNT]Staged_Property {
		staged_properties(t, "q", 1, false),
		staged_properties(t, "p", 2, false),
		staged_properties(t, "p", 1, true),
	}
	defer {
		support.destroy_all(base[:], staged_property_destroy)
		for &set in others {
			support.destroy_all(set[:], staged_property_destroy)
		}
	}
	for &a, i in base {
		testing.expect_value(t, staged_property_static_str(&a), names[i])
		testing.expect_value(t, staged_property_name(&a), "p")
		testing.expect_value(t, staged_property_feature_count(&a), 3)
		for &b, j in base {
			copy_ := staged_property_clone(&b)
			defer staged_property_destroy(&copy_)
			testing.expectf(t, staged_property_equal(&a, &copy_) == (i == j), "%s and %s", names[i], names[j])
		}
		for &set, what in others {
			// The masks differ only where there is one: from `opt_bool` on.
			equal := what == 2 && i < 10
			testing.expectf(t, staged_property_equal(&a, &set[i]) == equal, "%s, change %d", names[i], what)
		}
	}
	// A shared dictionary is its items too.
	dict := &base[STAGED_PROPERTY_COUNT - 1].(Staged_Shared_Dict)
	for change in 0 ..< 3 {
		copy_ := staged_shared_dict_clone(dict)
		defer staged_shared_dict_destroy(&copy_)
		testing.expect(t, staged_shared_dict_equal(dict, &copy_))
		switch change {
		case 0:
			staged_shared_dict_item_set_presence(&copy_.items[0], false)
		case 1:
			delete(copy_.items[0].suffix)
			copy_.items[0].suffix = strings.clone(":fr")
		case 2:
			item := pop(&copy_.items)
			staged_shared_dict_item_destroy(&item)
		}
		testing.expectf(t, !staged_shared_dict_equal(dict, &copy_), "change %d", change)
	}
}

@(test)
port__encoder__model__a_cloned_staged_layer_equals_its_source_until_a_part_changes :: proc(t: ^testing.T) {
	testkit.begin(t)
	ids := [3]Maybe(u64){1, nil, u64(1) << 40}
	geometry := geometry_values_make_tessellated()
	square := geo_types.Rect(i32){{0, 0}, {5, 5}}
	polygons := make([dynamic]geo_types.Polygon(i32))
	append(&polygons, geo_types.rect_to_polygon(square), geo_types.rect_to_polygon(square))
	shapes := [3]geo_types.Geometry(i32){square, geo_types.Multi_Polygon(i32){polygons}, square}
	for &shape in shapes {
		geometry_values_push_geom(&geometry, &shape)
		geo_types.geometry_destroy(&shape)
	}
	properties := make([dynamic]Staged_Property)
	first, second := staged_properties(t, "a", 1, false), staged_properties(t, "b", 1, true)
	append(&properties, first[3], second[19], first[20])
	for i in 0 ..< STAGED_PROPERTY_COUNT {
		if i != 3 && i != 20 {
			staged_property_destroy(&first[i])
		}
		if i != 19 {
			staged_property_destroy(&second[i])
		}
	}
	layer, err := staged_layer_make("layer", 4096, staged_id_from_optional(ids[:]), geometry, properties)
	defer staged_layer_destroy(&layer)
	if !testing.expect_value(t, err, nil) {
		return
	}

	differs :: proc(
		t: ^testing.T,
		layer: ^Staged_Layer,
		what: string,
		edit: proc(copy_: ^Staged_Layer),
		loc := #caller_location,
	) {
		copy_ := staged_layer_clone(layer)
		defer staged_layer_destroy(&copy_)
		testing.expectf(t, staged_layer_equal(&copy_, layer), "%s: a clone is equal", what, loc = loc)
		edit(&copy_)
		testing.expectf(t, !staged_layer_equal(&copy_, layer), "%s", what, loc = loc)
		testing.expectf(t, !staged_layer_equal(layer, &copy_), "%s, the other way", what, loc = loc)
	}
	differs(t, &layer, "name", proc(l: ^Staged_Layer) {
		delete(l.name)
		l.name = strings.clone("other")
	})
	differs(t, &layer, "extent", proc(l: ^Staged_Layer) {l.extent = Extent(512)})
	differs(t, &layer, "id", proc(l: ^Staged_Layer) {staged_id_destroy(&l.id)})
	differs(t, &layer, "types", proc(l: ^Staged_Layer) {l.geometry.vector_types[0] = .Point})
	differs(t, &layer, "geometries", proc(l: ^Staged_Layer) {(&l.geometry.geometry_offsets.?)[1] += 1})
	differs(t, &layer, "parts", proc(l: ^Staged_Layer) {(&l.geometry.part_offsets.?)[1] += 1})
	differs(t, &layer, "rings", proc(l: ^Staged_Layer) {(&l.geometry.ring_offsets.?)[1] += 1})
	differs(t, &layer, "indices", proc(l: ^Staged_Layer) {(&l.geometry.index_buffer.?)[1] += 1})
	differs(t, &layer, "triangles", proc(l: ^Staged_Layer) {(&l.geometry.triangle_offsets.?)[1] += 1})
	differs(t, &layer, "vertices", proc(l: ^Staged_Layer) {(&l.geometry.vertices.?)[1] += 1})
	differs(t, &layer, "no vertices", proc(l: ^Staged_Layer) {
		delete(l.geometry.vertices.?)
		l.geometry.vertices = nil
	})
	differs(t, &layer, "layout", proc(l: ^Staged_Layer) {l.geometry.layout = .Plain})
	differs(t, &layer, "columns", proc(l: ^Staged_Layer) {
		last := pop(&l.properties)
		staged_property_destroy(&last)
	})
	differs(t, &layer, "a column", proc(l: ^Staged_Layer) {
		(&l.properties[0].(Staged_Scalar(i32))).values[1] = 9
	})
}

@(test)
port__encoder__id__staged_id__ids_equal_only_their_copies :: proc(t: ^testing.T) {
	testkit.begin(t)
	big := u64(max(u32)) + 1
	ids := [9]Staged_Id {
		Staged_Id_None{},
		staged_id_from_optional({1, 2}),
		staged_id_from_optional({1, 3}),
		staged_id_from_optional({1, nil, 2}),
		staged_id_from_optional({1, 2, nil}),
		staged_id_from_optional({1, big}),
		staged_id_from_optional({2, big}),
		staged_id_from_optional({1, nil, big}),
		staged_id_from_optional({1, big, nil}),
	}
	defer for &id in ids {
		staged_id_destroy(&id)
	}
	for &a, i in ids {
		for &b, j in ids {
			copy_ := staged_id_clone(&b)
			defer staged_id_destroy(&copy_)
			testing.expectf(t, staged_id_equal(&a, &copy_) == (i == j), "%d and %d", i, j)
		}
	}
}

@(test)
port__encoder__unknown__an_unknown_layer_copies_its_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := [3]u8{9, 8, 7}
	unknown := encoded_unknown_from_unknown(Unknown{tag = 5, value = data[:]})
	defer encoded_unknown_destroy(&unknown)
	testing.expect_value(t, u32(unknown.tag), 5)
	testing.expect(t, slice.equal(unknown.value[:], data[:]))
	copy_ := encoded_unknown_clone(&unknown)
	defer encoded_unknown_destroy(&copy_)
	testing.expect(t, encoded_unknown_equal(&copy_, &unknown))
	copy_.value[2] = 6
	testing.expect(t, !encoded_unknown_equal(&copy_, &unknown))
	copy_.value[2] = 7
	copy_.tag = 6
	testing.expect(t, !encoded_unknown_equal(&copy_, &unknown))
}

@(test)
port__encoder__model__a_stream_is_named_by_its_column_and_path :: proc(t: ^testing.T) {
	testkit.begin(t)
	flat := stream_ctx_prop_data("name")
	testing.expect_value(t, stream_ctx_qualified(&flat), "name")
	child := stream_ctx_prop2(Offset_Type.String, "name", ":en")
	testing.expect_value(t, stream_ctx_qualified(&child), "name:en")
}

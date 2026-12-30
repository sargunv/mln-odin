#+test
#+private file
package mln_ffi_plugin_abi

import "base:runtime"
import "core:encoding/base64"
import "core:encoding/hex"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

import serde_json "mln:third_party/serde_json"

@(test)
json__opt_base64__tests__base64_round_trips_all_padding_lengths_and_rejects_bad_input :: proc(t: ^testing.T) {
	testkit.begin(t)
	for sample in ([?]string{"", "M", "ML", "MLN", "MLN\x01\x00\xff\x80"}) {
		encoded := base64.encode(transmute([]u8)sample)
		defer delete(encoded)
		decoded, err := opt_base64_decode(encoded)
		defer delete(decoded)
		if !testing.expect(t, err == nil) {
			return
		}
		testing.expect(t, slice.equal(decoded[:], transmute([]u8)sample))
	}
	encoded := base64.encode(transmute([]u8)string("MLN\x01"))
	defer delete(encoded)
	testing.expect_value(t, encoded, "TUxOAQ==")
	{
		out, err := opt_base64_decode("abc")
		defer delete(out)
		testing.expect(t, err != nil)
	}
	{
		out, err := opt_base64_decode("TUx!")
		defer delete(out)
		testing.expect(t, err != nil)
	}
	{
		out, err := opt_base64_decode("AA==AAAA")
		defer delete(out)
		testing.expect(t, err != nil)
	}
	{
		out, err := opt_base64_decode("AB==")
		defer delete(out)
		testing.expect(t, err != nil)
	}
}

// The descriptors of one type that were read, with what they encode to.
Kept :: struct($T: typeid) {
	values: [dynamic]T,
	texts:  [dynamic]string,
}

// Decodes `input` into the text the golden has for it, checking that a copy of
// the value equals it and that it equals each value of `kept`, which it joins,
// that encodes to the same text. `extra` is nil or writes the golden's last
// column.
check_descriptor :: proc(
	t: ^testing.T,
	kept: ^Kept($T),
	input: string,
	clone: proc(self: ^T, allocator: runtime.Allocator) -> T,
	equal: proc(a, b: ^T) -> bool,
	destroy: proc(self: ^T, allocator: runtime.Allocator),
	extra: proc(b: ^strings.Builder, self: ^T) = nil,
) -> (
	ok: bool,
	text: string,
	extra_text: string,
) {
	value, err := decode_json(T, transmute([]u8)input)
	defer destroy(&value, context.allocator)
	b := strings.builder_make(context.temp_allocator)
	if err != nil {
		abi_error_format(&b, err)
		return false, strings.to_string(b), ""
	}
	copy_ := clone(&value, context.allocator)
	testing.expectf(t, equal(&value, &copy_), "a copy differs: %s", input)
	destroy(&copy_, context.allocator)
	destroy(&copy_, context.allocator)
	bytes_, encode_err := encode_json(&value, context.temp_allocator)
	testing.expect(t, encode_err == nil)
	for &other, i in kept.values {
		same := kept.texts[i] == string(bytes_[:])
		testing.expectf(t, equal(&value, &other) == same, "%s\n  and  %s", bytes_[:], kept.texts[i])
	}
	append(&kept.values, clone(&value, kept.values.allocator))
	append(&kept.texts, strings.clone(string(bytes_[:]), kept.texts.allocator))
	if extra != nil {
		extra(&b, &value)
	}
	return true, string(bytes_[:]), strings.to_string(b)
}

@(test)
port__json__descriptors_decode_and_encode_as_serde_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, read_err := os.read_entire_file(testkit.package_file("testdata/wire-02/json.jsonl"), context.allocator)
	defer delete(data)
	if !testing.expect(t, read_err == nil) {
		return
	}
	// Freed with the arena.
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena)
	defer mem.dynamic_arena_destroy(&arena)
	kept_allocator := mem.dynamic_arena_allocator(&arena)
	layers := Kept(Layer_Desc_Json) {
		make([dynamic]Layer_Desc_Json, kept_allocator),
		make([dynamic]string, kept_allocator),
	}
	programs := Kept(Program_Desc_Json) {
		make([dynamic]Program_Desc_Json, kept_allocator),
		make([dynamic]string, kept_allocator),
	}
	expressions := Kept(Expr_Function_Desc_Json) {
		make([dynamic]Expr_Function_Desc_Json, kept_allocator),
		make([dynamic]string, kept_allocator),
	}
	projections := Kept(Projection_Desc_Json) {
		make([dynamic]Projection_Desc_Json, kept_allocator),
		make([dynamic]string, kept_allocator),
	}
	members := Kept(Member_Desc_Json) {
		make([dynamic]Member_Desc_Json, kept_allocator),
		make([dynamic]string, kept_allocator),
	}
	transforms := Kept(Feature_Transform_Desc_Json) {
		make([dynamic]Feature_Transform_Desc_Json, kept_allocator),
		make([dynamic]string, kept_allocator),
	}
	lines := string(data)
	count := 0
	for line in strings.split_lines_iterator(&lines) {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		row, row_err := serde_json.from_str(line, context.temp_allocator)
		if !testing.expect(t, row_err == nil) {
			return
		}
		column :: proc(row: serde_json.Value, i: int) -> string {
			text, _ := serde_json.value_as_str(serde_json.value_index_array(row, i))
			return text
		}
		input := column(row, 1)
		ok: bool
		text, extra: string
		switch column(row, 0) {
		case "layer":
			ok, text, extra = check_descriptor(
				t,
				&layers,
				input,
				layer_desc_json_clone,
				layer_desc_json_equal,
				layer_desc_json_destroy,
				proc(b: ^strings.Builder, self: ^Layer_Desc_Json) {
					for &property, i in self.properties {
						if i > 0 {
							strings.write_byte(b, ' ')
						}
						by_default := property_default_json_default_transitions(&property.default)
						strings.write_byte(b, '1' if by_default else '0')
						strings.write_byte(b, '1' if property_desc_json_effective_transitions(&property) else '0')
					}
				},
			)
		case "program":
			ok, text, extra = check_descriptor(
				t,
				&programs,
				input,
				program_desc_json_clone,
				program_desc_json_equal,
				program_desc_json_destroy,
			)
		case "expression":
			ok, text, extra = check_descriptor(
				t,
				&expressions,
				input,
				expr_function_desc_json_clone,
				expr_function_desc_json_equal,
				expr_function_desc_json_destroy,
			)
		case "projection":
			ok, text, extra = check_descriptor(
				t,
				&projections,
				input,
				projection_desc_json_clone,
				projection_desc_json_equal,
				projection_desc_json_destroy,
				proc(b: ^strings.Builder, self: ^Projection_Desc_Json) {
					bounds := tile_matrix_set_json_full_bounds(self.tile_matrix_set)
					bytes_, _ := encode_json(&bounds, context.temp_allocator)
					strings.write_string(b, string(bytes_[:]))
				},
			)
		case "member":
			ok, text, extra = check_descriptor(
				t,
				&members,
				input,
				member_desc_json_clone,
				member_desc_json_equal,
				member_desc_json_destroy,
			)
		case "feature_transform":
			ok, text, extra = check_descriptor(
				t,
				&transforms,
				input,
				feature_transform_desc_json_clone,
				feature_transform_desc_json_equal,
				feature_transform_desc_json_destroy,
			)
		}
		testing.expectf(
			t,
			ok == (column(row, 2) == "ok") && text == column(row, 3) && extra == column(row, 4),
			"%s\n  got  %s %s\n  want %s %s",
			input,
			text,
			extra,
			column(row, 3),
			column(row, 4),
		)
		count += 1
	}
	testing.expect_value(t, count, 7246)
}

// The value of a member that a descriptor does not have is skipped, not read:
// only its grammar can fail.
@(test)
port__json__unknown_members_are_skipped_unread :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, read_err := os.read_entire_file(testkit.package_file("testdata/wire-02/json_ignored.tsv"), context.allocator)
	defer delete(data)
	if !testing.expect(t, read_err == nil) {
		return
	}
	lines := string(data)
	count := 0
	for line in strings.split_lines_iterator(&lines) {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		row := strings.split(line, "\t", context.temp_allocator)
		input, input_err := hex.decode(transmute([]u8)row[1], context.temp_allocator)
		want, want_err := hex.decode(transmute([]u8)row[2], context.temp_allocator)
		testing.expect(t, input_err == nil && want_err == nil)
		value, err := decode_json(Feature_Transform_Desc_Json, input)
		defer feature_transform_desc_json_destroy(&value)
		b := strings.builder_make(context.temp_allocator)
		if err != nil {
			strings.write_byte(&b, '!')
			abi_error_format(&b, err)
		} else {
			bytes_, _ := encode_json(&value, context.temp_allocator)
			strings.write_string(&b, string(bytes_[:]))
		}
		got := strings.to_string(b)
		testing.expectf(t, got == string(want), "%s\n  got  %s\n  want %s", input, got, want)
		count += 1
	}
	testing.expect_value(t, count, 602)
}

// The parts of a program compare by value, each field of them.
@(test)
port__json__program_parts_compare_by_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	defined, same, other := Variants_Json("D"), Variants_Json("D"), Variants_Json("E")
	testing.expect(t, variants_json_equal(&defined, &same) && !variants_json_equal(&defined, &other))

	wgsl := Wgsl_Source_Json{"v", "f", "p"}
	wgsl_same, wgsl_other := wgsl, wgsl
	wgsl_other.prelude = "q"
	testing.expect(t, wgsl_source_json_equal(&wgsl, &wgsl_same) && !wgsl_source_json_equal(&wgsl, &wgsl_other))
	msl := Msl_Source_Json{"v", "f", "s", true}
	msl_same, msl_other := msl, msl
	msl_other.fast_math = false
	testing.expect(t, msl_source_json_equal(&msl, &msl_same) && !msl_source_json_equal(&msl, &msl_other))
	hlsl := Hlsl_Source_Json{"s", "v", "f"}
	hlsl_same, hlsl_other := hlsl, hlsl
	hlsl_other.shared = ""
	testing.expect(t, hlsl_source_json_equal(&hlsl, &hlsl_same) && !hlsl_source_json_equal(&hlsl, &hlsl_other))

	buffer := Buffer_Desc_Json {
		name   = "b",
		kind   = .Storage,
		stages = .Both,
	}
	buffer_kind, buffer_stages := buffer, buffer
	buffer_kind.kind = .Uniform
	buffer_stages.stages = .Vertex
	testing.expect(t, !buffer_desc_json_equal(&buffer, &buffer_kind))
	testing.expect(t, !buffer_desc_json_equal(&buffer, &buffer_stages))
	precision := Glsl_Es_Member_Precision_Json {
		block_name = "b",
		precision  = .High,
	}
	precision_other := precision
	precision_other.precision = .Low
	testing.expect(t, !glsl_es_member_precision_json_equal(&precision, &precision_other))

	program, program_err := decode_json(
		Program_Desc_Json,
		transmute([]u8)string(`{"name":"p","projection":"per_draw","clip_layer_depth":true,"properties":[]}`),
	)
	defer program_desc_json_destroy(&program)
	testing.expect(t, program_err == nil && program.clip_layer_depth)
	program_other := program
	program_other.clip_layer_depth = false
	testing.expect(t, !program_desc_json_equal(&program, &program_other))
}

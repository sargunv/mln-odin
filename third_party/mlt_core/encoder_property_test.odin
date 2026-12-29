#+test
#+private file
package mln_third_party_mlt_core

import "core:fmt"
import "core:math/rand"
import "core:mem"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import "mln:support"

import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"

// The round trips read the decoded columns through `encoder04_into_tile`, which
// gathers what a tile would hold.

// How many random cases a property test draws.
PROPTEST_CASES :: 256

arb_logical_encoder :: proc() -> Logical_Encoder {
	return rand.choice_enum(Logical_Encoder)
}

arb_physical_encoder :: proc() -> Physical_Encoder {
	return rand.choice_enum(Physical_Encoder)
}

// `Physical_Encoder` variants that are valid for 64-bit integers
// (i.e. everything except `Fast_PFOR`).
arb_physical_no_fastpfor :: proc() -> Physical_Encoder {
	return rand.choice([]Physical_Encoder{.None, .Var_Int})
}

arb_int_encoder :: proc() -> Int_Encoder {
	logical := arb_logical_encoder()
	return Int_Encoder{logical = logical, physical = arb_physical_encoder()}
}

// `Int_Encoder` strategy that excludes `Fast_PFOR`, which only handles 32-bit integers.
arb_int_encoder_no_fastpfor :: proc() -> Int_Encoder {
	logical := arb_logical_encoder()
	return Int_Encoder{logical = logical, physical = arb_physical_no_fastpfor()}
}

// A number of any bit pattern.
arb_bits :: proc($T: typeid) -> T {
	when size_of(T) == 8 {
		return transmute(T)rand.uint64()
	} else {
		return transmute(T)rand.uint32()
	}
}

// True or false, equally likely.
arb_bool :: proc() -> bool {
	return rand.int_max(2) == 1
}

// At least `lo` and fewer than `hi` values, about half of them nil, and whether
// any is present.
arb_opt_values :: proc($T: typeid, value: proc() -> T, lo := 1, hi := 100) -> (values: []Maybe(T), ok: bool) {
	values = make([]Maybe(T), rand.int_range(lo, hi))
	for &v in values {
		if arb_bool() {
			v = value()
			ok = true
		}
	}
	return
}

// `lo` to `hi` characters of `alphabet`.
arb_string :: proc(alphabet: string, lo, hi: int) -> string {
	out := make([]u8, rand.int_range(lo, hi + 1))
	for &c in out {
		c = alphabet[rand.int_max(len(alphabet))]
	}
	return string(out)
}

LOWER :: "abcdefghijklmnopqrstuvwxyz"
UPPER :: "ABCDEFGHIJKLMNOPQRSTUVWXYZ"

// `"[a-zA-Z0-9 ]{0,30}"`.
arb_name :: proc() -> string {
	return arb_string(LOWER + UPPER + "0123456789 ", 0, 30)
}

staged_len :: proc(staged: ^Staged_Property) -> int {
	switch &s in staged {
	case Staged_Scalar(bool):
		return len(s.values)
	case Staged_Scalar(i8):
		return len(s.values)
	case Staged_Scalar(u8):
		return len(s.values)
	case Staged_Scalar(i32):
		return len(s.values)
	case Staged_Scalar(u32):
		return len(s.values)
	case Staged_Scalar(i64):
		return len(s.values)
	case Staged_Scalar(u64):
		return len(s.values)
	case Staged_Scalar(f32):
		return len(s.values)
	case Staged_Scalar(f64):
		return len(s.values)
	case Staged_Opt_Scalar(bool):
		return len(s.presence)
	case Staged_Opt_Scalar(i8):
		return len(s.presence)
	case Staged_Opt_Scalar(u8):
		return len(s.presence)
	case Staged_Opt_Scalar(i32):
		return len(s.presence)
	case Staged_Opt_Scalar(u32):
		return len(s.presence)
	case Staged_Opt_Scalar(i64):
		return len(s.presence)
	case Staged_Opt_Scalar(u64):
		return len(s.presence)
	case Staged_Opt_Scalar(f32):
		return len(s.presence)
	case Staged_Opt_Scalar(f64):
		return len(s.presence)
	case Staged_Property_Str:
		return len(s.lengths)
	case Staged_Property_Opt_Str:
		return len(s.lengths)
	case Staged_Shared_Dict:
		return 0 if len(s.items) == 0 else len(s.items[0].ranges)
	}
	return 0
}

strs :: proc(vals: []string) -> []Maybe(string) {
	out := make([]Maybe(string), len(vals))
	for v, i in vals {
		out[i] = v
	}
	return out
}

presence :: proc(values: []Maybe($T)) -> Presence {
	for v in values {
		if v == nil {
			return Presence_Mixed{}
		}
	}
	return Presence_All_Present{}
}

// One `(name, values)` column for `shared_dict_prop`.
Col :: struct {
	name:   string,
	values: []Maybe(string),
}

shared_dict_prop :: proc(t: ^testing.T, name: string, children: []Col, loc := #caller_location) -> Staged_Property {
	columns := make([]Staged_Shared_Dict_Column, len(children))
	for c, i in children {
		columns[i] = Staged_Shared_Dict_Column {
			suffix   = c.name,
			values   = c.values,
			presence = presence(c.values),
		}
	}
	dict, err := staged_shared_dict_make(name, columns)
	if err != nil {
		testing.fail_now(t, fmt.tprintf("build shared dict: %v", err), loc)
	}
	return dict
}

// The feature count and columns of a shared dictionary, at least one value
// present.
arb_shared_dict_children :: proc() -> (n: int, children: []Col) {
	n = rand.int_range(1, 20)
	children = make([]Col, rand.int_range(1, 5))
	some := false
	for &child in children {
		child.name = arb_string(LOWER, 1, 6)
		present: bool
		child.values, present = arb_opt_values(string, proc() -> string {
				return arb_string(LOWER + UPPER + " ", 0, 20)
			}, n, n + 1)
		some ||= present
	}
	if !some {
		children[0].values[0] = ""
	}
	return
}

// Build a `(name, values)` pair for use as a `shared_dict_prop` column.
col :: proc(name: string, values: []Maybe(string)) -> Col {
	return Col{name, values}
}

// Shorthand for a non-null `Prop_Value_Str`.
ps :: proc(s: string) -> Prop_Value {
	return Prop_Value_Str(s)
}

// Create a `Geometry_Values` with `n` degenerate point features at the origin.
n_point_geometry :: proc(n: int) -> Geometry_Values {
	g: Geometry_Values
	for _ in 0 ..< n {
		p := geo_types.Geometry(i32)(geo_types.Point(i32){[2]i32{0, 0}})
		geometry_values_push_geom(&g, &p)
	}
	return g
}

max_staged_len :: proc(props: []Staged_Property) -> int {
	n := 0
	for &p in props {
		n = max(n, staged_len(&p))
	}
	return n
}

// Encode `props` as a layer with matching point geometry and return the raw bytes.
encode_to_bytes :: proc(t: ^testing.T, props: [dynamic]Staged_Property, loc := #caller_location) -> []u8 {
	return encode_to_bytes_explicit(t, props, explicit_encoder_all(INT_ENCODER_VARINT), loc)
}

// Encode `props` with explicit encoder config and return the raw bytes.
encode_to_bytes_explicit :: proc(
	t: ^testing.T,
	props: [dynamic]Staged_Property,
	cfg: Explicit_Encoder,
	loc := #caller_location,
) -> []u8 {
	n := max_staged_len(props[:])
	layer, layer_err := staged_layer_make("test", 4096, Staged_Id_None{}, n_point_geometry(n), props)
	if layer_err != nil {
		testing.fail_now(t, fmt.tprintf("staged layer: %v", layer_err), loc)
	}
	enc := encoder_explicit(cfg)
	codecs := codecs_default()
	defer codecs_destroy(&codecs)
	out, err := staged_layer_encode_into(layer, enc, &codecs)
	if err != nil {
		testing.fail_now(t, fmt.tprintf("encoding failed: %v", err), loc)
	}
	bytes_, bytes_err := encoder_into_layer_bytes(out)
	if bytes_err != nil {
		testing.fail_now(t, fmt.tprintf("into_layer_bytes failed: %v", bytes_err), loc)
	}
	return bytes_[:]
}

// What `Layer01::into_tile` would put in a tile, from the decoded columns.
// Borrows the layer's bytes; the rest is from the context allocator.
@(private = "package")
Encoder04_Tile :: struct {
	property_names: []string,
	// One slice per feature, one value per column.
	properties:     [][]Prop_Value,
	ids:            []Maybe(u64),
	geometry:       Geometry_Values,
}

// Decodes every column of `layer` and gathers what a tile would hold.
//
// Takes ownership of `layer`.
@(private = "package")
encoder04_into_tile :: proc(t: ^testing.T, layer: Layer01, d: ^Decoder, loc := #caller_location) -> Encoder04_Tile {
	parsed, err := layer01_decode_all(layer, d)
	if err != nil {
		testing.fail_now(t, fmt.tprintf("decode failed: %v", err), loc)
	}
	n := len(parsed.geometry.vector_types)
	names := make([dynamic]string)
	columns := make([dynamic][]Prop_Value)
	scalar :: proc(
		names: ^[dynamic]string,
		columns: ^[dynamic][]Prop_Value,
		v: ^Parsed_Scalar($T),
		value: proc(v: Maybe(T)) -> Prop_Value,
	) {
		values := present_values_materialize(&v.presence)
		column := make([]Prop_Value, len(values))
		for x, i in values {
			column[i] = value(x)
		}
		append(names, v.name)
		append(columns, column)
	}
	for &prop in parsed.properties {
		switch &v in prop {
		case Parsed_Scalar(bool):
			scalar(&names, &columns, &v, proc(v: Maybe(bool)) -> Prop_Value {return Prop_Value_Bool(v)})
		case Parsed_Scalar(i8):
			scalar(&names, &columns, &v, proc(v: Maybe(i8)) -> Prop_Value {return Prop_Value_I8(v)})
		case Parsed_Scalar(u8):
			scalar(&names, &columns, &v, proc(v: Maybe(u8)) -> Prop_Value {return Prop_Value_U8(v)})
		case Parsed_Scalar(i32):
			scalar(&names, &columns, &v, proc(v: Maybe(i32)) -> Prop_Value {return Prop_Value_I32(v)})
		case Parsed_Scalar(u32):
			scalar(&names, &columns, &v, proc(v: Maybe(u32)) -> Prop_Value {return Prop_Value_U32(v)})
		case Parsed_Scalar(i64):
			scalar(&names, &columns, &v, proc(v: Maybe(i64)) -> Prop_Value {return Prop_Value_I64(v)})
		case Parsed_Scalar(u64):
			scalar(&names, &columns, &v, proc(v: Maybe(u64)) -> Prop_Value {return Prop_Value_U64(v)})
		case Parsed_Scalar(f32):
			scalar(&names, &columns, &v, proc(v: Maybe(f32)) -> Prop_Value {return Prop_Value_F32(v)})
		case Parsed_Scalar(f64):
			scalar(&names, &columns, &v, proc(v: Maybe(f64)) -> Prop_Value {return Prop_Value_F64(v)})
		case Parsed_Strings:
			values := parsed_strings_materialize(&v)
			column := make([]Prop_Value, len(values))
			for x, i in values {
				column[i] = Prop_Value_Str(x)
			}
			append(&names, v.name)
			append(&columns, column)
		case Parsed_Shared_Dict:
			for &item in v.items {
				column := make([]Prop_Value, parsed_shared_dict_item_feature_count(&item))
				for &out, i in column {
					if x, ok := parsed_shared_dict_item_get(&item, &v, i); ok {
						out = Prop_Value_Str(x)
					} else {
						out = Prop_Value_Str(nil)
					}
				}
				append(&names, strings.concatenate({v.prefix, item.suffix}))
				append(&columns, column)
			}
		}
	}
	tile := Encoder04_Tile {
		property_names = names[:],
		properties     = make([][]Prop_Value, n),
		ids            = make([]Maybe(u64), n),
		geometry       = parsed.geometry,
	}
	for column, c in columns {
		if len(column) != n {
			testing.fail_now(t, fmt.tprintf("column %d holds %d values of %d", c, len(column), n), loc)
		}
	}
	for &feature, f in tile.properties {
		feature = make([]Prop_Value, len(columns))
		for column, c in columns {
			feature[c] = column[f]
		}
	}
	if id := parsed_layer01_id(&parsed); id != nil {
		for &out, f in tile.ids {
			if x, ok := present_values_get(&id^, f); ok {
				out = x
			}
		}
	}
	return tile
}

// Encode and immediately decode `props` into a tile using auto varint encoding.
encode_and_tile :: proc(t: ^testing.T, props: []Staged_Property, loc := #caller_location) -> Encoder04_Tile {
	return encode_and_tile_explicit(t, props, explicit_encoder_all(INT_ENCODER_VARINT), loc)
}

encode_and_tile_explicit :: proc(
	t: ^testing.T,
	props: []Staged_Property,
	cfg: Explicit_Encoder,
	loc := #caller_location,
) -> Encoder04_Tile {
	bytes_ := encode_to_bytes_explicit(t, slice.clone_to_dynamic(props), cfg, loc)
	d := decoder_default()
	defer decoder_destroy(&d)
	return encoder04_into_tile(t, encoder04_layer01(t, bytes_, loc), &d, loc)
}

// The `Layer01` in `bytes_`, still lazy. Bytes after it are ignored.
@(private = "package")
encoder04_layer01 :: proc(t: ^testing.T, bytes_: []u8, loc := #caller_location) -> Layer01 {
	p := parser_default()
	_, layer, err := layer_from_bytes(bytes_, &p)
	if err != nil {
		testing.fail_now(t, fmt.tprintf("layer parse failed: %v", err), loc)
	}
	return into_layer01(t, layer, loc)
}

expect_names :: proc(t: ^testing.T, tile: ^Encoder04_Tile, want: []string, loc := #caller_location) {
	testing.expectf(
		t,
		slice.equal(tile.property_names, want),
		"names: got %v, want %v",
		tile.property_names,
		want,
		loc = loc,
	)
}

expect_prop :: proc(
	t: ^testing.T,
	tile: ^Encoder04_Tile,
	feature, column: int,
	want: Prop_Value,
	loc := #caller_location,
) {
	got := tile.properties[feature][column]
	testing.expectf(t, got == want, "feature %d column %d: got %v, want %v", feature, column, got, want, loc = loc)
}

// Random optional integers survive a round trip.
//
// A column without nulls has no presence stream; `integer_absent` tests those.
integer_present :: proc(
	t: ^testing.T,
	$T: typeid,
	$V: typeid,
	$staged: proc(values: []Maybe(T)) -> Staged_Property,
	$int_encoder: proc() -> Int_Encoder,
) {
	testkit.proptest(
		t,
		PROPTEST_CASES,
		proc(t: ^testing.T) {
			arena: virtual.Arena
			context.allocator = geometry_test_arena(t, &arena)
			defer virtual.arena_destroy(&arena)
			values, ok := arb_opt_values(T, proc() -> T {return arb_bits(T)})
			enc := int_encoder()
			// All-null columns are skipped in encoding; only test when at
			// least one value is present.
			if !ok {
				return
			}
			tile := encode_and_tile_explicit(t, {staged(values)}, explicit_encoder_all(enc))
			expect_names(t, &tile, {"x"})
			for ov, i in values {
				expect_prop(t, &tile, i, 0, V(ov))
			}
		},
	)
}

// Random integers without nulls survive a round trip.
integer_absent :: proc(
	t: ^testing.T,
	$T: typeid,
	$V: typeid,
	$staged: proc(values: [dynamic]T) -> Staged_Property,
	$int_encoder: proc() -> Int_Encoder,
) {
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		arena: virtual.Arena
		context.allocator = geometry_test_arena(t, &arena)
		defer virtual.arena_destroy(&arena)
		values := make([dynamic]T, rand.int_range(1, 100))
		for &v in values {
			v = arb_bits(T)
		}
		enc := int_encoder()
		tile := encode_and_tile_explicit(t, {staged(slice.clone_to_dynamic(values[:]))}, explicit_encoder_all(enc))
		expect_names(t, &tile, {"x"})
		for v, i in values {
			expect_prop(t, &tile, i, 0, V(v))
		}
	})
}

// i32, u32 - all physical encoders are valid.

@(test)
port__encoder__property__tests__i32_present :: proc(t: ^testing.T) {
	testkit.begin(t)
	integer_present(t, i32, Prop_Value_I32, proc(values: []Maybe(i32)) -> Staged_Property {
			return staged_property_opt_i32("x", values)
		}, arb_int_encoder)
}

@(test)
port__encoder__property__tests__i32_absent :: proc(t: ^testing.T) {
	testkit.begin(t)
	integer_absent(t, i32, Prop_Value_I32, proc(values: [dynamic]i32) -> Staged_Property {
			return staged_property_i32("x", values)
		}, arb_int_encoder)
}

@(test)
port__encoder__property__tests__u32_present :: proc(t: ^testing.T) {
	testkit.begin(t)
	integer_present(t, u32, Prop_Value_U32, proc(values: []Maybe(u32)) -> Staged_Property {
			return staged_property_opt_u32("x", values)
		}, arb_int_encoder)
}

@(test)
port__encoder__property__tests__u32_absent :: proc(t: ^testing.T) {
	testkit.begin(t)
	integer_absent(t, u32, Prop_Value_U32, proc(values: [dynamic]u32) -> Staged_Property {
			return staged_property_u32("x", values)
		}, arb_int_encoder)
}

// FastPFOR does not support 64-bit integers.

@(test)
port__encoder__property__tests__i64_present :: proc(t: ^testing.T) {
	testkit.begin(t)
	integer_present(t, i64, Prop_Value_I64, proc(values: []Maybe(i64)) -> Staged_Property {
			return staged_property_opt_i64("x", values)
		}, arb_int_encoder_no_fastpfor)
}

@(test)
port__encoder__property__tests__i64_absent :: proc(t: ^testing.T) {
	testkit.begin(t)
	integer_absent(t, i64, Prop_Value_I64, proc(values: [dynamic]i64) -> Staged_Property {
			return staged_property_i64("x", values)
		}, arb_int_encoder_no_fastpfor)
}

@(test)
port__encoder__property__tests__u64_present :: proc(t: ^testing.T) {
	testkit.begin(t)
	integer_present(t, u64, Prop_Value_U64, proc(values: []Maybe(u64)) -> Staged_Property {
			return staged_property_opt_u64("x", values)
		}, arb_int_encoder_no_fastpfor)
}

@(test)
port__encoder__property__tests__u64_absent :: proc(t: ^testing.T) {
	testkit.begin(t)
	integer_absent(t, u64, Prop_Value_U64, proc(values: [dynamic]u64) -> Staged_Property {
			return staged_property_u64("x", values)
		}, arb_int_encoder_no_fastpfor)
}

@(test)
port__encoder__property__tests__bool_specific_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	values := []Maybe(bool){true, nil, false, true, nil}
	tile := encode_and_tile(t, {staged_property_opt_bool("active", values)})
	expect_names(t, &tile, {"active"})
	for ov, i in values {
		expect_prop(t, &tile, i, 0, Prop_Value_Bool(ov))
	}
}

@(test)
port__encoder__property__tests__bool_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(
		t,
		PROPTEST_CASES,
		proc(t: ^testing.T) {
			arena: virtual.Arena
			context.allocator = geometry_test_arena(t, &arena)
			defer virtual.arena_destroy(&arena)
			values, ok := arb_opt_values(bool, arb_bool)
			// All-null columns are skipped; only test when at least one value is present.
			if !ok {
				return
			}
			tile := encode_and_tile(t, {staged_property_opt_bool("flag", values)})
			expect_names(t, &tile, {"flag"})
			for ov, i in values {
				expect_prop(t, &tile, i, 0, Prop_Value_Bool(ov))
			}
		},
	)
}

// A number with any bits but a NaN's: NaN is excluded because NaN != NaN.
arb_not_nan :: proc($T: typeid) -> T {
	for {
		if v := arb_bits(T); v == v {
			return v
		}
	}
}

@(test)
port__encoder__property__tests__f32_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(
		t,
		PROPTEST_CASES,
		proc(t: ^testing.T) {
			arena: virtual.Arena
			context.allocator = geometry_test_arena(t, &arena)
			defer virtual.arena_destroy(&arena)
			values, ok := arb_opt_values(f32, proc() -> f32 {return arb_not_nan(f32)})
			// All-null columns are skipped; only test when at least one value is present.
			if !ok {
				return
			}
			tile := encode_and_tile(t, {staged_property_opt_f32("score", values)})
			expect_names(t, &tile, {"score"})
			for ov, i in values {
				expect_prop(t, &tile, i, 0, Prop_Value_F32(ov))
			}
		},
	)
}

@(test)
port__encoder__property__tests__f64_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(
		t,
		PROPTEST_CASES,
		proc(t: ^testing.T) {
			arena: virtual.Arena
			context.allocator = geometry_test_arena(t, &arena)
			defer virtual.arena_destroy(&arena)
			values, ok := arb_opt_values(f64, proc() -> f64 {return arb_not_nan(f64)})
			// All-null columns are skipped; only test when at least one value is present.
			if !ok {
				return
			}
			tile := encode_and_tile(t, {staged_property_opt_f64("score", values)})
			expect_names(t, &tile, {"score"})
			for ov, i in values {
				expect_prop(t, &tile, i, 0, Prop_Value_F64(ov))
			}
		},
	)
}

// `staged_property_str`, failing the test on an error.
str_prop :: proc(t: ^testing.T, name: string, values: []string, loc := #caller_location) -> Staged_Property {
	prop, err := staged_property_str(name, values)
	if err != nil {
		testing.fail_now(t, fmt.tprintf("str: %v", err), loc)
	}
	return prop
}

// `staged_property_opt_str`, failing the test on an error.
opt_str_prop :: proc(
	t: ^testing.T,
	name: string,
	values: []Maybe(string),
	loc := #caller_location,
) -> Staged_Property {
	prop, err := staged_property_opt_str(name, values)
	if err != nil {
		testing.fail_now(t, fmt.tprintf("opt_str: %v", err), loc)
	}
	return prop
}

@(test)
port__encoder__property__tests__str_scalar_with_nulls :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	values := slice.clone([]Maybe(string){"Berlin", nil, "Hamburg", nil})
	tile := encode_and_tile(t, {opt_str_prop(t, "city", values)})
	expect_names(t, &tile, {"city"})
	for ov, i in values {
		expect_prop(t, &tile, i, 0, Prop_Value_Str(ov))
	}
}

@(test)
port__encoder__property__tests__str_scalar_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	// Staging an empty column is a no-op at the staging layer (build_scalar_column
	// never produces an empty Staged_Property_Str; this test exercises the case where
	// a tile has zero features - the round-trip must not panic).
	tile := encode_and_tile(t, {str_prop(t, "unused", {})})
	// Zero features -> zero properties should be visible after decoding
	testing.expect_value(t, len(tile.properties), 0)
}

@(test)
port__encoder__property__tests__str_scalar_roundtrip_non_null :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		arena: virtual.Arena
		context.allocator = geometry_test_arena(t, &arena)
		defer virtual.arena_destroy(&arena)
		values := make([]string, rand.int_range(1, 50))
		for &v in values {
			v = arb_name()
		}
		tile := encode_and_tile(t, {str_prop(t, "name", values)})
		expect_names(t, &tile, {"name"})
		for v, i in values {
			expect_prop(t, &tile, i, 0, Prop_Value_Str(v))
		}
	})
}

@(test)
port__encoder__property__tests__str_scalar_roundtrip_with_nulls :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		arena: virtual.Arena
		context.allocator = geometry_test_arena(t, &arena)
		defer virtual.arena_destroy(&arena)
		values, ok := arb_opt_values(string, arb_name, 1, 50)
		if !ok {
			return
		}
		tile := encode_and_tile(t, {opt_str_prop(t, "name", values)})
		expect_names(t, &tile, {"name"})
		for ov, i in values {
			expect_prop(t, &tile, i, 0, Prop_Value_Str(ov))
		}
	})
}

// Like `explicit_encoder_all`, but with `str_enc` for string property columns.
//
// The captures are from the context allocator, the test's arena.
all_with_str :: proc(enc: Int_Encoder, str_enc: Str_Encoding) -> Explicit_Encoder {
	explicit := explicit_encoder_all(enc)
	explicit.get_str_encoding = support.closure_create(
		str_enc,
		proc(env: rawptr, name: string) -> Str_Encoding {return (^Str_Encoding)(env)^},
	)
	return explicit
}

@(test)
port__encoder__property__tests__fsst_scalar_string_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	values := []string{"Berlin", "Brandenburg", "Bremen", "Braunschweig"}
	tile := encode_and_tile_explicit(t, {str_prop(t, "name", values)}, all_with_str(INT_ENCODER_PLAIN, .Fsst))
	expect_names(t, &tile, {"name"})
	for s, i in values {
		expect_prop(t, &tile, i, 0, ps(s))
	}
}

// Encode `props` through the auto path (no explicit encoder) under `cfg`.
encode_to_bytes_auto :: proc(
	t: ^testing.T,
	props: [dynamic]Staged_Property,
	cfg: Encoder_Config,
	loc := #caller_location,
) -> []u8 {
	n := max_staged_len(props[:])
	extent, extent_err := extent_make(4096)
	if extent_err != nil {
		testing.fail_now(t, "extent", loc)
	}
	layer := Staged_Layer {
		name       = strings.clone("test"),
		extent     = extent,
		id         = Staged_Id_None{},
		geometry   = n_point_geometry(n),
		properties = props,
		allocator  = context.allocator,
	}
	enc := encoder_make(cfg)
	codecs := codecs_default()
	defer codecs_destroy(&codecs)
	out, err := staged_layer_encode_into(layer, enc, &codecs)
	if err != nil {
		testing.fail_now(t, fmt.tprintf("encoding failed: %v", err), loc)
	}
	bytes_, bytes_err := encoder_into_layer_bytes(out)
	if bytes_err != nil {
		testing.fail_now(t, fmt.tprintf("into_layer_bytes failed: %v", bytes_err), loc)
	}
	return bytes_[:]
}

// Regression: `Encoder_Config.allow_fsst` must actually gate `FSST` selection in the auto path.
// Previously the flag was dead - `FSST` was always competed, so toggling it changed nothing.
@(test)
port__encoder__property__tests__allow_fsst_gates_fsst_selection :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	// High-cardinality strings with a shared prefix.
	// Dictionary dedup can't help since all are distinct.
	// FSST exploits the shared redundancy, so it wins when allowed.
	values := make([]string, 400)
	for i in 0 ..< 400 {
		values[i] = fmt.aprintf("highway_segment_identifier_%08d", i)
	}
	col_ :: proc(t: ^testing.T, values: []string) -> [dynamic]Staged_Property {
		out := make([dynamic]Staged_Property)
		append(&out, str_prop(t, "name", values))
		return out
	}

	on := encoder_config_with_fsst(encoder_config_from_profile(Profile_Native(.Cellular4_G)), true)
	off := encoder_config_with_fsst(encoder_config_from_profile(Profile_Native(.Cellular4_G)), false)

	bytes_on := encode_to_bytes_auto(t, col_(t, values), on)
	bytes_off := encode_to_bytes_auto(t, col_(t, values), off)

	testing.expectf(
		t,
		len(bytes_on) < len(bytes_off),
		"FSST should shrink output when allowed: on=%d off=%d",
		len(bytes_on),
		len(bytes_off),
	)
}

// Round-trip a two-column shared dictionary with auto encoders and check all feature values.
check_two_col_dict :: proc(
	t: ^testing.T,
	name: string,
	s1: string,
	vals1: []Maybe(string),
	s2: string,
	vals2: []Maybe(string),
	loc := #caller_location,
) {
	tile := encode_and_tile(t, {shared_dict_prop(t, name, {col(s1, vals1), col(s2, vals2)}, loc)}, loc)
	expect_names(t, &tile, {strings.concatenate({name, s1}), strings.concatenate({name, s2})}, loc)
	for i in 0 ..< min(len(vals1), len(vals2)) {
		expect_prop(t, &tile, i, 0, Prop_Value_Str(vals1[i]), loc)
		expect_prop(t, &tile, i, 1, Prop_Value_Str(vals2[i]), loc)
	}
}

@(test)
port__encoder__property__tests__fsst_struct_shared_dict_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	check_two_col_dict(
		t,
		"name",
		":de",
		strs({"Berlin", "München", "Köln"}),
		":en",
		strs({"Berlin", "Munich", "Cologne"}),
	)
}

@(test)
port__encoder__property__tests__struct_with_nulls :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	check_two_col_dict(
		t,
		"name",
		":de",
		slice.clone([]Maybe(string){"Berlin", "München", nil}),
		":en",
		slice.clone([]Maybe(string){"Berlin", nil, "London"}),
	)
}

@(test)
port__encoder__property__tests__struct_shared_dict_inline_ranges_track_nulls_and_empty_strings :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	// This test validates internal range bookkeeping in Staged_Shared_Dict -
	// not the byte encoding pipeline - so it inspects the staged form directly.
	dict, err := staged_shared_dict_make(
		"name",
		{
			{suffix = ":de", values = slice.clone([]Maybe(string){"", nil, "Berlin"}), presence = Presence_Mixed{}},
			{
				suffix = ":en",
				values = slice.clone([]Maybe(string){"", "Berlin", ""}),
				presence = Presence_All_Present{},
			},
		},
	)
	if err != nil {
		testing.fail_now(t, fmt.tprintf("%v", err))
	}
	corpus := dict.data
	if len(dict.items) != 2 {
		testing.fail_now(t, "expected exactly 2 items")
	}
	de := &dict.items[0]
	en := &dict.items[1]

	// de: [Some(""), None, Some("Berlin")]
	testing.expect(t, de.ranges[0] != DICT_RANGE_NULL)
	testing.expect_value(t, de.ranges[0].start, de.ranges[0].end) // empty string: zero-length span
	testing.expect_value(t, de.ranges[1], DICT_RANGE_NULL) // null entry
	testing.expect(t, de.ranges[2] != DICT_RANGE_NULL)
	if de.ranges[2].start < 0 || de.ranges[2].end < 0 {
		testing.fail_now(t, "negative range")
	}
	start := int(de.ranges[2].start)
	end := int(de.ranges[2].end)
	testing.expect_value(t, corpus[start:end], "Berlin")

	// en: [Some(""), Some("Berlin"), Some("")]
	testing.expect(t, en.ranges[0] != DICT_RANGE_NULL)
	testing.expect_value(t, en.ranges[0].start, en.ranges[0].end) // empty string: zero-length span
	testing.expect_value(t, en.ranges[1], de.ranges[2]) // same deduped span for "Berlin"
	testing.expect(t, en.ranges[2] != DICT_RANGE_NULL)
	testing.expect_value(t, en.ranges[2].start, en.ranges[2].end) // empty string: zero-length span
}

@(test)
port__encoder__property__tests__struct_no_nulls :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	check_two_col_dict(
		t,
		"name",
		":de",
		strs({"Berlin", "München", "Hamburg"}),
		":en",
		strs({"Berlin", "Munich", "Hamburg"}),
	)
}

@(test)
port__encoder__property__tests__struct_shared_dict_deduplication :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	check_two_col_dict(t, "name", ":de", strs({"Berlin", "Berlin"}), ":en", strs({"Berlin", "London"}))
}

expect_props :: proc(t: ^testing.T, tile: ^Encoder04_Tile, feature: int, want: []Prop_Value, loc := #caller_location) {
	got := tile.properties[feature]
	testing.expectf(t, slice.equal(got, want), "feature %d: got %v, want %v", feature, got, want, loc = loc)
}

@(test)
port__encoder__property__tests__struct_mixed_with_scalars :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	tile := encode_and_tile(
		t,
		{
			staged_property_opt_u32("population", {3_748_000, 1_787_000}),
			shared_dict_prop(
				t,
				"name:",
				{col("de", strs({"Berlin", "Hamburg"})), col("en", strs({"Berlin", "Hamburg"}))},
			),
			staged_property_opt_u32("rank", {1, 2}),
		},
	)

	expect_names(t, &tile, {"population", "name:de", "name:en", "rank"})
	testing.expect_value(t, len(tile.properties), 2)
	expect_props(t, &tile, 0, {Prop_Value_U32(3_748_000), ps("Berlin"), ps("Berlin"), Prop_Value_U32(1)})
	expect_props(t, &tile, 1, {Prop_Value_U32(1_787_000), ps("Hamburg"), ps("Hamburg"), Prop_Value_U32(2)})
}

@(test)
port__encoder__property__tests__two_struct_groups_with_scalar_between :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	tile := encode_and_tile(
		t,
		{
			shared_dict_prop(
				t,
				"name:",
				{col("de", strs({"Berlin", "Hamburg"})), col("en", strs({"Berlin", "Hamburg"}))},
			),
			staged_property_opt_u32("population", {3_748_000, 1_787_000}),
			shared_dict_prop(t, "label:", {col("de", strs({"BE", "HH"})), col("en", strs({"BER", "HAM"}))}),
		},
	)

	expect_names(t, &tile, {"name:de", "name:en", "population", "label:de", "label:en"})
	testing.expect_value(t, len(tile.properties), 2)
	expect_props(t, &tile, 0, {ps("Berlin"), ps("Berlin"), Prop_Value_U32(3_748_000), ps("BE"), ps("BER")})
	expect_props(t, &tile, 1, {ps("Hamburg"), ps("Hamburg"), Prop_Value_U32(1_787_000), ps("HH"), ps("HAM")})
}

// The names a lazy layer's columns contribute, in order - a scalar or string
// column its name, a shared dictionary `prefix + suffix` per child.
layer01_prop_names :: proc(t: ^testing.T, layer: ^Layer01, loc := #caller_location) -> []string {
	names := make([dynamic]string)
	for &prop in layer.properties {
		raw, ok := prop.(Raw_Property)
		if !ok {
			testing.fail_now(t, "expected a lazy column", loc)
		}
		switch &c in raw {
		case Raw_Property_Bool:
			append(&names, c.name)
		case Raw_Property_I8:
			append(&names, c.name)
		case Raw_Property_U8:
			append(&names, c.name)
		case Raw_Property_I32:
			append(&names, c.name)
		case Raw_Property_U32:
			append(&names, c.name)
		case Raw_Property_I64:
			append(&names, c.name)
		case Raw_Property_U64:
			append(&names, c.name)
		case Raw_Property_F32:
			append(&names, c.name)
		case Raw_Property_F64:
			append(&names, c.name)
		case Raw_Strings:
			append(&names, c.name)
		case Raw_Shared_Dict:
			for &child in c.children {
				append(&names, strings.concatenate({c.name, child.name}))
			}
		}
	}
	return names[:]
}

@(test)
port__encoder__property__tests__lazy_layer01_iterate_prop_names_returns_column_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	// Encode a layer with a scalar column and a two-key SharedDict column.
	props := make([dynamic]Staged_Property)
	append(&props, staged_property_opt_u32("pop", {1_000, 2_000}))
	append(
		&props,
		shared_dict_prop(t, "addr:", {col("city", strs({"Berlin", "Rome"})), col("zip", strs({"10115", "00100"}))}),
	)
	bytes_ := encode_to_bytes(t, props)

	// Parse as a lazy Layer01 - no column data decoded yet.
	layer := encoder04_layer01(t, bytes_)

	names := layer01_prop_names(t, &layer)
	testing.expect(t, slice.equal(names, []string{"pop", "addr:city", "addr:zip"}), fmt.tprint(names))
}

@(test)
port__encoder__property__tests__struct_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		arena: virtual.Arena
		context.allocator = geometry_test_arena(t, &arena)
		defer virtual.arena_destroy(&arena)
		struct_name := arb_string(LOWER, 1, 8)
		n, children := arb_shared_dict_children()
		expected_names := make([]string, len(children))
		for child, i in children {
			expected_names[i] = strings.concatenate({struct_name, child.name})
			if slice.contains(expected_names[:i], expected_names[i]) {
				return
			}
		}
		tile := encode_and_tile(t, {shared_dict_prop(t, struct_name, children)})

		expect_names(t, &tile, expected_names)
		testing.expect_value(t, len(tile.properties), n)

		for feat_idx in 0 ..< len(tile.properties) {
			for child, col_idx in children {
				expect_prop(t, &tile, feat_idx, col_idx, Prop_Value_Str(child.values[feat_idx]))
			}
		}
	})
}

// One `(name, values)` column for `tile_from_cols`.
Tile_Col :: struct {
	name:   string,
	values: []Prop_Value,
}

// Build a `Tile_Layer` from heterogeneous column data (one `[]Prop_Value` per column).
tile_from_cols :: proc(t: ^testing.T, cols: []Tile_Col, loc := #caller_location) -> Tile_Layer {
	layer, err := try_tile_from_cols(cols)
	if err != nil {
		testing.fail_now(t, fmt.tprintf("from_parts: %v", err), loc)
	}
	return layer
}

// Fallible variant of `tile_from_cols` for tests that exercise layer validation.
try_tile_from_cols :: proc(cols: []Tile_Col) -> (Tile_Layer, Mlt_Error) {
	n := 0 if len(cols) == 0 else len(cols[0].values)
	property_names := make([dynamic]string, 0, len(cols))
	for c in cols {
		append(&property_names, strings.clone(c.name))
	}
	features := make([dynamic]Tile_Feature, 0, n)
	for i in 0 ..< n {
		properties := make([dynamic]Prop_Value, 0, len(cols))
		for &c in cols {
			append(&properties, prop_value_clone(&c.values[i]))
		}
		append(
			&features,
			Tile_Feature {
				id = nil,
				geometry = geo_types.Point(i32){[2]i32{0, 0}},
				properties = properties,
				allocator = context.allocator,
			},
		)
	}
	return tile_layer_from_parts("test", 4096, property_names, features)
}

tile_from_cols_with_ids :: proc(
	t: ^testing.T,
	ids: []Maybe(u64),
	cols: []Tile_Col,
	loc := #caller_location,
) -> Tile_Layer {
	layer := tile_from_cols(t, cols, loc)
	features := layer.features
	features_out := make([dynamic]Tile_Feature, 0, len(features))
	for i in 0 ..< min(len(features), len(ids)) {
		feature := features[i]
		feature.id = ids[i]
		append(&features_out, feature)
	}
	out, err := tile_layer_from_parts("test", 4096, layer.property_names, features_out)
	if err != nil {
		testing.fail_now(t, fmt.tprintf("from_parts: %v", err), loc)
	}
	return out
}

tile_from_ids :: proc(t: ^testing.T, ids: []Maybe(u64), loc := #caller_location) -> Tile_Layer {
	features := make([dynamic]Tile_Feature, 0, len(ids))
	for id in ids {
		append(
			&features,
			Tile_Feature {
				id = id,
				geometry = geo_types.Point(i32){[2]i32{0, 0}},
				properties = make([dynamic]Prop_Value),
				allocator = context.allocator,
			},
		)
	}
	layer, err := tile_layer_from_parts("test", 4096, make([dynamic]string), features)
	if err != nil {
		testing.fail_now(t, fmt.tprintf("from_parts: %v", err), loc)
	}
	return layer
}

// Convert a `[]string` slice into a column of `Prop_Value_Str` values.
str_vals :: proc(values: []string) -> []Prop_Value {
	out := make([]Prop_Value, len(values))
	for s, i in values {
		out[i] = Prop_Value_Str(s)
	}
	return out
}

analyze :: proc(t: ^testing.T, tile: ^Tile_Layer, allow_shared_dict: bool, loc := #caller_location) -> Layer_Stats {
	stats, err := tile_layer_analyze(tile, allow_shared_dict)
	if err != nil {
		testing.fail_now(t, fmt.tprintf("analyze: %v", err), loc)
	}
	return stats
}

expect_id_analysis :: proc(t: ^testing.T, analysis: ^Layer_Stats, loc := #caller_location) -> ^Property_Stats {
	id, ok := &analysis.id.?
	if !ok {
		testing.fail_now(t, "ID analysis", loc)
	}
	return id
}

@(test)
port__encoder__property__tests__staging_uses_id_presence_analysis :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	{
		all_present := tile_from_ids(t, {1, 2, 3})
		analysis := analyze(t, &all_present, false)
		id := expect_id_analysis(t, &analysis)
		testing.expect(t, property_typed_stats_values_fit_u32(&id.stats))
		curve_params := curve_params(&all_present)

		staged := staged_layer_from_tile(&all_present, .Unsorted, &analysis, false, curve_params)
		_, is_u32 := staged.id.(Staged_Scalar(u32))
		testing.expect(t, is_u32)
	}

	{
		mixed := tile_from_ids(t, {1, nil, 3})
		analysis := analyze(t, &mixed, false)
		id := expect_id_analysis(t, &analysis)
		testing.expect(t, property_typed_stats_values_fit_u32(&id.stats))
		curve_params := curve_params(&mixed)

		staged := staged_layer_from_tile(&mixed, .Unsorted, &analysis, false, curve_params)
		_, is_opt_u32 := staged.id.(Staged_Opt_Scalar(u32))
		testing.expect(t, is_opt_u32)
	}

	{
		large := tile_from_ids(t, {u64(max(u32)) + 1, nil, 3})
		analysis := analyze(t, &large, false)
		id := expect_id_analysis(t, &analysis)
		testing.expect(t, !property_typed_stats_values_fit_u32(&id.stats))
		curve_params := curve_params(&large)

		staged := staged_layer_from_tile(&large, .Unsorted, &analysis, false, curve_params)
		_, is_opt_u64 := staged.id.(Staged_Opt_Scalar(u64))
		testing.expect(t, is_opt_u64)
	}

	{
		all_null := tile_from_ids(t, {nil, nil, nil})
		analysis := analyze(t, &all_null, false)
		testing.expect(t, analysis.id == nil)
		curve_params := curve_params(&all_null)

		staged := staged_layer_from_tile(&all_null, .Unsorted, &analysis, false, curve_params)
		_, is_none := staged.id.(Staged_Id_None)
		testing.expect(t, is_none)
	}
}

stage_single_prop :: proc(
	t: ^testing.T,
	name: string,
	values: []Prop_Value,
	loc := #caller_location,
) -> Staged_Property {
	tile := tile_from_cols(t, {{name, values}}, loc)
	analysis := analyze(t, &tile, false, loc)
	curve_params := curve_params(&tile)
	staged := staged_layer_from_tile(&tile, .Unsorted, &analysis, false, curve_params)
	testing.expect_value(t, len(staged.properties), 1, loc = loc)
	if len(staged.properties) != 1 {
		testing.fail_now(t, "expected exactly one staged property", loc)
	}
	return pop(&staged.properties)
}

staged_kind :: proc(p: ^Staged_Property) -> string {
	#partial switch _ in p {
	case Staged_Scalar(u32):
		return "U32"
	case Staged_Opt_Scalar(u32):
		return "OptU32"
	case Staged_Scalar(i32):
		return "I32"
	case Staged_Opt_Scalar(i32):
		return "OptI32"
	case Staged_Scalar(u64):
		return "U64"
	case Staged_Opt_Scalar(u64):
		return "OptU64"
	case Staged_Scalar(i64):
		return "I64"
	case Staged_Opt_Scalar(i64):
		return "OptI64"
	}
	panic("unexpected staged kind")
}

staging_narrows_64bit_columns_to_smallest_fitting_type :: proc(t: ^testing.T, values: []Prop_Value, expected: string) {
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	p := stage_single_prop(t, "c", values)
	testing.expect_value(t, staged_kind(&p), expected)
}

@(test)
port__encoder__property__tests__staging_narrows_64bit_columns_to_smallest_fitting_type__case_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	staging_narrows_64bit_columns_to_smallest_fitting_type(
		t,
		{Prop_Value_I64(1_782_397_800), Prop_Value_I64(0)},
		"U32",
	)
}

@(test)
port__encoder__property__tests__staging_narrows_64bit_columns_to_smallest_fitting_type__case_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	staging_narrows_64bit_columns_to_smallest_fitting_type(
		t,
		{Prop_Value_U64(0), Prop_Value_U64(u64(max(u32)))},
		"U32",
	)
}

@(test)
port__encoder__property__tests__staging_narrows_64bit_columns_to_smallest_fitting_type__case_3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	staging_narrows_64bit_columns_to_smallest_fitting_type(t, {Prop_Value_I64(-5), Prop_Value_I64(2)}, "I32")
}

@(test)
port__encoder__property__tests__staging_narrows_64bit_columns_to_smallest_fitting_type__case_4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	staging_narrows_64bit_columns_to_smallest_fitting_type(
		t,
		{Prop_Value_I64(nil), Prop_Value_I64(1_782_397_800)},
		"OptU32",
	)
}

@(test)
port__encoder__property__tests__staging_narrows_64bit_columns_to_smallest_fitting_type__case_5 :: proc(t: ^testing.T) {
	testkit.begin(t)
	staging_narrows_64bit_columns_to_smallest_fitting_type(t, {Prop_Value_I64(nil), Prop_Value_I64(-5)}, "OptI32")
}

@(test)
port__encoder__property__tests__staging_narrows_64bit_columns_to_smallest_fitting_type__case_6 :: proc(t: ^testing.T) {
	testkit.begin(t)
	staging_narrows_64bit_columns_to_smallest_fitting_type(
		t,
		{Prop_Value_U64(0), Prop_Value_U64(u64(max(u32)) + 1)},
		"U64",
	)
}

@(test)
port__encoder__property__tests__staging_narrows_64bit_columns_to_smallest_fitting_type__case_7 :: proc(t: ^testing.T) {
	testkit.begin(t)
	staging_narrows_64bit_columns_to_smallest_fitting_type(
		t,
		{Prop_Value_I64(i64(min(i32)) - 1), Prop_Value_I64(0)},
		"I64",
	)
}

@(test)
port__encoder__property__tests__staging_narrows_64bit_columns_to_smallest_fitting_type__case_8 :: proc(t: ^testing.T) {
	testkit.begin(t)
	staging_narrows_64bit_columns_to_smallest_fitting_type(
		t,
		{Prop_Value_I64(i64(max(u32)) + 1), Prop_Value_I64(0)},
		"I64",
	)
}

@(test)
port__encoder__property__tests__narrowed_property_column_round_trips_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	ts := i64(1_782_397_800)
	tile := tile_from_cols(t, {{"ts", {Prop_Value_I64(ts), Prop_Value_I64(ts + 60), Prop_Value_I64(0)}}})
	bytes_, err := tile_layer_encode(&tile, encoder_config_from_profile(Profile_Native(.Cellular4_G)))
	if err != nil {
		testing.fail_now(t, fmt.tprintf("encode: %v", err))
	}

	d := decoder_default()
	defer decoder_destroy(&d)
	decoded := encoder04_into_tile(t, encoder04_layer01(t, bytes_[:]), &d)

	expect_names(t, &decoded, {"ts"})
	expect_prop(t, &decoded, 0, 0, Prop_Value_U32(u32(ts)))
	expect_prop(t, &decoded, 1, 0, Prop_Value_U32(u32(ts + 60)))
	expect_prop(t, &decoded, 2, 0, Prop_Value_U32(0))
}

presence_eq :: proc(a, b: Presence) -> bool {
	switch x in a {
	case Presence_All_Null:
		_, ok := b.(Presence_All_Null)
		return ok
	case Presence_All_Present:
		_, ok := b.(Presence_All_Present)
		return ok
	case Presence_Mixed:
		_, ok := b.(Presence_Mixed)
		return ok
	case int:
		y, ok := b.(int)
		return ok && x == y
	}
	return false
}

role_eq :: proc(a, b: Shared_Dict_Role) -> bool {
	switch x in a {
	case Shared_Dict_Role_None:
		_, ok := b.(Shared_Dict_Role_None)
		return ok
	case string:
		y, ok := b.(string)
		return ok && x == y
	case int:
		y, ok := b.(int)
		return ok && x == y
	}
	return false
}

typed_stats_eq :: proc(a, b: Property_Typed_Stats) -> bool {
	switch x in a {
	case Property_Typed_Stats_None:
		_, ok := b.(Property_Typed_Stats_None)
		return ok
	case Property_Typed_Stats_Bool:
		_, ok := b.(Property_Typed_Stats_Bool)
		return ok
	case Property_Typed_Stats_Signed:
		y, ok := b.(Property_Typed_Stats_Signed)
		return ok && x == y
	case Property_Typed_Stats_Unsigned:
		y, ok := b.(Property_Typed_Stats_Unsigned)
		return ok && x == y
	case Property_Typed_Stats_F32:
		_, ok := b.(Property_Typed_Stats_F32)
		return ok
	case Property_Typed_Stats_F64:
		_, ok := b.(Property_Typed_Stats_F64)
		return ok
	case Property_Typed_Stats_String:
		y, ok := b.(Property_Typed_Stats_String)
		return ok && role_eq(x.shared_dict, y.shared_dict)
	}
	return false
}

expect_presence :: proc(t: ^testing.T, got, want: Presence, loc := #caller_location) {
	testing.expectf(t, presence_eq(got, want), "got %v, want %v", got, want, loc = loc)
}

expect_stats :: proc(t: ^testing.T, got, want: Property_Typed_Stats, loc := #caller_location) {
	testing.expectf(t, typed_stats_eq(got, want), "got %v, want %v", got, want, loc = loc)
}

expect_role :: proc(t: ^testing.T, stats: ^Property_Typed_Stats, want: Shared_Dict_Role, loc := #caller_location) {
	got := property_typed_stats_shared_dict(stats)
	testing.expectf(t, role_eq(got, want), "got %v, want %v", got, want, loc = loc)
}

u32_col :: proc(values: []u32) -> []Prop_Value {
	out := make([]Prop_Value, len(values))
	for v, i in values {
		out[i] = Prop_Value_U32(v)
	}
	return out
}

@(test)
port__encoder__property__tests__analyze_layer_classifies_id_and_property_presence :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	tile := tile_from_cols_with_ids(
		t,
		{1, nil, 3},
		{
			{"all_present", u32_col({1, 2, 3})},
			{"mixed", {Prop_Value_Bool(true), Prop_Value_Bool(nil), Prop_Value_Bool(false)}},
			{"all_null", {Prop_Value_Str(nil), Prop_Value_Str(nil), Prop_Value_Str(nil)}},
		},
	)

	analysis := analyze(t, &tile, true)

	id := expect_id_analysis(t, &analysis)
	expect_presence(t, id.presence, 1)
	expect_stats(t, id.stats, Property_Typed_Stats_Unsigned{min = 1, max = 3})
	expect_presence(t, analysis.properties[0].presence, Presence_All_Present{})
	expect_stats(t, analysis.properties[0].stats, Property_Typed_Stats_Unsigned{min = 1, max = 3})
	expect_presence(t, analysis.properties[1].presence, Presence_Mixed{})
	expect_stats(t, analysis.properties[1].stats, Property_Typed_Stats_Bool{})
	expect_presence(t, analysis.properties[2].presence, Presence_All_Null{})
	expect_stats(t, analysis.properties[2].stats, Property_Typed_Stats_None{})
}

@(test)
port__encoder__property__tests__analyze_layer_records_matching_property_presence_as_aliases :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	tile := tile_from_cols_with_ids(
		t,
		{1, nil, 3, nil},
		{
			{"a", {Prop_Value_U32(1), Prop_Value_U32(nil), Prop_Value_U32(3), Prop_Value_U32(nil)}},
			{"b", {Prop_Value_Bool(true), Prop_Value_Bool(nil), Prop_Value_Bool(false), Prop_Value_Bool(nil)}},
			{"c", {Prop_Value_Str(nil), Prop_Value_Str("x"), Prop_Value_Str("y"), Prop_Value_Str(nil)}},
			{"d", {Prop_Value_I32(1), Prop_Value_I32(2), Prop_Value_I32(3), Prop_Value_I32(4)}},
			{"e", {Prop_Value_F64(nil), Prop_Value_F64(1.0), Prop_Value_F64(2.0), Prop_Value_F64(nil)}},
			{"f", {Prop_Value_F32(nil), Prop_Value_F32(nil), Prop_Value_F32(nil), Prop_Value_F32(nil)}},
		},
	)

	analysis := analyze(t, &tile, false)

	expect_presence(t, expect_id_analysis(t, &analysis).presence, 0)
	expect_presence(t, analysis.properties[0].presence, Presence_Mixed{})
	expect_presence(t, analysis.properties[1].presence, 0)
	expect_presence(t, analysis.properties[2].presence, Presence_Mixed{})
	expect_presence(t, analysis.properties[3].presence, Presence_All_Present{})
	expect_presence(t, analysis.properties[4].presence, 2)
	expect_presence(t, analysis.properties[5].presence, Presence_All_Null{})
}

@(test)
port__encoder__property__tests__analyze_layer_tracks_typed_property_stats :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	tile := tile_from_cols(
		t,
		{
			{"small_u64", {Prop_Value_U64(0), Prop_Value_U64(u64(max(u32)))}},
			{"large_u64", {Prop_Value_U64(0), Prop_Value_U64(u64(max(u32)) + 1)}},
			{"negative_i64", {Prop_Value_I64(-1), Prop_Value_I64(2)}},
			{"names", {Prop_Value_Str("a"), Prop_Value_Str("abcd")}},
		},
	)

	analysis := analyze(t, &tile, false)

	expect_stats(t, analysis.properties[0].stats, Property_Typed_Stats_Unsigned{min = 0, max = u64(max(u32))})
	testing.expect(t, property_typed_stats_values_fit_u32(&analysis.properties[0].stats))
	expect_stats(t, analysis.properties[1].stats, Property_Typed_Stats_Unsigned{min = 0, max = u64(max(u32)) + 1})
	testing.expect(t, !property_typed_stats_values_fit_u32(&analysis.properties[1].stats))
	expect_stats(t, analysis.properties[2].stats, Property_Typed_Stats_Signed{min = -1, max = 2})
	testing.expect(t, !property_typed_stats_values_fit_u32(&analysis.properties[2].stats))
	expect_stats(t, analysis.properties[3].stats, Property_Typed_Stats_String{shared_dict = Shared_Dict_Role_None{}})
}

tile_layer_rejects_property_type_coercions :: proc(t: ^testing.T, values: []Prop_Value) {
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	_, err := try_tile_from_cols({{"mixed", values}})
	mismatch, ok := err.(Mlt_Error_Property_Kind_Mismatch)
	testing.expectf(t, ok && mismatch.index == 0, "got %v", err)
}

@(test)
port__encoder__property__tests__tile_layer_rejects_property_type_coercions__case_01 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile_layer_rejects_property_type_coercions(t, {Prop_Value_I8(1), Prop_Value_I32(2)})
}

@(test)
port__encoder__property__tests__tile_layer_rejects_property_type_coercions__case_02 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile_layer_rejects_property_type_coercions(t, {Prop_Value_I8(1), Prop_Value_I64(2)})
}

@(test)
port__encoder__property__tests__tile_layer_rejects_property_type_coercions__case_03 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile_layer_rejects_property_type_coercions(t, {Prop_Value_I32(1), Prop_Value_I64(2)})
}

@(test)
port__encoder__property__tests__tile_layer_rejects_property_type_coercions__case_04 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile_layer_rejects_property_type_coercions(t, {Prop_Value_U8(1), Prop_Value_U32(2)})
}

@(test)
port__encoder__property__tests__tile_layer_rejects_property_type_coercions__case_05 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile_layer_rejects_property_type_coercions(t, {Prop_Value_U8(1), Prop_Value_U64(2)})
}

@(test)
port__encoder__property__tests__tile_layer_rejects_property_type_coercions__case_06 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile_layer_rejects_property_type_coercions(t, {Prop_Value_U32(1), Prop_Value_U64(2)})
}

@(test)
port__encoder__property__tests__tile_layer_rejects_property_type_coercions__case_07 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile_layer_rejects_property_type_coercions(t, {Prop_Value_I8(nil), Prop_Value_I32(2)})
}

@(test)
port__encoder__property__tests__tile_layer_rejects_property_type_coercions__case_08 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile_layer_rejects_property_type_coercions(t, {Prop_Value_I8(1), Prop_Value_I64(nil)})
}

@(test)
port__encoder__property__tests__tile_layer_rejects_property_type_coercions__case_09 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile_layer_rejects_property_type_coercions(t, {Prop_Value_I32(nil), Prop_Value_I64(2)})
}

@(test)
port__encoder__property__tests__tile_layer_rejects_property_type_coercions__case_10 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile_layer_rejects_property_type_coercions(t, {Prop_Value_U8(nil), Prop_Value_U32(2)})
}

@(test)
port__encoder__property__tests__tile_layer_rejects_property_type_coercions__case_11 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile_layer_rejects_property_type_coercions(t, {Prop_Value_U8(1), Prop_Value_U64(nil)})
}

@(test)
port__encoder__property__tests__tile_layer_rejects_property_type_coercions__case_12 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile_layer_rejects_property_type_coercions(t, {Prop_Value_U32(nil), Prop_Value_U64(2)})
}

@(test)
port__encoder__property__tests__tile_layer_rejects_property_type_coercions__case_13 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile_layer_rejects_property_type_coercions(t, {Prop_Value_F32(1.0), Prop_Value_F64(2.0)})
}

@(test)
port__encoder__property__tests__tile_layer_rejects_property_type_coercions__case_14 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile_layer_rejects_property_type_coercions(t, {Prop_Value_F32(nil), Prop_Value_F64(2.0)})
}

@(test)
port__encoder__property__tests__tile_layer_rejects_property_type_coercions__case_15 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile_layer_rejects_property_type_coercions(t, {Prop_Value_F32(1.0), Prop_Value_F64(nil)})
}

@(test)
port__encoder__property__tests__tile_layer_rejects_property_type_coercions__case_16 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile_layer_rejects_property_type_coercions(t, {Prop_Value_U32(nil), Prop_Value_Str("x")})
}

analyze_layer_accepts_typed_nulls_matching_column_type :: proc(
	t: ^testing.T,
	values: []Prop_Value,
	expected_stats: Property_Typed_Stats,
) {
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	tile := tile_from_cols(t, {{"typed_null", values}})
	analysis := analyze(t, &tile, false)
	expect_presence(t, analysis.properties[0].presence, Presence_Mixed{})
	expect_stats(t, analysis.properties[0].stats, expected_stats)
}

@(test)
port__encoder__property__tests__analyze_layer_accepts_typed_nulls_matching_column_type__case_01 :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	analyze_layer_accepts_typed_nulls_matching_column_type(
		t,
		{Prop_Value_Bool(nil), Prop_Value_Bool(true)},
		Property_Typed_Stats_Bool{},
	)
}

@(test)
port__encoder__property__tests__analyze_layer_accepts_typed_nulls_matching_column_type__case_02 :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	analyze_layer_accepts_typed_nulls_matching_column_type(
		t,
		{Prop_Value_I8(nil), Prop_Value_I8(-1)},
		Property_Typed_Stats_Signed{min = -1, max = -1},
	)
}

@(test)
port__encoder__property__tests__analyze_layer_accepts_typed_nulls_matching_column_type__case_03 :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	analyze_layer_accepts_typed_nulls_matching_column_type(
		t,
		{Prop_Value_U8(nil), Prop_Value_U8(1)},
		Property_Typed_Stats_Unsigned{min = 1, max = 1},
	)
}

@(test)
port__encoder__property__tests__analyze_layer_accepts_typed_nulls_matching_column_type__case_04 :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	analyze_layer_accepts_typed_nulls_matching_column_type(
		t,
		{Prop_Value_I32(nil), Prop_Value_I32(-2)},
		Property_Typed_Stats_Signed{min = -2, max = -2},
	)
}

@(test)
port__encoder__property__tests__analyze_layer_accepts_typed_nulls_matching_column_type__case_05 :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	analyze_layer_accepts_typed_nulls_matching_column_type(
		t,
		{Prop_Value_U32(nil), Prop_Value_U32(2)},
		Property_Typed_Stats_Unsigned{min = 2, max = 2},
	)
}

@(test)
port__encoder__property__tests__analyze_layer_accepts_typed_nulls_matching_column_type__case_06 :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	analyze_layer_accepts_typed_nulls_matching_column_type(
		t,
		{Prop_Value_I64(nil), Prop_Value_I64(-3)},
		Property_Typed_Stats_Signed{min = -3, max = -3},
	)
}

@(test)
port__encoder__property__tests__analyze_layer_accepts_typed_nulls_matching_column_type__case_07 :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	analyze_layer_accepts_typed_nulls_matching_column_type(
		t,
		{Prop_Value_U64(nil), Prop_Value_U64(3)},
		Property_Typed_Stats_Unsigned{min = 3, max = 3},
	)
}

@(test)
port__encoder__property__tests__analyze_layer_accepts_typed_nulls_matching_column_type__case_08 :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	analyze_layer_accepts_typed_nulls_matching_column_type(
		t,
		{Prop_Value_F32(nil), Prop_Value_F32(1.0)},
		Property_Typed_Stats_F32{},
	)
}

@(test)
port__encoder__property__tests__analyze_layer_accepts_typed_nulls_matching_column_type__case_09 :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	analyze_layer_accepts_typed_nulls_matching_column_type(
		t,
		{Prop_Value_F64(nil), Prop_Value_F64(1.0)},
		Property_Typed_Stats_F64{},
	)
}

@(test)
port__encoder__property__tests__analyze_layer_accepts_typed_nulls_matching_column_type__case_10 :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	analyze_layer_accepts_typed_nulls_matching_column_type(
		t,
		{Prop_Value_Str(nil), Prop_Value_Str("x")},
		Property_Typed_Stats_String{shared_dict = Shared_Dict_Role_None{}},
	)
}

// Analyzes `tile`, takes its curve parameters, and stages it.
stage_tile :: proc(
	t: ^testing.T,
	tile: ^Tile_Layer,
	sort_: Sort_Strategy,
	allow_shared_dict: bool,
	tessellate: bool,
	loc := #caller_location,
) -> Staged_Layer {
	analysis := analyze(t, tile, allow_shared_dict, loc)
	curve_params := curve_params(tile)
	return staged_layer_from_tile(tile, sort_, &analysis, tessellate, curve_params)
}

@(test)
port__encoder__property__tests__staging_uses_presence_analysis_for_scalar_variants_and_skips_all_null :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	tile := tile_from_cols(
		t,
		{
			{"all_present", u32_col({1, 2, 3})},
			{"mixed", {Prop_Value_Bool(true), Prop_Value_Bool(nil), Prop_Value_Bool(false)}},
			{"all_null", {Prop_Value_Str(nil), Prop_Value_Str(nil), Prop_Value_Str(nil)}},
		},
	)

	staged := stage_tile(t, &tile, .Unsorted, false, false)

	testing.expect_value(t, len(staged.properties), 2)
	if len(staged.properties) != 2 {
		return
	}
	_, is_u32 := staged.properties[0].(Staged_Scalar(u32))
	testing.expect(t, is_u32)
	_, is_opt_bool := staged.properties[1].(Staged_Opt_Scalar(bool))
	testing.expect(t, is_opt_bool)
}

@(test)
port__encoder__property__tests__analyze_layer_records_shared_dict_roles_by_property_index :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	vocab := []string{"Alice", "Bob", "Carol", "Dave"}
	tile := tile_from_cols(t, {{"name:en", str_vals(vocab)}, {"name:de", str_vals(vocab)}})

	analysis := analyze(t, &tile, true)

	prefix, ok := property_typed_stats_shared_dict(&analysis.properties[0].stats).(string)
	if !ok {
		testing.fail_now(t, "first string column should own the shared dictionary")
	}
	testing.expect_value(t, prefix, "name:")
	expect_role(t, &analysis.properties[1].stats, 0)
}

native_encoder :: proc() -> Encoder {
	return encoder_make(encoder_config_from_profile(Profile_Native(.Cellular4_G)))
}

write_props :: proc(t: ^testing.T, props: []Staged_Property, enc: ^Encoder, loc := #caller_location) {
	codecs := codecs_default()
	defer codecs_destroy(&codecs)
	for &prop in props {
		err := write_prop(&prop, enc, &codecs)
		testing.expectf(t, err == nil, "write_prop: %v", err, loc = loc)
	}
}

@(test)
port__encoder__property__tests__no_nulls_produces_encoded_output :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	values := make([dynamic]u32)
	append(&values, 1, 2, 3)
	props := []Staged_Property{staged_property_u32("pop", values)}
	enc := native_encoder()
	write_props(t, props, &enc)
	testing.expect(t, len(enc.meta) != 0, "non-null column should write one column")
}

eight_bit_column_is_rejected_in_v1 :: proc(t: ^testing.T, prop: Staged_Property) {
	prop := prop
	enc := native_encoder()
	codecs := codecs_default()
	defer codecs_destroy(&codecs)
	err := write_prop(&prop, &enc, &codecs)
	name, ok := err.(Mlt_Error_Eight_Bit_Needs_V2)
	testing.expectf(t, ok && string(name) == "x", "got %v", err)
}

@(test)
port__encoder__property__tests__eight_bit_column_is_rejected_in_v1__case_1_i8 :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	values := make([dynamic]i8)
	append(&values, 1)
	eight_bit_column_is_rejected_in_v1(t, staged_property_i8("x", values))
}

@(test)
port__encoder__property__tests__eight_bit_column_is_rejected_in_v1__case_2_opt_i8 :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	eight_bit_column_is_rejected_in_v1(t, staged_property_opt_i8("x", {1}))
}

@(test)
port__encoder__property__tests__eight_bit_column_is_rejected_in_v1__case_3_u8 :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	values := make([dynamic]u8)
	append(&values, 1)
	eight_bit_column_is_rejected_in_v1(t, staged_property_u8("x", values))
}

@(test)
port__encoder__property__tests__eight_bit_column_is_rejected_in_v1__case_4_opt_u8 :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	eight_bit_column_is_rejected_in_v1(t, staged_property_opt_u8("x", {1}))
}

@(test)
port__encoder__property__tests__all_nulls_encodes_without_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	props := []Staged_Property{staged_property_opt_i32("x", {nil, nil, nil})}
	enc := native_encoder()
	write_props(t, props, &enc)
}

@(test)
port__encoder__property__tests__sequential_u32_encodes_successfully :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	values := make([dynamic]u32, 0, 1_000)
	for v in u32(0) ..< 1_000 {
		append(&values, v)
	}
	props := []Staged_Property{staged_property_u32("id", values)}
	enc := native_encoder()
	write_props(t, props, &enc)
	testing.expect(t, len(enc.meta) != 0)
}

@(test)
port__encoder__property__tests__constant_u32_encodes_successfully :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	values := make([dynamic]u32, 500)
	slice.fill(values[:], 42)
	props := []Staged_Property{staged_property_u32("val", values)}
	enc := native_encoder()
	write_props(t, props, &enc)
	testing.expect(t, len(enc.meta) != 0)
}

@(test)
port__encoder__property__tests__similar_strings_grouped_into_shared_dict :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	vocab := []string{"Alice", "Bob", "Carol", "Dave"}
	tile := tile_from_cols(t, {{"name:en", str_vals(vocab)}, {"name:de", str_vals(vocab)}})

	res := analyze(t, &tile, true)
	expect_role(t, &res.properties[0].stats, "name:")
	got := property_typed_stats_shared_dict(&res.properties[1].stats)
	testing.expectf(
		t,
		role_eq(got, 0),
		"second similar string column should join the first column's SharedDict (got %v)",
		got,
	)
}

@(test)
port__encoder__property__tests__multiple_similar_string_columns_grouped :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	vocab := []string{"alpha", "beta", "gamma", "delta"}
	tile := tile_from_cols(
		t,
		{{"addr:zip", str_vals(vocab)}, {"addr:street", str_vals(vocab)}, {"addr:zipcode", str_vals(vocab)}},
	)

	res := analyze(t, &tile, true)
	expect_role(t, &res.properties[0].stats, "addr:")
	expect_role(t, &res.properties[1].stats, 0)
	got := property_typed_stats_shared_dict(&res.properties[2].stats)
	testing.expectf(
		t,
		role_eq(got, 0),
		"all similar string columns should join the first column's SharedDict (got %v)",
		got,
	)
}

@(test)
port__encoder__property__tests__dissimilar_strings_stay_scalar :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	tile := tile_from_cols(
		t,
		{
			{"city:de", str_vals({"Munich", "Manheim", "Garching"})},
			{"city:colourado", str_vals({"Black", "Red", "Gold"})},
		},
	)

	res := analyze(t, &tile, true)

	expect_role(t, &res.properties[0].stats, Shared_Dict_Role_None{})
	expect_role(t, &res.properties[1].stats, Shared_Dict_Role_None{})
}

@(test)
port__encoder__property__tests__mixed_scalars_and_grouped_strings :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	vocab := []string{"alpha", "beta", "gamma"}
	tile := tile_from_cols(
		t,
		{
			{"id", u32_col({1, 2, 3})},
			{"name:en", str_vals(vocab)},
			{"name:de", str_vals(vocab)},
			{"count", {Prop_Value_I32(10), Prop_Value_I32(20), Prop_Value_I32(30)}},
		},
	)

	res := analyze(t, &tile, true)

	expect_role(t, &res.properties[0].stats, Shared_Dict_Role_None{})
	expect_role(t, &res.properties[1].stats, "name:")
	expect_role(t, &res.properties[2].stats, 1)
	expect_role(t, &res.properties[3].stats, Shared_Dict_Role_None{})
}

@(test)
port__encoder__property__tests__high_cardinality_digit_columns_not_grouped :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	n :: 5000
	col_a := make([]Prop_Value, n)
	col_b := make([]Prop_Value, n)
	col_c := make([]Prop_Value, n)
	for i in 0 ..< n {
		col_a[i] = Prop_Value_Str(fmt.aprintf("way/%d", 100_000 + i))
		col_b[i] = Prop_Value_Str(fmt.aprintf("%d,%d", 200_000 + i, 300_000 + i))
		col_c[i] = Prop_Value_Str(fmt.aprintf("%d:%d|%d:%d", 200_000 + i, 4 + i, 300_000 + i, 8 + i))
	}

	tile := tile_from_cols(t, {{"@id", col_a}, {"relation_ids", col_b}, {"relation_data", col_c}})
	res := analyze(t, &tile, true)

	for &prop, idx in res.properties {
		got := property_typed_stats_shared_dict(&prop.stats)
		testing.expectf(
			t,
			role_eq(got, Shared_Dict_Role_None{}),
			"column %d should not be in a shared dict (got %v)",
			idx,
			got,
		)
	}
}

@(test)
port__encoder__property__tests__overlapping_name_columns_stay_grouped :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	n :: 500
	shared_names := make([]string, n)
	for i in 0 ..< n {
		shared_names[i] = fmt.aprintf("Place_%d", i)
	}
	col_name := str_vals(shared_names)
	col_en := make([]Prop_Value, n)
	for s, i in shared_names {
		if i % 10 == 0 {
			col_en[i] = Prop_Value_Str(fmt.aprintf("%s (EN)", s))
		} else {
			col_en[i] = Prop_Value_Str(s)
		}
	}

	tile := tile_from_cols(t, {{"name", col_name}, {"name:en", col_en}})
	res := analyze(t, &tile, true)

	expect_role(t, &res.properties[0].stats, "name")
	expect_role(t, &res.properties[1].stats, 0)
}

@(test)
port__encoder__property__tests__encode_with_explicit_encoder_works :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	values := make([dynamic]u32, 0, 1_000)
	for v in u32(1_000) ..< 2_000 {
		append(&values, v)
	}
	props := []Staged_Property{staged_property_u32("id", values)}
	enc := native_encoder()
	write_props(t, props, &enc)
	testing.expect(t, len(enc.meta) != 0)
}

// Union-find

@(test)
port__union_find__tests__quick_union__union_find :: proc(t: ^testing.T) {
	testkit.begin(t)
	uf := quick_union_uf_make(100)
	defer quick_union_uf_destroy(&uf)
	testing.expect_value(t, quick_union_uf_get(&uf, 0)^.size, 1)
	testing.expect_value(t, quick_union_uf_get(&uf, 1)^.size, 1)
	testing.expect(t, quick_union_uf_find(&uf, 0) != quick_union_uf_find(&uf, 1))
	testing.expect(t, quick_union_uf_find(&uf, 1) != quick_union_uf_find(&uf, 2))
	testing.expect(t, quick_union_uf_union(&uf, 0, 1))
	testing.expect(t, quick_union_uf_find(&uf, 0) == quick_union_uf_find(&uf, 1))
	testing.expect_value(t, quick_union_uf_get(&uf, 0)^.size, 2)
	testing.expect_value(t, quick_union_uf_get(&uf, 1)^.size, 2)
	testing.expect_value(t, quick_union_uf_get(&uf, 2)^.size, 1)
	testing.expect(t, !quick_union_uf_union(&uf, 0, 1))
	testing.expect_value(t, quick_union_uf_get(&uf, 0)^.size, 2)
	testing.expect_value(t, quick_union_uf_get(&uf, 1)^.size, 2)
	testing.expect_value(t, quick_union_uf_get(&uf, 2)^.size, 1)
	testing.expect(t, quick_union_uf_union(&uf, 1, 2))
	testing.expect_value(t, quick_union_uf_get(&uf, 0)^.size, 3)
	testing.expect_value(t, quick_union_uf_get(&uf, 1)^.size, 3)
	testing.expect_value(t, quick_union_uf_get(&uf, 2)^.size, 3)
	testing.expect(t, quick_union_uf_find(&uf, 0) == quick_union_uf_find(&uf, 1))
	testing.expect(t, quick_union_uf_find(&uf, 2) == quick_union_uf_find(&uf, 1))
	k100 := quick_union_uf_insert(&uf, UNION_BY_SIZE_DEFAULT)
	testing.expect_value(t, k100, 100)
	_ = quick_union_uf_union(&uf, k100, 0)
	testing.expect_value(t, quick_union_uf_get(&uf, 100)^.size, 4)
}

// The golden comparison (testdata/encoder04_README.md)

// The lines of `testdata/encoder04.txt`, from the context allocator.
@(private = "package")
encoder04_golden_lines :: proc(t: ^testing.T, loc := #caller_location) -> []string {
	path := testkit.package_file("testdata/encoder04.txt")
	data, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil {
		testing.fail_now(t, fmt.tprintf("could not read %s: %v", path, read_err), loc)
	}
	lines := make([dynamic]string)
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		if line == "" || line[0] == '#' {
			continue
		}
		append(&lines, line)
	}
	return lines[:]
}

// Space-separated tokens of a golden line.
@(private = "package")
Encoder04_Tokens :: struct {
	fields: []string,
	pos:    int,
}

@(private = "package")
encoder04_next :: proc(tk: ^Encoder04_Tokens) -> string {
	if tk.pos >= len(tk.fields) {
		return ""
	}
	tk.pos += 1
	return tk.fields[tk.pos - 1]
}

@(private = "package")
encoder04_next_int :: proc(tk: ^Encoder04_Tokens) -> i64 {
	v, _ := strconv.parse_i64(encoder04_next(tk))
	return v
}

encoder04_coord :: proc(tk: ^Encoder04_Tokens) -> [2]i32 {
	x := i32(encoder04_next_int(tk))
	y := i32(encoder04_next_int(tk))
	return {x, y}
}

encoder04_coords :: proc(tk: ^Encoder04_Tokens) -> [dynamic][2]i32 {
	n := int(encoder04_next_int(tk))
	out := make([dynamic][2]i32, 0, n)
	for _ in 0 ..< n {
		append(&out, encoder04_coord(tk))
	}
	return out
}

encoder04_polygon :: proc(tk: ^Encoder04_Tokens) -> geo_types.Polygon(i32) {
	rings := int(encoder04_next_int(tk))
	exterior := geo_types.Line_String(i32){encoder04_coords(tk)}
	interiors := make([dynamic]geo_types.Line_String(i32))
	for _ in 1 ..< rings {
		append(&interiors, geo_types.Line_String(i32){encoder04_coords(tk)})
	}
	return geo_types.polygon_make(exterior, interiors)
}

// One geometry in the golden's token form (`pt`, `ln`, `ls`, `pg`,
// `mpt`, `mls`, `mpg`, `gc`, `rc`, `tr`).
@(private = "package")
encoder04_geom :: proc(tk: ^Encoder04_Tokens) -> geo_types.Geometry(i32) {
	switch encoder04_next(tk) {
	case "pt":
		return geo_types.Point(i32){encoder04_coord(tk)}
	case "ls":
		return geo_types.Line_String(i32){encoder04_coords(tk)}
	case "pg":
		return encoder04_polygon(tk)
	case "mpt":
		coords := encoder04_coords(tk)
		points := make([dynamic]geo_types.Point(i32), 0, len(coords))
		for c in coords {
			append(&points, geo_types.Point(i32){c})
		}
		return geo_types.Multi_Point(i32){points}
	case "mls":
		n := int(encoder04_next_int(tk))
		lines := make([dynamic]geo_types.Line_String(i32), 0, n)
		for _ in 0 ..< n {
			append(&lines, geo_types.Line_String(i32){encoder04_coords(tk)})
		}
		return geo_types.Multi_Line_String(i32){lines}
	case "mpg":
		n := int(encoder04_next_int(tk))
		polygons := make([dynamic]geo_types.Polygon(i32), 0, n)
		for _ in 0 ..< n {
			append(&polygons, encoder04_polygon(tk))
		}
		return geo_types.Multi_Polygon(i32){polygons}
	case "gc":
		n := int(encoder04_next_int(tk))
		members := make([dynamic]geo_types.Geometry(i32), 0, n)
		for _ in 0 ..< n {
			append(&members, encoder04_geom(tk))
		}
		return geo_types.Geometry_Collection(i32){members}
	case "ln":
		start := encoder04_coord(tk)
		return geo_types.Line(i32){start = start, end = encoder04_coord(tk)}
	case "rc":
		lo := encoder04_coord(tk)
		return geo_types.Rect(i32){min = lo, max = encoder04_coord(tk)}
	case "tr":
		a := encoder04_coord(tk)
		b := encoder04_coord(tk)
		return geo_types.Triangle(i32){a, b, encoder04_coord(tk)}
	}
	panic("unknown geometry tag")
}

// A golden string: `~` is empty, anything else UTF-8 bytes in hex.
@(private = "package")
encoder04_str :: proc(s: string) -> string {
	if s == "~" {
		return ""
	}
	out := make([]u8, len(s) / 2)
	for i in 0 ..< len(out) {
		v, _ := strconv.parse_u64_of_base(s[2 * i:2 * i + 2], 16)
		out[i] = u8(v)
	}
	return string(out)
}

encoder04_fnv :: proc(bytes_: []u8) -> u64 {
	h := u64(0xcbf2_9ce4_8422_2325)
	for b in bytes_ {
		h ~= u64(b)
		h *= 0x0000_0100_0000_01b3
	}
	return h
}

// The golden's bytes form: `~` when empty, hex up to 2048 bytes, else `#len:fnv`.
encoder04_bytes_text :: proc(bytes_: []u8) -> string {
	if len(bytes_) == 0 {
		return "~"
	}
	if len(bytes_) > 2048 {
		return fmt.tprintf("#%d:%016x", len(bytes_), encoder04_fnv(bytes_))
	}
	b := strings.builder_make(context.temp_allocator)
	for x in bytes_ {
		fmt.sbprintf(&b, "%02x", x)
	}
	return strings.to_string(b)
}

// One golden string column's values: `-` for a null, else `encoder04_str`.
encoder04_opt_strs :: proc(list: string) -> []Maybe(string) {
	if list == "." {
		return {}
	}
	parts := strings.split(list, ",")
	out := make([]Maybe(string), len(parts))
	for p, i in parts {
		if p != "-" {
			out[i] = encoder04_str(p)
		}
	}
	return out
}

// `group_string_properties` over string columns, against the shared
// dictionaries that the oracle staged.
@(test)
port__encoder__property__shared_dict_grouping_matches_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	lines := encoder04_golden_lines(t)
	cases := 0
	for i := 0; i < len(lines); i += 1 {
		if !strings.has_prefix(lines[i], "strings ") {
			continue
		}
		head := Encoder04_Tokens{strings.fields(lines[i]), 1}
		name := encoder04_next(&head)
		ncols := int(encoder04_next_int(&head))
		n := int(encoder04_next_int(&head))
		cols := make([]Tile_Col, ncols)
		stats := make([]Property_Stats, ncols)
		for c in 0 ..< ncols {
			i += 1
			fields := strings.fields(lines[i])
			values := encoder04_opt_strs(fields[2])
			col_values := make([]Prop_Value, n)
			present := 0
			for v, f in values {
				col_values[f] = Prop_Value_Str(v)
				if v != nil {
					present += 1
				}
			}
			cols[c] = Tile_Col{encoder04_str(fields[1]), col_values}
			switch present {
			case 0:
				stats[c] = Property_Stats{Presence_All_Null{}, Property_Typed_Stats_None{}}
			case n:
				stats[c] = Property_Stats{Presence_All_Present{}, Property_Typed_Stats_String{Shared_Dict_Role_None{}}}
			case:
				stats[c] = Property_Stats{Presence_Mixed{}, Property_Typed_Stats_String{Shared_Dict_Role_None{}}}
			}
		}
		i += 1
		_, _, expected := strings.partition(lines[i], " => ")
		tile := tile_from_cols(t, cols)
		track: mem.Tracking_Allocator
		tracked := tracked_begin(&track)
		{
			context.allocator = tracked
			group_string_properties(&tile, stats)
		}

		want := make([]Shared_Dict_Role, ncols)
		for c in 0 ..< ncols {
			want[c] = Shared_Dict_Role_None{}
		}
		if expected != "." {
			for group in strings.fields(expected) {
				prefix, _, members := strings.partition(group, ":")
				owner := -1
				for m in strings.split(members, ",") {
					idx, _ := strconv.parse_int(m)
					if owner < 0 {
						owner = idx
						want[idx] = encoder04_str(prefix)
					} else {
						want[idx] = owner
					}
				}
			}
		}
		for c in 0 ..< ncols {
			got := property_typed_stats_shared_dict(&stats[c].stats)
			testing.expectf(t, role_eq(got, want[c]), "%s column %d: got %v, want %v", name, c, got, want[c])
			property_typed_stats_destroy(&stats[c].stats, tracked)
		}
		tracked_end(t, &track, name)
		cases += 1
	}
	testing.expect_value(t, cases, 61)
}

// The string encodings, as the golden lines name them.
str_config_names := [Str_Encoding]string {
	.Plain           = "plain",
	.Dict            = "dict",
	.Fsst            = "fsst",
	.Fsst_Dict       = "fsstdict",
	.Front_Dict      = "frontdict",
	.Fsst_Front_Dict = "fsstfrontdict",
}

encoder04_encoder :: proc(config: string) -> Encoder {
	for name, str_enc in str_config_names {
		if name == config {
			return encoder_explicit(all_with_str(INT_ENCODER_VARINT, str_enc))
		}
	}
	native := encoder_config_from_profile(Profile_Native(.Cellular4_G))
	switch config {
	case "offline":
		return encoder_make(encoder_config_from_profile(Profile_Native(.Offline)))
	case "nofsst":
		return encoder_make(encoder_config_with_fsst(native, false))
	}
	return encoder_make(native)
}

encoder04_list :: proc($T: typeid, list: string, parse: proc(s: string) -> T) -> [dynamic]T {
	out := make([dynamic]T)
	for p in strings.split(list, ",") {
		append(&out, parse(p))
	}
	return out
}

encoder04_opt_list :: proc($T: typeid, list: string, parse: proc(s: string) -> T) -> []Maybe(T) {
	parts := strings.split(list, ",")
	out := make([]Maybe(T), len(parts))
	for p, i in parts {
		if p != "-" {
			out[i] = parse(p)
		}
	}
	return out
}

parse_i :: proc(s: string) -> i64 {
	v, _ := strconv.parse_i64(s)
	return v
}

parse_u :: proc(s: string) -> u64 {
	v, _ := strconv.parse_u64(s)
	return v
}

parse_bits :: proc(s: string) -> u64 {
	v, _ := strconv.parse_u64_of_base(s, 16)
	return v
}

// The staged property a golden `prop` spec names.
encoder04_prop :: proc(t: ^testing.T, tk: ^Encoder04_Tokens) -> Staged_Property {
	kind := encoder04_next(tk)
	name := encoder04_str(encoder04_next(tk))
	switch kind {
	case "bool":
		return staged_property_bool(name, encoder04_list(bool, encoder04_next(tk), proc(s: string) -> bool {
				return s == "1"
			}))
	case "i32":
		return staged_property_i32(name, encoder04_list(i32, encoder04_next(tk), proc(s: string) -> i32 {
				return i32(parse_i(s))
			}))
	case "u32":
		return staged_property_u32(name, encoder04_list(u32, encoder04_next(tk), proc(s: string) -> u32 {
				return u32(parse_u(s))
			}))
	case "i64":
		return staged_property_i64(name, encoder04_list(i64, encoder04_next(tk), parse_i))
	case "u64":
		return staged_property_u64(name, encoder04_list(u64, encoder04_next(tk), parse_u))
	case "f32":
		return staged_property_f32(name, encoder04_list(f32, encoder04_next(tk), proc(s: string) -> f32 {
				return transmute(f32)u32(parse_bits(s))
			}))
	case "f64":
		return staged_property_f64(name, encoder04_list(f64, encoder04_next(tk), proc(s: string) -> f64 {
				return transmute(f64)parse_bits(s)
			}))
	case "i8":
		return staged_property_i8(name, encoder04_list(i8, encoder04_next(tk), proc(s: string) -> i8 {
				return i8(parse_i(s))
			}))
	case "optbool":
		return staged_property_opt_bool(name, encoder04_opt_list(bool, encoder04_next(tk), proc(s: string) -> bool {
				return s == "1"
			}))
	case "opti32":
		return staged_property_opt_i32(name, encoder04_opt_list(i32, encoder04_next(tk), proc(s: string) -> i32 {
				return i32(parse_i(s))
			}))
	case "optu32":
		return staged_property_opt_u32(name, encoder04_opt_list(u32, encoder04_next(tk), proc(s: string) -> u32 {
				return u32(parse_u(s))
			}))
	case "opti64":
		return staged_property_opt_i64(name, encoder04_opt_list(i64, encoder04_next(tk), parse_i))
	case "optu64":
		return staged_property_opt_u64(name, encoder04_opt_list(u64, encoder04_next(tk), parse_u))
	case "optf32":
		return staged_property_opt_f32(name, encoder04_opt_list(f32, encoder04_next(tk), proc(s: string) -> f32 {
				return transmute(f32)u32(parse_bits(s))
			}))
	case "optf64":
		return staged_property_opt_f64(name, encoder04_opt_list(f64, encoder04_next(tk), proc(s: string) -> f64 {
				return transmute(f64)parse_bits(s)
			}))
	case "optu8":
		return staged_property_opt_u8(name, encoder04_opt_list(u8, encoder04_next(tk), proc(s: string) -> u8 {
				return u8(parse_u(s))
			}))
	case "str":
		values := encoder04_opt_strs(encoder04_next(tk))
		plain := make([]string, len(values))
		for v, i in values {
			plain[i] = v.? or_else ""
		}
		return str_prop(t, name, plain)
	case "optstr":
		return opt_str_prop(t, name, encoder04_opt_strs(encoder04_next(tk)))
	case "dict":
		k := int(encoder04_next_int(tk))
		children := make([]Col, k)
		for c in 0 ..< k {
			suffix := encoder04_str(encoder04_next(tk))
			children[c] = Col{suffix, encoder04_opt_strs(encoder04_next(tk))}
		}
		return shared_dict_prop(t, name, children)
	}
	testing.fail_now(t, fmt.tprintf("unknown prop kind %s", kind))
}

// `write_prop` of one column into a fresh encoder, against the meta and data
// bytes the column adds to an mlt-core 0.26.0 layer.
@(test)
port__encoder__property__write_prop_matches_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	lines := encoder04_golden_lines(t)
	cases := 0
	for line in lines {
		if !strings.has_prefix(line, "prop ") {
			continue
		}
		call, _, expected := strings.partition(line, " => ")
		tk := Encoder04_Tokens{strings.fields(call), 1}
		config := encoder04_next(&tk)
		_ = encoder04_next(&tk) // the feature count, which the values carry
		prop := encoder04_prop(t, &tk)
		track: mem.Tracking_Allocator
		arena_allocator := context.allocator
		context.allocator = tracked_begin(&track)
		enc := encoder04_encoder(config)
		codecs := codecs_default()
		err := write_prop(&prop, &enc, &codecs)
		got: string
		if err != nil {
			got = "!"
		} else {
			got = fmt.tprintf("%s %s", encoder04_bytes_text(enc.meta[:]), encoder04_bytes_text(enc.data[:]))
		}
		testing.expectf(t, got == expected, "%.200s\n  got      %.300s\n  expected %.300s", call, got, expected)
		codecs_destroy(&codecs)
		encoder_destroy(&enc)
		context.allocator = arena_allocator
		tracked_end(t, &track, call)
		free_all(context.temp_allocator)
		cases += 1
	}
	testing.expect_value(t, cases, 400)
}

// The folded union-find crate against union-find 0.4.4: which unions join two
// sets, then each key's root, found from the largest key down, and its set's
// size.
@(test)
port__union_find__matches_union_find :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	cases := 0
	for line in encoder04_golden_lines(t) {
		if !strings.has_prefix(line, "uf ") {
			continue
		}
		call, _, expected := strings.partition(line, " => ")
		tk := Encoder04_Tokens{strings.fields(call), 1}
		n := int(encoder04_next_int(&tk))
		track: mem.Tracking_Allocator
		uf := quick_union_uf_make(n, tracked_begin(&track))
		b := strings.builder_make()
		for pair in strings.split(encoder04_next(&tk), ",") {
			first, _, second := strings.partition(pair, "-")
			key0, _ := strconv.parse_int(first)
			key1, _ := strconv.parse_int(second)
			strings.write_byte(&b, '1' if quick_union_uf_union(&uf, key0, key1) else '0')
		}
		copy_ := quick_union_uf_clone(&uf, mem.tracking_allocator(&track))
		roots := make([]int, n)
		#reverse for &root, key in roots {
			root = quick_union_uf_find(&uf, key)
		}
		for root, key in roots {
			fmt.sbprintf(&b, "%c%d", ' ' if key == 0 else ',', root)
			testing.expect_value(t, quick_union_uf_find(&copy_, key), root)
		}
		for key in 0 ..< n {
			set := quick_union_uf_get(&uf, key)
			testing.expect(t, set == quick_union_uf_get(&uf, key))
			fmt.sbprintf(&b, "%c%d", ' ' if key == 0 else ',', set^.size)
		}
		got := strings.to_string(b)
		testing.expectf(t, got == expected, "%s\n  got      %s\n  expected %s", call, got, expected)
		testing.expect_value(t, quick_union_uf_insert(&uf, UNION_BY_SIZE_DEFAULT), n)
		testing.expect_value(t, quick_union_uf_find(&uf, n), n)
		testing.expect_value(t, len(uf.payload), n + 1)
		testing.expect_value(t, len(copy_.payload), n)
		quick_union_uf_destroy(&uf)
		quick_union_uf_destroy(&copy_)
		tracked_end(t, &track, call)
		cases += 1
	}
	testing.expect_value(t, cases, 24)
}

#+test
#+private file
package mln_third_party_mlt_core

import "core:mem/virtual"
import "core:testing"

import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"

// Encodes the layer and reads it back.
layer_tile :: proc(t: ^testing.T, staged: Staged_Layer, loc := #caller_location) -> Tile_Layer {
	codecs := codecs_default()
	defer codecs_destroy(&codecs)
	enc, enc_err := staged_layer_encode_into(
		staged,
		encoder_make(encoder_config_from_profile(Profile_Native(.Cellular4_G))),
		&codecs,
	)
	if !testing.expectf(t, enc_err == nil, "%v", enc_err, loc = loc) {
		testing.fail_now(t, "encode failed", loc)
	}
	buf, buf_err := encoder_into_layer_bytes(enc)
	if !testing.expectf(t, buf_err == nil, "%v", buf_err, loc = loc) {
		testing.fail_now(t, "into_layer_bytes failed", loc)
	}
	return layer_bytes_into_tile(t, buf[:], loc)
}

two_points :: proc() -> Geometry_Values {
	g: Geometry_Values
	first := geo_types.Geometry(i32)(geo_types.Point(i32){[2]i32{0, 0}})
	geometry_values_push_geom(&g, &first)
	second := geo_types.Geometry(i32)(geo_types.Point(i32){[2]i32{1, 1}})
	geometry_values_push_geom(&g, &second)
	return g
}

new_staged :: proc(t: ^testing.T, props: []Staged_Property, loc := #caller_location) -> Staged_Layer {
	properties := make([dynamic]Staged_Property)
	append(&properties, ..props)
	staged, err := staged_layer_make("t", 4096, Staged_Id_None{}, two_points(), properties)
	if !testing.expectf(t, err == nil, "%v", err, loc = loc) {
		testing.fail_now(t, "staged layer", loc)
	}
	return staged
}

// `into_tile` must produce a **typed** null (e.g. `Prop_Value_Bool{nil}`)
// for null slots, matching the column's actual type, even when the **first**
// feature is null.
@(test)
port__encoder__tile__tests__null_first_feature_preserves_later_typed_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	tile := layer_tile(t, new_staged(t, {staged_property_opt_bool("flag", {nil, false})}))

	names := tile.property_names[:]
	testing.expectf(t, len(names) == 1 && names[0] == "flag", "%v", names)
	// Null slot -> typed null matching the column type
	testing.expect_value(t, tile.features[0].properties[0], Prop_Value(Prop_Value_Bool(nil)))
	// Non-null value after the null must not be dropped
	testing.expect_value(t, tile.features[1].properties[0], Prop_Value(Prop_Value_Bool(false)))
}

// Every scalar type must produce a typed null for null slots and a typed
// non-null value for present slots, even when the first feature is null.
@(test)
port__encoder__tile__tests__null_first_feature_across_types :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	s, s_err := staged_property_opt_str("s", {nil, "ok"})
	testing.expect_value(t, s_err, nil)
	tile := layer_tile(
		t,
		new_staged(
			t,
			{
				staged_property_opt_bool("b", {nil, true}),
				staged_property_opt_i32("i32", {nil, -3}),
				staged_property_opt_u32("u32", {nil, 4}),
				staged_property_opt_i64("i64", {nil, -5}),
				staged_property_opt_u64("u64", {nil, 6}),
				staged_property_opt_f32("f32", {nil, 7.0}),
				staged_property_opt_f64("f64", {nil, 8.0}),
				s,
			},
		),
	)

	// Feature 0: every column is null -> typed null for each column
	n := tile.features[0].properties[:]
	testing.expect_value(t, n[0], Prop_Value(Prop_Value_Bool(nil)))
	testing.expect_value(t, n[1], Prop_Value(Prop_Value_I32(nil)))
	testing.expect_value(t, n[2], Prop_Value(Prop_Value_U32(nil)))
	testing.expect_value(t, n[3], Prop_Value(Prop_Value_I64(nil)))
	testing.expect_value(t, n[4], Prop_Value(Prop_Value_U64(nil)))
	testing.expect_value(t, n[5], Prop_Value(Prop_Value_F32(nil)))
	testing.expect_value(t, n[6], Prop_Value(Prop_Value_F64(nil)))
	testing.expect_value(t, n[7], Prop_Value(Prop_Value_Str(nil)))

	// Feature 1: every column has its typed non-null value
	p := tile.features[1].properties[:]
	testing.expect_value(t, p[0], Prop_Value(Prop_Value_Bool(true)))
	testing.expect_value(t, p[1], Prop_Value(Prop_Value_I32(-3)))
	testing.expect_value(t, p[2], Prop_Value(Prop_Value_U32(4)))
	testing.expect_value(t, p[3], Prop_Value(Prop_Value_I64(-5)))
	testing.expect_value(t, p[4], Prop_Value(Prop_Value_U64(6)))
	testing.expect_value(t, p[5], Prop_Value(Prop_Value_F32(7.0)))
	testing.expect_value(t, p[6], Prop_Value(Prop_Value_F64(8.0)))
	testing.expect_value(t, p[7], Prop_Value(Prop_Value_Str("ok")))
}

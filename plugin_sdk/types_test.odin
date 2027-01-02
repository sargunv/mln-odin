#+test
#+private file
package mln_plugin_sdk

import "base:runtime"
import "core:fmt"
import "core:hash"
import "core:log"
import "core:reflect"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"

@(test)
types__tests__lat_lng_wrapped_normalizes_longitudes :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		input:    f64,
		expected: f64,
	}
	cases := [?]Case {
		{0.0, 0.0},
		{-180.0, -180.0},
		{180.0, -180.0},
		{support.next_down(f64(180.0)), support.next_down(f64(180.0))},
		{-540.0, 180.0},
		{540.0, -180.0},
		{190.0, -170.0},
		{-190.0, 170.0},
	}
	for c_ in cases {
		if !testing.expect_value(t, lat_lng_wrapped(Lat_Lng{10.0, c_.input}).longitude, c_.expected) {
			log.errorf("input=%v", c_.input)
		}
	}
}

@(test)
types__tests__color_to_premultiplied_clamps_rgb_and_scales_by_alpha :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, color_to_premultiplied(Color{0.5, 1.5, -0.2, 0.5}), [4]f32{0.25, 0.5, 0.0, 0.5})
	testing.expect_value(t, color_to_premultiplied(COLOR_TRANSPARENT), [4]f32{0.0, 0.0, 0.0, 0.0})
}

From_Bits :: #type proc(bits_: u32) -> Maybe(u32)

@(test)
types__tests__flag_sets_take_their_own_bits_and_reject_unknown_ones :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		name:      string,
		all:       u32,
		from_bits: From_Bits,
	}
	cases := [4]Case{{"RenderPasses", transmute(u32)RENDER_PASSES_ALL, proc(b: u32) -> Maybe(u32) {
				p, ok := render_passes_from_bits(b)
				return transmute(u32)p if ok else nil
			}}, {"TileChanges", transmute(u32)TILE_CHANGES_ALL, proc(b: u32) -> Maybe(u32) {
				c_, ok := tile_changes_from_bits(b)
				return transmute(u32)c_ if ok else nil
			}}, {"ExprCapabilities", transmute(u32)EXPR_CAPABILITIES_ALL, proc(b: u32) -> Maybe(u32) {
				c_, ok := expr_capabilities_from_bits(b)
				return transmute(u32)c_ if ok else nil
			}}, {"ResourceUse", transmute(u32)RESOURCE_USE_ALL, proc(b: u32) -> Maybe(u32) {
				u, ok := resource_use_from_bits(b)
				return transmute(u32)u if ok else nil
			}}}
	for c_ in cases {
		if !testing.expect_value(t, c_.from_bits(0), Maybe(u32)(0)) {
			log.errorf("%s", c_.name)
		}
		if !testing.expect_value(t, c_.from_bits(c_.all), Maybe(u32)(c_.all)) {
			log.errorf("%s", c_.name)
		}
		if !testing.expect_value(t, c_.from_bits(c_.all + 1), Maybe(u32)(nil)) {
			log.errorf("%s", c_.name)
		}
		if !testing.expect_value(t, c_.from_bits(1 << 31), Maybe(u32)(nil)) {
			log.errorf("%s", c_.name)
		}
	}
}

// The expected bits and hashes below come from the oracle.

@(test)
port__types__lat_lng_wrapped_matches_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The bits of the longitude and of the wrapped one.
	cases := [?][2]u64 {
		{0x8000000000000000, 0x8000000000000000},
		{0x40667fffffffffff, 0x40667fffffffffff},
		{0xc066800000000001, 0x40667fffffffffff},
		{0x40767b3333333333, 0xbfd3333333333000},
		{0xc0767b3333333333, 0x3fd3333333333400},
		{0x40934a449ba5e354, 0x40635224dd2f1aa0},
		{0xc0934a449ba5e354, 0xc0635224dd2f1aa0},
		{0x4376345785d8a000, 0xc055000000000000},
		{0xc376345785d8a000, 0x4053000000000000},
		{0x0000000000000001, 0x0000000000000001},
		{0x7ff8000000000000, 0x7ff8000000000000},
		{0x7ff0000000000000, 0x7ff8000000000000},
		{0x408c200000000000, 0xc066800000000000},
		{0xc08c200000000000, 0x4066800000000000},
	}
	for c_ in cases {
		wrapped := lat_lng_wrapped(Lat_Lng{0.0, transmute(f64)c_[0]}).longitude
		if wrapped != wrapped {
			testing.expectf(t, c_[1] == 0x7ff8000000000000, "%x", c_[0])
			continue
		}
		testing.expectf(t, transmute(u64)wrapped == c_[1], "%x: %x, not %x", c_[0], transmute(u64)wrapped, c_[1])
	}
}

@(test)
port__types__lat_lng_and_crs_points_know_finite_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	inf := transmute(f64)u64(0x7ff0000000000000)
	testing.expect(t, lat_lng_is_finite({1.0, -2.0}))
	testing.expect(t, !lat_lng_is_finite(LAT_LNG_INVALID))
	testing.expect(t, !lat_lng_is_finite({1.0, inf}))
	testing.expect(t, !lat_lng_is_finite({-inf, 1.0}))
	testing.expect(t, crs_point_is_finite({1.0, -2.0}))
	testing.expect(t, !crs_point_is_finite(CRS_POINT_INVALID))
	testing.expect(t, crs_bounds_is_valid({{0.0, 0.0}, {1.0, 1.0}}))
	testing.expect(t, !crs_bounds_is_valid({{0.0, 0.0}, {0.0, 1.0}}))
	testing.expect(t, !crs_bounds_is_valid({{0.0, 2.0}, {1.0, 1.0}}))
	testing.expect(t, !crs_bounds_is_valid({{0.0, 0.0}, {inf, 1.0}}))
}

@(test)
port__types__pixels_to_tile_units_matches_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		z:        u32,
		pixels:   f32,
		zoom:     f32,
		expected: u32,
	}
	cases := [?]Case {
		{0, 1.0, 0.0, 0x41800000},
		{3, 10.0, 3.7, 0x42c4fbad},
		{14, 2.5, 13.999, 0x42201c6a},
		{14, 0.1, 16.3, 0x3ea65972},
		{22, -7.25, 24.99, 0xc1699d1e},
		{5, 3.0, 0.123, 0x44b04f1b},
		{31, 1.0, -0.5, 0x513504f3},
		{10, 100.0, 11.1, 0x443a9b47},
		{8, 1.5, 8.987654, 0x4141a670},
	}
	for c_ in cases {
		units := tile_id_pixels_to_tile_units(tile_id_from_canonical(c_.z, 0, 0), c_.pixels, c_.zoom)
		testing.expectf(t, transmute(u32)units == c_.expected, "%v: %x", c_, transmute(u32)units)
	}
}

@(test)
port__types__feature_ids_hash_like_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		id:       Feature_Id,
		expected: u64,
	}
	cases := [?]Case {
		{u64(7), 0x9e3fa6b58a5042f8},
		{i64(-7), 0x16d11abb8959ea5e},
		{"seven", 0x7b00aa1331b130ed},
		{"", 0x01c88436817422c3},
	}
	for &c_ in cases {
		h := support.hasher_make()
		feature_id_hash(&c_.id, &h)
		testing.expectf(t, support.hasher_finish(&h) == c_.expected, "%v", c_.id)
	}
}

@(test)
port__types__feature_ids_clone_and_compare :: proc(t: ^testing.T) {
	testkit.begin(t)
	ids := [?]Feature_Id{u64(7), i64(7), "7", ""}
	for &id, i in ids {
		clone := feature_id_clone(&id)
		defer feature_id_destroy(&clone)
		for &other, j in ids {
			testing.expect_value(t, feature_id_equal(&clone, &other), i == j)
		}
	}
	text: Feature_Id = "seven"
	clone := feature_id_clone(&text)
	feature_id_destroy(&clone)
	feature_id_destroy(&clone)
	testing.expect_value(t, clone, Feature_Id(u64(0)))
}

@(test)
port__types__defaults_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	light := LIGHT_INFO_DEFAULT
	testing.expect_value(t, light.anchor, Light_Anchor.Viewport)
	testing.expect_value(t, light.position, [3]f32{0.0, 0.0, 1.0})
	testing.expect_value(t, light.color, COLOR_WHITE)
	testing.expect_value(t, light.intensity, 0.5)
	testing.expect_value(t, light.ambient, nil)
	testing.expect_value(t, SAMPLER_STATE_DEFAULT, Sampler_State{filter = .Linear})
	testing.expect_value(t, PLACEMENT_PARAMS_DEFAULT.box_scale, 1.0)
	testing.expect_value(t, draw_range_indexes(6), Draw_Range{index_count = 6, instance_count = 1})
	testing.expect_value(t, Draw_Options{}.depth, Depth_Mode(Depth_Mode_Layer{sub_layer = .L0, write = false}))
	testing.expect(t, color_is_none(COLOR_NONE))
	testing.expect(t, !color_is_none(COLOR_TRANSPARENT))
}

@(test)
port__types__tile_changes_name_their_bits :: proc(t: ^testing.T) {
	testkit.begin(t)
	changes := Tile_Changes{.Dynamic} + {.Sort}
	testing.expect(t, .Paint not_in changes)
	testing.expect(t, .Opacity not_in changes)
	testing.expect(t, .Dynamic in changes)
	testing.expect(t, .Sort in changes)
	testing.expect(t, changes & {.Paint, .Dynamic} != {})
	testing.expect(t, Tile_Changes{.Opacity} & {.Paint, .Dynamic} == {})
	testing.expect(t, Tile_Changes{} == {})
	changes += {.Paint}
	testing.expect(t, Tile_Changes{.Paint, .Sort} <= changes)
	testing.expect(t, !(TILE_CHANGES_ALL <= changes))
	testing.expect_value(t, transmute(u32)Render_Passes{.Opaque}, 1)
	testing.expect_value(t, transmute(u32)Render_Passes{.Translucent}, 2)
	testing.expect_value(t, EXPR_CAPABILITIES_ALL & {.Tile}, Expr_Capabilities{.Tile})
}

@(test)
port__projection__tile_bounds_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		z:        u8,
		x, y:     u32,
		// min.x, min.y, max.x, max.y
		expected: [4]u64,
	}
	cases := [?]Case {
		{0, 0, 0, {0xc150000006666666, 0xc150000026666667, 0x415000000cccccce, 0x414fffffd999999a}},
		{1, 1, 0, {0x3fa99999a0000000, 0xbfdccccccd000000, 0x415000000cccccce, 0x414fffffd999999a}},
		{5, 17, 30, {0x411000003ccccce0, 0xc14e00004b99999b, 0x412000002333333d, 0xc14c00004a666668}},
		{22, 4000000, 3, {0x414d090017d23336, 0x414ffffbd9999733, 0x414d090117d233d0, 0x414ffffcd99997cd}},
		{31, 4294967295, 12345, {0x416800000fe00001, 0x414fffe7bc998b22, 0x4168000010000001, 0x414fffe7bd198b22}},
		{255, 1, 2, {0xc150000006666666, 0x414fffffd999999a, 0xc150000006666666, 0x414fffffd999999a}},
	}
	tms := Tile_Matrix_Set{{-4194304.1, 4194303.7}, 8388608.3}
	for c_ in cases {
		bounds := tile_matrix_set_tile_bounds(tms, c_.z, c_.x, c_.y)
		testing.expectf(t, transmute([4]u64)bounds == c_.expected, "%v", c_)
	}
	testing.expect_value(t, tile_matrix_set_full_bounds(tms), tile_matrix_set_tile_bounds(tms, 0, 0, 0))
}

@(test)
port__projection__descriptors_start_with_the_full_square :: proc(t: ^testing.T) {
	testkit.begin(t)
	tms := Tile_Matrix_Set{{-2.0, 2.0}, 4.0}
	desc := projection_desc_make("acme:flat", tms, {-60.0, 85.0})
	testing.expect_value(t, desc.name, "acme:flat")
	testing.expect_value(t, desc.tile_matrix_set, tms)
	testing.expect_value(t, desc.valid_bounds, Crs_Bounds{{-2.0, -2.0}, {2.0, 2.0}})
	testing.expect_value(t, desc.latitude_range, [2]f64{-60.0, 85.0})
	testing.expect_value(t, desc.meters_per_unit, 1.0)
	testing.expect(t, !desc.wraps)
	testing.expect_value(t, desc.distance_metric, DISTANCE_METRIC_EARTH)
	desc.valid_bounds = {{0.0, 0.0}, {1.0, 1.0}}
	desc.meters_per_unit = 0.3048
	desc.wraps = true
	desc.distance_metric = Distance_Metric_Planar{}
	testing.expect_value(t, desc.valid_bounds, Crs_Bounds{{0.0, 0.0}, {1.0, 1.0}})
	testing.expect_value(t, desc.meters_per_unit, 0.3048)
	testing.expect(t, desc.wraps)
	testing.expect_value(t, desc.distance_metric, Distance_Metric(Distance_Metric_Planar{}))
}

@(test)
port__error__displays_its_status_and_message :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		status:   Status,
		expected: string,
	}
	cases := [?]Case {
		{.Invalid_Argument, "InvalidArgument"},
		{.Invalid_State, "InvalidState"},
		{.Wrong_Thread, "WrongThread"},
		{.Unsupported, "Unsupported"},
		{.Native_Error, "NativeError"},
		{.Cancelled, "Cancelled"},
		{.Busy, "Busy"},
		{.Target_Lost, "TargetLost"},
		{.Not_Found, "NotFound"},
		{.Already_Exists, "AlreadyExists"},
		{Status(0), "Other(0)"},
		{Status(-9), "Other(-9)"},
		{Status(5), "Other(5)"},
		{Status(min(i32)), "Other(-2147483648)"},
	}
	for c_ in cases {
		b := strings.builder_make(context.temp_allocator)
		error_format(&b, error_make(c_.status, ""))
		testing.expect_value(t, strings.to_string(b), c_.expected)
		strings.builder_reset(&b)
		error_format(&b, error_make(c_.status, "why"))
		testing.expect_value(
			t,
			strings.to_string(b),
			strings.concatenate({c_.expected, ": why"}, context.temp_allocator),
		)
	}
}

@(test)
port__error__clones_and_compares :: proc(t: ^testing.T) {
	testkit.begin(t)
	errors := [?]Error {
		nil,
		error_invalid_argument("a"),
		error_invalid_state("a"),
		error_unsupported("a"),
		error_not_found("a"),
		error_already_exists("a"),
		error_native("a"),
		error_native("b"),
		error_make(Status(5), "a"),
		error_make(Status(6), "a"),
	}
	for err, i in errors {
		clone := error_clone(err)
		defer error_destroy(&clone)
		for other, j in errors {
			testing.expectf(t, error_equal(clone, other) == (i == j), "%d %d", i, j)
		}
	}
	clone := error_clone(errors[1])
	error_destroy(&clone)
	testing.expect(t, clone == nil)
	error_destroy(&clone)
}

@(test)
port__expression__types_and_overloads_clone_and_compare :: proc(t: ^testing.T) {
	testkit.begin(t)
	types := [?]Expr_Type {
		Expr_Type_Null{},
		Expr_Type_Number{},
		Expr_Type_Value{},
		expr_type_array(Expr_Type_Number{}),
		expr_type_array(Expr_Type_String{}),
		expr_type_array_n(Expr_Type_Number{}, 0),
		expr_type_array_n(Expr_Type_Number{}, 2),
		expr_type_array(expr_type_array_n(Expr_Type_Number{}, 2)),
	}
	defer for &type in types {
		expr_type_destroy(&type)
	}
	for &type, i in types {
		clone := expr_type_clone(&type)
		defer expr_type_destroy(&clone)
		for &other, j in types {
			testing.expectf(t, expr_type_equal(&clone, &other) == (i == j), "%d %d", i, j)
		}
	}

	fixed: [dynamic]Expr_Type
	append(&fixed, expr_type_clone(&types[6]), Expr_Type(Expr_Type_Color{}))
	descs := [?]Expr_Overload_Desc {
		{params = fixed, result = expr_type_clone(&types[7])},
		{params = make([dynamic]Expr_Type), result = Expr_Type_Null{}},
		{params = Expr_Params_Varargs(Expr_Type_Null{}), result = Expr_Type_Null{}},
		{params = Expr_Params_Varargs(expr_type_clone(&types[3])), result = Expr_Type_Null{}},
		{params = Expr_Params_Varargs(Expr_Type_Null{}), result = Expr_Type_Null{}, capabilities = {.Camera}},
	}
	defer for &desc in descs {
		expr_overload_desc_destroy(&desc)
	}
	testing.expect_value(t, descs[0].capabilities, Expr_Capabilities{})
	for &desc, i in descs {
		clone := expr_overload_desc_clone(&desc)
		defer expr_overload_desc_destroy(&clone)
		for &other, j in descs {
			testing.expectf(t, expr_overload_desc_equal(&clone, &other) == (i == j), "%d %d", i, j)
		}
	}
}

@(test)
port__expression__values_clone_and_compare :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := [?]Expr_Value {
		Expr_Value_Null{},
		false,
		true,
		f64(0.0),
		f64(1.5),
		COLOR_WHITE,
		COLOR_BLACK,
		Expr_Value_Json("[1]"),
		Expr_Value_String("[1]"),
		Expr_Value_String(""),
	}
	for &value, i in values {
		clone := expr_value_clone(&value)
		defer expr_value_destroy(&clone)
		for &other, j in values {
			testing.expectf(t, expr_value_equal(&clone, &other) == (i == j), "%d %d", i, j)
		}
	}
	text := expr_value_from_string("[1]")
	defer expr_value_destroy(&text)
	testing.expect(t, expr_value_equal(&text, &values[8]))

	// A NaN is not equal to itself.
	number: Expr_Value = F64_NAN
	testing.expect(t, !expr_value_equal(&number, &number))
	color: Expr_Value = Color{0.0, f32(F64_NAN), 0.0, 1.0}
	testing.expect(t, !expr_value_equal(&color, &color))
}

@(test)
port__shaders__texts_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		name:    string,
		text:    string,
		len:     int,
		fnv1a64: u64,
	}
	cases := [?]Case {
		{"GROUND_VISIBILITY_WGSL", GROUND_VISIBILITY_WGSL, 1209, 0xdb0a77f95fc616f4},
		{"GROUND_VISIBILITY_MSL", GROUND_VISIBILITY_MSL, 1395, 0x933cd8a9771b538f},
		{"GROUND_VISIBILITY_GLSL", GROUND_VISIBILITY_GLSL, 1333, 0xa81d330d5de1d8b3},
		{"GROUND_VISIBILITY_HLSL", GROUND_VISIBILITY_HLSL, 1778, 0xd79b72813a77d6da},
		{"SHADOWS_DEFINE", SHADOWS_DEFINE, 7, 0x431a88bd148b6276},
		{"SHADOW_SAMPLE_WGSL_BODY", SHADOW_SAMPLE_WGSL_BODY, 2456, 0xca2d8aa089f8c2f6},
		{"SHADOW_SAMPLE_WGSL", SHADOW_SAMPLE_WGSL, 2478, 0xcd4cf457a330d447},
		{"SHADOW_SAMPLE_MSL_BODY", SHADOW_SAMPLE_MSL_BODY, 2462, 0xf12970194564f29f},
		{"SHADOW_SAMPLE_MSL", SHADOW_SAMPLE_MSL, 2490, 0x7087e16d78c784d3},
		{"SHADOW_SAMPLE_GLSL_BODY", SHADOW_SAMPLE_GLSL_BODY, 2387, 0x43b1690c3cb3d1ba},
		{"SHADOW_SAMPLE_GLSL", SHADOW_SAMPLE_GLSL, 2409, 0x1cc0090e1c9c8863},
		{"SHADOW_SAMPLE_HLSL_BODY", SHADOW_SAMPLE_HLSL_BODY, 2383, 0x57848bbe5ff3d685},
		{"SHADOW_SAMPLE_HLSL", SHADOW_SAMPLE_HLSL, 2405, 0x4a4b2049b8b75846},
	}
	for c_ in cases {
		testing.expectf(t, len(c_.text) == c_.len, "%s: %d", c_.name, len(c_.text))
		testing.expectf(t, hash.fnv64a(transmute([]u8)c_.text) == c_.fnv1a64, "%s", c_.name)
	}
}

// layer.odin: the descriptors' constructors, what the handles destroy, the
// cursors and the downcasts.

@(test)
port__layer__resource_uses_name_their_bits :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, Resource_Use{} == {})
	testing.expect(t, Resource_Use{.Draw} != {})
	testing.expect(t, .Draw in Resource_Use{.Draw})
	testing.expect(t, .Draw not_in Resource_Use{.Layout})
	testing.expect(t, .Layout in Resource_Use{.Layout})
	testing.expect(t, .Layout not_in Resource_Use{.Draw})
	use := Resource_Use{} + {.Draw}
	testing.expect(t, !(RESOURCE_USE_ALL <= use))
	use += {.Layout}
	testing.expect_value(t, use, RESOURCE_USE_ALL)
}

@(test)
port__layer__property_descriptors_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		default:     Property_Default,
		transitions: bool,
	}
	color: Property_Default = COLOR_NONE
	text: Property_Default = "text"
	cases := [?]Case {
		{Property_Default_Float(1.0), true},
		{true, false},
		{COLOR_WHITE, true},
		{[2]f32{1.0, 2.0}, true},
		{Lat_Lng{1.0, 2.0}, true},
		{Property_Default_Rotation_Degrees(90.0), true},
		{"text", false},
		{Property_Default_Enum{variants = {"a", "b"}, default_index = 1}, false},
		{Property_Default_Resource{default_url = "url", usage = {.Draw}, kind = 0}, false},
		{&color, true},
		{&text, false},
	}
	for c_, i in cases {
		paint := property_desc_paint("p", c_.default)
		testing.expectf(t, paint.transitions == c_.transitions, "%d", i)
		driven := property_desc_paint_data_driven("p", "a_p", c_.default)
		testing.expectf(t, driven.transitions == c_.transitions, "%d", i)
		testing.expectf(t, !property_desc_layout("p", c_.default).transitions, "%d", i)
		testing.expectf(t, !property_desc_layout_data_driven("p", c_.default).transitions, "%d", i)
	}

	// (scope, data_driven, attribute_name, default) of each constructor.
	expect_desc :: proc(
		t: ^testing.T,
		desc: Property_Desc,
		scope: Property_Scope,
		data_driven: bool,
		attribute_name: string,
		loc := #caller_location,
	) {
		testing.expect_value(t, desc.name, "p", loc = loc)
		testing.expect_value(t, desc.scope, scope, loc = loc)
		testing.expect_value(t, desc.data_driven, data_driven, loc = loc)
		testing.expect(t, !desc.paint_lays_out, loc = loc)
		testing.expect_value(t, desc.attribute_name, attribute_name, loc = loc)
	}
	expect_resource :: proc(
		t: ^testing.T,
		desc: Property_Desc,
		expected: Property_Default_Resource,
		loc := #caller_location,
	) {
		resource, ok := desc.default.(Property_Default_Resource)
		testing.expect(t, ok, loc = loc)
		testing.expect_value(t, resource, expected, loc = loc)
		testing.expect(t, !desc.transitions, loc = loc)
	}
	expect_desc(t, property_desc_paint("p", true), .Paint, false, "")
	expect_desc(t, property_desc_paint_data_driven("p", "a_p", true), .Paint, true, "a_p")
	expect_desc(t, property_desc_layout("p", true), .Layout, false, "")
	expect_desc(t, property_desc_layout_data_driven("p", true), .Layout, true, "")
	resource := property_desc_resource("p", "url", {.Layout})
	expect_desc(t, resource, .Layout, true, "")
	expect_resource(t, resource, {"url", {.Layout}, 0})
	resource = property_desc_resource_kind("p", "url", RESOURCE_USE_ALL, 7)
	expect_desc(t, resource, .Layout, true, "")
	expect_resource(t, resource, {"url", RESOURCE_USE_ALL, 7})
	resource = property_desc_paint_resource("p", "url")
	expect_desc(t, resource, .Paint, false, "")
	expect_resource(t, resource, {"url", {.Draw}, 0})
	resource = property_desc_paint_resource_kind("p", "url", 7)
	expect_desc(t, resource, .Paint, false, "")
	expect_resource(t, resource, {"url", {.Draw}, 7})

	testing.expect_value(t, Layer_Desc{}.input, Layer_Input.Frame)
}

@(test)
port__layer__loaded_feature_infos_clone_and_compare :: proc(t: ^testing.T) {
	testkit.begin(t)
	infos := [?]Loaded_Feature_Info {
		{1, .Point, 2, nil},
		{1, .Point, 2, Feature_Id(u64(0))},
		{1, .Point, 2, Feature_Id("a")},
		{1, .Point, 2, Feature_Id("b")},
		{0, .Point, 2, Feature_Id("a")},
		{1, .Polygon, 2, Feature_Id("a")},
		{1, .Point, 3, Feature_Id("a")},
	}
	for &info, i in infos {
		clone := loaded_feature_info_clone(&info)
		defer loaded_feature_info_destroy(&clone)
		for &other, j in infos {
			testing.expectf(t, loaded_feature_info_equal(&clone, &other) == (i == j), "%d %d", i, j)
		}
	}
	clone := loaded_feature_info_clone(&infos[2])
	loaded_feature_info_destroy(&clone)
	testing.expect_value(t, clone.id, nil)
	loaded_feature_info_destroy(&clone)
}

// Calls `destroy` on `handle` and on nil: `drops` counts one.
expect_one_destroy :: proc(t: ^testing.T, handle: ^$H, destroy: proc(_: ^H), drops: ^int, loc := #caller_location) {
	destroy(handle)
	testing.expect_value(t, drops^, 1, loc = loc)
	destroy(nil)
	testing.expect_value(t, drops^, 1, loc = loc)
}

@(test)
port__layer__owned_handles_drop_their_host_handle_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A host handle of the interface `H`, counting its drops.
	Host_Handle :: struct($H: typeid) {
		handle: H,
		drops:  int,
	}
	{
		host: Host_Handle(Vertex_Buffer)
		vtable := Vertex_Buffer_VTable {
			destroy = proc(h: ^Vertex_Buffer) {(^Host_Handle(Vertex_Buffer))(h).drops += 1},
		}
		host.handle.vtable = &vtable
		expect_one_destroy(t, &host.handle, vertex_buffer_destroy, &host.drops)
	}
	{
		host: Host_Handle(Index_Buffer)
		vtable := Index_Buffer_VTable {
			destroy = proc(h: ^Index_Buffer) {(^Host_Handle(Index_Buffer))(h).drops += 1},
		}
		host.handle.vtable = &vtable
		expect_one_destroy(t, &host.handle, index_buffer_destroy, &host.drops)
	}
	{
		host: Host_Handle(Target)
		vtable := Target_VTable {
			destroy = proc(h: ^Target) {(^Host_Handle(Target))(h).drops += 1},
		}
		host.handle.vtable = &vtable
		expect_one_destroy(t, &host.handle, target_destroy, &host.drops)
	}
	{
		host: Host_Handle(Paint_Attributes)
		vtable := Paint_Attributes_VTable {
			destroy = proc(h: ^Paint_Attributes) {(^Host_Handle(Paint_Attributes))(h).drops += 1},
		}
		host.handle.vtable = &vtable
		expect_one_destroy(t, &host.handle, paint_attributes_destroy, &host.drops)
	}
	{
		host: Host_Handle(Mesh)
		vtable := Mesh_VTable {
			destroy = proc(h: ^Mesh) {(^Host_Handle(Mesh))(h).drops += 1},
		}
		host.handle.vtable = &vtable
		expect_one_destroy(t, &host.handle, mesh_destroy, &host.drops)
	}
	{
		host: Host_Handle(Ground_Heights)
		vtable := Ground_Heights_VTable {
			destroy = proc(h: ^Ground_Heights) {(^Host_Handle(Ground_Heights))(h).drops += 1},
		}
		host.handle.vtable = &vtable
		expect_one_destroy(t, &host.handle, ground_heights_destroy, &host.drops)
	}
	{
		host: Host_Handle(Loaded_Resource)
		vtable := Loaded_Resource_VTable {
			destroy = proc(h: ^Loaded_Resource) {(^Host_Handle(Loaded_Resource))(h).drops += 1},
		}
		host.handle.vtable = &vtable
		expect_one_destroy(t, &host.handle, loaded_resource_destroy, &host.drops)
	}
}

// A counted host handle behind the interface `H`, whose drop counts in `drops`.
Shared_Host_Handle :: struct($H: typeid) {
	using arc: support.Arc,
	handle:    H,
	id:        u64,
	drops:     ^int, // Borrowed: valid until the test ends.
}

shared_host_handle_create :: proc($H: typeid, vtable: $V, id: u64, drops: ^int) -> ^H {
	Host :: Shared_Host_Handle(H)
	destroy :: proc(self: ^Host) {self.drops^ += 1}
	host := support.arc_create(Host{id = id, drops = drops}, destroy)
	host.handle = {
		owner  = &host.arc,
		vtable = vtable,
	}
	return &host.handle
}

@(test)
port__layer__textures_share_a_host_handle_until_the_last_drops :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops: int
	vtable := Texture_VTable {
		id = proc(h: ^Texture) -> u64 {
			return container_of(h, Shared_Host_Handle(Texture), "handle").id
		},
	}
	a := shared_host_handle_create(Texture, &vtable, 7, &drops)
	same := shared_host_handle_create(Texture, &vtable, 7, &drops)
	other := shared_host_handle_create(Texture, &vtable, 8, &drops)
	clone := texture_clone(a)
	testing.expect(t, clone == a)
	testing.expect_value(t, texture_id(clone), 7)
	testing.expect(t, texture_equal(a, same))
	testing.expect(t, !texture_equal(a, other))
	texture_destroy(a)
	testing.expect_value(t, drops, 0)
	texture_destroy(clone)
	testing.expect_value(t, drops, 1)
	texture_destroy(same)
	texture_destroy(other)
	texture_destroy(nil)
	testing.expect_value(t, drops, 3)
}

@(test)
port__layer__weak_resources_share_a_host_handle_until_the_last_drops :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops: int
	vtable := Weak_Resource_Handle_VTable {
		is_alive = proc(h: ^Weak_Resource_Handle) -> bool {
			return container_of(h, Shared_Host_Handle(Weak_Resource_Handle), "handle").id == 1
		},
	}
	weak := Weak_Resource {
		id     = 5,
		handle = shared_host_handle_create(Weak_Resource_Handle, &vtable, 1, &drops),
	}
	clone := weak_resource_clone(&weak)
	testing.expect_value(t, clone.id, 5)
	weak_resource_destroy(&weak)
	weak_resource_destroy(&weak)
	testing.expect_value(t, drops, 0)
	testing.expect(t, weak_resource_is_alive(&clone))
	weak_resource_destroy(&clone)
	testing.expect_value(t, drops, 1)
}

@(test)
port__layer__after_gpu_hands_its_callbacks_to_the_host :: proc(t: ^testing.T) {
	testkit.begin(t)
	Counts :: struct {
		runs, releases: int,
	}
	callback :: proc(counts: ^Counts) -> support.Task(Gpu_End) {
		return support.task_make(
			counts,
			proc(counts: ^^Counts, end: Gpu_End) {counts^.runs += 1},
			proc(counts: ^^Counts) {counts^.releases += 1},
		)
	}
	drops: int
	counts: Counts
	vtable := After_Gpu_VTable {
		// The host with id 1 runs a callback, another refuses it.
		push = proc(h: ^After_Gpu, callback: support.Task(Gpu_End)) -> Error {
			task := callback
			if container_of(h, Shared_Host_Handle(After_Gpu), "handle").id != 1 {
				support.task_discard(&task)
				return error_invalid_state("no queue")
			}
			support.task_run(&task, max(Gpu_End))
			return nil
		},
	}
	runs := shared_host_handle_create(After_Gpu, &vtable, 1, &drops)
	clone := after_gpu_clone(runs)
	after_gpu_destroy(runs)
	testing.expect_value(t, drops, 0)
	testing.expect(t, after_gpu_push(clone, callback(&counts)) == nil)
	testing.expect_value(t, counts, Counts{1, 1})
	after_gpu_destroy(clone)
	after_gpu_destroy(nil)
	testing.expect_value(t, drops, 1)

	refuses := shared_host_handle_create(After_Gpu, &vtable, 2, &drops)
	defer after_gpu_destroy(refuses)
	testing.expect(t, error_equal(after_gpu_push(refuses, callback(&counts)), error_invalid_state("no queue")))
	testing.expect_value(t, counts, Counts{1, 2})
}

@(test)
port__layer__constant_expressions_need_no_host :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A nil context: a call to the host would crash.
	cx: ^Evaluate_Cx
	number := compiled_expr_constant(f32(2.5))
	color := compiled_expr_constant(COLOR_WHITE)
	vector := compiled_expr_constant([2]f32{1.0, 2.0})
	testing.expect_value(t, evaluate_cx_eval_expr_f32(cx, &number, 0.0), 2.5)
	testing.expect_value(t, evaluate_cx_eval_expr_color(cx, &color, COLOR_NONE), COLOR_WHITE)
	testing.expect_value(t, evaluate_cx_eval_expr_vec2(cx, &vector, {}), [2]f32{1.0, 2.0})
}

@(test)
port__layer__prepare_visits_the_tiles_it_has :: proc(t: ^testing.T) {
	testkit.begin(t)
	Host :: struct {
		backend: Prepare_Cx_Read_Backend,
		tiles:   [5]Tile,
	}
	host: Host
	vtable := Prepare_Cx_Read_Backend_VTable {
		tile_count = proc(b: ^Prepare_Cx_Read_Backend) -> int {return 5},
		tile = proc(b: ^Prepare_Cx_Read_Backend, index: int) -> ^Tile {
			if index == 0 || index == 2 || index == 4 {
				return nil
			}
			return &container_of(b, Host, "backend").tiles[index]
		},
	}
	host.backend.vtable = &vtable
	cx := Prepare_Cx(int) {
		ro = &host.backend,
	}
	it := prepare_cx_tiles(&cx)
	for index in ([?]int{1, 3}) {
		tile, ok := prepare_cx_tiles_next(&it)
		testing.expect(t, ok)
		testing.expect(t, tile == &host.tiles[index])
	}
	_, ok := prepare_cx_tiles_next(&it)
	testing.expect(t, !ok)
	_, ok = prepare_cx_tiles_next(&it)
	testing.expect(t, !ok)
}

@(test)
port__layer__prepare_lends_tile_resources_of_its_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	Host :: struct {
		backend: Prepare_Cx_Backend,
		value:   i32,
	}
	host: Host
	lend :: proc(b: ^Prepare_Cx_Backend, tile_id: Tile_Id) -> (tile_resources: any, err: Error) {
		switch tile_id.canonical_z {
		case 0:
			return any{&container_of(b, Host, "backend").value, typeid_of(i32)}, nil
		case 1:
			return {}, nil
		}
		return {}, error_not_found("no tile")
	}
	vtable := Prepare_Cx_Backend_VTable {
		tile_resources = lend,
		tile_resources_and_allocator = proc(
			b: ^Prepare_Cx_Backend,
			tile_id: Tile_Id,
		) -> (
			tile_resources: any,
			resources: ^Resources,
			err: Error,
		) {
			tile_resources = lend(b, tile_id) or_return
			return tile_resources, (^Resources)(b), nil
		},
	}
	host.backend.vtable = &vtable
	cx := Prepare_Cx(i32) {
		rw = &host.backend,
	}
	other := Prepare_Cx(u32) {
		rw = &host.backend,
	}
	Case :: struct {
		z:       u32,
		value:   ^i32,
		message: string,
	}
	cases := [?]Case{{0, &host.value, ""}, {1, nil, ""}, {2, nil, "no tile"}}
	for c_ in cases {
		tile_id := tile_id_from_canonical(c_.z, 0, 0)
		value, err := prepare_cx_tile_resources(&cx, tile_id)
		testing.expect(t, value == c_.value)
		testing.expect_value(t, "" if err == nil else err.message, c_.message)
		res: ^Resources
		value, res, err = prepare_cx_tile_resources_and_allocator(&cx, tile_id)
		testing.expect(t, value == c_.value)
		testing.expect_value(t, "" if err == nil else err.message, c_.message)
		testing.expect_value(t, res != nil, err == nil)
		of_another_type, _ := prepare_cx_tile_resources(&other, tile_id)
		testing.expect(t, of_another_type == nil)
	}
}

@(test)
port__layer__frames_give_their_shapes_and_shadow :: proc(t: ^testing.T) {
	testkit.begin(t)
	Host :: struct {
		backend: Frame,
		shadows: bool,
	}
	host: Host
	vtable := Frame_VTable {
		shadow_frame = proc(b: ^Frame) -> (params: Shadow_Params, receiver: Shadow_Frame_Receiver, ok: bool) {
			if !container_of(b, Host, "backend").shadows {
				return {}, {}, false
			}
			return {intensity = 0.5}, {flat_z = {1.0, 2.0, 3.0, 4.0}}, true
		},
		collision_shape_count = proc(b: ^Frame) -> int {return 3},
		collision_shape = proc(b: ^Frame, index: int) -> (shape: Collision_Shape, ok: bool) {
			if index == 1 {
				return {}, false
			}
			return Collision_Shape{kind = Collision_Shape_Kind_Circle{radius = f32(index)}, placed = true}, true
		},
	}
	host.backend.vtable = &vtable
	frame := &host.backend
	expected := [?]Collision_Shape {
		{Collision_Shape_Kind_Circle{radius = 0.0}, true},
		{},
		{Collision_Shape_Kind_Circle{radius = 2.0}, true},
	}
	it := frame_collision_shapes(frame)
	for shape in expected {
		got, ok := frame_collision_shapes_next(&it)
		testing.expect(t, ok)
		testing.expect_value(t, got, shape)
	}
	_, more := frame_collision_shapes_next(&it)
	testing.expect(t, !more)

	_, ok := frame_shadow(frame)
	testing.expect(t, !ok)
	host.shadows = true
	shadow, shadowed := frame_shadow(frame)
	testing.expect(t, shadowed)
	testing.expect(t, shadow.frame == frame)
	testing.expect_value(t, shadow.params, Shadow_Params{intensity = 0.5})
	testing.expect_value(t, shadow.frame_receiver.flat_z, [4]f32{1.0, 2.0, 3.0, 4.0})
}

// Every proc of the package that only calls the host: it calls its slot with its
// own arguments, in order, and gives back what the slot returned. Each argument
// has a value of its own, so that two of one type can't be swapped unseen.

// The slots return this one's bytes.
@(rodata)
seven := [1]u8{7}

// What a slot that can fail returns.
failed :: proc() -> Error {
	return error_native("failed")
}

// Writes a value as the tests below spell it: `_` for a struct, a union, a slice
// or a view of the host's that they don't look into.
write_value :: proc(b: ^strings.Builder, value: any) {
	switch v in value {
	case Error:
		strings.write_string(b, "ok" if v == nil else v.message)
	case Tile_Id:
		fmt.sbprintf(b, "tile %d", v.canonical_z)
	case [2]f32:
		fmt.sbprintf(b, "vec %v", v.x)
	case Lat_Lng:
		fmt.sbprintf(b, "at %v", v.latitude)
	case Color:
		fmt.sbprintf(b, "color %v", v.r)
	case [2]i16:
		fmt.sbprintf(b, "point %d", v.x)
	case []u8:
		fmt.sbprintf(b, "bytes %v", v)
	case ^Evaluated_Layer, ^View, ^Draw_Group, ^Frame:
		strings.write_string(b, "_")
	case:
		#partial switch info in reflect.type_info_base(type_info_of(value.id)).variant {
		case ^runtime.Type_Info_Integer,
		     ^runtime.Type_Info_Float,
		     ^runtime.Type_Info_Boolean,
		     ^runtime.Type_Info_String,
		     ^runtime.Type_Info_Enum:
			fmt.sbprint(b, value)
		case ^runtime.Type_Info_Bit_Set:
			// Each set has 32 bits.
			fmt.sbprint(b, (^u32)(value.data)^)
		case ^runtime.Type_Info_Pointer:
			strings.write_string(b, "nil" if (^rawptr)(value.data)^ == nil else "ptr")
		case ^runtime.Type_Info_Union:
			if len(info.variants) > 1 {
				strings.write_string(b, "_")
			} else if inner := reflect.get_union_variant(value); inner == nil {
				strings.write_string(b, "nil")
			} else {
				write_value(b, inner)
			}
		case:
			strings.write_string(b, "_")
		}
	}
}

write_values :: proc(b: ^strings.Builder, values: []any) {
	for value, i in values {
		if i > 0 {
			strings.write_string(b, ", ")
		}
		write_value(b, value)
	}
}

// Notes a call of `slot` in the test's `strings.Builder`, `context.user_ptr`.
note :: proc(slot: string, args: ..any) {
	b := (^strings.Builder)(context.user_ptr)
	strings.write_string(b, slot)
	strings.write_byte(b, '(')
	write_values(b, args)
	strings.write_byte(b, ')')
}

// What a slot returns: `result`, noting its call.
give :: proc(result: $T, slot: string, args: ..any) -> T {
	note(slot, ..args)
	return result
}

// Checks what the last call noted and returned, `slot(args..) = results..`.
expect_call :: proc(t: ^testing.T, expected: string, results: ..any, loc := #caller_location) {
	b := (^strings.Builder)(context.user_ptr)
	if len(results) > 0 {
		strings.write_string(b, " = ")
		write_values(b, results)
	}
	testing.expect_value(t, strings.to_string(b^), expected, loc = loc)
	strings.builder_reset(b)
}

@(test)
port__calls__expr_compile_cx_calls_the_slot_of_each_method :: proc(t: ^testing.T) {
	testkit.begin(t)
	notes := strings.builder_make(context.temp_allocator)
	context.user_ptr = &notes
	host_vtable := Expr_Compile_Cx_VTable {
		compile_f32 = proc(_: ^Expr_Compile_Cx, json_: string) -> (Compiled_Expr(f32), Error) {
			return give(Compiled_Expr(f32){}, "compile_f32", json_), failed()
		},
		compile_color = proc(_: ^Expr_Compile_Cx, json_: string) -> (Compiled_Expr(Color), Error) {
			return give(Compiled_Expr(Color){}, "compile_color", json_), failed()
		},
		compile_vec2 = proc(_: ^Expr_Compile_Cx, json_: string) -> (Compiled_Expr([2]f32), Error) {
			return give(Compiled_Expr([2]f32){}, "compile_vec2", json_), failed()
		},
	}
	host := Expr_Compile_Cx {
		vtable = &host_vtable,
	}
	expr_compile_cx_ := &host

	expect_call(t, "compile_f32(s1) = _, failed", expr_compile_cx_compile_f32(expr_compile_cx_, "s1"))
	expect_call(t, "compile_color(s1) = _, failed", expr_compile_cx_compile_color(expr_compile_cx_, "s1"))
	expect_call(t, "compile_vec2(s1) = _, failed", expr_compile_cx_compile_vec2(expr_compile_cx_, "s1"))
}

@(test)
port__calls__style_view_calls_the_slot_of_each_method :: proc(t: ^testing.T) {
	testkit.begin(t)
	notes := strings.builder_make(context.temp_allocator)
	context.user_ptr = &notes
	host_vtable := Style_View_VTable {
		root_member_any = proc(_: ^Style_View, name: string) -> any {
			return give(any{}, "root_member_any", name)
		},
		layer_count = proc(_: ^Style_View) -> int {return give(int(7), "layer_count")},
		layer_id = proc(_: ^Style_View, index: int) -> (id: string, ok: bool) {
			return give(Maybe(string)("seven"), "layer_id", index).?
		},
		layer_type = proc(_: ^Style_View, index: int) -> (layer_type: string, ok: bool) {
			return give(Maybe(string)("seven"), "layer_type", index).?
		},
		layer_source = proc(_: ^Style_View, index: int) -> (source: string, ok: bool) {
			return give(Maybe(string)("seven"), "layer_source", index).?
		},
		layer_source_layer = proc(_: ^Style_View, index: int) -> (source_layer: string, ok: bool) {
			return give(Maybe(string)("seven"), "layer_source_layer", index).?
		},
		layer_visible = proc(_: ^Style_View, index: int) -> bool {
			return give(true, "layer_visible", index)
		},
		layer_zoom_range = proc(_: ^Style_View, index: int) -> (f32, f32, bool) {
			return give(f32(7.5), "layer_zoom_range", index), 7.5, true
		},
		layer_member_any = proc(_: ^Style_View, index: int, name: string) -> any {
			return give(any{}, "layer_member_any", index, name)
		},
	}
	host := Style_View {
		vtable = &host_vtable,
	}
	style_view_ := &host

	expect_call(t, "root_member_any(s2) = nil", style_view_root_member(style_view_, i32, "s2"))
	expect_call(t, "layer_count() = 7", style_view_layer_count(style_view_))
	expect_call(t, "layer_id(1) = seven", testkit.maybe(style_view_layer_id(style_view_, 1)))
	expect_call(t, "layer_type(1) = seven", testkit.maybe(style_view_layer_type(style_view_, 1)))
	expect_call(t, "layer_source(1) = seven", testkit.maybe(style_view_layer_source(style_view_, 1)))
	expect_call(t, "layer_source_layer(1) = seven", testkit.maybe(style_view_layer_source_layer(style_view_, 1)))
	expect_call(t, "layer_visible(1) = true", style_view_layer_visible(style_view_, 1))
	expect_call(t, "layer_zoom_range(1) = 7.5, 7.5, true", style_view_layer_zoom_range(style_view_, 1))
	expect_call(t, "layer_member_any(2, s3) = nil", style_view_layer_member(style_view_, i32, 2, "s3"))
}

@(test)
port__calls__transform_plan_calls_the_slot_of_each_method :: proc(t: ^testing.T) {
	testkit.begin(t)
	notes := strings.builder_make(context.temp_allocator)
	context.user_ptr = &notes
	host_vtable := Transform_Plan_VTable {
		attach = proc(
			_: ^Transform_Plan,
			target_layer: string,
			aux: Transform_Aux,
			config: []u8,
			empty_aux: Empty_Aux,
		) -> Error {
			return give(failed(), "attach", target_layer, aux, config, empty_aux)
		},
	}
	host := Transform_Plan {
		vtable = &host_vtable,
	}
	transform_plan_ := &host

	expect_call(
		t,
		"attach(s1, _, bytes [3], Run) = failed",
		transform_plan_attach(transform_plan_, "s1", "layer", {3}, .Run),
	)
}

@(test)
port__calls__feature_transform_cx_calls_the_slot_of_each_method :: proc(t: ^testing.T) {
	testkit.begin(t)
	notes := strings.builder_make(context.temp_allocator)
	context.user_ptr = &notes
	host_vtable := Feature_Transform_Cx_VTable {
		tile_id = proc(_: ^Feature_Transform_Cx) -> Tile_Id {
			return give(Tile_Id{canonical_z = 7}, "tile_id")
		},
		zoom = proc(_: ^Feature_Transform_Cx) -> f64 {return give(f64(7.5), "zoom")},
		config = proc(_: ^Feature_Transform_Cx) -> []u8 {return give(seven[:], "config")},
		feature_count = proc(_: ^Feature_Transform_Cx) -> int {return give(int(7), "feature_count")},
		load_feature = proc(
			_: ^Feature_Transform_Cx,
			index: int,
			_: runtime.Allocator,
		) -> (
			Transform_Feature_Info,
			Error,
		) {
			return give(Transform_Feature_Info{}, "load_feature", index), failed()
		},
		feature_ring = proc(_: ^Feature_Transform_Cx, ring_index: int) -> ([][2]i16, bool) {
			return give(([][2]i16)(nil), "feature_ring", ring_index), true
		},
		aux_feature_count = proc(_: ^Feature_Transform_Cx) -> int {
			return give(int(7), "aux_feature_count")
		},
		load_aux_feature = proc(
			_: ^Feature_Transform_Cx,
			index: int,
			_: runtime.Allocator,
		) -> (
			Transform_Feature_Info,
			Error,
		) {
			return give(Transform_Feature_Info{}, "load_aux_feature", index), failed()
		},
		aux_feature_ring = proc(_: ^Feature_Transform_Cx, ring_index: int) -> ([][2]i16, bool) {
			return give(([][2]i16)(nil), "aux_feature_ring", ring_index), true
		},
	}
	host := Feature_Transform_Cx {
		vtable = &host_vtable,
	}
	feature_transform_cx_ := &host

	expect_call(t, "tile_id() = tile 7", feature_transform_cx_tile_id(feature_transform_cx_))
	expect_call(t, "zoom() = 7.5", feature_transform_cx_zoom(feature_transform_cx_))
	expect_call(t, "config() = bytes [7]", feature_transform_cx_config(feature_transform_cx_))
	expect_call(t, "feature_count() = 7", feature_transform_cx_feature_count(feature_transform_cx_))
	expect_call(t, "load_feature(1) = _, failed", feature_transform_cx_load_feature(feature_transform_cx_, 1))
	expect_call(t, "feature_ring(1) = _, true", feature_transform_cx_feature_ring(feature_transform_cx_, 1))
	expect_call(t, "aux_feature_count() = 7", feature_transform_cx_aux_feature_count(feature_transform_cx_))
	expect_call(t, "load_aux_feature(1) = _, failed", feature_transform_cx_load_aux_feature(feature_transform_cx_, 1))
	expect_call(t, "aux_feature_ring(1) = _, true", feature_transform_cx_aux_feature_ring(feature_transform_cx_, 1))
}

@(test)
port__calls__feature_transform_builder_calls_the_slot_of_each_method :: proc(t: ^testing.T) {
	testkit.begin(t)
	notes := strings.builder_make(context.temp_allocator)
	context.user_ptr = &notes
	host_vtable := Feature_Transform_Builder_VTable {
		drop_feature = proc(_: ^Feature_Transform_Builder, index: int) -> Error {
			return give(failed(), "drop_feature", index)
		},
		replace_geometry = proc(
			_: ^Feature_Transform_Builder,
			index: int,
			feature_type: Feature_Type,
			rings: [][][2]i16,
		) -> Error {
			return give(failed(), "replace_geometry", index, feature_type, rings)
		},
	}
	host := Feature_Transform_Builder {
		vtable = &host_vtable,
	}
	feature_transform_builder_ := &host

	expect_call(t, "drop_feature(1) = failed", feature_transform_builder_drop_feature(feature_transform_builder_, 1))
	expect_call(
		t,
		"replace_geometry(1, Polygon, _) = failed",
		feature_transform_builder_replace_geometry(feature_transform_builder_, 1, .Polygon, nil),
	)
}

@(test)
port__calls__host_calls_the_slot_of_each_method :: proc(t: ^testing.T) {
	testkit.begin(t)
	notes := strings.builder_make(context.temp_allocator)
	context.user_ptr = &notes
	host_vtable := Host_VTable {
		create_program = proc(_: ^Host, desc: ^Program_Desc) -> (^Program, Error) {
			return give((^Program)(nil), "create_program", desc), failed()
		},
	}
	host := Host {
		vtable = &host_vtable,
	}
	program_desc_: Program_Desc

	expect_call(t, "create_program(ptr) = nil, failed", host_create_program(&host, &program_desc_))
}

@(test)
port__calls__resources_calls_the_slot_of_each_method :: proc(t: ^testing.T) {
	testkit.begin(t)
	notes := strings.builder_make(context.temp_allocator)
	context.user_ptr = &notes
	target_host_vtable := Target_VTable {
		texture = proc(_: ^Target) -> ^Texture {return give((^Texture)(nil), "texture")},
	}
	target_host := Target {
		vtable = &target_host_vtable,
	}
	resources_host_vtable := Resources_VTable {
		target_set_size = proc(_: ^Resources, target: ^Target, width: u32, height: u32) -> Error {
			return give(failed(), "target_set_size", target, width, height)
		},
		target_holds = proc(_: ^Resources, target: ^Target) -> bool {
			return give(true, "target_holds", target)
		},
		mesh_set_texture = proc(_: ^Resources, mesh: ^Mesh, slot: Texture_Slot, texture: ^Texture) -> Error {
			return give(failed(), "mesh_set_texture", mesh, slot, texture)
		},
		mesh_set_sampler = proc(_: ^Resources, mesh: ^Mesh, slot: Texture_Slot, sampler: Sampler_State) -> Error {
			return give(failed(), "mesh_set_sampler", mesh, slot, sampler)
		},
		mesh_set_paint = proc(_: ^Resources, mesh: ^Mesh, paint: ^Paint_Attributes) -> Error {
			return give(failed(), "mesh_set_paint", mesh, paint)
		},
		mesh_bind_vertices = proc(_: ^Resources, mesh: ^Mesh, binding: ^Vertex_Binding) -> Error {
			return give(failed(), "mesh_bind_vertices", mesh, binding)
		},
		apply_ground_heights = proc(
			_: ^Resources,
			heights: ^Ground_Heights,
			mesh: ^Mesh,
			frame: ^Frame,
			tile_id: Tile_Id,
			attribute_name: string,
			centers: [][2]i16,
		) -> Error {
			return give(failed(), "apply_ground_heights", heights, mesh, frame, tile_id, attribute_name, centers)
		},
		create_program = proc(_: ^Resources, desc: ^Program_Desc) -> (^Program, Error) {
			return give((^Program)(nil), "create_program", desc), failed()
		},
		create_ground_heights = proc(_: ^Resources) -> (^Ground_Heights, Error) {
			return give((^Ground_Heights)(nil), "create_ground_heights"), failed()
		},
		create_vertices = proc(
			_: ^Resources,
			bytes_: []u8,
			vertex_count: int,
			stride: u32,
		) -> (
			^Vertex_Buffer,
			Error,
		) {
			return give((^Vertex_Buffer)(nil), "create_vertices", bytes_, vertex_count, stride), failed()
		},
		create_dynamic_vertices = proc(
			_: ^Resources,
			bytes_: []u8,
			vertex_count: int,
			stride: u32,
		) -> (
			^Vertex_Buffer,
			Error,
		) {
			return give((^Vertex_Buffer)(nil), "create_dynamic_vertices", bytes_, vertex_count, stride), failed()
		},
		update_vertices = proc(_: ^Resources, buffer: ^Vertex_Buffer, bytes_: []u8) -> bool {
			return give(true, "update_vertices", buffer, bytes_)
		},
		create_indexes = proc(_: ^Resources, indexes: []u16) -> (^Index_Buffer, Error) {
			return give((^Index_Buffer)(nil), "create_indexes", indexes), failed()
		},
		quad_indexes = proc(_: ^Resources) -> (^Index_Buffer, Error) {
			return give((^Index_Buffer)(nil), "quad_indexes"), failed()
		},
		create_texture = proc(_: ^Resources, format: Texture_Format, sampler: Sampler_State) -> (^Texture, Error) {
			return give((^Texture)(nil), "create_texture", format, sampler), failed()
		},
		write_texture = proc(_: ^Resources, texture: ^Texture, data: []u8, width: u32, height: u32) -> Error {
			return give(failed(), "write_texture", texture, data, width, height)
		},
		write_texture_region = proc(
			_: ^Resources,
			texture: ^Texture,
			data: []u8,
			x: u32,
			y: u32,
			width: u32,
			height: u32,
		) -> Error {
			return give(failed(), "write_texture_region", texture, data, x, y, width, height)
		},
		create_target = proc(
			_: ^Resources,
			width: u32,
			height: u32,
			channel_type: Texture_Channel_Type,
			clear_color: Color,
		) -> (
			^Target,
			Error,
		) {
			return give((^Target)(nil), "create_target", width, height, channel_type, clear_color), failed()
		},
		create_mesh = proc(_: ^Resources, desc: ^Mesh_Desc) -> (^Mesh, Error) {
			return give((^Mesh)(nil), "create_mesh", desc), failed()
		},
	}
	resources_host := Resources {
		vtable = &resources_host_vtable,
	}
	mesh_host_vtable := Mesh_VTable {
		seq = proc(_: ^Mesh) -> i64 {return give(i64(7), "seq")},
	}
	mesh_host := Mesh {
		vtable = &mesh_host_vtable,
	}
	target_ := &target_host
	mesh_ := &mesh_host
	ground_heights_ := Ground_Heights{}
	resources_ := &resources_host
	texture_: Texture
	paint_attributes_: Paint_Attributes
	vertex_binding_: Vertex_Binding
	program_desc_: Program_Desc
	vertex_buffer_: Vertex_Buffer
	mesh_desc_: Mesh_Desc

	expect_call(t, "texture() = nil", target_texture(target_))
	expect_call(t, "target_set_size(ptr, 2, 3) = failed", target_set_size(target_, resources_, 2, 3))
	expect_call(t, "target_holds(ptr) = true", target_holds(target_, resources_))
	expect_call(t, "seq() = 7", mesh_seq(mesh_))
	expect_call(t, "mesh_set_texture(ptr, 2, ptr) = failed", mesh_set_texture(mesh_, resources_, 2, &texture_))
	expect_call(t, "mesh_set_sampler(ptr, 2, _) = failed", mesh_set_sampler(mesh_, resources_, 2, {}))
	expect_call(t, "mesh_set_paint(ptr, ptr) = failed", mesh_set_paint(mesh_, resources_, &paint_attributes_))
	expect_call(t, "mesh_bind_vertices(ptr, ptr) = failed", mesh_bind_vertices(mesh_, resources_, &vertex_binding_))
	expect_call(
		t,
		"apply_ground_heights(ptr, ptr, _, tile 4, s5, _) = failed",
		ground_heights_apply(&ground_heights_, mesh_, resources_, {}, {canonical_z = 4}, "s5", nil),
	)
	expect_call(t, "create_program(ptr) = nil, failed", resources_create_program(resources_, &program_desc_))
	expect_call(t, "create_ground_heights() = nil, failed", resources_create_ground_heights(resources_))
	expect_call(t, "create_vertices(bytes [1], 2, 3) = nil, failed", resources_create_vertices(resources_, {1}, 2, 3))
	expect_call(
		t,
		"create_dynamic_vertices(bytes [1], 2, 3) = nil, failed",
		resources_create_dynamic_vertices(resources_, {1}, 2, 3),
	)
	expect_call(
		t,
		"update_vertices(ptr, bytes [2]) = true",
		resources_update_vertices(resources_, &vertex_buffer_, {2}),
	)
	expect_call(t, "create_indexes(_) = nil, failed", resources_create_indexes(resources_, nil))
	expect_call(t, "quad_indexes() = nil, failed", resources_quad_indexes(resources_))
	expect_call(t, "create_texture(R32_Float, _) = nil, failed", resources_create_texture(resources_, .R32_Float, {}))
	expect_call(
		t,
		"write_texture(ptr, bytes [2], 3, 4) = failed",
		resources_write_texture(resources_, &texture_, {2}, 3, 4),
	)
	expect_call(
		t,
		"write_texture_region(ptr, bytes [2], 3, 4, 5, 6) = failed",
		resources_write_texture_region(resources_, &texture_, {2}, 3, 4, 5, 6),
	)
	expect_call(
		t,
		"create_target(1, 2, Float, color 4) = nil, failed",
		resources_create_target(resources_, 1, 2, .Float, {4, 0, 0, 0}),
	)
	expect_call(t, "create_mesh(ptr) = nil, failed", resources_create_mesh(resources_, &mesh_desc_))
}

@(test)
port__calls__evaluated_layer_calls_the_slot_of_each_method :: proc(t: ^testing.T) {
	testkit.begin(t)
	notes := strings.builder_make(context.temp_allocator)
	context.user_ptr = &notes
	host_vtable := Evaluated_Layer_VTable {
		id = proc(_: ^Evaluated_Layer) -> string {return give(string("seven"), "id")},
		paint_is_constant = proc(_: ^Evaluated_Layer, slot: u32) -> bool {
			return give(true, "paint_is_constant", slot)
		},
		paint_f32 = proc(_: ^Evaluated_Layer, slot: u32) -> (f32, Error) {
			return give(f32(7.5), "paint_f32", slot), failed()
		},
		paint_f32_constant_or = proc(_: ^Evaluated_Layer, slot: u32, fallback: f32) -> (f32, Error) {
			return give(f32(7.5), "paint_f32_constant_or", slot, fallback), failed()
		},
		paint_bool = proc(_: ^Evaluated_Layer, slot: u32) -> (bool, Error) {
			return give(true, "paint_bool", slot), failed()
		},
		paint_color = proc(_: ^Evaluated_Layer, slot: u32) -> (Color, Error) {
			return give(Color{7, 0, 0, 0}, "paint_color", slot), failed()
		},
		paint_color_constant_or = proc(_: ^Evaluated_Layer, slot: u32, fallback: Color) -> (Color, Error) {
			return give(Color{7, 0, 0, 0}, "paint_color_constant_or", slot, fallback), failed()
		},
		paint_vec2 = proc(_: ^Evaluated_Layer, slot: u32) -> ([2]f32, Error) {
			return give([2]f32{7, 0}, "paint_vec2", slot), failed()
		},
		paint_lat_lng = proc(_: ^Evaluated_Layer, slot: u32) -> (Lat_Lng, Error) {
			return give(Lat_Lng{7, 0}, "paint_lat_lng", slot), failed()
		},
		paint_rotation_degrees = proc(_: ^Evaluated_Layer, slot: u32) -> (f32, Error) {
			return give(f32(7.5), "paint_rotation_degrees", slot), failed()
		},
		paint_str = proc(_: ^Evaluated_Layer, slot: u32) -> (string, Error) {
			return give(string("seven"), "paint_str", slot), failed()
		},
		paint_enum = proc(_: ^Evaluated_Layer, slot: u32) -> (u32, Error) {
			return give(u32(7), "paint_enum", slot), failed()
		},
		member_any = proc(_: ^Evaluated_Layer, name: string) -> any {
			return give(any{}, "member_any", name)
		},
		paint_map_keys = proc(_: ^Evaluated_Layer, slot: u32, _: runtime.Allocator) -> ([]string, Error) {
			return give([]string{}, "paint_map_keys", slot), failed()
		},
		paint_map_is_constant = proc(_: ^Evaluated_Layer, slot: u32, key: string) -> bool {
			return give(true, "paint_map_is_constant", slot, key)
		},
		paint_map_f32 = proc(_: ^Evaluated_Layer, slot: u32, key: string) -> (Maybe(f32), Error) {
			return give(Maybe(f32)(f32(7.5)), "paint_map_f32", slot, key), failed()
		},
		paint_map_bool = proc(_: ^Evaluated_Layer, slot: u32, key: string) -> (Maybe(bool), Error) {
			return give(Maybe(bool)(true), "paint_map_bool", slot, key), failed()
		},
		paint_map_color = proc(_: ^Evaluated_Layer, slot: u32, key: string) -> (Maybe(Color), Error) {
			return give(Maybe(Color)(Color{7, 0, 0, 0}), "paint_map_color", slot, key), failed()
		},
		paint_map_vec2 = proc(_: ^Evaluated_Layer, slot: u32, key: string) -> (Maybe([2]f32), Error) {
			return give(Maybe([2]f32)([2]f32{7, 0}), "paint_map_vec2", slot, key), failed()
		},
		paint_map_lat_lng = proc(_: ^Evaluated_Layer, slot: u32, key: string) -> (Maybe(Lat_Lng), Error) {
			return give(Maybe(Lat_Lng)(Lat_Lng{7, 0}), "paint_map_lat_lng", slot, key), failed()
		},
		paint_map_rotation_degrees = proc(_: ^Evaluated_Layer, slot: u32, key: string) -> (Maybe(f32), Error) {
			return give(Maybe(f32)(f32(7.5)), "paint_map_rotation_degrees", slot, key), failed()
		},
		paint_map_string = proc(
			_: ^Evaluated_Layer,
			slot: u32,
			key: string,
			_: runtime.Allocator,
		) -> (
			Maybe(string),
			Error,
		) {
			return give(Maybe(string)("seven"), "paint_map_string", slot, key), failed()
		},
		paint_map_enum = proc(_: ^Evaluated_Layer, slot: u32, key: string) -> (Maybe(u32), Error) {
			return give(Maybe(u32)(u32(7)), "paint_map_enum", slot, key), failed()
		},
	}
	host := Evaluated_Layer {
		vtable = &host_vtable,
	}
	evaluated_layer_ := &host
	paint_map_ := evaluated_layer_paint_map(evaluated_layer_, 9)

	expect_call(t, "id() = seven", evaluated_layer_id(evaluated_layer_))
	expect_call(t, "paint_is_constant(1) = true", evaluated_layer_paint_is_constant(evaluated_layer_, 1))
	expect_call(t, "paint_f32(1) = 7.5, failed", evaluated_layer_paint_f32(evaluated_layer_, 1))
	expect_call(
		t,
		"paint_f32_constant_or(1, 2.5) = 7.5, failed",
		evaluated_layer_paint_f32_constant_or(evaluated_layer_, 1, 2.5),
	)
	expect_call(t, "paint_bool(1) = true, failed", evaluated_layer_paint_bool(evaluated_layer_, 1))
	expect_call(t, "paint_color(1) = color 7, failed", evaluated_layer_paint_color(evaluated_layer_, 1))
	expect_call(
		t,
		"paint_color_constant_or(1, color 2) = color 7, failed",
		evaluated_layer_paint_color_constant_or(evaluated_layer_, 1, {2, 0, 0, 0}),
	)
	expect_call(t, "paint_vec2(1) = vec 7, failed", evaluated_layer_paint_vec2(evaluated_layer_, 1))
	expect_call(t, "paint_lat_lng(1) = at 7, failed", evaluated_layer_paint_lat_lng(evaluated_layer_, 1))
	expect_call(
		t,
		"paint_rotation_degrees(1) = 7.5, failed",
		evaluated_layer_paint_rotation_degrees(evaluated_layer_, 1),
	)
	expect_call(t, "paint_str(1) = seven, failed", evaluated_layer_paint_str(evaluated_layer_, 1))
	expect_call(t, "paint_enum(1) = 7, failed", evaluated_layer_paint_enum(evaluated_layer_, 1))
	expect_call(t, "member_any(s1) = nil", evaluated_layer_member(evaluated_layer_, "s1", i32))
	expect_call(t, "paint_map_keys(9) = _, failed", paint_map_keys(paint_map_))
	expect_call(t, "paint_map_is_constant(9, s1) = true", paint_map_is_constant(paint_map_, "s1"))
	expect_call(t, "paint_map_f32(9, s1) = 7.5, failed", paint_map_f32(paint_map_, "s1"))
	expect_call(t, "paint_map_bool(9, s1) = true, failed", paint_map_bool(paint_map_, "s1"))
	expect_call(t, "paint_map_color(9, s1) = color 7, failed", paint_map_color(paint_map_, "s1"))
	expect_call(t, "paint_map_vec2(9, s1) = vec 7, failed", paint_map_vec2(paint_map_, "s1"))
	expect_call(t, "paint_map_lat_lng(9, s1) = at 7, failed", paint_map_lat_lng(paint_map_, "s1"))
	expect_call(t, "paint_map_rotation_degrees(9, s1) = 7.5, failed", paint_map_rotation_degrees(paint_map_, "s1"))
	expect_call(t, "paint_map_string(9, s1) = seven, failed", paint_map_string(paint_map_, "s1"))
	expect_call(t, "paint_map_enum(9, s1) = 7, failed", paint_map_enum_index(paint_map_, "s1"))
}

@(test)
port__calls__evaluate_cx_calls_the_slot_of_each_method :: proc(t: ^testing.T) {
	testkit.begin(t)
	notes := strings.builder_make(context.temp_allocator)
	context.user_ptr = &notes
	host_vtable := Evaluate_Cx_VTable {
		evaluated = proc(_: ^Evaluate_Cx) -> ^Evaluated_Layer {
			return give((^Evaluated_Layer)(nil), "evaluated")
		},
		time_point_ns = proc(_: ^Evaluate_Cx) -> (time_ns: i64, ok: bool) {
			return give(Maybe(i64)(i64(7)), "time_point_ns").?
		},
	}
	host := Evaluate_Cx {
		vtable = &host_vtable,
	}
	evaluate_cx_ := &host

	expect_call(t, "evaluated() = _", evaluate_cx_evaluated(evaluate_cx_))
	expect_call(t, "time_point_ns() = 7", testkit.maybe(evaluate_cx_time_point_ns(evaluate_cx_)))
}

@(test)
port__calls__update_cx_calls_the_slot_of_each_method :: proc(t: ^testing.T) {
	testkit.begin(t)
	notes := strings.builder_make(context.temp_allocator)
	context.user_ptr = &notes
	read_vtable := Update_Cx_Read_Backend_VTable {
		evaluated = proc(_: ^Update_Cx_Read_Backend) -> ^Evaluated_Layer {
			return give((^Evaluated_Layer)(nil), "evaluated")
		},
		source_max_zoom = proc(_: ^Update_Cx_Read_Backend) -> (zoom: u8, ok: bool) {
			return give(Maybe(u8)(u8(7)), "source_max_zoom").?
		},
		tile_count = proc(_: ^Update_Cx_Read_Backend) -> int {return give(int(7), "tile_count")},
		tile = proc(_: ^Update_Cx_Read_Backend, index: int) -> ^Tile {
			return give((^Tile)(nil), "tile", index)
		},
	}
	read := Update_Cx_Read_Backend {
		vtable = &read_vtable,
	}
	mut_vtable := Update_Cx_Backend_VTable {
		pick_tiles = proc(_: ^Update_Cx_Backend, tiles: []Tile_Id) -> Error {
			return give(failed(), "pick_tiles", tiles)
		},
		set_elevation_bounds = proc(_: ^Update_Cx_Backend, min_elevation: f32, max_elevation: f32) -> Error {
			return give(failed(), "set_elevation_bounds", min_elevation, max_elevation)
		},
	}
	mut := Update_Cx_Backend {
		vtable = &mut_vtable,
	}
	update_cx_ := Update_Cx {
		ro = &read,
		rw = &mut,
	}

	expect_call(t, "evaluated() = _", update_cx_evaluated(&update_cx_))
	expect_call(t, "source_max_zoom() = 7", testkit.maybe(update_cx_source_max_zoom(&update_cx_)))
	expect_call(t, "tile_count() = 7", update_cx_tile_count(&update_cx_))
	expect_call(t, "tile(1) = nil", update_cx_tile(&update_cx_, 1))
	expect_call(t, "pick_tiles(_) = failed", update_cx_pick_tiles(&update_cx_, nil))
	expect_call(t, "set_elevation_bounds(1.5, 2.5) = failed", update_cx_set_elevation_bounds(&update_cx_, 1.5, 2.5))
}

@(test)
port__calls__loaded_resource_calls_the_slot_of_each_method :: proc(t: ^testing.T) {
	testkit.begin(t)
	notes := strings.builder_make(context.temp_allocator)
	context.user_ptr = &notes
	host_vtable := Loaded_Resource_VTable {
		id = proc(_: ^Loaded_Resource) -> Resource_Id {return give(Resource_Id(7), "id")},
		buffer_count = proc(_: ^Loaded_Resource) -> int {return give(int(7), "buffer_count")},
		buffer = proc(_: ^Loaded_Resource, index: int) -> []u8 {return give(seven[:], "buffer", index)},
		image_count = proc(_: ^Loaded_Resource) -> int {return give(int(7), "image_count")},
		image = proc(_: ^Loaded_Resource, index: int) -> (image: Decoded_Image, ok: bool) {
			return give(Maybe(Decoded_Image)(nil), "image", index).?
		},
		downgrade = proc(_: ^Loaded_Resource) -> (Weak_Resource, Error) {
			return give(Weak_Resource{}, "downgrade"), failed()
		},
	}
	host := Loaded_Resource {
		vtable = &host_vtable,
	}
	loaded_resource_ := &host

	expect_call(t, "id() = 7", loaded_resource_id(loaded_resource_))
	expect_call(t, "buffer_count() = 7", loaded_resource_buffer_count(loaded_resource_))
	expect_call(t, "buffer(1) = bytes [7]", loaded_resource_buffer(loaded_resource_, 1))
	expect_call(t, "image_count() = 7", loaded_resource_image_count(loaded_resource_))
	expect_call(t, "image(1) = nil", testkit.maybe(loaded_resource_image(loaded_resource_, 1)))
	expect_call(t, "downgrade() = _, failed", loaded_resource_downgrade(loaded_resource_))
}

@(test)
port__calls__resource_decode_cx_calls_the_slot_of_each_method :: proc(t: ^testing.T) {
	testkit.begin(t)
	notes := strings.builder_make(context.temp_allocator)
	context.user_ptr = &notes
	host_vtable := Resource_Decode_Cx_VTable {
		kind = proc(_: ^Resource_Decode_Cx) -> u32 {return give(u32(7), "kind")},
		url = proc(_: ^Resource_Decode_Cx) -> string {return give(string("seven"), "url")},
		bytes = proc(_: ^Resource_Decode_Cx) -> []u8 {return give(seven[:], "bytes")},
	}
	host := Resource_Decode_Cx {
		vtable = &host_vtable,
	}
	resource_decode_cx_ := &host

	expect_call(t, "kind() = 7", resource_decode_cx_kind(resource_decode_cx_))
	expect_call(t, "url() = seven", resource_decode_cx_url(resource_decode_cx_))
	expect_call(t, "bytes() = bytes [7]", resource_decode_cx_bytes(resource_decode_cx_))
}

@(test)
port__calls__resource_builder_calls_the_slot_of_each_method :: proc(t: ^testing.T) {
	testkit.begin(t)
	notes := strings.builder_make(context.temp_allocator)
	context.user_ptr = &notes
	host_vtable := Resource_Builder_VTable {
		set_layout = proc(_: ^Resource_Builder, bytes_: []u8) -> Error {
			return give(failed(), "set_layout", bytes_)
		},
		add_buffer = proc(_: ^Resource_Builder, bytes_: []u8) -> (int, Error) {
			return give(int(7), "add_buffer", bytes_), failed()
		},
		add_encoded_image = proc(_: ^Resource_Builder, bytes_: []u8, alpha: Image_Alpha) -> (int, Error) {
			return give(int(7), "add_encoded_image", bytes_, alpha), failed()
		},
	}
	host := Resource_Builder {
		vtable = &host_vtable,
	}
	resource_builder_ := &host

	expect_call(t, "set_layout(bytes [1]) = failed", resource_builder_set_layout(resource_builder_, {1}))
	expect_call(t, "add_buffer(bytes [1]) = 7, failed", resource_builder_add_buffer(resource_builder_, {1}))
	expect_call(
		t,
		"add_encoded_image(bytes [1], Straight) = 7, failed",
		resource_builder_add_encoded_image(resource_builder_, {1}, .Straight),
	)
}

@(test)
port__calls__tile_cx_calls_the_slot_of_each_method :: proc(t: ^testing.T) {
	testkit.begin(t)
	notes := strings.builder_make(context.temp_allocator)
	context.user_ptr = &notes
	tile_host_vtable := Tile_VTable {
		resource = proc(_: ^Tile, index: int) -> ^Loaded_Resource {
			return give((^Loaded_Resource)(nil), "resource", index)
		},
	}
	tile_host := Tile {
		vtable = &tile_host_vtable,
	}
	paint_resources_host_vtable := Paint_Resources_Backend_VTable {
		paint_resource = proc(_: ^Paint_Resources_Backend, paint_slot: u32) -> ^Loaded_Resource {
			return give((^Loaded_Resource)(nil), "paint_resource", paint_slot)
		},
	}
	paint_resources_host := Paint_Resources_Backend {
		vtable = &paint_resources_host_vtable,
	}
	tile_cx_ := Tile_Cx {
		tile            = &tile_host,
		paint_resources = &paint_resources_host,
	}

	expect_call(t, "resource(1) = nil", tile_cx_resource(&tile_cx_, 1))
	expect_call(t, "paint_resource(1) = nil", tile_cx_paint_resource(&tile_cx_, 1))
}

@(test)
port__calls__prepare_cx_calls_the_slot_of_each_method :: proc(t: ^testing.T) {
	testkit.begin(t)
	notes := strings.builder_make(context.temp_allocator)
	context.user_ptr = &notes
	read_vtable := Prepare_Cx_Read_Backend_VTable {
		paint_resource = proc(_: ^Paint_Resources_Backend, paint_slot: u32) -> ^Loaded_Resource {
			return give((^Loaded_Resource)(nil), "paint_resource", paint_slot)
		},
		tile_count = proc(_: ^Prepare_Cx_Read_Backend) -> int {return give(int(7), "tile_count")},
		tile = proc(_: ^Prepare_Cx_Read_Backend, index: int) -> ^Tile {
			return give((^Tile)(nil), "tile", index)
		},
		picked_tiles = proc(_: ^Prepare_Cx_Read_Backend, _: runtime.Allocator) -> []Tile_Id {
			return give([]Tile_Id{}, "picked_tiles")
		},
		destination_info = proc(_: ^Prepare_Cx_Read_Backend) -> Shared_Target_Info {
			return give(Shared_Target_Info{}, "destination_info")
		},
		style_image_version = proc(_: ^Prepare_Cx_Read_Backend) -> u64 {
			return give(u64(7), "style_image_version")
		},
		style_image_info = proc(_: ^Prepare_Cx_Read_Backend, name: string) -> (info: Style_Image_Info, ok: bool) {
			return give(Maybe(Style_Image_Info)(nil), "style_image_info", name).?
		},
		style_image_pixels = proc(_: ^Prepare_Cx_Read_Backend, name: string) -> []u8 {
			return give(seven[:], "style_image_pixels", name)
		},
	}
	read := Prepare_Cx_Read_Backend {
		vtable = &read_vtable,
	}
	mut_vtable := Prepare_Cx_Backend_VTable {
		resources = proc(_: ^Prepare_Cx_Backend) -> ^Resources {return give((^Resources)(nil), "resources")},
		take_tile_changes = proc(_: ^Prepare_Cx_Backend, tile_id: Tile_Id) -> Tile_Changes {
			return give(Tile_Changes{.Paint, .Opacity, .Dynamic}, "take_tile_changes", tile_id)
		},
		read_shared_target = proc(_: ^Prepare_Cx_Backend, name: string) -> ^Texture {
			return give((^Texture)(nil), "read_shared_target", name)
		},
		shared_target_info = proc(_: ^Prepare_Cx_Backend, name: string) -> (info: Shared_Target_Info, ok: bool) {
			return give(Maybe(Shared_Target_Info)(nil), "shared_target_info", name).?
		},
		style_image_texture = proc(_: ^Prepare_Cx_Backend, name: string) -> ^Texture {
			return give((^Texture)(nil), "style_image_texture", name)
		},
		request_repaint = proc(_: ^Prepare_Cx_Backend) {note("request_repaint")},
		request_repaint_after_ns = proc(_: ^Prepare_Cx_Backend, delay_ns: u64) {
			note("request_repaint_after_ns", delay_ns)
		},
	}
	mut := Prepare_Cx_Backend {
		vtable = &mut_vtable,
	}
	prepare_cx_ := Prepare_Cx(i32) {
		ro = &read,
		rw = &mut,
	}

	expect_call(t, "paint_resource(1) = nil", prepare_cx_paint_resource(&prepare_cx_, 1))
	expect_call(t, "tile_count() = 7", prepare_cx_tile_count(&prepare_cx_))
	expect_call(t, "tile(1) = nil", prepare_cx_tile(&prepare_cx_, 1))
	expect_call(t, "resources() = nil", prepare_cx_resources(&prepare_cx_))
	expect_call(t, "take_tile_changes(tile 1) = 7", prepare_cx_take_tile_changes(&prepare_cx_, {canonical_z = 1}))
	expect_call(t, "picked_tiles() = _", prepare_cx_picked_tiles(&prepare_cx_))
	expect_call(t, "read_shared_target(s1) = nil", prepare_cx_read_shared_target(&prepare_cx_, "s1"))
	expect_call(t, "destination_info() = _", prepare_cx_destination_info(&prepare_cx_))
	expect_call(t, "shared_target_info(s1) = nil", testkit.maybe(prepare_cx_shared_target_info(&prepare_cx_, "s1")))
	expect_call(t, "style_image_version() = 7", prepare_cx_style_image_version(&prepare_cx_))
	expect_call(t, "style_image_info(s1) = nil", testkit.maybe(prepare_cx_style_image_info(&prepare_cx_, "s1")))
	expect_call(t, "style_image_texture(s1) = nil", prepare_cx_style_image_texture(&prepare_cx_, "s1"))
	expect_call(t, "style_image_pixels(s1) = bytes [7]", prepare_cx_style_image_pixels(&prepare_cx_, "s1"))
	prepare_cx_request_repaint(&prepare_cx_)
	expect_call(t, "request_repaint()")
	prepare_cx_request_repaint_after_ns(&prepare_cx_, 1)
	expect_call(t, "request_repaint_after_ns(1)")
}

@(test)
port__calls__tile_calls_the_slot_of_each_method :: proc(t: ^testing.T) {
	testkit.begin(t)
	notes := strings.builder_make(context.temp_allocator)
	context.user_ptr = &notes
	host_vtable := Tile_VTable {
		id = proc(_: ^Tile) -> Tile_Id {return give(Tile_Id{canonical_z = 7}, "id")},
		draw_id = proc(_: ^Tile) -> Tile_Id {return give(Tile_Id{canonical_z = 7}, "draw_id")},
		shadow_only = proc(_: ^Tile) -> bool {return give(true, "shadow_only")},
		render_passes = proc(_: ^Tile) -> Render_Passes {return give(RENDER_PASSES_ALL, "render_passes")},
		has_data_for_pass = proc(_: ^Tile, pass: Render_Pass) -> bool {
			return give(true, "has_data_for_pass", pass)
		},
		geometry = proc(_: ^Tile) -> ^Tile_Geometry {
			return give((^Tile_Geometry)(nil), "geometry")
		},
		geometry_vertices = proc(_: ^Tile, stream: Vertex_Stream_Id) -> ^Vertex_Buffer {
			return give((^Vertex_Buffer)(nil), "geometry_vertices", stream)
		},
		geometry_indexes = proc(_: ^Tile, stream: Index_Stream_Id) -> ^Index_Buffer {
			return give((^Index_Buffer)(nil), "geometry_indexes", stream)
		},
		paint_attributes = proc(_: ^Tile, res: ^Resources, evaluated: ^Evaluated_Layer) -> ^Paint_Attributes {
			return give((^Paint_Attributes)(nil), "paint_attributes", res, evaluated)
		},
		paint_attributes_with_keys = proc(
			_: ^Tile,
			res: ^Resources,
			evaluated: ^Evaluated_Layer,
			keys: []Tile_Paint_Attributes_With_Keys_Key,
		) -> ^Paint_Attributes {
			return give((^Paint_Attributes)(nil), "paint_attributes_with_keys", res, evaluated, keys)
		},
		raster_info = proc(_: ^Tile) -> (info: Raster_Tile_Info, ok: bool) {
			return give(Maybe(Raster_Tile_Info)(nil), "raster_info").?
		},
		resource = proc(_: ^Tile, index: int) -> ^Loaded_Resource {
			return give((^Loaded_Resource)(nil), "resource", index)
		},
		placement_version = proc(_: ^Tile) -> u64 {return give(u64(7), "placement_version")},
		placement_states = proc(_: ^Tile) -> []Placement_Item_State {
			return give(([]Placement_Item_State)(nil), "placement_states")
		},
	}
	host := Tile {
		vtable = &host_vtable,
	}
	tile_ := &host
	resources_: Resources

	expect_call(t, "id() = tile 7", tile_id(tile_))
	expect_call(t, "draw_id() = tile 7", Tile_Id(tile_draw_id(tile_)))
	expect_call(t, "shadow_only() = true", tile_shadow_only(tile_))
	expect_call(t, "render_passes() = 3", tile_render_passes(tile_))
	expect_call(t, "has_data_for_pass(Translucent) = true", tile_has_data_for_pass(tile_, .Translucent))
	expect_call(t, "geometry() = nil", tile_geometry(tile_))
	expect_call(t, "geometry_vertices(1) = nil", tile_geometry_vertices(tile_, 1))
	expect_call(t, "geometry_indexes(1) = nil", tile_geometry_indexes(tile_, 1))
	expect_call(t, "paint_attributes(ptr, _) = nil", tile_paint_attributes(tile_, &resources_, {}))
	expect_call(
		t,
		"paint_attributes_with_keys(ptr, _, _) = nil",
		tile_paint_attributes_with_keys(tile_, &resources_, {}, nil),
	)
	expect_call(t, "raster_info() = nil", testkit.maybe(tile_raster_info(tile_)))
	expect_call(t, "resource(1) = nil", tile_resource(tile_, 1))
	expect_call(t, "placement_version() = 7", tile_placement_version(tile_))
	expect_call(t, "placement_states() = _", tile_placement_states(tile_))
}

@(test)
port__calls__tile_geometry_calls_the_slot_of_each_method :: proc(t: ^testing.T) {
	testkit.begin(t)
	notes := strings.builder_make(context.temp_allocator)
	context.user_ptr = &notes
	host_vtable := Tile_Geometry_VTable {
		vertex_stream_count = proc(_: ^Tile_Geometry) -> int {return give(int(7), "vertex_stream_count")},
		vertex_count = proc(_: ^Tile_Geometry, stream: Vertex_Stream_Id) -> int {
			return give(int(7), "vertex_count", stream)
		},
		vertex_stride = proc(_: ^Tile_Geometry, stream: Vertex_Stream_Id) -> u32 {
			return give(u32(7), "vertex_stride", stream)
		},
		index_stream_count = proc(_: ^Tile_Geometry) -> int {return give(int(7), "index_stream_count")},
		index_count = proc(_: ^Tile_Geometry, stream: Index_Stream_Id) -> int {
			return give(int(7), "index_count", stream)
		},
		draw_ranges = proc(_: ^Tile_Geometry) -> []Draw_Range {
			return give(([]Draw_Range)(nil), "draw_ranges")
		},
		metadata = proc(_: ^Tile_Geometry) -> []u8 {return give(seven[:], "metadata")},
		max_elevation = proc(_: ^Tile_Geometry) -> f32 {return give(f32(7.5), "max_elevation")},
		binder_interpolation_factor = proc(_: ^Tile_Geometry, layer_id: string, paint_slot: u32, zoom: f32) -> f32 {
			return give(f32(7.5), "binder_interpolation_factor", layer_id, paint_slot, zoom)
		},
		binder_map_interpolation_factor = proc(
			_: ^Tile_Geometry,
			layer_id: string,
			paint_slot: u32,
			key: string,
			zoom: f32,
		) -> f32 {
			return give(f32(7.5), "binder_map_interpolation_factor", layer_id, paint_slot, key, zoom)
		},
		binder_statistics_max_f32 = proc(
			_: ^Tile_Geometry,
			layer_id: string,
			paint_slot: u32,
		) -> (
			value: f32,
			ok: bool,
		) {
			return give(Maybe(f32)(f32(7.5)), "binder_statistics_max_f32", layer_id, paint_slot).?
		},
	}
	host := Tile_Geometry {
		vtable = &host_vtable,
	}
	tile_geometry_ := &host

	expect_call(t, "vertex_stream_count() = 7", tile_geometry_vertex_stream_count(tile_geometry_))
	expect_call(t, "vertex_count(1) = 7", tile_geometry_vertex_count(tile_geometry_, 1))
	expect_call(t, "vertex_stride(1) = 7", tile_geometry_vertex_stride(tile_geometry_, 1))
	expect_call(t, "index_stream_count() = 7", tile_geometry_index_stream_count(tile_geometry_))
	expect_call(t, "index_count(1) = 7", tile_geometry_index_count(tile_geometry_, 1))
	expect_call(t, "draw_ranges() = _", tile_geometry_draw_ranges(tile_geometry_))
	expect_call(t, "metadata() = bytes [7]", tile_geometry_metadata(tile_geometry_))
	expect_call(t, "max_elevation() = 7.5", tile_geometry_max_elevation(tile_geometry_))
	expect_call(
		t,
		"binder_interpolation_factor(s1, 2, 3.5) = 7.5",
		tile_geometry_binder_interpolation_factor(tile_geometry_, "s1", 2, 3.5),
	)
	expect_call(
		t,
		"binder_map_interpolation_factor(s1, 2, s3, 4.5) = 7.5",
		tile_geometry_binder_map_interpolation_factor(tile_geometry_, "s1", 2, "s3", 4.5),
	)
	expect_call(
		t,
		"binder_statistics_max_f32(s1, 2) = 7.5",
		testkit.maybe(tile_geometry_binder_statistics_max_f32(tile_geometry_, "s1", 2)),
	)
}

@(test)
port__calls__tile_build_cx_calls_the_slot_of_each_method :: proc(t: ^testing.T) {
	testkit.begin(t)
	notes := strings.builder_make(context.temp_allocator)
	context.user_ptr = &notes
	host_vtable := Tile_Build_Cx_VTable {
		tile_id = proc(_: ^Tile_Build_Cx) -> Tile_Id {return give(Tile_Id{canonical_z = 7}, "tile_id")},
		zoom = proc(_: ^Tile_Build_Cx) -> f64 {return give(f64(7.5), "zoom")},
		mode = proc(_: ^Tile_Build_Cx) -> Map_Mode {return give(Map_Mode.Tile, "mode")},
		pixel_ratio = proc(_: ^Tile_Build_Cx) -> f32 {return give(f32(7.5), "pixel_ratio")},
		first_load = proc(_: ^Tile_Build_Cx) -> bool {return give(true, "first_load")},
		layer_count = proc(_: ^Tile_Build_Cx) -> int {return give(int(7), "layer_count")},
		layer = proc(_: ^Tile_Build_Cx, index: int) -> ^Evaluated_Layer {
			return give((^Evaluated_Layer)(nil), "layer", index)
		},
		eval_layout_f32 = proc(
			_: ^Tile_Build_Cx,
			layer_index: int,
			layout_slot: u32,
			for_current_feature: bool,
		) -> (
			f32,
			Error,
		) {
			return give(f32(7.5), "eval_layout_f32", layer_index, layout_slot, for_current_feature), failed()
		},
		eval_layout_bool = proc(
			_: ^Tile_Build_Cx,
			layer_index: int,
			layout_slot: u32,
			for_current_feature: bool,
		) -> (
			bool,
			Error,
		) {
			return give(true, "eval_layout_bool", layer_index, layout_slot, for_current_feature), failed()
		},
		eval_layout_color = proc(
			_: ^Tile_Build_Cx,
			layer_index: int,
			layout_slot: u32,
			for_current_feature: bool,
		) -> (
			Color,
			Error,
		) {
			return give(
				Color{7, 0, 0, 0},
				"eval_layout_color",
				layer_index,
				layout_slot,
				for_current_feature,
			), failed()
		},
		eval_layout_vec2 = proc(
			_: ^Tile_Build_Cx,
			layer_index: int,
			layout_slot: u32,
			for_current_feature: bool,
		) -> (
			[2]f32,
			Error,
		) {
			return give([2]f32{7, 0}, "eval_layout_vec2", layer_index, layout_slot, for_current_feature), failed()
		},
		eval_layout_lat_lng = proc(
			_: ^Tile_Build_Cx,
			layer_index: int,
			layout_slot: u32,
			for_current_feature: bool,
		) -> (
			Lat_Lng,
			Error,
		) {
			return give(Lat_Lng{7, 0}, "eval_layout_lat_lng", layer_index, layout_slot, for_current_feature), failed()
		},
		eval_layout_rotation_degrees = proc(
			_: ^Tile_Build_Cx,
			layer_index: int,
			layout_slot: u32,
			for_current_feature: bool,
		) -> (
			f32,
			Error,
		) {
			return give(
				f32(7.5),
				"eval_layout_rotation_degrees",
				layer_index,
				layout_slot,
				for_current_feature,
			), failed()
		},
		eval_layout_str = proc(
			_: ^Tile_Build_Cx,
			layer_index: int,
			layout_slot: u32,
			for_current_feature: bool,
		) -> (
			string,
			Error,
		) {
			return give(string("seven"), "eval_layout_str", layer_index, layout_slot, for_current_feature), failed()
		},
		eval_draw_resource = proc(
			_: ^Tile_Build_Cx,
			layer_index: int,
			layout_slot: u32,
			for_current_feature: bool,
		) -> (
			Maybe(u32),
			Error,
		) {
			return give(
				Maybe(u32)(u32(7)),
				"eval_draw_resource",
				layer_index,
				layout_slot,
				for_current_feature,
			), failed()
		},
		eval_layout_resource = proc(
			_: ^Tile_Build_Cx,
			layer_index: int,
			layout_slot: u32,
			for_current_feature: bool,
		) -> (
			Maybe(Layout_Resource),
			Error,
		) {
			return give(
				Maybe(Layout_Resource)(nil),
				"eval_layout_resource",
				layer_index,
				layout_slot,
				for_current_feature,
			), failed()
		},
		eval_layout_enum = proc(
			_: ^Tile_Build_Cx,
			layer_index: int,
			layout_slot: u32,
			for_current_feature: bool,
		) -> (
			u32,
			Error,
		) {
			return give(u32(7), "eval_layout_enum", layer_index, layout_slot, for_current_feature), failed()
		},
		feature_count = proc(_: ^Tile_Build_Cx) -> int {return give(int(7), "feature_count")},
		load_feature = proc(
			_: ^Tile_Build_Cx,
			selected_index: int,
			_: runtime.Allocator,
		) -> (
			Loaded_Feature_Info,
			Error,
		) {
			return give(Loaded_Feature_Info{}, "load_feature", selected_index), failed()
		},
		feature_ring = proc(_: ^Tile_Build_Cx, ring_index: int) -> [][2]i16 {
			return give(([][2]i16)(nil), "feature_ring", ring_index)
		},
		ground_frames = proc(
			_: ^Tile_Build_Cx,
			points: [][2]i16,
			_: runtime.Allocator,
		) -> (
			[]Maybe(Ground_Frame),
			Error,
		) {
			return give([]Maybe(Ground_Frame){}, "ground_frames", points), failed()
		},
		populate_binders = proc(_: ^Tile_Build_Cx, vertex_count: int) -> Error {
			return give(failed(), "populate_binders", vertex_count)
		},
		index_current_feature = proc(_: ^Tile_Build_Cx) -> Error {
			return give(failed(), "index_current_feature")
		},
		depend_on_image = proc(_: ^Tile_Build_Cx, name: string) -> Error {
			return give(failed(), "depend_on_image", name)
		},
	}
	host := Tile_Build_Cx {
		vtable = &host_vtable,
	}
	tile_build_cx_ := &host

	expect_call(t, "tile_id() = tile 7", tile_build_cx_tile_id(tile_build_cx_))
	expect_call(t, "zoom() = 7.5", tile_build_cx_zoom(tile_build_cx_))
	expect_call(t, "mode() = Tile", tile_build_cx_mode(tile_build_cx_))
	expect_call(t, "pixel_ratio() = 7.5", tile_build_cx_pixel_ratio(tile_build_cx_))
	expect_call(t, "first_load() = true", tile_build_cx_first_load(tile_build_cx_))
	expect_call(t, "layer_count() = 7", tile_build_cx_layer_count(tile_build_cx_))
	expect_call(t, "layer(1) = _", tile_build_cx_layer(tile_build_cx_, 1))
	expect_call(
		t,
		"eval_layout_f32(1, 2, true) = 7.5, failed",
		tile_build_cx_eval_layout_f32(tile_build_cx_, 1, 2, true),
	)
	expect_call(
		t,
		"eval_layout_bool(1, 2, true) = true, failed",
		tile_build_cx_eval_layout_bool(tile_build_cx_, 1, 2, true),
	)
	expect_call(
		t,
		"eval_layout_color(1, 2, true) = color 7, failed",
		tile_build_cx_eval_layout_color(tile_build_cx_, 1, 2, true),
	)
	expect_call(
		t,
		"eval_layout_vec2(1, 2, true) = vec 7, failed",
		tile_build_cx_eval_layout_vec2(tile_build_cx_, 1, 2, true),
	)
	expect_call(
		t,
		"eval_layout_lat_lng(1, 2, true) = at 7, failed",
		tile_build_cx_eval_layout_lat_lng(tile_build_cx_, 1, 2, true),
	)
	expect_call(
		t,
		"eval_layout_rotation_degrees(1, 2, true) = 7.5, failed",
		tile_build_cx_eval_layout_rotation_degrees(tile_build_cx_, 1, 2, true),
	)
	expect_call(
		t,
		"eval_layout_str(1, 2, true) = seven, failed",
		tile_build_cx_eval_layout_str(tile_build_cx_, 1, 2, true),
	)
	expect_call(
		t,
		"eval_draw_resource(1, 2, true) = 7, failed",
		tile_build_cx_eval_draw_resource(tile_build_cx_, 1, 2, true),
	)
	expect_call(
		t,
		"eval_layout_resource(1, 2, true) = nil, failed",
		tile_build_cx_eval_layout_resource(tile_build_cx_, 1, 2, true),
	)
	expect_call(
		t,
		"eval_layout_enum(1, 2, true) = 7, failed",
		tile_build_cx_eval_layout_enum(tile_build_cx_, 1, 2, true),
	)
	expect_call(t, "feature_count() = 7", tile_build_cx_feature_count(tile_build_cx_))
	expect_call(t, "load_feature(1) = _, failed", tile_build_cx_load_feature(tile_build_cx_, 1))
	expect_call(t, "feature_ring(1) = _", tile_build_cx_feature_ring(tile_build_cx_, 1))
	expect_call(t, "ground_frames(_) = _, failed", tile_build_cx_ground_frames(tile_build_cx_, nil))
	expect_call(t, "populate_binders(1) = failed", tile_build_cx_populate_binders(tile_build_cx_, 1))
	expect_call(t, "index_current_feature() = failed", tile_build_cx_index_current_feature(tile_build_cx_))
	expect_call(t, "depend_on_image(s1) = failed", tile_build_cx_depend_on_image(tile_build_cx_, "s1"))
}

@(test)
port__calls__tile_geometry_builder_calls_the_slot_of_each_method :: proc(t: ^testing.T) {
	testkit.begin(t)
	notes := strings.builder_make(context.temp_allocator)
	context.user_ptr = &notes
	host_vtable := Tile_Geometry_Builder_VTable {
		add_vertices = proc(
			_: ^Tile_Geometry_Builder,
			bytes_: []u8,
			vertex_count: int,
			stride: u32,
		) -> (
			Vertex_Stream_Id,
			Error,
		) {
			return give(Vertex_Stream_Id(7), "add_vertices", bytes_, vertex_count, stride), failed()
		},
		add_indexes = proc(_: ^Tile_Geometry_Builder, indexes: []u16) -> (Index_Stream_Id, Error) {
			return give(Index_Stream_Id(7), "add_indexes", indexes), failed()
		},
		add_draw_range = proc(_: ^Tile_Geometry_Builder, range: Draw_Range) -> Error {
			return give(failed(), "add_draw_range", range)
		},
		set_metadata = proc(_: ^Tile_Geometry_Builder, bytes_: []u8) -> Error {
			return give(failed(), "set_metadata", bytes_)
		},
		set_max_elevation = proc(_: ^Tile_Geometry_Builder, max_elevation: f32) -> Error {
			return give(failed(), "set_max_elevation", max_elevation)
		},
		add_collision_item = proc(_: ^Tile_Geometry_Builder, item: Collision_Item) -> Error {
			return give(failed(), "add_collision_item", item)
		},
	}
	host := Tile_Geometry_Builder {
		vtable = &host_vtable,
	}
	tile_geometry_builder_ := &host

	expect_call(
		t,
		"add_vertices(bytes [1], 2, 3) = 7, failed",
		tile_geometry_builder_add_vertices(tile_geometry_builder_, {1}, 2, 3),
	)
	expect_call(t, "add_indexes(_) = 7, failed", tile_geometry_builder_add_indexes(tile_geometry_builder_, nil))
	expect_call(t, "add_draw_range(_) = failed", tile_geometry_builder_add_draw_range(tile_geometry_builder_, {}))
	expect_call(t, "set_metadata(bytes [1]) = failed", tile_geometry_builder_set_metadata(tile_geometry_builder_, {1}))
	expect_call(
		t,
		"set_max_elevation(1.5) = failed",
		tile_geometry_builder_set_max_elevation(tile_geometry_builder_, 1.5),
	)
	expect_call(
		t,
		"add_collision_item(_) = failed",
		tile_geometry_builder_add_collision_item(tile_geometry_builder_, {}),
	)
}

@(test)
port__calls__frame_calls_the_slot_of_each_method :: proc(t: ^testing.T) {
	testkit.begin(t)
	notes := strings.builder_make(context.temp_allocator)
	context.user_ptr = &notes
	host_vtable := Frame_VTable {
		info = proc(_: ^Frame) -> Frame_Info {return give(Frame_Info{}, "info")},
		view = proc(_: ^Frame) -> ^View {return give((^View)(nil), "view")},
		light = proc(_: ^Frame) -> Light_Info {return give(Light_Info{}, "light")},
		tile_projection = proc(_: ^Frame, tile_id: Tile_Id, transform: Tile_Transform) -> (Projection_Ubo, Error) {
			return give(Projection_Ubo{}, "tile_projection", tile_id, transform), failed()
		},
		camera_relative_projection = proc(_: ^Frame, origin_world: [3]f64, volume_depth: bool) -> [16]f32 {
			return give([16]f32{}, "camera_relative_projection", origin_world, volume_depth)
		},
		ground_height = proc(_: ^Frame, tile_id: Tile_Id, x: f32, y: f32) -> f32 {
			return give(f32(7.5), "ground_height", tile_id, x, y)
		},
		ground_depth_texture = proc(_: ^Frame) -> ^Texture {
			return give((^Texture)(nil), "ground_depth_texture")
		},
		shadow_map_texture = proc(_: ^Frame) -> (^Texture, Error) {
			return give((^Texture)(nil), "shadow_map_texture"), failed()
		},
		shadow_caster_projection = proc(
			_: ^Frame,
			tile_id: Tile_Id,
			transform: Tile_Transform,
		) -> (
			Projection_Ubo,
			Error,
		) {
			return give(Projection_Ubo{}, "shadow_caster_projection", tile_id, transform), failed()
		},
		shadow_tile_receiver = proc(
			_: ^Frame,
			tile_id: Tile_Id,
			transform: Tile_Transform,
		) -> (
			Shadow_Tile_Receiver,
			Error,
		) {
			return give(Shadow_Tile_Receiver{}, "shadow_tile_receiver", tile_id, transform), failed()
		},
	}
	host := Frame {
		vtable = &host_vtable,
	}
	frame_ := &host
	frame_shadow_ := Frame_Shadow {
		frame = &host,
	}

	expect_call(t, "info() = _", frame_info(frame_))
	expect_call(t, "view() = _", frame_view(frame_))
	expect_call(t, "light() = _", frame_light(frame_))
	expect_call(t, "tile_projection(tile 1, _) = _, failed", frame_tile_projection(frame_, {canonical_z = 1}, {}))
	expect_call(t, "camera_relative_projection(_, true) = _", frame_camera_relative_projection(frame_, {}, true))
	expect_call(t, "ground_height(tile 1, 2.5, 3.5) = 7.5", frame_ground_height(frame_, {canonical_z = 1}, 2.5, 3.5))
	expect_call(t, "ground_depth_texture() = nil", frame_ground_depth_texture(frame_))
	expect_call(t, "shadow_map_texture() = nil, failed", frame_shadow_map(&frame_shadow_))
	expect_call(
		t,
		"shadow_caster_projection(tile 1, _) = _, failed",
		frame_shadow_caster_projection(&frame_shadow_, {canonical_z = 1}, {}),
	)
	expect_call(
		t,
		"shadow_tile_receiver(tile 1, _) = _, failed",
		frame_shadow_tile_receiver(&frame_shadow_, {canonical_z = 1}, {}),
	)
}

@(test)
port__calls__view_calls_the_slot_of_each_method :: proc(t: ^testing.T) {
	testkit.begin(t)
	notes := strings.builder_make(context.temp_allocator)
	context.user_ptr = &notes
	host_vtable := View_VTable {
		info = proc(_: ^View) -> View_Info {return give(View_Info{}, "info")},
		eye_world = proc(_: ^View) -> [3]f64 {return give([3]f64{}, "eye_world")},
		world_from_lat_lng = proc(_: ^View, lat_lng: Lat_Lng) -> (f64, f64, Error) {
			return give(f64(7.5), "world_from_lat_lng", lat_lng), 7.5, failed()
		},
		lat_lng_near_center = proc(_: ^View, lat_lng: Lat_Lng) -> (Lat_Lng, Error) {
			return give(Lat_Lng{7, 0}, "lat_lng_near_center", lat_lng), failed()
		},
		ground_meters_per_world_unit_at = proc(_: ^View, lat_lng: Lat_Lng) -> f64 {
			return give(f64(7.5), "ground_meters_per_world_unit_at", lat_lng)
		},
		world_copies = proc(_: ^View, _: runtime.Allocator) -> ([]i16, Error) {
			return give([]i16{}, "world_copies"), failed()
		},
		project_tile_point = proc(
			_: ^View,
			tile_id: Tile_Id,
			x: f64,
			y: f64,
			elevation_m: f64,
		) -> (
			Projected_Point,
			Error,
		) {
			return give(Projected_Point{}, "project_tile_point", tile_id, x, y, elevation_m), failed()
		},
		map_aligned_scale_at = proc(_: ^View, tile_id: Tile_Id, x: f64, y: f64) -> f64 {
			return give(f64(7.5), "map_aligned_scale_at", tile_id, x, y)
		},
		globe_extrude_scale = proc(_: ^View, tile_id: Tile_Id) -> f32 {
			return give(f32(7.5), "globe_extrude_scale", tile_id)
		},
		tile_unit_translation = proc(
			_: ^View,
			tile_id: Tile_Id,
			translate: [2]f32,
			anchor: Alignment,
		) -> (
			[2]f32,
			Error,
		) {
			return give([2]f32{7, 0}, "tile_unit_translation", tile_id, translate, anchor), failed()
		},
		tile_ground_frame = proc(_: ^View, tile_id: Tile_Id, x: f64, y: f64) -> (Maybe(Ground_Frame), Error) {
			return give(Maybe(Ground_Frame)(nil), "tile_ground_frame", tile_id, x, y), failed()
		},
		height_meters_per_world_unit = proc(_: ^View) -> f64 {
			return give(f64(7.5), "height_meters_per_world_unit")
		},
	}
	host := View {
		vtable = &host_vtable,
	}
	view_ := &host

	expect_call(t, "info() = _", view_info(view_))
	expect_call(t, "eye_world() = _", view_eye_world(view_))
	expect_call(t, "world_from_lat_lng(at 1) = 7.5, 7.5, failed", view_world_from_lat_lng(view_, {1, 0}))
	expect_call(t, "lat_lng_near_center(at 1) = at 7, failed", view_lat_lng_near_center(view_, {1, 0}))
	expect_call(t, "ground_meters_per_world_unit_at(at 1) = 7.5", view_ground_meters_per_world_unit_at(view_, {1, 0}))
	expect_call(t, "world_copies() = _, failed", view_world_copies(view_))
	expect_call(
		t,
		"project_tile_point(tile 1, 2.5, 3.5, 4.5) = _, failed",
		view_project_tile_point(view_, {canonical_z = 1}, 2.5, 3.5, 4.5),
	)
	expect_call(
		t,
		"map_aligned_scale_at(tile 1, 2.5, 3.5) = 7.5",
		view_map_aligned_scale_at(view_, {canonical_z = 1}, 2.5, 3.5),
	)
	expect_call(t, "globe_extrude_scale(tile 1) = 7.5", view_globe_extrude_scale(view_, {canonical_z = 1}))
	expect_call(
		t,
		"tile_unit_translation(tile 1, vec 2, Map) = vec 7, failed",
		view_tile_unit_translation(view_, {canonical_z = 1}, {2, 0}, .Map),
	)
	expect_call(
		t,
		"tile_ground_frame(tile 1, 2.5, 3.5) = nil, failed",
		view_tile_ground_frame(view_, {canonical_z = 1}, 2.5, 3.5),
	)
	expect_call(t, "height_meters_per_world_unit() = 7.5", view_height_meters_per_world_unit(view_))
}

@(test)
port__calls__draws_calls_the_slot_of_each_method :: proc(t: ^testing.T) {
	testkit.begin(t)
	notes := strings.builder_make(context.temp_allocator)
	context.user_ptr = &notes
	host_vtable := Draws_VTable {
		main = proc(_: ^Draws) -> ^Draw_Group {return give((^Draw_Group)(nil), "main")},
		shadow = proc(_: ^Draws) -> ^Draw_Group {return give((^Draw_Group)(nil), "shadow")},
		target = proc(_: ^Draws, target: ^Target) -> ^Draw_Group {
			return give((^Draw_Group)(nil), "target", target)
		},
		lend = proc(_: ^Draws, at: Lend_At) -> Error {return give(failed(), "lend", at)},
	}
	host := Draws {
		vtable = &host_vtable,
	}
	draws_ := &host
	target_: Target

	expect_call(t, "main() = _", draws_main(draws_))
	expect_call(t, "shadow() = _", draws_shadow(draws_))
	expect_call(t, "target(ptr) = _", draws_target(draws_, &target_))
	expect_call(t, "lend(Pass) = failed", draws_lend(draws_, .Pass))
}

@(test)
port__calls__draw_group_calls_the_slot_of_each_method :: proc(t: ^testing.T) {
	testkit.begin(t)
	notes := strings.builder_make(context.temp_allocator)
	context.user_ptr = &notes
	host_vtable := Draw_Group_VTable {
		push = proc(_: ^Draw_Group, mesh: ^Mesh, options: Draw_Options, blocks: [][]u8) -> Error {
			return give(failed(), "push", mesh, options, blocks)
		},
		push_at = proc(
			_: ^Draw_Group,
			mesh: ^Mesh,
			tile_id: Tile_Id,
			projection: ^Projection_Ubo,
			options: Draw_Options,
			blocks: [][]u8,
		) -> Error {
			return give(failed(), "push_at", mesh, tile_id, projection, options, blocks)
		},
		set_block = proc(_: ^Draw_Group, program: ^Program, buffer_name: string, bytes_: []u8) -> Error {
			return give(failed(), "set_block", program, buffer_name, bytes_)
		},
		set_composite = proc(_: ^Draw_Group, composite: Composite) -> Error {
			return give(failed(), "set_composite", composite)
		},
	}
	host := Draw_Group {
		vtable = &host_vtable,
	}
	draw_group_ := &host
	mesh_: Mesh
	projection_ubo_: Projection_Ubo
	program_: Program

	expect_call(t, "push(ptr, _, _) = failed", draw_group_push(draw_group_, &mesh_, {}, nil))
	expect_call(
		t,
		"push_at(ptr, tile 2, ptr, _, _) = failed",
		draw_group_push_at(draw_group_, &mesh_, {canonical_z = 2}, &projection_ubo_, {}, nil),
	)
	expect_call(t, "set_block(ptr, s2, bytes [3]) = failed", draw_group_set_block(draw_group_, &program_, "s2", {3}))
	expect_call(t, "set_composite(_) = failed", draw_group_set_composite(draw_group_, {}))
}

@(test)
port__calls__after_gpu_ref_calls_the_slot_of_each_method :: proc(t: ^testing.T) {
	testkit.begin(t)
	notes := strings.builder_make(context.temp_allocator)
	context.user_ptr = &notes
	host_vtable := After_Gpu_Ref_VTable {
		clone_handle = proc(_: ^After_Gpu_Ref) -> (^After_Gpu, Error) {
			return give((^After_Gpu)(nil), "clone_handle"), failed()
		},
		push = proc(_: ^After_Gpu_Ref, callback: support.Task(Gpu_End)) -> Error {
			return give(failed(), "push", callback)
		},
	}
	host := After_Gpu_Ref {
		vtable = &host_vtable,
	}
	after_gpu_ref_ := &host

	expect_call(t, "clone_handle() = nil, failed", after_gpu_ref_clone_handle(after_gpu_ref_))
	expect_call(t, "push(_) = failed", after_gpu_ref_push(after_gpu_ref_, {}))
}

@(test)
port__calls__hit_cx_calls_the_slot_of_each_method :: proc(t: ^testing.T) {
	testkit.begin(t)
	notes := strings.builder_make(context.temp_allocator)
	context.user_ptr = &notes
	host_vtable := Hit_Cx_VTable {
		info = proc(_: ^Hit_Cx) -> Hit_Info {return give(Hit_Info{}, "info")},
		evaluated = proc(_: ^Hit_Cx) -> ^Evaluated_Layer {return give((^Evaluated_Layer)(nil), "evaluated")},
		view = proc(_: ^Hit_Cx) -> ^View {return give((^View)(nil), "view")},
		feature_ring = proc(_: ^Hit_Cx, index: int) -> [][2]i16 {
			return give(([][2]i16)(nil), "feature_ring", index)
		},
		eval_paint_f32 = proc(_: ^Hit_Cx, slot: u32) -> (f32, Error) {
			return give(f32(7.5), "eval_paint_f32", slot), failed()
		},
		eval_paint_bool = proc(_: ^Hit_Cx, slot: u32) -> (bool, Error) {
			return give(true, "eval_paint_bool", slot), failed()
		},
		eval_paint_color = proc(_: ^Hit_Cx, slot: u32) -> (Color, Error) {
			return give(Color{7, 0, 0, 0}, "eval_paint_color", slot), failed()
		},
		eval_paint_vec2 = proc(_: ^Hit_Cx, slot: u32) -> ([2]f32, Error) {
			return give([2]f32{7, 0}, "eval_paint_vec2", slot), failed()
		},
		eval_paint_rotation_degrees = proc(_: ^Hit_Cx, slot: u32) -> (f32, Error) {
			return give(f32(7.5), "eval_paint_rotation_degrees", slot), failed()
		},
		eval_paint_enum = proc(_: ^Hit_Cx, slot: u32) -> (u32, Error) {
			return give(u32(7), "eval_paint_enum", slot), failed()
		},
		eval_paint_string = proc(_: ^Hit_Cx, slot: u32, _: runtime.Allocator) -> (string, Error) {
			return give(string("seven"), "eval_paint_string", slot), failed()
		},
		eval_layout_f32 = proc(_: ^Hit_Cx, slot: u32) -> (f32, Error) {
			return give(f32(7.5), "eval_layout_f32", slot), failed()
		},
		eval_layout_bool = proc(_: ^Hit_Cx, slot: u32) -> (bool, Error) {
			return give(true, "eval_layout_bool", slot), failed()
		},
		eval_layout_color = proc(_: ^Hit_Cx, slot: u32) -> (Color, Error) {
			return give(Color{7, 0, 0, 0}, "eval_layout_color", slot), failed()
		},
		eval_layout_vec2 = proc(_: ^Hit_Cx, slot: u32) -> ([2]f32, Error) {
			return give([2]f32{7, 0}, "eval_layout_vec2", slot), failed()
		},
		eval_layout_rotation_degrees = proc(_: ^Hit_Cx, slot: u32) -> (f32, Error) {
			return give(f32(7.5), "eval_layout_rotation_degrees", slot), failed()
		},
		eval_layout_enum = proc(_: ^Hit_Cx, slot: u32) -> (u32, Error) {
			return give(u32(7), "eval_layout_enum", slot), failed()
		},
		eval_layout_string = proc(_: ^Hit_Cx, slot: u32, _: runtime.Allocator) -> (string, Error) {
			return give(string("seven"), "eval_layout_string", slot), failed()
		},
		ground_height = proc(_: ^Hit_Cx, point: [2]i16) -> f64 {
			return give(f64(7.5), "ground_height", point)
		},
		translated_query_geometry = proc(
			_: ^Hit_Cx,
			translate: [2]f32,
			anchor: Alignment,
			_: runtime.Allocator,
		) -> (
			[][2]i16,
			Error,
		) {
			return give([][2]i16{}, "translated_query_geometry", translate, anchor), failed()
		},
		plane_geometry = proc(
			_: ^Hit_Cx,
			elevation_m: f64,
			translate: [2]f32,
			anchor: Alignment,
			_: runtime.Allocator,
		) -> (
			[][2]i16,
			Error,
		) {
			return give([][2]i16{}, "plane_geometry", elevation_m, translate, anchor), failed()
		},
		viewport_point = proc(_: ^Hit_Cx, x: f64, y: f64, elevation_m: f64) -> (point: [2]f32, ok: bool) {
			return give(Maybe([2]f32)([2]f32{7, 0}), "viewport_point", x, y, elevation_m).?
		},
		map_aligned_scale_at = proc(_: ^Hit_Cx, x: f64, y: f64) -> f64 {
			return give(f64(7.5), "map_aligned_scale_at", x, y)
		},
		pitch_scaled_size = proc(
			_: ^Hit_Cx,
			size: f32,
			point: [2]i16,
			elevation_m: f64,
			pitch_scale: Alignment,
			pitch_alignment: Alignment,
		) -> f32 {
			return give(f32(7.5), "pitch_scaled_size", size, point, elevation_m, pitch_scale, pitch_alignment)
		},
		shows = proc(_: ^Hit_Cx, x: f64, y: f64, elevation_m: f64) -> bool {
			return give(true, "shows", x, y, elevation_m)
		},
	}
	host := Hit_Cx {
		vtable = &host_vtable,
	}
	hit_cx_ := &host

	expect_call(t, "info() = _", hit_cx_info(hit_cx_))
	expect_call(t, "evaluated() = _", hit_cx_evaluated(hit_cx_))
	expect_call(t, "view() = _", hit_cx_view(hit_cx_))
	expect_call(t, "feature_ring(1) = _", hit_cx_feature_ring(hit_cx_, 1))
	expect_call(t, "eval_paint_f32(1) = 7.5, failed", hit_cx_eval_paint_f32(hit_cx_, 1))
	expect_call(t, "eval_paint_bool(1) = true, failed", hit_cx_eval_paint_bool(hit_cx_, 1))
	expect_call(t, "eval_paint_color(1) = color 7, failed", hit_cx_eval_paint_color(hit_cx_, 1))
	expect_call(t, "eval_paint_vec2(1) = vec 7, failed", hit_cx_eval_paint_vec2(hit_cx_, 1))
	expect_call(t, "eval_paint_rotation_degrees(1) = 7.5, failed", hit_cx_eval_paint_rotation_degrees(hit_cx_, 1))
	expect_call(t, "eval_paint_enum(1) = 7, failed", hit_cx_eval_paint_enum(hit_cx_, 1))
	expect_call(t, "eval_paint_string(1) = seven, failed", hit_cx_eval_paint_string(hit_cx_, 1))
	expect_call(t, "eval_layout_f32(1) = 7.5, failed", hit_cx_eval_layout_f32(hit_cx_, 1))
	expect_call(t, "eval_layout_bool(1) = true, failed", hit_cx_eval_layout_bool(hit_cx_, 1))
	expect_call(t, "eval_layout_color(1) = color 7, failed", hit_cx_eval_layout_color(hit_cx_, 1))
	expect_call(t, "eval_layout_vec2(1) = vec 7, failed", hit_cx_eval_layout_vec2(hit_cx_, 1))
	expect_call(t, "eval_layout_rotation_degrees(1) = 7.5, failed", hit_cx_eval_layout_rotation_degrees(hit_cx_, 1))
	expect_call(t, "eval_layout_enum(1) = 7, failed", hit_cx_eval_layout_enum(hit_cx_, 1))
	expect_call(t, "eval_layout_string(1) = seven, failed", hit_cx_eval_layout_string(hit_cx_, 1))
	expect_call(t, "ground_height(point 1) = 7.5", hit_cx_ground_height(hit_cx_, {1, 0}))
	expect_call(
		t,
		"translated_query_geometry(vec 1, Map) = _, failed",
		hit_cx_translated_query_geometry(hit_cx_, {1, 0}, .Map),
	)
	expect_call(t, "plane_geometry(1.5, vec 2, Map) = _, failed", hit_cx_plane_geometry(hit_cx_, 1.5, {2, 0}, .Map))
	expect_call(
		t,
		"viewport_point(1.5, 2.5, 3.5) = vec 7",
		testkit.maybe(hit_cx_viewport_point(hit_cx_, 1.5, 2.5, 3.5)),
	)
	expect_call(t, "map_aligned_scale_at(1.5, 2.5) = 7.5", hit_cx_map_aligned_scale_at(hit_cx_, 1.5, 2.5))
	expect_call(
		t,
		"pitch_scaled_size(1.5, point 2, 3.5, Map, Viewport) = 7.5",
		hit_cx_pitch_scaled_size(hit_cx_, 1.5, {2, 0}, 3.5, .Map, .Viewport),
	)
	expect_call(t, "shows(1.5, 2.5, 3.5) = true", hit_cx_shows(hit_cx_, 1.5, 2.5, 3.5))
}

@(test)
port__calls__frame_query_cx_calls_the_slot_of_each_method :: proc(t: ^testing.T) {
	testkit.begin(t)
	notes := strings.builder_make(context.temp_allocator)
	context.user_ptr = &notes
	read_vtable := Frame_Query_Cx_Read_Backend_VTable {
		evaluated = proc(_: ^Frame_Query_Cx_Read_Backend) -> ^Evaluated_Layer {
			return give((^Evaluated_Layer)(nil), "evaluated")
		},
		view = proc(_: ^Frame_Query_Cx_Read_Backend) -> ^View {return give((^View)(nil), "view")},
		geometry = proc(_: ^Frame_Query_Cx_Read_Backend) -> []Screen_Point {
			return give(([]Screen_Point)(nil), "geometry")
		},
		has_ground = proc(_: ^Frame_Query_Cx_Read_Backend) -> bool {return give(true, "has_ground")},
		ground_height = proc(_: ^Frame_Query_Cx_Read_Backend, tile_id: Tile_Id, x: f32, y: f32) -> f32 {
			return give(f32(7.5), "ground_height", tile_id, x, y)
		},
		ground_visibility = proc(
			_: ^Frame_Query_Cx_Read_Backend,
			tile_id: Tile_Id,
			x: f64,
			y: f64,
			elevation_m: f64,
		) -> f64 {
			return give(f64(7.5), "ground_visibility", tile_id, x, y, elevation_m)
		},
	}
	read := Frame_Query_Cx_Read_Backend {
		vtable = &read_vtable,
	}
	mut_vtable := Frame_Query_Cx_Backend_VTable {
		push_feature_json = proc(_: ^Frame_Query_Cx_Backend, geojson_feature: string) -> Error {
			return give(failed(), "push_feature_json", geojson_feature)
		},
		push_point_feature = proc(_: ^Frame_Query_Cx_Backend, position: Lat_Lng) -> Error {
			return give(failed(), "push_point_feature", position)
		},
	}
	mut := Frame_Query_Cx_Backend {
		vtable = &mut_vtable,
	}
	frame_query_cx_ := Frame_Query_Cx {
		ro = &read,
		rw = &mut,
	}

	expect_call(t, "evaluated() = _", frame_query_cx_evaluated(&frame_query_cx_))
	expect_call(t, "view() = _", frame_query_cx_view(&frame_query_cx_))
	expect_call(t, "geometry() = _", frame_query_cx_geometry(&frame_query_cx_))
	expect_call(t, "has_ground() = true", frame_query_cx_has_ground(&frame_query_cx_))
	expect_call(
		t,
		"ground_height(tile 1, 2.5, 3.5) = 7.5",
		frame_query_cx_ground_height(&frame_query_cx_, {canonical_z = 1}, 2.5, 3.5),
	)
	expect_call(
		t,
		"ground_visibility(tile 1, 2.5, 3.5, 4.5) = 7.5",
		frame_query_cx_ground_visibility(&frame_query_cx_, {canonical_z = 1}, 2.5, 3.5, 4.5),
	)
	expect_call(t, "push_feature_json(s1) = failed", frame_query_cx_push_feature_json(&frame_query_cx_, "s1"))
	expect_call(t, "push_point_feature(at 1) = failed", frame_query_cx_push_point_feature(&frame_query_cx_, {1, 0}))
}

@(test)
port__calls__evaluated_expressions_ask_the_host_for_its_own :: proc(t: ^testing.T) {
	testkit.begin(t)
	notes := strings.builder_make(context.temp_allocator)
	context.user_ptr = &notes
	host_vtable := Evaluate_Cx_VTable {
		eval_expr_f32 = proc(_: ^Evaluate_Cx, expr: ^Compiled_Expr(f32), fallback: f32) -> f32 {
			note("eval_expr_f32", expr, fallback)
			return 7.5
		},
		eval_expr_color = proc(_: ^Evaluate_Cx, expr: ^Compiled_Expr(Color), fallback: Color) -> Color {
			note("eval_expr_color", expr, fallback)
			return {7, 0, 0, 0}
		},
		eval_expr_vec2 = proc(_: ^Evaluate_Cx, expr: ^Compiled_Expr([2]f32), fallback: [2]f32) -> [2]f32 {
			note("eval_expr_vec2", expr, fallback)
			return {7, 0}
		},
	}
	host := Evaluate_Cx {
		vtable = &host_vtable,
	}
	cx := &host
	number := compiled_expr_from_handle(f32, nil)
	color := compiled_expr_from_handle(Color, nil)
	vector := compiled_expr_from_handle([2]f32, nil)
	expect_call(t, "eval_expr_f32(ptr, 1.5) = 7.5", evaluate_cx_eval_expr_f32(cx, &number, 1.5))
	expect_call(t, "eval_expr_color(ptr, color 2) = color 7", evaluate_cx_eval_expr_color(cx, &color, {2, 0, 0, 0}))
	expect_call(t, "eval_expr_vec2(ptr, vec 3) = vec 7", evaluate_cx_eval_expr_vec2(cx, &vector, {3, 0}))
}

@(test)
port__calls__programs_resolve_names_through_the_host :: proc(t: ^testing.T) {
	testkit.begin(t)
	notes := strings.builder_make(context.temp_allocator)
	context.user_ptr = &notes
	host_vtable := Program_VTable {
		buffer_id = proc(_: ^Program, name: string) -> (u32, Error) {
			note("buffer_id", name)
			return 7, failed() if name == "none" else nil
		},
		texture_slot = proc(_: ^Program, name: string) -> (u32, Error) {
			note("texture_slot", name)
			return 2, failed() if name == "none" else nil
		},
	}
	host := Program {
		vtable = &host_vtable,
	}
	program := &host
	expect_call(t, "buffer_id(paint) = 7, ok", program_buffer_id(program, "paint"))
	expect_call(t, "buffer_id(none) = 0, failed", program_buffer_id(program, "none"))
	expect_call(t, "texture_slot(image) = 2, ok", program_texture_slot(program, "image"))
	expect_call(t, "texture_slot(none) = 0, failed", program_texture_slot(program, "none"))
	testing.expect_value(t, u32(Buffer_Binding(7)), 7)
}

@(test)
port__calls__source_plugins_are_called_through_their_interface :: proc(t: ^testing.T) {
	testkit.begin(t)
	notes := strings.builder_make(context.temp_allocator)
	context.user_ptr = &notes
	vtable := Source_Plugin_VTable {
		options = proc(_: ^Source_Plugin) -> Source_Type_Options {
			note("options")
			return source_type_options_raster("tiles")
		},
		fetch_tile = proc(_: ^Source_Plugin, info: Tile_Fetch_Info, request: ^Tile_Request) {
			note("fetch_tile", info.source_id, request)
		},
		cancel_tile = proc(_: ^Source_Plugin, info: Tile_Cancel_Info) {
			note("cancel_tile", info.source_id)
		},
	}
	plugin := Source_Plugin {
		vtable = &vtable,
	}
	expect_call(t, "options() = tiles", source_plugin_options(&plugin).name)
	request: Tile_Request
	source_plugin_fetch_tile(&plugin, {source_id = "a"}, &request)
	expect_call(t, "fetch_tile(a, ptr)")
	source_plugin_cancel_tile(&plugin, {source_id = "b"})
	expect_call(t, "cancel_tile(b)")
}

// The erased values the hosts read: a slot lends `value` below, and a nil one
// gives none.
@(test)
port__calls__hosts_downcast_what_they_lent :: proc(t: ^testing.T) {
	testkit.begin(t)
	value: u32
	context.user_ptr = &value
	lend :: proc() -> any {
		return any{context.user_ptr, typeid_of(u32)}
	}
	expect_lent :: proc(t: ^testing.T, lent: any, loc := #caller_location) {
		got, ok := &lent.(u32)
		testing.expect(t, ok && got == context.user_ptr, loc = loc)
	}

	none: support.Erased
	{
		vtable: Evaluated_Layer_VTable
		backend := Evaluated_Layer {
			vtable = &vtable,
		}
		testing.expect(t, evaluated_layer_as_any(&backend) == nil)
		vtable.as_any = proc(_: ^Evaluated_Layer) -> any {return lend()}
		expect_lent(t, evaluated_layer_as_any(&backend))

		// A member is given only as its own type.
		vtable.member_any = proc(_: ^Evaluated_Layer, name: string) -> any {
			return lend() if name == "a" else {}
		}
		layer := &backend
		testing.expect(t, layer == &backend)
		testing.expect(t, evaluated_layer_member(layer, "a", u32) == &value)
		testing.expect(t, evaluated_layer_member(layer, "a", i32) == nil)
		testing.expect(t, evaluated_layer_member(layer, "b", u32) == nil)
	}
	{
		vtable: Frame_VTable
		backend := Frame {
			vtable = &vtable,
		}
		testing.expect_value(t, frame_ground_token(&backend), none)
		// The token is owned: it lives in the caller's allocator.
		vtable.ground_token = proc(_: ^Frame, allocator: runtime.Allocator) -> support.Erased {
			return support.erased_make(u32(7), nil, allocator)
		}
		token := frame_ground_token(&backend)
		defer support.erased_destroy(&token)
		seven, ok := support.erased_get(token, u32)
		testing.expect(t, ok && seven^ == 7)
	}
}

@(test)
port__layer__contexts_give_back_what_they_were_made_of :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer: Evaluated_Layer
	frame: Frame
	tile: Tile
	resources: Resources
	paint_resources: Paint_Resources_Backend
	tile_cx := Tile_Cx {
		evaluated          = &layer,
		projection_variant = .Globe,
		frame              = &frame,
		tile               = &tile,
		resources          = &resources,
		paint_resources    = &paint_resources,
	}
	testing.expect(t, tile_cx.evaluated == &layer)
	testing.expect_value(t, tile_cx.projection_variant, Projection_Variant.Globe)
	testing.expect(t, tile_cx.frame == &frame)
	testing.expect(t, tile_cx.tile == &tile)
	testing.expect(t, tile_cx.resources == &resources)

	read_vtable := Prepare_Cx_Read_Backend_VTable {
		destination_info = proc(_: ^Prepare_Cx_Read_Backend) -> Shared_Target_Info {
			return {width = 3, height = 4, channel_type = .Float}
		},
	}
	read := Prepare_Cx_Read_Backend {
		vtable = &read_vtable,
	}
	prepare_cx := Prepare_Cx(i32) {
		evaluated          = &layer,
		frame              = &frame,
		projection_variant = .Globe_Standing,
		ro                 = &read,
	}
	testing.expect(t, prepare_cx.evaluated == &layer)
	testing.expect(t, prepare_cx.frame == &frame)
	testing.expect_value(t, prepare_cx.projection_variant, Projection_Variant.Globe_Standing)
	width, height := prepare_cx_destination_size(&prepare_cx)
	testing.expect_value(t, [2]u32{width, height}, [2]u32{3, 4})

	after_gpu: After_Gpu_Ref
	stage := Lend_Stage_Pass {
		backend = .Metal,
		pass = Metal_Pass{color_format = 5},
		layer_depth = 0.25,
	}
	params := Lend_Parameters {
		at = .Pass,
		frame = {zoom = 3.0},
		stage = stage,
		after_gpu = &after_gpu,
	}
	testing.expect_value(t, params.at, Lend_At.Pass)
	testing.expect(t, params.frame.zoom == 3.0)
	testing.expect_value(t, params.stage, Lend_Stage(stage))
	testing.expect(t, params.after_gpu == &after_gpu)
	params = Lend_Parameters {
		at = .Before_Passes,
	}
	testing.expect_value(t, params.after_gpu, nil)
}

@(test)
port__program__descriptors_name_their_fields :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(
		t,
		Block_Member{"m", Block_Member_Type_Vec3{}, 16},
		Block_Member{name = "m", ty = Block_Member_Type_Vec3{}, offset = 16},
	)
	testing.expect_value(
		t,
		Attribute_Desc{name = "a", format = .Short2},
		Attribute_Desc{name = "a", format = .Short2, variants = Variants_All{}},
	)
	testing.expect_value(
		t,
		attribute_desc_standing("a", .Short2),
		Attribute_Desc{name = "a", format = .Short2, variants = Variants_Standing{}},
	)
	testing.expect_value(
		t,
		Vertex_Attribute{"a", .Float3, 12},
		Vertex_Attribute{name = "a", format = .Float3, offset = 12},
	)
	testing.expect_value(t, TEXTURE_DESC_UNUSED.stages, Shader_Stages.Fragment)
	testing.expect_value(t, TEXTURE_DESC_UNUSED.read, Texture_Read.Filtered)
	pack := []u8{1, 2}
	testing.expect(t, raw_data(vulkan_pack(pack)) == raw_data(pack) && len(vulkan_pack(pack)) == 2)
}

@(test)
port__source__options_and_responses_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(
		t,
		source_type_options_geometry("a"),
		Source_Type_Options{name = "a", kind = Geometry_Source_Options{}},
	)
	testing.expect_value(
		t,
		source_type_options_raster_dem("a"),
		Source_Type_Options{name = "a", kind = Raster_Dem_Source_Options{}},
	)
	testing.expect_value(
		t,
		source_type_options_raster("a"),
		Source_Type_Options{name = "a", kind = Source_Kind_Options_Raster{}},
	)
}

@(test)
port__types__conversions_and_constructors_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	// `to_premultiplied`'s bits, from the oracle; the first is a NaN.
	bits := transmute([4]u32)color_to_premultiplied({f32(F64_NAN), -0.0, 2.0, 0.3})
	testing.expect(t, transmute(f32)bits[0] != transmute(f32)bits[0])
	testing.expect_value(t, [3]u32{bits[1], bits[2], bits[3]}, [3]u32{0x80000000, 0x3e99999a, 0x3e99999a})
	bits = transmute([4]u32)color_to_premultiplied({0.1, 0.2, 0.7, 1.5})
	testing.expect_value(t, bits, [4]u32{0x3e19999a, 0x3e99999a, 0x3f866666, 0x3fc00000})
	bits = transmute([4]u32)color_to_premultiplied(COLOR_NONE)
	testing.expect_value(t, bits, [4]u32{})
	bits = transmute([4]u32)color_to_premultiplied({1.0, 1.5, 1.5, 1.0})
	testing.expect_value(t, bits, transmute([4]u32)[4]f32{1.0, 1.0, 1.0, 1.0})
	bits = transmute([4]u32)color_to_premultiplied({-1.0, -1.0, -1.0, 1.0})
	testing.expect_value(t, bits, transmute([4]u32)[4]f32{0.0, 0.0, 0.0, 1.0})

	testing.expect_value(t, Lat_Lng{1.0, 2.0}, Lat_Lng{latitude = 1.0, longitude = 2.0})
	testing.expect_value(t, lat_lng_wrapped({1.0, 190.0}).latitude, 1.0)
	testing.expect_value(t, Crs_Point{1.0, 2.0}, Crs_Point{x = 1.0, y = 2.0})
	testing.expect_value(t, MEAN_EARTH_RADIUS_M, f64(0h41584db033333333))

	canonical := Canonical_Tile_Id{3, 1, 2}
	testing.expect_value(t, canonical, Canonical_Tile_Id{z = 3, x = 1, y = 2})
	expected := Tile_Id {
		overscaled_z = 3,
		wrap         = 0,
		canonical_z  = 3,
		canonical_x  = 1,
		canonical_y  = 2,
	}
	testing.expect_value(t, tile_id_from_canonical(3, 1, 2), expected)
	testing.expect_value(t, tile_id_canonical({5, -1, 3, 1, 2}), canonical)
	expected.wrap = -1
	testing.expect_value(t, tile_id_with_wrap(-1, canonical), expected)
	testing.expect_value(t, tile_id_unwrapped(-1, 3, 1, 2), expected)

	params := Shadow_Params {
		intensity        = 1.0,
		ground_darkening = 2.0,
		depth_bias       = 3.0,
		penumbra         = 4.0,
		texel_size       = 5.0,
	}
	testing.expect_value(t, shadow_params_packed(&params), [4]f32{1.0, 3.0, 4.0, 5.0})

	// The zero values that are defaults.
	testing.expect_value(t, Collision_Shape{}.kind, Collision_Shape_Kind(Collision_Shape_Kind_Box{}))
	testing.expect_value(t, Tile_Transform{}, Tile_Transform{translate_anchor = .Map, matrix_ = .Main})
	testing.expect_value(t, Depth_Mode{}, Depth_Mode(Depth_Mode_Layer{sub_layer = .L0, write = false}))
	testing.expect_value(t, PLACEMENT_PARAMS_DEFAULT, Placement_Params{box_scale = 1.0})
}

@(test)
port__types__flag_sets_combine :: proc(t: ^testing.T) {
	testkit.begin(t)
	passes := Render_Passes{} + {.Opaque}
	testing.expect_value(t, transmute(u32)passes, 1)
	testing.expect(t, Render_Passes{} == {} && passes != {})
	testing.expect(t, passes <= RENDER_PASSES_ALL)
	testing.expect(t, !(RENDER_PASSES_ALL <= passes))
	passes += {.Translucent}
	testing.expect_value(t, passes, RENDER_PASSES_ALL)

	testing.expect(t, .Paint in Tile_Changes{.Paint} && .Opacity in Tile_Changes{.Opacity})
	testing.expect(
		t,
		Tile_Changes{.Paint} & {.Paint, .Dynamic} != {} && Tile_Changes{.Sort} & {.Paint, .Dynamic} == {},
	)
	testing.expect(t, .Dynamic not_in Tile_Changes{.Sort} && .Sort not_in Tile_Changes{.Dynamic})
	testing.expect(t, Tile_Changes{.Paint} != {})

	caps := Expr_Capabilities{.Camera} + {.Host}
	testing.expect_value(t, transmute(u32)caps, 3)
	testing.expect(t, Expr_Capabilities{} == {} && caps != {})
	testing.expect(t, .Host in caps)
	testing.expect(t, !(Expr_Capabilities{.Host, .Tile} <= caps))
	caps += {.Tile}
	testing.expect_value(t, transmute(u32)caps, 7)
	testing.expect_value(t, transmute(u32)Expr_Capabilities{.Feature}, 8)
}

@(test)
port__extension__plugins_are_registered_with_their_own_table :: proc(t: ^testing.T) {
	testkit.begin(t)
	Plugin :: struct {
		drops: ^int,
	}
	destroy :: proc(plugin: ^Plugin) {plugin.drops^ += 1}
	// A host that calls each plugin once and drops it.
	Host :: struct {
		plugin_registrar: Plugin_Registrar,
		called:           string,
	}
	vtable := Plugin_Registrar_VTable {
		add_expression_plugin = proc(
			registrar: ^Plugin_Registrar,
			plugin: support.Erased,
			table: ^Expression_Plugin_Type(struct {}),
		) -> Error {
			plugin := plugin
			container_of(registrar, Host, "plugin_registrar").called = table.name
			support.erased_destroy(&plugin)
			return nil
		},
		add_projection_plugin = proc(
			registrar: ^Plugin_Registrar,
			plugin: support.Erased,
			table: ^Projection_Plugin_Type(struct {}),
		) -> Error {
			plugin := plugin
			container_of(registrar, Host, "plugin_registrar").called = table.desc((^struct{})(plugin.ptr)).name
			support.erased_destroy(&plugin)
			return nil
		},
		add_member_plugin = proc(
			registrar: ^Plugin_Registrar,
			member: support.Erased,
			table: ^Style_Member_Type(struct {}),
		) -> Error {
			member := member
			container_of(registrar, Host, "plugin_registrar").called = table.name
			support.erased_destroy(&member)
			return nil
		},
		add_feature_transform_plugin = proc(
			registrar: ^Plugin_Registrar,
			transform: support.Erased,
			table: ^Feature_Transform_Type(struct {}),
		) -> Error {
			transform := transform
			container_of(registrar, Host, "plugin_registrar").called = table.name
			support.erased_destroy(&transform)
			return failed()
		},
	}
	host := Host {
		plugin_registrar = {vtable = &vtable},
	}
	drops: int
	expression := Expression_Plugin_Type(Plugin) {
		name    = "expression",
		destroy = destroy,
	}
	err := plugin_registrar_add_expression_plugin(&host.plugin_registrar, Plugin{&drops}, &expression)
	testing.expect(t, err == nil && host.called == "expression" && drops == 1)
	projection := Projection_Plugin_Type(Plugin) {
		desc = proc(plugin: ^Plugin) -> Projection_Desc {return {name = "projection" if plugin.drops^ == 1 else ""}},
		destroy = destroy,
	}
	err = plugin_registrar_add_projection_plugin(&host.plugin_registrar, Plugin{&drops}, &projection)
	testing.expect(t, err == nil && host.called == "projection" && drops == 2)
	member := Style_Member_Type(Plugin) {
		name    = "member",
		destroy = destroy,
	}
	err = plugin_registrar_add_member_plugin(&host.plugin_registrar, Plugin{&drops}, &member)
	testing.expect(t, err == nil && host.called == "member" && drops == 3)
	transform := Feature_Transform_Type(Plugin) {
		name    = "transform",
		destroy = destroy,
	}
	err = plugin_registrar_add_feature_transform_plugin(&host.plugin_registrar, Plugin{&drops}, &transform)
	testing.expect(t, error_equal(err, failed()) && host.called == "transform" && drops == 4)
}

@(test)
port__types__constants_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, COLOR_BLACK, Color{r = 0.0, g = 0.0, b = 0.0, a = 1.0})
	testing.expect_value(t, COLOR_WHITE, Color{r = 1.0, g = 1.0, b = 1.0, a = 1.0})
	testing.expect_value(t, COLOR_TRANSPARENT, Color{})
	testing.expect_value(t, COLOR_NONE, Color{r = f32(0hff7fffff)})
	// The sets' bits, which cross the plugin ABI.
	testing.expect_value(
		t,
		[4]Render_Passes{{}, {.Opaque}, {.Translucent}, RENDER_PASSES_ALL},
		transmute([4]Render_Passes)[4]u32{0, 1, 2, 3},
	)
	testing.expect_value(
		t,
		[6]Tile_Changes{{}, {.Paint}, {.Opacity}, {.Dynamic}, {.Sort}, TILE_CHANGES_ALL},
		transmute([6]Tile_Changes)[6]u32{0, 1, 2, 4, 8, 15},
	)
	testing.expect_value(
		t,
		[6]Expr_Capabilities{{}, {.Camera}, {.Host}, {.Tile}, {.Feature}, EXPR_CAPABILITIES_ALL},
		transmute([6]Expr_Capabilities)[6]u32{0, 1, 2, 4, 8, 15},
	)
	testing.expect_value(
		t,
		[4]Resource_Use{{}, {.Draw}, {.Layout}, RESOURCE_USE_ALL},
		transmute([4]Resource_Use)[4]u32{0, 1, 2, 3},
	)
	testing.expect_value(t, TILE_EXTENT, 8192)
	testing.expect_value(t, MAX_TEXTURES, 3)

	// `to_premultiplied` clamps each channel at both ends.
	testing.expect_value(t, color_to_premultiplied({3.0, 3.0, 3.0, 1.0}), [4]f32{1.0, 1.0, 1.0, 1.0})
	testing.expect(t, !crs_bounds_is_valid({{0.0, 1.0}, {1.0, 1.0}}))
}

@(test)
port__expression__drops_leave_the_zero_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	type := expr_type_array(expr_type_array(Expr_Type_Color{}))
	expr_type_destroy(&type)
	expr_type_destroy(&type)
	_, is_null := type.(Expr_Type_Null)
	testing.expect(t, is_null)

	fixed := make([dynamic]Expr_Type)
	append(&fixed, expr_type_array(Expr_Type_Color{}))
	desc := Expr_Overload_Desc {
		params = fixed,
		result = expr_type_array(Expr_Type_Null{}),
	}
	desc.capabilities = EXPR_CAPABILITIES_ALL
	other_fixed := make([dynamic]Expr_Type)
	append(&other_fixed, Expr_Type(Expr_Type_Color{}))
	other: Expr_Params = other_fixed
	// Of one length, but of other types.
	testing.expect(t, !expr_params_equal(&desc.params, &other))
	testing.expect(t, !expr_params_equal(&other, &desc.params))
	expr_params_destroy(&other)
	expr_params_destroy(&other)
	zero, is_fixed := other.([dynamic]Expr_Type)
	testing.expect(t, is_fixed && raw_data(zero) == nil)
	expr_overload_desc_destroy(&desc)
	expr_overload_desc_destroy(&desc)
	zero, is_fixed = desc.params.([dynamic]Expr_Type)
	testing.expect(t, is_fixed && raw_data(zero) == nil)
	_, is_null = desc.result.(Expr_Type_Null)
	testing.expect(t, is_null)
	testing.expect_value(t, desc.capabilities, Expr_Capabilities{})

	value := expr_value_from_string("a")
	expr_value_destroy(&value)
	expr_value_destroy(&value)
	_, is_null_value := value.(Expr_Value_Null)
	testing.expect(t, is_null_value)
	a, b: Expr_Value = Expr_Value_String("a"), Expr_Value_String("b")
	testing.expect(t, !expr_value_equal(&a, &b))
	a, b = Expr_Value_Json("1"), Expr_Value_Json("2")
	testing.expect(t, !expr_value_equal(&a, &b))

	text := strings.builder_make(context.temp_allocator)
	error_format(&text, nil)
	testing.expect_value(t, strings.to_string(text), "")
}

@(test)
port__layer__descriptors_start_with_rusts_defaults :: proc(t: ^testing.T) {
	testkit.begin(t)
	descs := [?]Property_Desc {
		property_desc_paint("p", [2]f32{1.0, 2.0}),
		property_desc_paint_data_driven("p", "a_p", [2]f32{1.0, 2.0}),
		property_desc_layout("p", [2]f32{1.0, 2.0}),
		property_desc_layout_data_driven("p", [2]f32{1.0, 2.0}),
	}
	for desc, i in descs {
		default, ok := desc.default.([2]f32)
		testing.expectf(t, ok && default == [2]f32{1.0, 2.0}, "%d", i)
	}
	desc := Layer_Desc {
		name  = "l",
		input = .Geometry_Tiles,
	}
	testing.expect_value(t, desc.name, "l")
	testing.expect_value(t, desc.input, Layer_Input.Geometry_Tiles)
	testing.expect_value(t, desc.tile_order, Tile_Order.By_Id)
	testing.expect_value(t, desc.terrain_mode, Terrain_Mode.Flat)
	testing.expect_value(t, len(desc.properties), 0)
	testing.expect(t, !desc.is_volume && !desc.reports_content_elevation)
	testing.expect(t, !desc.reads_style_images && !desc.participates_in_placement)
}

@(test)
port__layer__prepare_visits_its_first_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	vtable := Prepare_Cx_Read_Backend_VTable {
		tile_count = proc(_: ^Prepare_Cx_Read_Backend) -> int {return 1},
		tile = proc(_: ^Prepare_Cx_Read_Backend, index: int) -> ^Tile {
			@(static) tile: Tile
			return &tile if index == 0 else nil
		},
	}
	backend := Prepare_Cx_Read_Backend {
		vtable = &vtable,
	}
	cx := Prepare_Cx(int) {
		ro = &backend,
	}
	it := prepare_cx_tiles(&cx)
	_, ok := prepare_cx_tiles_next(&it)
	testing.expect(t, ok)
	_, ok = prepare_cx_tiles_next(&it)
	testing.expect(t, !ok)
}

@(test)
port__extension__empty_handles_and_infos_drop_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	expr := compiled_expr_from_handle(f32, nil)
	compiled_expr_destroy(&expr)
	testing.expect(t, compiled_expr_constant_value(&expr) != nil) // The zero value.
	text := Feature_Id("a")
	info := Transform_Feature_Info {
		id = feature_id_clone(&text),
	}
	transform_feature_info_destroy(&info)
	transform_feature_info_destroy(&info)
	testing.expect_value(t, info.id, nil)
}

// A host that keeps the layer plugin it is given.
Layer_Host :: struct {
	plugin_registrar: Plugin_Registrar,
	plugin:           support.Erased, // Owned.
	table:            ^Layer_Plugin_Type(struct {}, support.Erased, support.Erased), // Borrowed: valid while `plugin` lives.
}

layer_host_take :: proc(host: ^Layer_Host, plugin: $P, table: ^Layer_Plugin_Type(P, $I, $R)) -> Error {
	vtable := Plugin_Registrar_VTable {
		add_layer_plugin = proc(
			registrar: ^Plugin_Registrar,
			plugin: support.Erased,
			table: ^Layer_Plugin_Type(struct {}, support.Erased, support.Erased),
		) -> Error {
			host := container_of(registrar, Layer_Host, "plugin_registrar")
			host.plugin, host.table = plugin, table
			return nil
		},
	}
	host.plugin_registrar.vtable = &vtable
	defer host.plugin_registrar.vtable = nil
	return plugin_registrar_add_layer_plugin(&host.plugin_registrar, plugin, table)
}

@(test)
port__extension__a_layers_optional_hooks_reach_its_instance :: proc(t: ^testing.T) {
	testkit.begin(t)
	Plugin :: struct {
		fade: u64,
	}
	Instance :: struct {
		update, hit_frame, lend: rawptr,
		distance:                f64,
	}
	instance_type := Layer_Instance_Type(Instance, u32) {
		evaluate = proc(_: ^Instance, _: ^Evaluate_Cx) -> Evaluation {return {}},
		update = proc(instance: ^Instance, cx: ^Update_Cx) {instance.update = cx},
		hit = proc(instance: ^Instance, _: ^Hit_Cx) -> Hit {return instance.distance},
		hit_frame = proc(instance: ^Instance, cx: ^Frame_Query_Cx) {instance.hit_frame = cx},
		lend = proc(instance: ^Instance, params: ^Lend_Parameters) {instance.lend = params},
	}
	table := Layer_Plugin_Type(Plugin, Instance, u32) {
		instance_type = &instance_type,
		desc = proc(_: ^Plugin) -> Layer_Desc {return {}},
		create_instance = proc(_: ^Plugin, _: ^Evaluated_Layer) -> (instance: Instance, err: Error) {
			return {distance = 2.5}, nil
		},
		tile_fade_ns = proc(plugin: ^Plugin, _: ^Evaluated_Layer) -> u64 {return plugin.fade},
	}
	host: Layer_Host
	testing.expect(t, layer_host_take(&host, Plugin{fade = 7}, &table) == nil)
	defer support.erased_destroy(&host.plugin)
	plugin, is_plugin := support.erased_get(host.plugin, Plugin)
	testing.expect(t, is_plugin && plugin.fade == 7)
	testing.expect_value(t, host.table.tile_fade_ns((^struct{})(host.plugin.ptr), {}), 7)

	boxed, err := host.table.create_instance((^struct{})(host.plugin.ptr), {})
	testing.expect(t, err == nil)
	defer support.erased_destroy(&boxed)
	instance, is_instance := support.erased_get(boxed, Instance)
	testing.expect(t, is_instance)
	type := host.table.instance_type
	testing.expect(t, type.create_tile_resources == nil && type.prepare == nil)
	update_cx: Update_Cx
	type.update(&boxed, &update_cx)
	testing.expect(t, instance.update == &update_cx)
	testing.expect_value(t, type.hit(&boxed, {}), Hit(2.5))
	query_cx: Frame_Query_Cx
	type.hit_frame(&boxed, &query_cx)
	testing.expect(t, instance.hit_frame == &query_cx)
	params: Lend_Parameters
	type.lend(&boxed, &params)
	testing.expect(t, instance.lend == &params)
}

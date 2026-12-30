#+test
#+private file
package mln_gfx

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "mln:support"
import "mln:support/testkit"

// Each test makes its programs as locals: a key tells programs apart by address.

program :: proc(name: string) -> Program {
	return Program {
		name = name,
		buffers = {},
		paint_params = nil,
		projection = .None,
		clip_layer_depth = false,
		attributes = {},
		instance_attributes = {},
		textures = {},
		properties = {},
		defines = {},
		sources = SOURCES_NONE,
	}
}

// Each define of `key` as its text, `NAME` or `NAME=value`, in temp memory.
defines :: proc(key: ^Shader_Key) -> []string {
	text :: proc(define: Define_Value) -> string {
		if define.value == "" {
			return define.name
		}
		return fmt.tprintf("%s=%s", define.name, define.value)
	}
	values := shader_key_define_values(key, context.temp_allocator)
	texts := make([]string, len(values), context.temp_allocator)
	for value, i in values {
		texts[i] = text(value)
	}
	return texts
}

expect_defines :: proc(t: ^testing.T, got: []string, want: []string, loc := #caller_location) {
	testing.expectf(t, slice.equal(got, want), "%v != %v", got, want, loc = loc)
}

// Ends the test on an error. Takes ownership of `key`.
with_named :: proc(t: ^testing.T, key: Shader_Key, name, value: string, loc := #caller_location) -> Shader_Key {
	named, err := shader_key_with_named_define(key, name, value)
	if err != nil {
		testing.fail_now(t, error_text(err), loc)
	}
	return named
}

// The message of `err`, the error of `shader_key_with_named_define`. Ends the
// test on success. Takes ownership of `key`.
refused_text :: proc(t: ^testing.T, key: Shader_Key, err: Invalid_Define, loc := #caller_location) -> string {
	key := key
	shader_key_destroy(&key)
	if err == nil {
		testing.fail_now(t, "called `Result::unwrap_err()` on an `Ok` value", loc)
	}
	return error_text(err)
}

// The message of `err`, in temp memory.
error_text :: proc(err: Invalid_Define) -> string {
	b := strings.builder_make(context.temp_allocator)
	invalid_define_format(&b, err)
	return strings.to_string(b)
}

// Ends the test where `p` doesn't declare the define.
declared_define :: proc(t: ^testing.T, p: ^Program, name: string, loc := #caller_location) -> Define {
	define, ok := program_define(p, name)
	if !ok {
		testing.fail_now(t, "the program declares no define of the name", loc)
	}
	return define
}

@(test)
gpu__tests__sample_counts_resolve_clamps_down_to_supported :: proc(t: ^testing.T) {
	testkit.begin(t)
	one_four := Sample_Counts{.One, .Four}
	testing.expect_value(t, sample_counts_resolve(one_four, 0), 1)
	testing.expect_value(t, sample_counts_resolve(one_four, 1), 1)
	testing.expect_value(t, sample_counts_resolve(one_four, 2), 1)
	testing.expect_value(t, sample_counts_resolve(one_four, 3), 1)
	testing.expect_value(t, sample_counts_resolve(one_four, 4), 4)
	testing.expect_value(t, sample_counts_resolve(one_four, 8), 4)
	testing.expect_value(t, sample_counts_resolve(one_four, max(u32)), 4)

	one_two_four := Sample_Counts{.One, .Two, .Four}
	testing.expect_value(t, sample_counts_resolve(one_two_four, 2), 2)
	testing.expect_value(t, sample_counts_resolve(one_two_four, 3), 2)
	testing.expect_value(t, sample_counts_resolve(one_two_four, 4), 4)
	testing.expect_value(t, sample_counts_resolve(one_two_four, 8), 4)

	testing.expect_value(t, sample_counts_resolve({.One}, 4), 1)
	testing.expect(t, sample_counts_contains(one_four, 4))
	testing.expect(t, !sample_counts_contains(one_four, 2))
	testing.expect(t, !sample_counts_contains(one_four, 3))
	testing.expect(t, !sample_counts_contains(one_four, 5))
}

@(test)
gpu__tests__a_define_has_one_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	p := program("P")
	key := with_named(t, Shader_Key{program = &p}, "A", "1")
	other, refused := shader_key_with_named_define(key, "A", "2")
	defer shader_key_destroy(&other)
	testing.expect(t, refused != nil)
}

@(test)
gpu__tests__named_defines_ignore_order_and_repeats :: proc(t: ^testing.T) {
	testkit.begin(t)
	p := program("P")
	key := with_named(t, Shader_Key{program = &p}, "B", "")
	key = with_named(t, with_named(t, key, "A", ""), "B", "")
	defer shader_key_destroy(&key)
	expected := with_named(t, with_named(t, Shader_Key{program = &p}, "A", ""), "B", "")
	defer shader_key_destroy(&expected)
	testing.expect(t, shader_key_equal(&key, &expected))
	expect_defines(t, defines(&key), {"A", "B"})
}

@(test)
gpu__tests__shader_keys_of_two_programs_differ :: proc(t: ^testing.T) {
	testkit.begin(t)
	p := program("P")
	q := program("Q")
	of_p := Shader_Key {
		program = &p,
	}
	defer shader_key_destroy(&of_p)
	of_q := Shader_Key {
		program = &q,
	}
	defer shader_key_destroy(&of_q)
	testing.expect(t, !shader_key_equal(&of_p, &of_q))
}

@(test)
gpu__tests__a_program_that_clips_to_its_layers_depth_always_defines_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	p := program("P")
	clipped := program("CLIPPED")
	clipped.clip_layer_depth = true
	of_p := Shader_Key {
		program = &p,
	}
	defer shader_key_destroy(&of_p)
	expect_defines(t, defines(&of_p), {})
	of_clipped := Shader_Key {
		program = &clipped,
	}
	defer shader_key_destroy(&of_clipped)
	expect_defines(t, defines(&of_clipped), {"CLIP_LAYER_DEPTH"})
}

@(test)
gpu__tests__a_variant_defines_its_projection :: proc(t: ^testing.T) {
	testkit.begin(t)
	p := program("P")
	mercator := Shader_Key {
		program    = &p,
		projection = .Mercator,
		uniforms   = Property_Set(0),
	}
	defer shader_key_destroy(&mercator)
	expect_defines(t, defines(&mercator), {})
	globe := Shader_Key {
		program    = &p,
		projection = .Globe,
		uniforms   = Property_Set(0),
	}
	defer shader_key_destroy(&globe)
	expect_defines(t, defines(&globe), {"PROJECTION_GLOBE"})
	terrain := Shader_Key {
		program    = &p,
		projection = .Terrain,
		uniforms   = Property_Set(0),
	}
	defer shader_key_destroy(&terrain)
	expect_defines(t, defines(&terrain), {"TERRAIN"})
	globe_terrain := Shader_Key {
		program    = &p,
		projection = .Globe_Terrain,
		uniforms   = Property_Set(0),
	}
	defer shader_key_destroy(&globe_terrain)
	expect_defines(t, defines(&globe_terrain), {"PROJECTION_GLOBE", "TERRAIN"})
}

@(test)
gpu__tests__a_variant_defines_the_uniforms_it_reads_in_text_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	properties := [3]Property{"color", "opacity", "arc"}
	p := program("P")
	p.properties = properties[:]
	none := Shader_Key {
		program    = &p,
		projection = .Mercator,
		uniforms   = Property_Set(0),
	}
	defer shader_key_destroy(&none)
	expect_defines(t, defines(&none), {})
	not_color := property_set_of(&p, proc(property: ^Property) -> bool {
		return property^ != "color"
	})
	some := Shader_Key {
		program    = &p,
		projection = .Mercator,
		uniforms   = not_color,
	}
	defer shader_key_destroy(&some)
	expect_defines(t, defines(&some), {"HAS_UNIFORM_u_arc", "HAS_UNIFORM_u_opacity"})
	every := property_set_of(&p, proc(property: ^Property) -> bool {
		return true
	})
	all := Shader_Key {
		program    = &p,
		projection = .Mercator,
		uniforms   = every,
	}
	defer shader_key_destroy(&all)
	expect_defines(t, defines(&all), {"HAS_UNIFORM_u_arc", "HAS_UNIFORM_u_color", "HAS_UNIFORM_u_opacity"})
}

@(test)
gpu__tests__declared_defines_join_a_variants_in_text_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	p := program("P")
	p.clip_layer_depth = true
	p.defines = {"ELEVATION_COLOR", "TILE_CLIP"}
	key := Shader_Key {
		program    = &p,
		projection = .Globe_Terrain,
		uniforms   = Property_Set(0),
	}
	key = shader_key_with_define(
		shader_key_with_define(key, declared_define(t, &p, "TILE_CLIP")),
		declared_define(t, &p, "ELEVATION_COLOR"),
	)
	defer shader_key_destroy(&key)
	expect_defines(
		t,
		defines(&key),
		{"CLIP_LAYER_DEPTH", "ELEVATION_COLOR", "PROJECTION_GLOBE", "TERRAIN", "TILE_CLIP"},
	)
}

@(test)
gpu__tests__declared_defines_ignore_order_and_repeats :: proc(t: ^testing.T) {
	testkit.begin(t)
	p := program("P")
	p.defines = {"ELEVATION_COLOR", "TILE_CLIP"}
	tile_clip, elevation_color := declared_define(t, &p, "TILE_CLIP"), declared_define(t, &p, "ELEVATION_COLOR")
	a := shader_key_with_define(shader_key_with_define(Shader_Key{program = &p}, tile_clip), elevation_color)
	defer shader_key_destroy(&a)
	b := shader_key_with_define(
		shader_key_with_define(shader_key_with_define(Shader_Key{program = &p}, elevation_color), tile_clip),
		tile_clip,
	)
	defer shader_key_destroy(&b)
	testing.expect(t, shader_key_equal(&a, &b))
}

@(test)
gpu__tests__a_declared_define_may_be_added_by_its_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	p := program("P")
	p.defines = {"TILE_CLIP"}
	named := with_named(t, Shader_Key{program = &p}, "TILE_CLIP", "")
	defer shader_key_destroy(&named)
	declared := shader_key_with_define(Shader_Key{program = &p}, declared_define(t, &p, "TILE_CLIP"))
	defer shader_key_destroy(&declared)
	testing.expect(t, shader_key_equal(&named, &declared))
}

@(test)
gpu__tests__setting_a_define_says_whether_the_key_changed :: proc(t: ^testing.T) {
	testkit.begin(t)
	p := program("P")
	p.defines = {"TILE_CLIP"}
	tile_clip := declared_define(t, &p, "TILE_CLIP")
	toggled := Shader_Key {
		program = &p,
	}
	defer shader_key_destroy(&toggled)
	testing.expect(t, shader_key_set_define(&toggled, tile_clip, true))
	testing.expect(t, !shader_key_set_define(&toggled, tile_clip, true))
	testing.expect(t, shader_key_set_define(&toggled, tile_clip, false))
	fresh := Shader_Key {
		program = &p,
	}
	defer shader_key_destroy(&fresh)
	testing.expect(t, shader_key_equal(&toggled, &fresh))
}

@(test)
gpu__tests__another_programs_define_leaves_a_key_alone :: proc(t: ^testing.T) {
	testkit.begin(t)
	p := program("P")
	p.defines = {"TILE_CLIP"}
	q := program("Q")
	key := Shader_Key {
		program = &q,
	}
	defer shader_key_destroy(&key)
	testing.expect(t, !shader_key_set_define(&key, declared_define(t, &p, "TILE_CLIP"), true))
	fresh := Shader_Key {
		program = &q,
	}
	defer shader_key_destroy(&fresh)
	testing.expect(t, shader_key_equal(&key, &fresh))
}

@(test)
gpu__tests__a_named_define_joins_the_keys_defines_with_its_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	p := program("P")
	key := Shader_Key {
		program    = &p,
		projection = .Terrain,
		uniforms   = Property_Set(0),
	}
	key = with_named(t, with_named(t, key, "ZZZ", ""), "FOO", "1")
	defer shader_key_destroy(&key)
	expect_defines(t, defines(&key), {"FOO=1", "TERRAIN", "ZZZ"})
}

@(test)
gpu__tests__a_named_define_must_not_be_one_the_engine_sets :: proc(t: ^testing.T) {
	testkit.begin(t)
	p := program("P")
	refused :: proc(t: ^testing.T, p: ^Program, name, value: string, loc := #caller_location) -> string {
		key, err := shader_key_with_named_define(Shader_Key{program = p}, name, value)
		return refused_text(t, key, err, loc)
	}
	testing.expect_value(t, refused(t, &p, "TERRAIN", ""), `invalid define "TERRAIN": the engine sets it`)
	testing.expect_value(
		t,
		refused(t, &p, "PROJECTION_GLOBE", ""),
		`invalid define "PROJECTION_GLOBE": the engine sets it`,
	)
	testing.expect_value(
		t,
		refused(t, &p, "CLIP_LAYER_DEPTH", ""),
		`invalid define "CLIP_LAYER_DEPTH": the engine sets it`,
	)
	testing.expect_value(
		t,
		refused(t, &p, "HAS_UNIFORM_u_color", ""),
		`invalid define "HAS_UNIFORM_u_color": the engine sets it`,
	)
	ratio := with_named(t, Shader_Key{program = &p}, "DEVICE_PIXEL_RATIO", "3.0")
	defer shader_key_destroy(&ratio)
	expect_defines(t, defines(&ratio), {"DEVICE_PIXEL_RATIO=3.0"})
}

@(test)
gpu__tests__a_named_define_must_be_an_identifier :: proc(t: ^testing.T) {
	testkit.begin(t)
	p := program("P")
	refused :: proc(t: ^testing.T, p: ^Program, name: string, loc := #caller_location) -> string {
		key, err := shader_key_with_named_define(Shader_Key{program = p}, name, "")
		return refused_text(t, key, err, loc)
	}
	testing.expect_value(t, refused(t, &p, ""), `invalid define "": not an identifier`)
	testing.expect_value(t, refused(t, &p, "FOO BAR"), `invalid define "FOO BAR": not an identifier`)
	testing.expect_value(t, refused(t, &p, "FOO=1"), `invalid define "FOO=1": not an identifier`)
	testing.expect_value(t, refused(t, &p, "1FOO"), `invalid define "1FOO": not an identifier`)
}

@(test)
gpu__tests__a_named_defines_value_must_not_span_lines :: proc(t: ^testing.T) {
	testkit.begin(t)
	p := program("P")
	key, err := shader_key_with_named_define(Shader_Key{program = &p}, "FOO", "1\n#define TERRAIN")
	refused := refused_text(t, key, err)
	testing.expect_value(t, refused, `invalid define "FOO": its value spans lines`)
}

@(test)
gpu__tests__a_declared_define_takes_no_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	p := program("P")
	p.defines = {"TILE_CLIP"}
	key, err := shader_key_with_named_define(Shader_Key{program = &p}, "TILE_CLIP", "1")
	refused := refused_text(t, key, err)
	testing.expect_value(t, refused, `invalid define "TILE_CLIP": the program declares it without a value`)
}

@(test)
gpu__tests__a_variant_includes_the_items_of_each_define_it_compiles_with :: proc(t: ^testing.T) {
	testkit.begin(t)
	properties := [2]Property{"color", "arc"}
	p := program("P")
	p.clip_layer_depth = true
	p.properties = properties[:]
	p.defines = {"ELEVATION_COLOR", "TILE_CLIP"}
	color := property_set_of(&p, proc(property: ^Property) -> bool {
		return property^ == "color"
	})
	key := Shader_Key {
		program    = &p,
		projection = .Globe,
		uniforms   = color,
	}
	key = with_named(t, shader_key_with_define(key, declared_define(t, &p, "TILE_CLIP")), "FOO", "1")
	defer shader_key_destroy(&key)
	testing.expect(t, shader_key_includes(&key, Variants("PROJECTION_GLOBE")))
	testing.expect(t, !shader_key_includes(&key, Variants("TERRAIN")))
	testing.expect(t, shader_key_includes(&key, Variants("CLIP_LAYER_DEPTH")))
	testing.expect(t, shader_key_includes(&key, Variants("HAS_UNIFORM_u_color")))
	testing.expect(t, !shader_key_includes(&key, Variants("HAS_UNIFORM_u_arc")))
	testing.expect(t, shader_key_includes(&key, Variants("TILE_CLIP")))
	testing.expect(t, !shader_key_includes(&key, Variants("ELEVATION_COLOR")))
	testing.expect(t, shader_key_includes(&key, Variants("FOO")))
	testing.expect(t, !shader_key_includes(&key, Variants("BAR")))
}

@(test)
gpu__tests__texture_writes_fit_their_region_and_texture :: proc(t: ^testing.T) {
	testkit.begin(t)
	size := Size {
		width  = 4,
		height = 2,
	}
	region := Texture_Region {
		x = 1,
		y = 0,
		size = Size{width = 3, height = 2},
	}
	data24: [24]u8
	data20: [20]u8
	bytes_per_row, err := texture_region_write_bytes_per_row(&region, size, .Rgba8_Unorm, data24[:])
	testing.expect(t, err == nil && bytes_per_row == 12)
	_, err = texture_region_write_bytes_per_row(&region, size, .Rgba8_Unorm, data20[:])
	testing.expect(t, err != nil)
	_, err = texture_region_write_bytes_per_row(&region, size, .Depth32_Float, data24[:])
	testing.expect(t, err != nil)
	past := region
	past.x = 2
	_, err = texture_region_write_bytes_per_row(&past, size, .Rgba8_Unorm, data24[:])
	testing.expect(t, err != nil)
}

@(test)
gpu__tests__a_disabled_stencil_mode_leaves_the_stencil_alone :: proc(t: ^testing.T) {
	testkit.begin(t)
	disabled := STENCIL_MODE_DISABLED
	disabled_state := stencil_state_from_stencil_mode(&disabled)
	testing.expect(t, stencil_state_is_disabled(&disabled_state))
	masked := STENCIL_MODE_DISABLED
	masked.mask = 0xFF
	masked_state := stencil_state_from_stencil_mode(&masked)
	testing.expect(t, !stencil_state_is_disabled(&masked_state))
}

@(test)
gpu__tests__with_owner_preserves_weak_tracking_and_drops_owners_after_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The names of the destroyed values.
	Order :: struct {
		using arc: support.Arc,
		mutex:     sync.Mutex,
		entries:   [dynamic]string, // guarded by mutex
	}
	order_destroy :: proc(self: ^Order) {
		delete(self.entries)
	}
	Destroy_Order :: struct {
		order: ^Order, // Strong.
		name:  string,
	}
	// Notes the order its values are destroyed in.
	destroy_order_destroy :: proc(self: ^Destroy_Order) {
		sync.mutex_lock(&self.order.mutex)
		append(&self.order.entries, self.name)
		sync.mutex_unlock(&self.order.mutex)
		support.arc_release(self.order)
	}

	order := support.arc_create(Order{entries = make([dynamic]string)}, order_destroy)
	defer support.arc_release(order)
	image := gpu_image_create(Destroy_Order{support.arc_clone(order), "source"}, destroy_order_destroy)
	weak := support.arc_downgrade(image)
	defer support.weak_release(&weak)
	owner := support.arc_erased_create(
		support.erased_make(Destroy_Order{support.arc_clone(order), "owner"}, destroy_order_destroy),
	)
	decorated := gpu_image_with_owner(image, owner)
	image = {}
	testing.expect(t, weak_gpu_image_is_live(&weak))
	upgraded := support.weak_upgrade(weak)
	if upgraded == nil {
		support.arc_release(decorated)
		testing.fail_now(t, "weak handle must stay attached after with_owner")
	}
	testing.expect(t, decorated == upgraded)
	support.arc_release(decorated)
	testing.expect(t, weak_gpu_image_is_live(&weak))
	sync.mutex_lock(&order.mutex)
	testing.expect(t, len(order.entries) == 0)
	sync.mutex_unlock(&order.mutex)
	support.arc_release(upgraded)
	testing.expect(t, !weak_gpu_image_is_live(&weak))
	sync.mutex_lock(&order.mutex)
	testing.expectf(
		t,
		slice.equal(order.entries[:], []string{"source", "owner"}),
		"%v != [source owner]",
		order.entries,
	)
	sync.mutex_unlock(&order.mutex)
}

@(test)
port__gpu__gpu_error_debug_format_writes_rusts_derived_debug :: proc(t: ^testing.T) {
	testkit.begin(t)
	b := strings.builder_make(context.temp_allocator)
	cases := [?]struct {
		err:  Gpu_Error,
		want: string,
	} {
		{Gpu_Error_Unknown_Id("buffer"), `UnknownId("buffer")`},
		{Gpu_Error_In_Use("texture"), `InUse("texture")`},
		{Gpu_Error_Unsupported("format"), `Unsupported("format")`},
		{Gpu_Error_Invalid("a \"b\"\n"), `Invalid("a \"b\"\n")`},
		{Gpu_Error_Out_Of_Memory("page"), `OutOfMemory("page")`},
		{nil, ""},
	}
	for c in cases {
		strings.builder_reset(&b)
		gpu_error_debug_format(&b, c.err)
		testing.expect_value(t, strings.to_string(b), c.want)
	}
}

@(test)
port__gpu__texture_region_debug_format_writes_rusts_derived_debug :: proc(t: ^testing.T) {
	testkit.begin(t)
	b := strings.builder_make(context.temp_allocator)
	texture_region_debug_format(&b, Texture_Region{x = 1, y = 2, size = {width = 3, height = 0}})
	testing.expect_value(t, strings.to_string(b), "TextureRegion { x: 1, y: 2, size: Size { width: 3, height: 0 } }")
}

@(test)
port__gpu__shader_key_debug_format_writes_rusts_derived_debug :: proc(t: ^testing.T) {
	testkit.begin(t)
	p := program("FillShader")
	p.properties = {"color", "opacity"}
	p.defines = {"DECLARED"}
	b := strings.builder_make(context.temp_allocator)
	plain := Shader_Key {
		program = &p,
	}
	defer shader_key_destroy(&plain)
	shader_key_debug_format(&b, &plain)
	testing.expect_value(
		t,
		strings.to_string(b),
		"ShaderKey { program: FillShader, projection: Mercator, uniforms: PropertySet(0), defines: 0, named: None }",
	)
	uniforms := property_set_of(&p, proc(property: ^Property) -> bool {
			return property^ == "opacity"
		})
	key := Shader_Key {
		program    = &p,
		projection = .Globe,
		uniforms   = uniforms,
	}
	key = with_named(t, key, "DECLARED", "")
	key = with_named(t, key, "B", `a "b"`)
	key = with_named(t, key, "A", "")
	defer shader_key_destroy(&key)
	strings.builder_reset(&b)
	shader_key_debug_format(&b, &key)
	testing.expect_value(
		t,
		strings.to_string(b),
		`ShaderKey { program: FillShader, projection: Globe, uniforms: PropertySet(2), defines: 1, named: Some([NamedDefine { name: "A", value: "" }, NamedDefine { name: "B", value: "a \"b\"" }]) }`,
	)
}

@(test)
port__gpu__pipeline_key_debug_format_writes_rusts_derived_debug :: proc(t: ^testing.T) {
	testkit.begin(t)
	key := Pipeline_Key {
		vertex_buffers = make([dynamic]Vertex_Buffer_Layout),
		state = {
			primitive = .Triangles,
			cull = CULL_FACE_MODE_BACK_CCW,
			blend = Blend_Function_Add{src_factor = .One, dst_factor = .One_Minus_Src_Alpha},
			color_mask = {r = true, g = true, b = false, a = true},
			depth = {compare = .Less_Equal, write = true},
			stencil = {
				test = Test_Greater_Equal{mask = 255},
				write_mask = 15,
				fail = .Keep,
				depth_fail = .Increment_Wrap,
				pass = .Replace,
			},
		},
		targets = {color = .Rgba8_Unorm, depth_stencil = .Depth32_Float_Stencil8, sample_count = 1},
	}
	defer pipeline_key_destroy(&key)
	attributes := make([dynamic]Vertex_Attribute)
	append(&attributes, Vertex_Attribute{0, .Short2, 0}, Vertex_Attribute{1, .Float, 4})
	append(&key.vertex_buffers, Vertex_Buffer_Layout{stride = 8, step = .Vertex, attributes = attributes})
	append(&key.vertex_buffers, Vertex_Buffer_Layout{stride = 4, step = .Instance})
	b := strings.builder_make(context.temp_allocator)
	pipeline_key_debug_format(&b, &key)
	testing.expect_value(
		t,
		strings.to_string(b),
		"PipelineKey { shader: ShaderId(IdData { slot: null, map: 0 }), vertex_buffers: [VertexBufferLayout { stride: 8, step: Vertex, attributes: [VertexAttribute { location: 0, format: Short2, offset: 0 }, VertexAttribute { location: 1, format: Float, offset: 4 }] }, VertexBufferLayout { stride: 4, step: Instance, attributes: [] }], state: FixedState { primitive: Triangles, cull: CullFaceMode { enabled: true, side: Back, winding: CounterClockwise }, blend: Add(LinearBlend { src_factor: One, dst_factor: OneMinusSrcAlpha }), color_mask: Mask { r: true, g: true, b: false, a: true }, depth: DepthState { compare: LessEqual, write: true }, stencil: StencilState { test: GreaterEqual { mask: 255 }, write_mask: 15, fail: Keep, depth_fail: IncrementWrap, pass: Replace } }, targets: TargetFormats { color: Some(Rgba8Unorm), depth_stencil: Some(Depth32FloatStencil8), sample_count: 1 } }",
	)
	key.state.blend = Blend_Function_Max{}
	key.state.stencil.test = Test_Always{}
	key.targets = {}
	strings.builder_reset(&b)
	pipeline_key_debug_format(&b, &key)
	text := strings.to_string(b)
	testing.expect(
		t,
		strings.has_suffix(
			text,
			", blend: Max, color_mask: Mask { r: true, g: true, b: false, a: true }, depth: DepthState { compare: LessEqual, write: true }, stencil: StencilState { test: Always, write_mask: 15, fail: Keep, depth_fail: IncrementWrap, pass: Replace } }, targets: TargetFormats { color: None, depth_stencil: None, sample_count: 0 } }",
		),
		text,
	)
}

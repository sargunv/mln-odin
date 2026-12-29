#+test
#+private file
package mln_builtins

// feature: bench
import "core:slice"
@(require) import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
// feature: bench
@(require) import mln_style "mln:style"
// feature: bench
@(require) import "mln:support"
import "mln:support/testkit"
// feature: bench
@(require) import serde_json "mln:third_party/serde_json"

// A tile's fill, without a pattern, of one triangle, built `opaque` or
// not, reading `color` and `opacity` from uniforms (`uniform_paint`) or
// per-vertex attributes. Free it with `fill_tile_destroy`.
fill_tile :: proc(res: ^mln_engine.Resources, uniform_paint: bool, opaque: bool) -> Fill_Tile {
	shader := mln_engine.resources_shader_key(res, &programs_fill, mln_engine.Uniforms{}, .Mercator)
	geometry := Fill_Geometry {
		vertices     = make([dynamic]mln_engine.Vertex_Binding),
		vertex_count = 3,
		instances    = nil,
		mode         = mln_gfx.DRAW_MODE_TRIANGLES,
		indexes      = mln_engine.resources_indexes(res, {0, 1, 2}),
		ranges       = make([dynamic]mln_engine.Draw_Range),
	}
	append(&geometry.ranges, mln_engine.draw_range_indexes(0))
	depth := fill_depth(opaque)
	fill := fill_draw_make(res, shader, fill_color_mode(opaque), .L1, depth, geometry, nil)
	return Fill_Tile {
		pattern = false,
		uniform_paint = uniform_paint,
		opaque = opaque,
		hardware_line_outline = false,
		fill = fill,
		outline = nil,
	}
}

// `mln_engine.bench_evaluate` exists only with the `bench` feature.
when mln_engine.FEATURE_BENCH {
	// The values at `zoom` of a fill layer with the paint properties
	// `paint`, the text of a JSON object, as the renderer evaluates them. A new
	// strong reference; release it with `support.arc_release`.
	evaluate :: proc(
		t: ^testing.T,
		paint: string,
		zoom: f64,
		loc := #caller_location,
	) -> ^mln_engine.Evaluated_Layer(mln_style.Fill) {
		json_, json_err := serde_json.from_str(
			strings.concatenate(
				{`{"type": "fill", "id": "fill", "source": "s", "paint": `, paint, `}`},
				context.temp_allocator,
			),
		)
		defer serde_json.value_destroy(&json_)
		if json_err != nil {
			testing.fail_now(t, "the layer isn't JSON", loc)
		}
		error: mln_style.Convertible_Error
		defer mln_style.convertible_error_destroy(&error)
		registry_ := registry()
		defer support.arc_release(registry_)
		convertible := mln_style.convertible_from_t(&json_)
		layer, converted := mln_style.convert_layer(registry_.style, &convertible, &error)
		if !converted {
			testing.fail_now(t, error.message, loc)
		}
		defer mln_style.layer_destroy(&layer)
		style := mln_style.layer_style_recover(mln_style.Fill, layer.style)
		if style == nil {
			testing.fail_now(t, "a fill layer", loc)
		}
		parameters := mln_style.property_evaluation_parameters_make(zoom)
		defer mln_style.property_evaluation_parameters_destroy(&parameters)
		return mln_engine.bench_evaluate(&render_fill_layer_type, style, &parameters)
	}

	// Whether the layer `values` draws in the opaque pass and its fills
	// draw opaque.
	opaque :: proc(values: ^mln_engine.Evaluated_Layer(mln_style.Fill)) -> (pass, fills: bool) {
		pattern := !mln_style.property_value_is_undefined(&values.style.paint.fill_pattern.value)
		return .Opaque in values.render_passes, fills_opaque(pattern, &values.paint)
	}

	// Checks whether a layer with `paint` draws in the opaque pass, and whether
	// its fills draw opaque.
	expect_opaque :: proc(t: ^testing.T, paint: string, pass, fills: bool, loc := #caller_location) {
		values := evaluate(t, paint, 10.0, loc)
		defer support.arc_release(values)
		actual_pass, actual_fills := opaque(values)
		testing.expect_value(t, actual_pass, pass, loc)
		testing.expect_value(t, actual_fills, fills, loc)
	}

	// Only a layer of one opaque color, drawn straight onto the frame, draws
	// in the opaque pass: a layer composite blends a layer's draws in the
	// translucent pass.
	@(test)
	layers__fill__layer__tests__a_fill_draws_opaque_where_it_covers_what_is_under_it :: proc(t: ^testing.T) {
		testkit.begin(t)
		expect_opaque(t, `{}`, true, true)
		expect_opaque(t, `{"fill-color": "red"}`, true, true)
		expect_opaque(t, `{"fill-color": "rgba(255, 0, 0, 0.5)"}`, false, false)
		expect_opaque(t, `{"fill-opacity": 0.5}`, false, false)
		expect_opaque(t, `{"fill-color": ["to-color", ["get", "c"]]}`, false, false)
		expect_opaque(t, `{"fill-opacity": ["get", "o"]}`, false, false)
		expect_opaque(t, `{"fill-pattern": "dots"}`, false, false)
		expect_opaque(t, `{"fill-layer-opacity": 0.5}`, false, false)
		expect_opaque(t, `{"fill-layer-blend": "multiply"}`, false, false)
		expect_opaque(t, `{"fill-layer-opacity": 1, "fill-layer-blend": "normal"}`, true, true)
	}

	// A tile's fill keeps drawing as the layer's values say from frame to
	// frame, as a zoom carries its opacity across 1 and back, or a change
	// of its layer opacity puts it in a layer composite. A tile whose mesh
	// reads per-vertex paint attributes stays translucent even when the
	// frame's uniform values are opaque.
	@(test)
	layers__fill__layer__tests__a_tile_fill_follows_the_layer_across_opaque_and_translucent :: proc(t: ^testing.T) {
		testkit.begin(t)
		with_resources(
			t,
			proc(t: ^testing.T, res: ^mln_engine.Resources) {
				Frame :: struct {
					paint:    string,
					zoom:     f64,
					expected: bool,
				}
				fading :: `{"fill-opacity": ["interpolate", ["linear"], ["zoom"], 10, 0.5, 12, 1]}`
				frames := [?]Frame {
					{fading, 10.0, false},
					{fading, 12.0, true},
					{fading, 11.0, false},
					{fading, 13.0, true},
					{`{"fill-layer-opacity": 0.5}`, 13.0, false},
					{`{}`, 13.0, true},
					{`{"fill-layer-blend": "screen"}`, 13.0, false},
				}
				tile := fill_tile(res, true, false)
				defer fill_tile_destroy(&tile)
				for frame in frames {
					values := evaluate(t, frame.paint, frame.zoom)
					defer support.arc_release(values)
					fill_tile_update_opaque(&tile, res, &values.paint)
					fill, ok := &tile.fill.?
					if !testing.expect(t, ok, "the fill") {
						return
					}
					depth: mln_gfx.Depth_Mask_Type = .Read_Write if frame.expected else .Read_Only
					testing.expectf(
						t,
						tile.opaque == frame.expected && fill.depth == depth,
						"%s at %v: expected (%v, %v), got (%v, %v)",
						frame.paint,
						frame.zoom,
						frame.expected,
						depth,
						tile.opaque,
						fill.depth,
					)
				}

				// A tile with per-vertex paint attributes stays translucent even
				// while the frame's uniform values are opaque.
				data_driven := fill_tile(res, false, false)
				defer fill_tile_destroy(&data_driven)
				values := evaluate(t, `{}`, 13.0)
				defer support.arc_release(values)
				fill_tile_update_opaque(&data_driven, res, &values.paint)
				fill, ok := &data_driven.fill.?
				if !testing.expect(t, ok, "the fill") {
					return
				}
				testing.expect(t, !data_driven.opaque)
				testing.expect_value(t, fill.depth, mln_gfx.Depth_Mask_Type.Read_Only)
			},
		)
	}
}

// The pulled outlines' shader finds a vertex's paint values where the
// paint attributes read them.
@(test)
layers__fill__layer__tests__the_paint_layout_of_pulled_outlines_is_the_paint_attributes :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_resources(
		t,
		proc(t: ^testing.T, res: ^mln_engine.Resources) {
			testing.expectf(
				t,
				outline_paint_layout(nil) == 0,
				"every property a uniform: got %v",
				outline_paint_layout(nil),
			)

			// A vertex's fill color, its opacity, then its outline color.
			paint := mln_engine.resources_vertices(res, [][5]f32{{}})
			defer mln_engine.vertex_buffer_destroy(&paint)
			attributes := make([dynamic]mln_engine.Vertex_Attribute)
			append(
				&attributes,
				mln_engine.Vertex_Attribute{name = "color", format = .Float2, offset = 0},
				mln_engine.Vertex_Attribute{name = "opacity", format = .Float, offset = 8},
				mln_engine.Vertex_Attribute{name = "outline_color", format = .Float2, offset = 12},
			)
			// Five words a vertex: the outline color at 3, the opacity at 2.
			binding := mln_engine.vertex_binding_make(&paint, 20, attributes)
			defer mln_engine.vertex_binding_destroy(&binding)
			testing.expect_value(t, outline_paint_layout(&binding), 0x0002_0305)

			// An interpolated outline color alone.
			interpolated := mln_engine.resources_vertices(res, [][4]f32{{}})
			defer mln_engine.vertex_buffer_destroy(&interpolated)
			outline_color := make([dynamic]mln_engine.Vertex_Attribute)
			append(&outline_color, mln_engine.Vertex_Attribute{name = "outline_color", format = .Float4, offset = 0})
			outline_binding := mln_engine.vertex_binding_make(&interpolated, 16, outline_color)
			defer mln_engine.vertex_binding_destroy(&outline_binding)
			testing.expect_value(t, outline_paint_layout(&outline_binding), 4)
		},
	)
}

// The layer's constant ids and slot are the ones its programs give.
@(test)
port__layers__fill__layer__const_asserts :: proc(t: ^testing.T) {
	testkit.begin(t)
	vertices, has_vertices := mln_gfx.program_vertices_binding(&programs_fill_outline_pulled, "outlineVertices")
	testing.expect(t, has_vertices, "the program has no outlineVertices")
	testing.expect_value(t, OUTLINE_VERTICES_ID, vertices)
	ends, has_ends := mln_gfx.program_vertices_binding(&programs_fill_outline_pulled, "outlineEnds")
	testing.expect(t, has_ends, "the program has no outlineEnds")
	testing.expect_value(t, OUTLINE_ENDS_ID, ends)
	paint, has_paint := mln_gfx.program_vertices_binding(&programs_fill_outline_pulled, "outlinePaint")
	testing.expect(t, has_paint, "the program has no outlinePaint")
	testing.expect_value(t, OUTLINE_PAINT_ID, paint)
	slot, has_image := mln_gfx.program_texture_slot(&programs_fill_pattern, "image")
	testing.expect(t, has_image, "the program has no image")
	testing.expect_value(t, FILL_LAYER_IMAGE_SLOT, slot)
}

// The define is one of each of the fill programs'.
@(test)
port__layers__fill__programs__const_asserts :: proc(t: ^testing.T) {
	testkit.begin(t)
	define, ok := mln_gfx.program_define(&programs_fill, "TILE_CLIP")
	testing.expect(t, ok, "the program has no TILE_CLIP")
	testing.expect_value(t, FILL_PROGRAMS_TILE_CLIP, define)
}

// The outlines' shader reads nothing of paint values that hold neither the
// outline color nor the opacity, and finds one of the two without the other.
@(test)
port__layers__fill__layer__the_paint_layout_of_pulled_outlines_skips_what_they_do_not_read :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_resources(t, proc(t: ^testing.T, res: ^mln_engine.Resources) {
		paint := mln_engine.resources_vertices(res, [][3]f32{{}})
		defer mln_engine.vertex_buffer_destroy(&paint)

		unread := make([dynamic]mln_engine.Vertex_Attribute)
		append(&unread, mln_engine.Vertex_Attribute{name = "color", format = .Float2, offset = 4})
		unread_binding := mln_engine.vertex_binding_make(&paint, 12, unread)
		defer mln_engine.vertex_binding_destroy(&unread_binding)
		testing.expect_value(t, outline_paint_layout(&unread_binding), 0)

		opacity := make([dynamic]mln_engine.Vertex_Attribute)
		append(&opacity, mln_engine.Vertex_Attribute{name = "opacity", format = .Float, offset = 8})
		opacity_binding := mln_engine.vertex_binding_make(&paint, 12, opacity)
		defer mln_engine.vertex_binding_destroy(&opacity_binding)
		testing.expect_value(t, outline_paint_layout(&opacity_binding), 0x0002_0003)
	})
}

// Only a device whose lines are narrower than an outline draws quads, and one
// that rasterizes on the CPU never does.
@(test)
port__layers__fill__layer__a_device_without_wide_lines_draws_outlines_as_quads :: proc(t: ^testing.T) {
	testkit.begin(t)
	draws :: proc(max_line_width: f32, cpu_rasterizer: bool) -> bool {
		caps := mln_gfx.Caps {
			max_line_width = max_line_width,
			cpu_rasterizer = cpu_rasterizer,
		}
		return draws_outline_quads(&caps)
	}
	testing.expect(t, draws(1, false))
	testing.expect(t, !draws(2, false), "lines as wide as an outline")
	testing.expect(t, !draws(1, true), "a CPU rasterizer")
	testing.expect(t, !draws(8, true))
}

// The quad an instanced outline draws each segment with.
@(test)
port__layers__fill__an_outline_segment_is_an_instance_of_a_strip :: proc(t: ^testing.T) {
	testkit.begin(t)
	vertices := fill_outline_vertices()
	defer delete(vertices, context.allocator)
	testing.expectf(t, slice.equal(vertices, [][2]i16{{0, 0}, {0, 1}, {1, 0}, {1, 1}}), "got %v", vertices)
	indices := quad_strip_indices()
	defer delete(indices, context.allocator)
	testing.expectf(t, slice.equal(indices, []u16{0, 1, 2, 3}), "got %v", indices)
	testing.expect_value(
		t,
		fill_outline_segment(7),
		Segment_Base{vertex_length = 4, index_length = 4, instance_count = 7},
	)
}

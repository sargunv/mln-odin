#+test
#+private file
package mln_builtins

import "core:testing"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
@(require) import mln_style "mln:style" // feature: layer-symbol
import "mln:support/testkit"

FIRST_SLOT :: mln_gfx.Texture_Slot(0)
SECOND_SLOT :: mln_gfx.Texture_Slot(1)

// Checks which texture `binding` gives each of the first two slots of a draw of
// `program`, and frees the binding; nil is no texture.
expect_slots :: proc(
	t: ^testing.T,
	res: ^mln_engine.Resources,
	binding: Atlas_Binding,
	program: ^mln_gfx.Program,
	first, second: ^mln_engine.Texture,
	loc := #caller_location,
) {
	binding := binding
	defer atlas_binding_destroy(&binding)
	shader := mln_engine.resources_shader_key(res, program, {}, .Mercator)
	defer mln_gfx.shader_key_destroy(&shader)
	textures := atlas_binding_textures(&binding, &shader)
	defer for &texture in textures {
		if held, ok := &texture.?; ok {
			mln_engine.store_shared_destroy(held)
		}
	}
	for &texture, i in textures {
		held, ok := &texture.?
		expected := first if i == 0 else second if i == 1 else nil
		testing.expect_value(t, ok, expected != nil, loc)
		if ok && expected != nil {
			testing.expectf(t, mln_engine.store_shared_equal(held, expected), "slot %d", i, loc = loc)
		}
	}
}

// A pattern and an icon sample the icon atlas from the first slot, a text the
// glyph atlas, and a program that samples both takes the glyphs from the first
// slot and the icons from the second.
@(test)
port__layers__atlas_binding__a_program_samples_the_atlases_it_reads :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_resources(
		t,
		proc(t: ^testing.T, res: ^mln_engine.Resources) {
			atlases := mln_engine.Tile_Atlas_Textures {
				glyph = mln_engine.resources_texture(res, .R8_Unorm, mln_gfx.SAMPLER_STATE_DEFAULT),
				icon  = mln_engine.resources_texture(res, .Rgba8_Unorm, mln_gfx.SAMPLER_STATE_DEFAULT),
			}
			defer mln_engine.tile_atlas_textures_destroy(&atlases)
			when FEATURE_LAYER_FILL || FEATURE_LAYER_FILL_EXTRUSION || FEATURE_LAYER_LINE {
				expect_slots(
					t,
					res,
					atlas_binding_pattern(&atlases, FIRST_SLOT, true),
					&programs_fill_pattern,
					mln_engine.tile_atlas_textures_icon(&atlases),
					nil,
				)
			}
			when FEATURE_LAYER_SYMBOL {
				glyph := mln_engine.tile_atlas_textures_glyph(&atlases)
				icon := mln_engine.tile_atlas_textures_icon(&atlases)
				expect_slots(
					t,
					res,
					atlas_binding_icon(&atlases, SECOND_SLOT, FIRST_SLOT, .Map, false),
					&programs_symbol_icon,
					icon,
					nil,
				)
				expect_slots(
					t,
					res,
					atlas_binding_text(&atlases, SECOND_SLOT, FIRST_SLOT, .Map, true),
					&programs_symbol_sdf,
					glyph,
					nil,
				)
				expect_slots(
					t,
					res,
					atlas_binding_text(&atlases, SECOND_SLOT, FIRST_SLOT, .Viewport, true),
					&programs_symbol_text_and_icon,
					glyph,
					icon,
				)
				// An atlas without a page yet has no texture to give.
				empty: mln_engine.Tile_Atlas_Textures
				expect_slots(
					t,
					res,
					atlas_binding_icon(&empty, SECOND_SLOT, FIRST_SLOT, .Map, false),
					&programs_symbol_icon,
					nil,
					nil,
				)
			}
		},
	)
}

// What each kind of draw says of how its atlases filter, and that a copy
// outlives the binding it was made of.
@(test)
port__layers__atlas_binding__a_binding_knows_its_kind_and_alignment :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_resources(
		t,
		proc(t: ^testing.T, res: ^mln_engine.Resources) {
			atlases := mln_engine.Tile_Atlas_Textures {
				icon = mln_engine.resources_texture(res, .Rgba8_Unorm, mln_gfx.SAMPLER_STATE_DEFAULT),
			}
			defer mln_engine.tile_atlas_textures_destroy(&atlases)
			// `is_text`, `always_linear_icons`, `map_aligned` and
			// `text_size_is_zoom_constant`.
			expect_flags :: proc(t: ^testing.T, binding: Atlas_Binding, flags: [4]bool, loc := #caller_location) {
				binding := binding
				copied := atlas_binding_clone(&binding)
				defer atlas_binding_destroy(&copied)
				atlas_binding_destroy(&binding)
				testing.expect_value(
					t,
					[4]bool {
						copied.is_text,
						copied.always_linear_icons,
						copied.map_aligned,
						copied.text_size_is_zoom_constant,
					},
					flags,
					loc,
				)
				testing.expect(t, copied.icon != nil, loc = loc)
				testing.expect(t, copied.glyph == nil, loc = loc)
			}
			when FEATURE_LAYER_FILL || FEATURE_LAYER_FILL_EXTRUSION || FEATURE_LAYER_LINE {
				expect_flags(t, atlas_binding_pattern(&atlases, FIRST_SLOT, true), {false, true, false, false})
				expect_flags(t, atlas_binding_pattern(&atlases, FIRST_SLOT, false), {false, false, false, false})
			}
			when FEATURE_LAYER_SYMBOL {
				expect_flags(
					t,
					atlas_binding_icon(&atlases, SECOND_SLOT, FIRST_SLOT, .Map, false),
					{false, false, true, false},
				)
				expect_flags(
					t,
					atlas_binding_icon(&atlases, SECOND_SLOT, FIRST_SLOT, .Viewport, true),
					{false, true, false, false},
				)
				expect_flags(
					t,
					atlas_binding_text(&atlases, SECOND_SLOT, FIRST_SLOT, .Map, false),
					{true, false, true, false},
				)
				expect_flags(
					t,
					atlas_binding_text(&atlases, SECOND_SLOT, FIRST_SLOT, .Viewport, true),
					{true, false, false, true},
				)
			}
		},
	)
}

when FEATURE_LAYER_SYMBOL {
	// The glyphs of a text filter linearly in every frame. The icons do where
	// the camera moves or pitches or the draw turns with the map, an icon draw's
	// also where it always does, and a text's where its size changes with the
	// zoom; else each of their texels keeps its color.
	@(test)
	port__layers__atlas_binding__a_frame_filters_the_icons_that_it_resamples :: proc(t: ^testing.T) {
		testkit.begin(t)
		with_resources(t, proc(t: ^testing.T, res: ^mln_engine.Resources) {
			atlases := mln_engine.Tile_Atlas_Textures {
				glyph = mln_engine.resources_texture(res, .R8_Unorm, mln_gfx.SAMPLER_STATE_DEFAULT),
				icon  = mln_engine.resources_texture(res, .Rgba8_Unorm, mln_gfx.SAMPLER_STATE_DEFAULT),
			}
			defer mln_engine.tile_atlas_textures_destroy(&atlases)
			icon :: proc(
				atlases: ^mln_engine.Tile_Atlas_Textures,
				rotation: Alignment,
				linear: bool,
			) -> Atlas_Binding {
				return atlas_binding_icon(atlases, SECOND_SLOT, FIRST_SLOT, rotation, linear)
			}
			text :: proc(
				atlases: ^mln_engine.Tile_Atlas_Textures,
				rotation: Alignment,
				constant: bool,
			) -> Atlas_Binding {
				return atlas_binding_text(atlases, SECOND_SLOT, FIRST_SLOT, rotation, constant)
			}
			still, moving, pitched := Test_Frame{}, Test_Frame {
					moving = true,
				}, Test_Frame {
					pitch = 0.5,
				}

			expect_icon_filter(t, res, icon(&atlases, .Viewport, false), still, .Nearest)
			expect_icon_filter(t, res, icon(&atlases, .Viewport, true), still, .Linear)
			expect_icon_filter(t, res, icon(&atlases, .Map, false), still, .Linear)
			expect_icon_filter(t, res, icon(&atlases, .Viewport, false), moving, .Linear)
			expect_icon_filter(t, res, icon(&atlases, .Viewport, false), pitched, .Linear)

			expect_icon_filter(t, res, text(&atlases, .Viewport, true), still, .Nearest)
			expect_icon_filter(t, res, text(&atlases, .Viewport, false), still, .Linear)
			expect_icon_filter(t, res, text(&atlases, .Map, true), still, .Linear)
			expect_icon_filter(t, res, text(&atlases, .Viewport, true), moving, .Linear)
			expect_icon_filter(t, res, text(&atlases, .Viewport, true), pitched, .Linear)
		})
	}

	// The camera of a frame that binds atlases.
	Test_Frame :: struct {
		moving: bool,
		// In radians.
		pitch:  f64,
	}

	// Binds `binding` to a mesh, an icon's or one of a text with icons, and
	// checks the mesh's textures and how `frame` samples each. Frees `binding`.
	expect_icon_filter :: proc(
		t: ^testing.T,
		res: ^mln_engine.Resources,
		binding: Atlas_Binding,
		frame: Test_Frame,
		icons: mln_gfx.Texture_Filter_Type,
		loc := #caller_location,
	) {
		binding := binding
		defer atlas_binding_destroy(&binding)
		state := mln_engine.transform_state_default()
		defer mln_engine.transform_state_destroy(&state)
		mln_engine.transform_state_set_size(&state, {512, 512})
		mln_engine.transform_state_set_pitch(&state, frame.pitch)
		layer_frame := mln_engine.Layer_Frame {
			view          = &state.view,
			camera_moving = frame.moving,
		}
		program := &programs_symbol_text_and_icon if binding.is_text else &programs_symbol_icon
		mesh := mln_engine.resources_mesh(
			res,
			{
				shader = mln_engine.resources_shader_key(res, program, {}, .Mercator),
				color_mode = mln_gfx.COLOR_MODE_ALPHA_BLENDED,
				cull_face_mode = mln_gfx.CULL_FACE_MODE_DISABLED,
				mode = mln_gfx.DRAW_MODE_TRIANGLES,
				indexes = mln_engine.resources_quad_indexes(res),
			},
		)
		defer mln_engine.objects_mesh_destroy(&mesh)
		atlas_binding_bind(&binding, &mesh, res, &layer_frame)

		linear := mln_gfx.Sampler_State {
			filter         = .Linear,
			wrap_u         = .Clamp,
			wrap_v         = .Clamp,
			max_anisotropy = 1,
		}
		icon := linear
		icon.filter = icons
		first, second: Maybe(mln_gfx.Sampler_State) = icon, nil
		if binding.is_text {
			first, second = linear, icon
		}
		// The mesh's objects, in the context's store of them.
		entry := mesh.key.holder.key
		chunk := res.context_.meshes.chunks[entry.slot / len(res.context_.meshes.chunks[0].slots)]
		objects := chunk.slots[entry.slot % len(chunk.slots)].value
		testing.expect_value(t, objects.samplers[0], first, loc)
		testing.expect_value(t, objects.samplers[1], second, loc)
		for &texture, i in objects.textures[:3] {
			held, ok := &texture.?
			expected: ^mln_engine.Texture
			switch {
			case i == 0 && binding.is_text:
				expected, _ = &binding.glyph.?
			case i == 0, i == 1 && binding.is_text:
				expected, _ = &binding.icon.?
			}
			testing.expect_value(t, ok, expected != nil, loc)
			if ok && expected != nil {
				testing.expectf(t, mln_engine.store_shared_equal(held, expected), "slot %d", i, loc = loc)
			}
		}
	}
}

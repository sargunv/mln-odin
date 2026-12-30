#+test
#+private file
package mln_engine

import "core:testing"
import mln_gfx "mln:gfx"
import "mln:support/testkit"
import glam "mln:third_party/glam"

// A projection of each tile that scales by `scale` and the tile's column, in
// temp memory.
make_proj :: proc(tiles: []Unwrapped_Tile_ID, scale: f32) -> []mln_gfx.Projection_UBO {
	projections := make([]mln_gfx.Projection_UBO, len(tiles), context.temp_allocator)
	for tile, i in tiles {
		tile_scale := scale + f32(tile.canonical.x)
		projections[i].matrix_ = glam.mat4_to_cols_array(glam.mat4_from_scale({tile_scale, tile_scale, tile_scale}))
	}
	return projections
}

@(test)
render__clip_masks__tests__unchanged_projections_skip_reupload :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			masks := clip_masks_default()
			defer clip_masks_destroy(&masks)
			tiles := [2]Unwrapped_Tile_ID{unwrapped_tile_id_make(1, 0, 0), unwrapped_tile_id_make(1, 1, 0)}

			clip_masks_update(&masks, gpu, context_, false, tiles[:], make_proj(tiles[:], 1.0))
			after_first := context_.device.stats.num_uniform_updates

			// Identical tiles and projections skip writing the storage buffer.
			clip_masks_update(&masks, gpu, context_, false, tiles[:], make_proj(tiles[:], 1.0))
			testing.expect_value(t, context_.device.stats.num_uniform_updates, after_first)

			// Changed projection writes the storage buffer in place.
			clip_masks_update(&masks, gpu, context_, false, tiles[:], make_proj(tiles[:], 2.0))
			testing.expect_value(t, context_.device.stats.num_uniform_updates, after_first + 1)

			// Invalidating after a failed submission forces a rewrite of unchanged projections.
			draw_context_write_dynamic_vertices_again(context_)
			clip_masks_update(&masks, gpu, context_, false, tiles[:], make_proj(tiles[:], 2.0))
			testing.expect_value(t, context_.device.stats.num_uniform_updates, after_first + 2)
		},
	)
}

// The constant is the location of the program's attribute.
@(test)
port__render__clip_masks__const_asserts :: proc(t: ^testing.T) {
	testkit.begin(t)
	location, ok := mln_gfx.program_location(&programs_clipping_mask, "pos")
	testing.expect(t, ok)
	testing.expect_value(t, CLIP_MASKS_POS_LOCATION, u32(location))
}

// The masks of the tiles that stay keep their meshes, those of the tiles gone
// go, and a target's stencil clears by drawing where the backend clears it so.
@(test)
port__render__clip_masks__masks_draw_and_clear_a_target_until_their_tiles_go :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			size := mln_gfx.Size{16, 16}
			stencil, err := mln_gfx.gpu_create_texture(
				gpu,
				&{
					label = "test",
					size = size,
					format = .Depth24_Plus_Stencil8,
					usage = {render_target = true},
					sample_count = 1,
				},
			)
			testing.expectf(t, err == nil, "%v", err)
			err = mln_gfx.gpu_begin_pass(
				gpu,
				&{label = "test", depth_stencil = mln_gfx.depth_stencil_attachment_cleared(stencil, .Discard)},
			)
			testing.expectf(t, err == nil, "%v", err)
			target := Draw_Target {
				targets = {color = nil, depth_stencil = .Depth24_Plus_Stencil8, sample_count = 1},
				scissor = mln_gfx.scissor_whole(size),
			}

			masks := clip_masks_default()
			tiles := [2]Unwrapped_Tile_ID{unwrapped_tile_id_make(1, 0, 0), unwrapped_tile_id_make(1, 1, 0)}

			clip_masks_update(&masks, gpu, context_, false, tiles[:], make_proj(tiles[:], 1.0))
			stats := &context_.device.stats

			clip_masks_clear(&masks, gpu, target, context_)
			testing.expect_value(t, stats.num_draw_calls, 1)
			clip_masks_draw(&masks, gpu, {{tiles[0], 1}, {tiles[1], 2}}, target, context_)
			testing.expect_value(t, stats.num_draw_calls, 3)

			// The masks of the second tile alone, whose slot is the first now.
			clip_masks_update(&masks, gpu, context_, false, tiles[1:], make_proj(tiles[1:], 1.0))
			clip_masks_draw(&masks, gpu, {{tiles[1], 1}}, target, context_)
			testing.expect_value(t, stats.num_draw_calls, 4)

			err = mln_gfx.gpu_end_pass(gpu)
			testing.expectf(t, err == nil, "%v", err)
			failure, failed := resources_device_take_failure(&context_.device).?
			testing.expectf(t, !failed, "%s", failure)

			// Without tiles only what clears the stencil is left.
			clip_masks_update(&masks, gpu, context_, false, {}, {})
			draw_context_destroy_released(context_, gpu)
			testing.expect_value(t, stats.num_buffers, 3)
			clip_masks_destroy(&masks)
			draw_context_destroy_released(context_, gpu)
			testing.expect_value(t, stats.num_buffers, 0)
			err = mln_gfx.gpu_destroy(gpu, stencil)
			testing.expectf(t, err == nil, "%v", err)
		},
	)
}

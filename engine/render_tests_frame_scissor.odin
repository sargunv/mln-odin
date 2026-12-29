#+test
#+private file
package mln_engine

// A frustum offset insets the frame's scissor: the frame's layers draw within
// it, in each pass at its target's scale, and nowhere once nothing of the view
// is left, while a frame drawn into a texture reaches its target whole.

import "core:fmt"
import "core:testing"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support/testkit"

SIDE :: u32(256)

SHAPES :: `{
    "type": "geojson",
    "data": {"type": "Polygon", "coordinates": [[[-60, -60], [60, -60], [60, 60], [-60, 60], [-60, -60]]]}
}`

// A map of `SIDE` pixels a side at zoom 2 whose frustum is inset by
// `offset`. Free it with `transform_destroy`.
transform :: proc(offset: ^Edge_Insets) -> Transform {
	transform_ := transform_make(.Height_Only)
	resize_err := transform_resize(&transform_, {SIDE, SIDE})
	fmt.assertf(resize_err == nil, "resizes: %v", resize_err)
	transform_jump_to(&transform_, &Camera_Options{zoom = 2.0})
	transform_set_frustum_offset(&transform_, offset)
	return transform_
}

// The view of `transform(offset)`. Free it with `view_destroy`.
inset_view :: proc(offset: Edge_Insets) -> View {
	offset := offset
	transform_ := transform(&offset)
	defer transform_destroy(&transform_)
	return view_clone(&transform_.state.view)
}

// The scissors of the draws in the passes that `picked` picks by their
// label and whether they have a depth and stencil. Temp memory.
scissors :: proc(renderer: ^Test_Renderer, picked: proc(label: string, depth: bool) -> bool) -> []mln_gfx.Scissor {
	passes := renderer.gpu.passes[:]
	draws := renderer.gpu.scissors[:]
	result := make([dynamic]mln_gfx.Scissor, context.temp_allocator)
	for draw in draws {
		if draw.pass_index < 0 || draw.pass_index >= len(passes) {
			continue
		}
		pass := &passes[draw.pass_index]
		if picked(pass.label, pass.depth_stencil != nil) {
			append(&result, draw.scissor)
		}
	}
	return result[:]
}

// Whether every scissor is `expected`.
all_are :: proc(scissors_: []mln_gfx.Scissor, expected: mln_gfx.Scissor) -> bool {
	for scissor in scissors_ {
		if scissor != expected {
			return false
		}
	}
	return true
}

@(test)
render__tests__frame_scissor__an_offset_that_leaves_none_of_the_view_draws_no_layer :: proc(t: ^testing.T) {
	testkit.begin(t)
	STYLE ::
		`{
            "version": 8,
            "sources": {"shapes": ` +
		SHAPES +
		`},
            "layers": [
                {"id": "background", "type": "background", "paint": {"background-color": "white"}},
                {"id": "fill", "type": "fill", "source": "shapes", "paint": {"fill-color": "blue"}}
            ]
        }`
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_make({SIDE, SIDE}, &pool_)
	defer test_renderer_destroy(&renderer)
	view := inset_view(Edge_Insets{top = 0.0, left = f64(SIDE), bottom = 0.0, right = 0.0})
	draw_whole_map(
		&renderer,
		&pool_,
		update_parameters(mln_style.shared_style_create(style_of(STYLE)), view, .Continuous),
	)

	layers := scissors(&renderer, proc(label: string, depth: bool) -> bool {
			return label == "main buffer"
		})
	testing.expectf(t, len(layers) == 0, "%v", layers)
}

@(test)
render__tests__frame_scissor__a_frame_drawn_into_a_texture_reaches_its_target_whole :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A layer that blends in the shader has the frame draw into a texture,
	// which a pass without depth then copies into the frame's target.
	STYLE ::
		`{
            "version": 8,
            "sources": {"shapes": ` +
		SHAPES +
		`},
            "layers": [
                {"id": "background", "type": "background", "paint": {"background-color": "white"}},
                {
                    "id": "fill",
                    "type": "fill",
                    "source": "shapes",
                    "paint": {"fill-color": "blue", "fill-layer-blend": "multiply"}
                }
            ]
        }`
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_with_window_attachments({SIDE, SIDE}, &pool_)
	defer test_renderer_destroy(&renderer)
	view := inset_view(Edge_Insets{top = 32.0, left = 64.0, bottom = 0.0, right = 0.0})
	draw_whole_map(
		&renderer,
		&pool_,
		update_parameters(mln_style.shared_style_create(style_of(STYLE)), view, .Continuous),
	)

	layers := scissors(&renderer, proc(label: string, depth: bool) -> bool {
			return label == "main buffer" && depth
		})
	testing.expect(t, len(layers) != 0, "the frame drew no layer")
	testing.expectf(t, all_are(layers, {x = 64, y = 32, width = 192, height = 224}), "%v", layers)
	copies := scissors(&renderer, proc(label: string, depth: bool) -> bool {
		return label == "main buffer" && !depth
	})
	testing.expect(t, len(copies) != 0, "the frame wasn't copied into its target")
	testing.expectf(t, all_are(copies, mln_gfx.scissor_whole({SIDE, SIDE})), "%v", copies)
}

@(test)
render__tests__frame_scissor__the_grounds_depth_draws_within_the_scissor_at_its_textures_scale :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Circles hide behind the ground, whose depth draws into a texture of
	// half the frame's size.
	STYLE :: `{
        "version": 8,
        "terrain": {"source": "dem"},
        "sources": {
            "dem": {"type": "raster-dem", "tiles": ["dem/{z}/{x}/{y}.png"], "tileSize": 256, "maxzoom": 10},
            "point": {"type": "geojson", "data": {"type": "Point", "coordinates": [0, 0]}}
        },
        "layers": [
            {"id": "background", "type": "background", "paint": {"background-color": "white"}},
            {"id": "circle", "type": "circle", "source": "point"}
        ]
    }`
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_make({SIDE, SIDE}, &pool_)
	defer test_renderer_destroy(&renderer)
	view := inset_view(Edge_Insets{top = 32.0, left = 64.0, bottom = 0.0, right = 0.0})
	parameters := update_parameters(mln_style.shared_style_create(style_of(STYLE)), view, .Continuous)
	parameters.file_source = sea_level_dem()
	draw_whole_map(&renderer, &pool_, parameters)

	ground := scissors(&renderer, proc(label: string, depth: bool) -> bool {
		return label == "ground depth"
	})
	testing.expect(t, len(ground) != 0, "the frames drew no ground")
	testing.expectf(t, all_are(ground, {x = 32, y = 16, width = 96, height = 112}), "%v", ground)
}

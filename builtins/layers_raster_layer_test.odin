#+test
#+private file
package mln_builtins

// The bits are what an optimized build of the oracle gives.

@(require) import "base:intrinsics" // feature: layer-raster
@(require) import "core:testing" // feature: layer-raster
@(require) import "core:time" // feature: layer-raster
@(require) import mln_engine "mln:engine" // feature: layer-raster
@(require) import mln_gfx "mln:gfx" // feature: layer-raster
@(require) import mln_style "mln:style" // feature: layer-raster
@(require) import "mln:support" // feature: layer-raster
@(require) import "mln:support/testkit" // feature: layer-raster

when FEATURE_LAYER_RASTER {
	raster_layer_test_bits :: proc(value: f32) -> u32 {
		return transmute(u32)value
	}

	// FNV-1a of the little-endian bytes of `value`'s bits.
	FNV_OFFSET :: u64(0xcbf2_9ce4_8422_2325)
	fnv :: proc(h: ^u64, value: f32) {
		b := raster_layer_test_bits(value)
		for i in 0 ..< u32(4) {
			h^ = (h^ ~ u64(b >> (8 * i) & 0xff)) * 0x0000_0100_0000_01b3
		}
	}

	@(test)
	port__layers__raster__layer__spin_weights :: proc(t: ^testing.T) {
		testkit.begin(t)
		Case :: struct {
			spin:    f32,
			weights: [4]u32,
		}
		cases := [?]Case {
			{0.0, {0x3f800000, 0x00000000, 0x00000000, 0}},
			{1.0, {0x3f7ff958, 0xbc244180, 0x3c25eb55, 0}},
			{-30.0, {0x3f692290, 0x3eaaaaab, 0xbe79df93, 0}},
			{90.0, {0x3eaaaaaa, 0xbe79df93, 0x3f692290, 0}},
			{120.0, {0xb32aaaab, 0x32aaaaab, 0x3f800000, 0}},
			{180.0, {0xbeaaaaab, 0x3f2aaaab, 0x3f2aaaa9, 0}},
			{359.9, {0x3f7fffef, 0x3a8428ab, 0xba8406ab, 0}},
		}
		for c in cases {
			w := spin_weights(c.spin)
			for weight, i in w {
				same := testkit.golden_float(weight, transmute(f32)c.weights[i])
				testing.expectf(t, same, "%v degrees: %v", c.spin, w)
			}
		}
		h := FNV_OFFSET
		for i in -36000 ..= 36000 {
			for w in spin_weights(f32(i) / 100.0) {
				fnv(&h, w)
			}
		}
		testing.expectf(t, testkit.golden_hash(h, 0xd400025f7afbe280), "got %#16x", h)
	}

	@(test)
	port__layers__raster__layer__saturation_and_contrast_factors :: proc(t: ^testing.T) {
		testkit.begin(t)
		testing.expect_value(t, raster_layer_test_bits(saturation_factor(-1.0)), 0x3f800000)
		testing.expect_value(t, raster_layer_test_bits(saturation_factor(0.0)), 0x80000000)
		testing.expect_value(t, raster_layer_test_bits(saturation_factor(0.5)), 0xbf7efa5e)
		testing.expect_value(t, raster_layer_test_bits(saturation_factor(1.0)), 0xc479bd02)
		testing.expect_value(t, raster_layer_test_bits(contrast_factor(-1.0)), 0x00000000)
		testing.expect_value(t, raster_layer_test_bits(contrast_factor(0.0)), 0x3f800000)
		testing.expect_value(t, raster_layer_test_bits(contrast_factor(0.5)), 0x40000000)
		// Infinite.
		testing.expect_value(t, raster_layer_test_bits(contrast_factor(1.0)), 0x7f800000)
		saturations, contrasts := FNV_OFFSET, FNV_OFFSET
		for i in -1000 ..= 1000 {
			x := f32(i) / 1000.0
			fnv(&saturations, saturation_factor(x))
			fnv(&contrasts, contrast_factor(x))
		}
		testing.expect_value(t, saturations, 0x2f88e2dc936a55a1)
		testing.expect_value(t, contrasts, 0x8541250435fec9e3)
	}

	// A tile without a parent fades by its opacity, one with a parent blends
	// with the part of the parent's image that it covers.
	@(test)
	port__layers__raster__layer__fade :: proc(t: ^testing.T) {
		testkit.begin(t)
		tile :: proc(z: u8, x, y: u32) -> mln_engine.Overscaled_Tile_ID {
			return mln_engine.Overscaled_Tile_ID{overscaled_z = z, wrap = 0, canonical = {z = z, x = x, y = y}}
		}
		fade_t, tl_parent, scale_parent, opacity := raster_layer_test_fade(tile(3, 5, 6), nil, 0.25)
		testing.expect_value(t, fade_t, 0.0)
		testing.expect_value(t, tl_parent, [2]f32{0.0, 0.0})
		testing.expect_value(t, scale_parent, 1.0)
		testing.expect_value(t, opacity, 0.25)

		Case :: struct {
			tile, parent: mln_engine.Overscaled_Tile_ID,
			tl_parent:    [2]u32,
			scale_parent: u32,
		}
		cases := [?]Case {
			{tile(3, 5, 6), tile(2, 2, 3), {0x3f000000, 0x00000000}, 0x3f000000},
			{tile(5, 21, 14), tile(2, 2, 1), {0x3f200000, 0x3f400000}, 0x3e000000},
			{tile(3, 5, 6), tile(3, 5, 6), {0, 0}, 0x3f800000},
			// A parent that is deeper than the tile, and one that isn't above it.
			{tile(3, 5, 6), tile(5, 20, 24), {0, 0}, 0x3f800000},
			{tile(3, 5, 6), tile(2, 3, 3), {0, 0}, 0x3f000000},
			{tile(22, 4194303, 1), tile(0, 0, 0), {0x3f7ffffc, 0x34800000}, 0x34800000},
		}
		for c in cases {
			fade_t, tl_parent, scale_parent, opacity = raster_layer_test_fade(c.tile, c.parent, 0.25)
			testing.expect_value(t, fade_t, 0.75)
			testing.expect_value(
				t,
				[2]u32{raster_layer_test_bits(tl_parent[0]), raster_layer_test_bits(tl_parent[1])},
				c.tl_parent,
			)
			testing.expect_value(t, raster_layer_test_bits(scale_parent), c.scale_parent)
			testing.expect_value(t, opacity, 1.0)
		}
	}

	// A duration past the largest is the largest, and a negative one or NaN
	// none.
	@(test)
	port__layers__raster__layer__tile_fade :: proc(t: ^testing.T) {
		testkit.begin(t)
		testing.expect_value(t, raster_layer_test_tile_fade(300.0), 300 * time.Millisecond)
		testing.expect_value(t, raster_layer_test_tile_fade(0.1), 100 * time.Microsecond)
		testing.expect_value(t, raster_layer_test_tile_fade(0.0), 0)
		testing.expect_value(t, raster_layer_test_tile_fade(-5.0), 0)
		testing.expect_value(t, raster_layer_test_tile_fade(transmute(f32)u32(0x7fc00000)), 0)
		// Past the 292 years that a `time.Duration` holds.
		testing.expect_value(t, raster_layer_test_tile_fade(1e16), max(time.Duration))
		testing.expect_value(t, raster_layer_test_tile_fade(1e25), max(time.Duration))
		testing.expect_value(t, raster_layer_test_tile_fade(max(f32)), max(time.Duration))
		testing.expect_value(t, raster_layer_test_tile_fade(transmute(f32)u32(0x7f800000)), max(time.Duration))
	}

	// The engine's types that it keeps the names of to itself.
	Transform_Parameters :: intrinsics.type_elem_type(
		intrinsics.type_field_type(mln_engine.Layer_Frame, "transform_params"),
	)
	Render_Layer_Base :: intrinsics.type_elem_type(
		intrinsics.type_field_type(mln_engine.Tile_Cx(mln_style.Raster), "base"),
	)
	Raster_Contents :: intrinsics.type_elem_type(intrinsics.type_variant_type_of(mln_engine.Raster_Tile, 0))

	// An opaque raster layer draws in the opaque pass only straight onto the
	// frame, a transparent one doesn't draw, and a drape of any holds at every
	// zoom. A layer that blends as a whole compiles the composite's shader too,
	// one whose tiles fade the fading variant, and one that adjusts its colors
	// the adjusting ones.
	@(test)
	port__layers__raster__layer__how_it_draws_follows_the_opacity_and_the_blend :: proc(t: ^testing.T) {
		testkit.begin(t)
		with_resources(
			t,
			proc(t: ^testing.T, res: ^mln_engine.Resources) {
				raster := &render_raster_layer_type
				Case :: struct {
					opacity: f32,
					blend:   mln_style.Layer_Blend_Type,
					fade:    f32,
					hue:     f32,
					draws:   bool,
					opaque:  bool,
					// The defines of the raster shader's variants, and then whether the
					// composite's comes.
					shaders: [][]mln_gfx.Define,
					blends:  bool,
				}
				plain, adjusted := []mln_gfx.Define{}, []mln_gfx.Define{RASTER_COLOR_ADJUST}
				faded, both := []mln_gfx.Define{RASTER_FADE}, []mln_gfx.Define{RASTER_FADE, RASTER_COLOR_ADJUST}
				cases := [?]Case {
					{1.0, .Normal, 0, 0, true, true, {plain}, false},
					{0.99, .Normal, 0, 0, true, false, {plain}, false},
					{0.0, .Normal, 0, 0, false, false, {plain}, false},
					{1.0, .Multiply, 0, 0, true, false, {plain}, true},
					{1.0, .Normal, 300, 0, true, true, {faded, plain}, false},
					{1.0, .Normal, 0, 90, true, true, {adjusted}, false},
					{1.0, .Multiply, 300, 90, true, false, {both, adjusted}, true},
				}
				for c in cases {
					evaluated: mln_engine.Evaluated_Layer(mln_style.Raster)
					evaluated.paint.raster_opacity = c.opacity
					evaluated.paint.raster_layer_blend = c.blend
					evaluated.paint.raster_fade_duration = c.fade
					evaluated.paint.raster_hue_rotate = c.hue
					evaluated.paint.raster_brightness_max = f32(1.0)
					evaluation := raster.evaluate(nil, {evaluated = &evaluated})
					testing.expect_value(t, evaluation.draws, c.draws)
					testing.expect_value(t, evaluation.opaque, c.opaque)
					testing.expect_value(t, evaluation.drapes_by_zoom, false)

					values := mln_engine.Layer_Values(mln_style.Raster) {
						evaluated = &evaluated,
					}
					keys: [dynamic]mln_gfx.Shader_Key
					defer {
						support.destroy_list(&keys, mln_gfx.shader_key_destroy)
					}
					cx := mln_engine.Shaders_Cx(mln_style.Raster) {
						values     = &values,
						res        = res^,
						projection = .Mercator,
						keys       = &keys,
					}
					raster.shaders(nil, &cx)
					if !testing.expect_value(t, len(keys), len(c.shaders) + int(c.blends)) do continue
					for defines, i in c.shaders {
						expected := mln_engine.resources_shader_key(res, &programs_raster, {}, .Mercator)
						defer mln_gfx.shader_key_destroy(&expected)
						for define in defines {
							mln_gfx.shader_key_set_define(&expected, define, true)
						}
						testing.expect(t, keys[i].program == expected.program)
						testing.expectf(t, keys[i].defines == expected.defines, "%v: %v", c, keys[i].defines)
					}
				}
			},
		)
	}

	// A 512 px square Mercator view of the null island at zoom 1. Free it with
	// `mln_engine.view_destroy`.
	view_at_null_island :: proc(t: ^testing.T) -> mln_engine.View {
		camera := mln_engine.CAMERA_DEFAULT
		camera.zoom = 1.0
		camera.fov = 36.87
		map_view := mln_engine.Map_View {
			camera = camera,
			extent = mln_engine.Logical_Extent{size = {512, 512}, scale_factor = 1.0},
			viewport = mln_engine.VIEWPORT_DEFAULT,
			projection = mln_engine.view_projection_mercator(),
		}
		defer mln_engine.map_view_destroy(&map_view)
		state, err := mln_engine.map_view_to_state(&map_view)
		defer mln_engine.transform_state_destroy(&state)
		if !testing.expect(t, err == nil) {
			testing.fail_now(t)
		}
		return mln_engine.view_clone(&state.view)
	}

	// The contents `id` of a tile whose image is 2 texels a side, all of
	// `alpha`. The caller releases the image.
	contents :: proc(id: mln_engine.Simple_Identity, alpha: u8) -> Raster_Contents {
		image := mln_style.bitmap_image_make(mln_style.Premultiplied, mln_style.Size{2, 2})
		for &byte_ in image.data {
			byte_ = alpha
		}
		return {id = id, image = mln_style.shared_premultiplied_image_create(image)}
	}

	// A tile draws opaque where every image it shows is, at full opacity. It
	// draws with its parent's image only while that shows, and the layer keeps
	// the textures of the parents its tiles fade with, and of its tiles while
	// their image is the same.
	@(test)
	port__layers__raster__layer__a_fading_tile_draws_with_its_parents_image :: proc(t: ^testing.T) {
		testkit.begin(t)
		with_resources(
			t,
			proc(t: ^testing.T, res: ^mln_engine.Resources) {
				raster := &render_raster_layer_type
				view := view_at_null_island(t)
				defer mln_engine.view_destroy(&view)
				transform := Transform_Parameters {
					view = view,
				}
				defer delete(transform.tile_projections.projections)
				frame := mln_engine.Layer_Frame {
					view             = &view,
					transform_params = &transform,
				}
				evaluated: mln_engine.Evaluated_Layer(mln_style.Raster)
				evaluated.paint.raster_opacity = f32(1.0)
				evaluated.paint.raster_fade_duration = f32(100.0)
				evaluated.paint.raster_brightness_max = f32(1.0)
				values := mln_engine.Layer_Values(mln_style.Raster) {
					evaluated = &evaluated,
				}
				base := Render_Layer_Base {
					projection_variant = .Mercator,
				}
				layer := raster.new(&values, context.allocator)
				defer raster.destroy(&layer)
				tiles := mln_engine.tile_map_default(Image_Draw, raster.destroy_tile)
				defer mln_engine.tile_map_destroy(&tiles)

				opaque, clear_ := contents(1, 255), contents(2, 128)
				opaque_parent, clear_parent := contents(3, 255), contents(4, 128)
				defer {
					mln_engine.raster_image_destroy(&opaque.image)
					mln_engine.raster_image_destroy(&clear_.image)
					mln_engine.raster_image_destroy(&opaque_parent.image)
					mln_engine.raster_image_destroy(&clear_parent.image)
				}

				render_tile := mln_engine.Render_Tile {
					id           = mln_engine.unwrapped_tile_id_make(1, 0, 0),
					overscaled_z = 1,
					mask         = mln_engine.Tile_Mask_Whole{},
				}
				tile := mln_engine.Frame_Tile(mln_engine.Raster_Tiles) {
					tile = &render_tile,
				}
				id := mln_engine.frame_tile_id(tile)
				parent_id := mln_engine.overscaled_tile_id_make(0, 0, mln_style.canonical_tile_id_make(0, 0, 0))
				append(&tiles.set.ids, id)
				resize(&tiles.set.states, 1)
				resize(&tiles.values, 1)

				Case :: struct {
					image:   ^Raster_Contents,
					// The parent whose image the tile fades with, and how long the
					// tile faded, of 100 ms; nil and nil: it doesn't fade.
					parent:  ^Raster_Contents,
					elapsed: Maybe(time.Duration),
					// What the tile draws, opaque or not, with its parent's image or
					// not.
					opaque:  bool,
					faded:   bool,
				}
				HALF :: 50 * time.Millisecond
				cases := [?]Case {
					{&opaque, nil, nil, true, false},
					{&clear_, nil, nil, false, false},
					{&opaque, nil, HALF, false, false},
					{&opaque, nil, 2 * HALF, true, false},
					{&opaque, &opaque_parent, HALF, true, true},
					{&opaque, &opaque_parent, HALF, true, true},
					{&opaque, &clear_parent, HALF, false, true},
					{&clear_, &opaque_parent, HALF, false, true},
					// The parent's image no longer shows, though the tile still fades.
					{&opaque, &clear_parent, 2 * HALF, true, false},
					{&opaque, nil, nil, true, false},
				}
				for c, i in cases {
					// A change of the paint alone keeps the tile's draws, whose variant
					// follows it.
					adjusts := i % 3 == 1
					evaluated.paint.raster_contrast = f32(0.5) if adjusts else f32(0.0)
					data := mln_engine.Raster_Tile(c.image)
					tile.data = data
					tile.fade = nil
					if elapsed, fades := c.elapsed.?; fades {
						fade := mln_engine.Tile_Tile_Fade(mln_engine.Raster_Tiles) {
							elapsed = elapsed,
							fade_in = true,
						}
						if c.parent != nil {
							fade.parent = mln_engine.Tile_Tile_Fade_Parent(mln_engine.Raster_Tiles) {
								tile_id   = parent_id,
								tile_data = mln_engine.Raster_Tile(c.parent),
							}
						}
						tile.fade = fade
					}

					// The tile's value of its image, as the engine makes it again for
					// another; case 5 makes it again for the same one.
					slot := &tiles.values[0]
					value, held := &slot.value.?
					if !held || value.image != mln_engine.raster_tile_id(data) || i == 5 {
						tile_cx := mln_engine.Tile_Cx(mln_style.Raster) {
							base   = &base,
							values = &values,
							res    = res^,
						}
						before: Image_Draw
						if held {
							before = value^
						}
						previous := slot.value
						slot.value = nil
						texture := before.texture.texture.holder
						slot.value = raster.tile(&layer, &tile_cx, tile, data, previous)
						value, held = &slot.value.?
						if !testing.expect(t, held) do return
						// The draw is new, and the texture the same for the same image.
						testing.expect(t, value.mesh.id != before.mesh.id)
						testing.expectf(
							t,
							(value.texture.texture.holder == texture) == (before.image == value.image),
							"case %d",
							i,
						)
					}

					prepare_cx := mln_engine.Render_Layer_Prepare_Cx(mln_style.Raster, Image_Draw) {
						base   = &base,
						values = &values,
						tiles  = &tiles,
						res    = res^,
						frame  = &frame,
					}
					draws := mln_engine.draws_default()
					defer mln_engine.draws_destroy(&draws)
					raster.prepare(&layer, &prepare_cx, {tile}, &draws)

					value, held = &slot.value.?
					if !testing.expect(t, held) do return
					group := &draws.main
					if !testing.expect_value(t, len(group.pending), 1) do return
					drawn, _ := &group.pending[0].?
					testing.expectf(t, .Opaque in drawn.passes == c.opaque, "case %d: %v", i, drawn.passes)
					faded, fades := &value.faded.?
					testing.expectf(t, fades == c.faded, "case %d", i)
					if fades {
						testing.expect_value(t, drawn.mesh.id, faded.mesh.id)
						testing.expect_value(
							t,
							faded.parent,
							mln_engine.raster_tile_id(mln_engine.Raster_Tile(c.parent)),
						)
					} else {
						testing.expect_value(t, drawn.mesh.id, value.mesh.id)
					}
					// The draw's variant reads the parent's image only where it shows.
					entry := drawn.mesh.key.holder.key
					meshes := res.context_.meshes.chunks[:]
					objects := meshes[entry.slot / len(meshes[0].slots)].slots[entry.slot % len(meshes[0].slots)].value
					variant := mln_engine.resources_shader_key(res, &programs_raster, {}, .Mercator)
					defer mln_gfx.shader_key_destroy(&variant)
					mln_gfx.shader_key_set_define(&variant, RASTER_FADE, c.faded)
					mln_gfx.shader_key_set_define(&variant, RASTER_COLOR_ADJUST, adjusts)
					testing.expectf(
						t,
						objects.shader.defines == variant.defines,
						"case %d: %v",
						i,
						objects.shader.defines,
					)
					testing.expectf(t, (objects.textures[1] != nil) == c.faded, "case %d", i)
					// The parents' textures are the frame's.
					testing.expectf(t, len(layer.parent_textures) == int(c.parent != nil), "case %d", i)
					if c.parent != nil {
						testing.expect(
							t,
							mln_engine.raster_tile_id(mln_engine.Raster_Tile(c.parent)) in layer.parent_textures,
						)
					}
					// A raster tile's texture has mips.
					for chunk in res.context_.textures.chunks {
						for &texture in chunk.slots {
							if texture.held {
								testing.expect(t, texture.value.mipmapped)
							}
						}
					}
				}
			},
		)
	}
}

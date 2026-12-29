#+build darwin
#+test
#+private file
package mln_engine

// Tests of map_target_2.odin with the host's Metal objects: a borrowed ring,
// and the layer that a map presents to.

@(require) import "core:strings" // feature: metal
@(require) import NS "core:sys/darwin/Foundation" // feature: metal
@(require) import "core:testing" // feature: metal
@(require) import mln_mtl "mln:backends/metal" // feature: metal
@(require) import mln_gfx "mln:gfx" // feature: metal
@(require) import mln_style "mln:style" // feature: metal
@(require) import "mln:support" // feature: metal
@(require) import "mln:support/testkit" // feature: metal
@(require) import MTL "vendor:darwin/Metal" // feature: metal
@(require) import CA "vendor:darwin/QuartzCore" // feature: metal

when HAS_METAL {
	SIZE :: mln_style.Size{32, 32}

	// The host's device and queue, which the textures of a ring are on. Free it
	// with `host_destroy`.
	Host :: struct {
		device: mln_mtl.Device, // Owned.
		queue:  ^MTL.CommandQueue, // Strong (+1).
	}

	@(require_results)
	host_make :: proc(t: ^testing.T, loc := #caller_location) -> Host {
		system := MTL.CreateSystemDefaultDevice()
		defer system->release()
		queue := system->newCommandQueue()
		device, err := mln_mtl.device_from_raw(system, queue)
		testing.expect(t, err == nil, "the host's device", loc = loc)
		return {device = device, queue = queue}
	}

	host_destroy :: proc(self: ^Host) {
		mln_mtl.device_destroy(&self.device)
		self.queue->release()
		self^ = {}
	}

	// `N` textures of `size` pixels that the CPU can read. Release each.
	@(require_results)
	make_textures :: proc(host: ^Host, size: mln_style.Size, $N: int) -> (textures: [N]^MTL.Texture) {
		descriptor := MTL.TextureDescriptor.alloc()->init()
		defer descriptor->release()
		descriptor->setTextureType(._2D)
		descriptor->setPixelFormat(.RGBA8Unorm)
		descriptor->setWidth(NS.UInteger(size.width))
		descriptor->setHeight(NS.UInteger(size.height))
		descriptor->setStorageMode(.Shared)
		descriptor->setUsage({.ShaderRead, .RenderTarget})
		for &texture in textures {
			texture = host.device.device->newTextureWithDescriptor(descriptor)
		}
		return
	}

	release_textures :: proc(textures: []^MTL.Texture) {
		for texture in textures {
			texture->release()
		}
	}

	// The map takes it over.
	@(require_results)
	ring_of :: proc(textures: []^MTL.Texture, size: mln_style.Size) -> Borrowed_Ring {
		raw := make([]rawptr, len(textures), context.temp_allocator)
		for texture, i in textures {
			raw[i] = texture
		}
		return borrowed_ring_metal(mln_mtl.borrowed_textures_from_raw(raw, nil, {size.width, size.height}))
	}

	attach_ring :: proc(t: ^testing.T, map_: ^Map, host: ^Host, textures: []^MTL.Texture, loc := #caller_location) {
		target := Map_Target_Borrowed {
			size                = SIZE,
			ring                = ring_of(textures, SIZE),
			device              = mln_mtl.device_clone(&host.device),
			producer_sync_kinds = {.Queue_Order},
		}
		unified_unwrap(t, map_set_target(map_, target), "attach borrowed ring", loc)
	}

	// The middle pixel of `texture`, once the queue's GPU work is done.
	@(require_results)
	center_pixel :: proc(host: ^Host, texture: ^MTL.Texture) -> (pixel: [4]u8) {
		support.autorelease_scope()
		done := host.queue->commandBuffer()
		done->commit()
		done->waitUntilCompleted()
		region := MTL.Region {
			origin = {x = NS.UInteger(texture->width() / 2), y = NS.UInteger(texture->height() / 2)},
			size = {width = 1, height = 1, depth = 1},
		}
		texture->getBytes(&pixel, 4, region, 0)
		return
	}

	@(require_results)
	acquire :: proc(t: ^testing.T, map_: ^Map, loc := #caller_location) -> Acquired_Frame {
		frame, ok, err := map_acquire_frame(map_)
		unified_unwrap(t, err, "acquire", loc)
		if !ok {
			testing.fail_now(t, "a frame", loc)
		}
		return frame
	}

	expect_no_frame :: proc(t: ^testing.T, map_: ^Map, loc := #caller_location) {
		frame, ok, err := map_acquire_frame(map_)
		defer acquired_frame_destroy(&frame)
		unified_unwrap(t, err, "acquire", loc)
		testing.expect(t, !ok, "no frame", loc = loc)
	}

	@(require_results)
	sync_of :: proc(kind: mln_gfx.Sync_Kind) -> mln_gfx.Consumer_Sync {
		return {sync = {kind = kind}}
	}

	expect_released :: proc(t: ^testing.T, err: Release_Frame_Error, loc := #caller_location) {
		if err != nil {
			unified_unwrap(t, err.error, "release", loc)
		}
	}

	discard :: proc(t: ^testing.T, map_: ^Map, frame: Acquired_Frame, loc := #caller_location) {
		if err := map_discard_frame(map_, frame); err != nil {
			unified_unwrap(t, err.error, "discard", loc)
		}
	}

	set_color :: proc(t: ^testing.T, map_: ^Map, color: string, loc := #caller_location) {
		value := strings.concatenate({`"`, color, `"`}, context.temp_allocator)
		unified_unwrap(t, map_set_style_layer_property(map_, "bg", "background-color", value), color, loc)
	}

	// The `Frame_Result.generation` of a frame that `map_` renders.
	@(require_results)
	rendered_generation :: proc(t: ^testing.T, map_: ^Map, loc := #caller_location) -> u64 {
		frame, err := map_render(map_, .Force)
		defer frame_result_destroy(&frame)
		unified_unwrap(t, err, "render", loc)
		testing.expect_value(t, frame.disposition, Frame_Disposition.Rendered, loc)
		return frame.generation
	}

	// A ring of the host's Metal textures on the host's queue.
	@(test)
	port__map__target__borrowed_ring_renders_acquires_replaces_and_quarantines :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_metal(t, unified_has_device()) do return
		support.autorelease_scope()
		host := host_make(t)
		defer host_destroy(&host)
		textures := make_textures(&host, SIZE, 3)
		defer release_textures(textures[:])

		map_ := unified_portable_map(.Continuous, SIZE)
		defer map_destroy(&map_)
		attach_ring(t, &map_, &host, textures[:])
		plan, has_plan := map_ring_plan(&map_)
		if !has_plan {
			testing.fail_now(t, "borrowed ring plan")
		}
		testing.expect_value(t, plan.depth, 3)
		testing.expect_value(t, plan.producer, mln_gfx.Sync_Kind.Queue_Order)
		testing.expect(t, .Queue_Order in plan.consumer)
		testing.expect(t, .Cpu_Complete in plan.consumer)
		testing.expect(t, plan.export_kind == nil)

		// A borrowed ring's map resizes with new textures only.
		unified_expect_kind(t, map_resize(&map_, Logical_Extent{size = {64, 64}, scale_factor = 1.0}), .Unsupported)
		testing.expect_value(t, unified_extent(&map_).size, SIZE)

		// The host reads red from slot 0 on the queue that drew it.
		testing.expect(t, map_set_style_json(&map_, solid_background_style("#ff0000")) == nil, "load red")
		unified_render(t, &map_, .If_Changed, .Rendered, "render red")
		pixels, pixels_err := map_read_pixels(&map_)
		mln_style.bitmap_image_destroy(&pixels)
		unified_expect_kind(t, pixels_err, .Unsupported)
		first := acquire(t, &map_)
		testing.expect_value(t, first.slot, 0)
		testing.expect_value(t, acquired_frame_producer_sync(&first).kind, mln_gfx.Sync_Kind.Queue_Order)
		testing.expect(t, acquired_frame_accepts(&first, .Queue_Order))
		if texture := acquired_frame_texture(&first); testing.expect(t, texture != nil, "metal texture") {
			metal, is_metal := texture.kind.(Frame_Texture_Kind_Metal)
			testing.expect(t, is_metal)
			testing.expect_value(t, metal.texture, u64(uintptr(textures[0])))
		}
		testing.expect_value(t, center_pixel(&host, textures[0]), [4]u8{255, 0, 0, 255})
		expect_released(t, map_release_frame(&map_, first, sync_of(.Queue_Order)))
		testing.expect_value(t, map_acquired_frames(&map_), 0)

		// Of several frames that nobody acquired, the host gets the newest.
		set_color(t, &map_, "#00ff00")
		unified_render(t, &map_, .If_Changed, .Rendered, "render green")
		set_color(t, &map_, "#0000ff")
		blue := unified_render(t, &map_, .If_Changed, .Rendered, "render blue")
		newest := acquire(t, &map_)
		testing.expect_value(t, newest.result.frame_generation, blue)
		testing.expect_value(t, center_pixel(&host, textures[newest.slot]), [4]u8{0, 0, 255, 255})
		expect_no_frame(t, &map_)

		// With every slot held, nothing renders.
		unified_render(t, &map_, .Force, .Rendered, "render 2nd")
		second := acquire(t, &map_)
		unified_render(t, &map_, .Force, .Rendered, "render 3rd")
		third := acquire(t, &map_)
		testing.expect_value(t, map_acquired_frames(&map_), 3)
		unified_render(t, &map_, .Force, .Target_Not_Ready, "render full")

		// The ring can't go while the host holds its frames.
		NEW_SIZE :: mln_style.Size{40, 24}
		NEW_PIXELS :: mln_style.Size{80, 48}
		new_textures := make_textures(&host, NEW_PIXELS, 3)
		defer release_textures(new_textures[:])
		_, held_err := map_set_ring(
			&map_,
			Logical_Extent{size = NEW_SIZE, scale_factor = 2.0},
			ring_of(new_textures[:], NEW_PIXELS),
		)
		unified_expect_kind(t, held_err, .Invalid_State)
		_, _, release_err := map_release_target(&map_)
		unified_expect_kind(t, release_err, .Invalid_State)

		// A sync that the ring doesn't take gives the frame and the sync back.
		bad_sync := map_release_frame(&map_, third, sync_of(.Sync_Fd))
		if !testing.expect(t, bad_sync != nil, "unsupported sync") do return
		testing.expect_value(t, bad_sync.error.kind, mln_style.Error_Kind.Unsupported)
		testing.expect(t, bad_sync.consumer != nil)
		returned, was_returned := bad_sync.frame.?
		if !testing.expect(t, was_returned, "unconsumed frame returned") do return
		bad_sync.frame = nil
		release_frame_error_destroy(&bad_sync)
		testing.expect_value(t, map_acquired_frames(&map_), 3)

		// Discarding quarantines each slot, also in a ring of the same textures.
		discard(t, &map_, returned)
		discard(t, &map_, newest)
		discard(t, &map_, second)
		testing.expect_value(t, map_acquired_frames(&map_), 0)
		unified_render(t, &map_, .If_Changed, .Target_Not_Ready, "all quarantined")
		sync_, err := map_set_ring(
			&map_,
			Logical_Extent{size = {24, 24}, scale_factor = 1.0},
			ring_of(textures[:], SIZE),
		)
		unified_unwrap(t, err, "replace keeping quarantined textures")
		testing.expect_value(t, unified_extent(&map_).size, mln_style.Size{24, 24})
		unified_render(t, &map_, .Force, .Target_Not_Ready, "still quarantined")

		// Of the quarantined textures, a ring that keeps one in another slot
		// draws into the others.
		mixed := [3]^MTL.Texture{new_textures[0], textures[0], new_textures[1]}
		mixed_textures := make_textures(&host, SIZE, 2)
		defer release_textures(mixed_textures[:])
		mixed[0], mixed[2] = mixed_textures[0], mixed_textures[1]
		_, err = map_set_ring(&map_, Logical_Extent{size = SIZE, scale_factor = 1.0}, ring_of(mixed[:], SIZE))
		unified_unwrap(t, err, "keep one quarantined texture")
		for slot in ([?]int{2, 0, 2}) {
			unified_render(t, &map_, .Force, .Rendered, "render beside the quarantined slot")
			frame := acquire(t, &map_)
			testing.expect_value(t, frame.slot, slot)
			expect_released(t, map_release_frame(&map_, frame, sync_of(.Queue_Order)))
		}

		// New textures are free, and the extent and scale factor follow. A
		// frame of the ring before them is gone.
		unified_render(t, &map_, .Force, .Rendered, "render a frame that nobody acquires")
		sync_, err = map_set_ring(
			&map_,
			Logical_Extent{size = NEW_SIZE, scale_factor = 2.0},
			ring_of(new_textures[:], NEW_PIXELS),
		)
		unified_unwrap(t, err, "set fresh ring")
		testing.expect_value(t, sync_.kind, mln_gfx.Sync_Kind.Queue_Order)
		testing.expect_value(t, map_.scale_factor, 2.0)
		testing.expect_value(t, unified_extent(&map_).size, NEW_SIZE)
		expect_no_frame(t, &map_)
		unified_render(t, &map_, .If_Changed, .Rendered, "render new ring")
		frame_new := acquire(t, &map_)
		if texture := acquired_frame_texture(&frame_new); testing.expect(t, texture != nil, "new texture") {
			testing.expect_value(t, texture.size, mln_gfx.Size{80, 48})
		}
		testing.expect_value(t, center_pixel(&host, new_textures[frame_new.slot]), [4]u8{0, 0, 255, 255})

		// Another map gives the frame and the sync back.
		other_map := unified_portable_map(.Continuous, SIZE)
		defer map_destroy(&other_map)
		other_textures := make_textures(&host, SIZE, 1)
		defer release_textures(other_textures[:])
		attach_ring(t, &other_map, &host, other_textures[:])
		wrong_release := map_release_frame(&other_map, frame_new, sync_of(.Queue_Order))
		if !testing.expect(t, wrong_release != nil, "wrong map release") do return
		testing.expect_value(t, wrong_release.error.kind, mln_style.Error_Kind.Invalid_State)
		release_back, has_release_back := wrong_release.frame.?
		consumer, has_consumer := wrong_release.consumer.?
		if !testing.expect(t, has_release_back && has_consumer, "returned from wrong release") do return
		wrong_discard := map_discard_frame(&other_map, release_back)
		if !testing.expect(t, wrong_discard != nil, "wrong map discard") do return
		testing.expect_value(t, wrong_discard.error.kind, mln_style.Error_Kind.Invalid_State)
		expect_released(t, map_release_frame(&map_, wrong_discard.frame, consumer))
		testing.expect_value(t, map_acquired_frames(&map_), 0)

		map_clear_target(&map_)
		testing.expect(t, !map_has_target(&map_))
		expect_absent(t, map_ring_plan(&map_))

		// A release lets go of the ring, quarantine included, and keeps the
		// renderer for the next one.
		testing.expect(t, map_set_style_json(&other_map, solid_background_style("#ff00ff")) == nil, "load magenta")
		unified_render(t, &other_map, .If_Changed, .Rendered, "render other")
		discard(t, &other_map, acquire(t, &other_map))
		unified_render(t, &other_map, .Force, .Target_Not_Ready, "other quarantined")
		released_sync, has_sync, released_err := map_release_target(&other_map)
		unified_unwrap(t, released_err, "release other target")
		testing.expect(t, has_sync)
		testing.expect_value(t, released_sync.kind, mln_gfx.Sync_Kind.Queue_Order)
		unified_render(t, &other_map, .Force, .Target_Not_Ready, "other released")
		sync_, err = map_set_ring(
			&other_map,
			Logical_Extent{size = SIZE, scale_factor = 1.0},
			ring_of(other_textures[:], SIZE),
		)
		unified_unwrap(t, err, "restore other ring")
		testing.expect_value(t, sync_.kind, mln_gfx.Sync_Kind.Cpu_Complete)
		unified_render(t, &other_map, .If_Changed, .Rendered, "render restored")
		restored := acquire(t, &other_map)
		testing.expect_value(t, center_pixel(&host, other_textures[restored.slot]), [4]u8{255, 0, 255, 255})
		expect_released(t, map_release_frame(&other_map, restored, sync_of(.Queue_Order)))
	}

	// A frame carries the generation of its target, which each change of the
	// target counts, and a change to what the target already is does not.
	@(test)
	port__map__target__frames_count_the_changes_of_their_target :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_metal(t, unified_has_device()) do return
		support.autorelease_scope()
		host := host_make(t)
		defer host_destroy(&host)
		textures := make_textures(&host, SIZE, 2)
		defer release_textures(textures[:])
		map_ := unified_portable_map(.Continuous, SIZE)
		defer map_destroy(&map_)
		testing.expect(t, map_set_style_json(&map_, solid_background_style("#ff0000")) == nil)

		attach_ring(t, &map_, &host, textures[:])
		testing.expect_value(t, rendered_generation(t, &map_), 1)
		extent := Logical_Extent {
			size         = SIZE,
			scale_factor = 1.0,
		}
		sync_, err := map_set_ring(&map_, extent, ring_of(textures[:], SIZE))
		unified_unwrap(t, err)
		testing.expect_value(t, sync_.kind, mln_gfx.Sync_Kind.Cpu_Complete)
		testing.expect_value(t, rendered_generation(t, &map_), 1)
		_, err = map_set_ring(&map_, extent, ring_of(textures[:1], SIZE))
		unified_expect_kind(t, err, .Invalid_Argument)
		testing.expect_value(t, rendered_generation(t, &map_), 1)
		// The ring's order, its scale factor and its size each count.
		textures[0], textures[1] = textures[1], textures[0]
		_, err = map_set_ring(&map_, extent, ring_of(textures[:], SIZE))
		unified_unwrap(t, err)
		testing.expect_value(t, rendered_generation(t, &map_), 2)
		extent.scale_factor = 2.0
		_, err = map_set_ring(&map_, extent, ring_of(textures[:], SIZE))
		unified_unwrap(t, err)
		testing.expect_value(t, map_.scale_factor, 2.0)
		testing.expect_value(t, rendered_generation(t, &map_), 3)
		extent.size = {16, 16}
		_, err = map_set_ring(&map_, extent, ring_of(textures[:], SIZE))
		unified_unwrap(t, err)
		testing.expect_value(t, unified_extent(&map_).size, extent.size)
		testing.expect_value(t, rendered_generation(t, &map_), 4)
		_, _, err = map_release_target(&map_)
		unified_unwrap(t, err)
		// The release lets go of the ring and of the frame that nobody acquired.
		attached, _ := &map_.attached.?
		testing.expect(t, target_session_borrowed_ring(&attached.session) == nil)
		testing.expect(
			t,
			target_session_release_slot(&attached.session, 0, sync_of(.Queue_Order)) ==
			Slot_Release_Outcome(Slot_Release_Outcome_Already_Released{}),
		)
		expect_no_frame(t, &map_)
		_, err = map_set_ring(&map_, extent, ring_of(textures[:], SIZE))
		unified_unwrap(t, err)
		testing.expect_value(t, rendered_generation(t, &map_), 6)
	}

	// How many frames an overlay drew over, and how often it was dropped.
	Overlay_Counts :: struct {
		drawn, dropped: int,
		size:           mln_gfx.Size,
	}

	@(require_results)
	counting_overlay :: proc(counts: ^Overlay_Counts) -> Surface_Overlay {
		return Surface_Overlay_Metal(
			support.closure_create(counts, proc(env: rawptr, target: ^mln_mtl.Overlay_Target) {
					counts := (^^Overlay_Counts)(env)^
					counts.drawn += 1
					counts.size = target.size
				}, proc(env: ^^Overlay_Counts) {
					env^.dropped += 1
				}),
		)
	}

	// A map on a layer draws the overlay over its frames, through a resize, a
	// release and another layer, each with the overlay that was set for it.
	@(test)
	port__map__target__a_layer_shows_the_overlay_set_for_it :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_metal(t, unified_has_device()) do return
		support.autorelease_scope()
		layers: [2]^CA.MetalLayer
		for &layer in layers {
			layer = CA.MetalLayer.alloc()->init()
		}
		defer for layer in layers {
			layer->release()
		}
		surface_of :: proc(layer: ^CA.MetalLayer) -> Device_Surface {
			return device_surface_metal_layer(mln_mtl.layer_from_raw(layer))
		}
		map_ := unified_portable_map(.Continuous, SIZE)
		defer map_destroy(&map_)
		testing.expect(t, map_set_style_json(&map_, solid_background_style("#ff0000")) == nil)
		counts: [4]Overlay_Counts

		// The overlay waits for a surface, which an offscreen target isn't.
		unified_expect_kind(t, map_set_surface(&map_, SIZE, surface_of(layers[0])), .Invalid_State)
		map_set_overlay(&map_, counting_overlay(&counts[0]))
		map_set_overlay(&map_, counting_overlay(&counts[1]))
		testing.expect_value(t, counts[0].dropped, 1)
		unified_unwrap(t, map_set_target(&map_, Map_Target_Offscreen{size = SIZE, device = nil}))
		unified_expect_kind(t, map_set_surface(&map_, {8, 8}, surface_of(layers[0])), .Unsupported)
		testing.expect_value(t, unified_extent(&map_).size, SIZE)
		testing.expect_value(t, counts[1].dropped, 0)
		unified_unwrap(
			t,
			map_set_target(&map_, Map_Target_Surface{size = SIZE, surface = surface_of(layers[0]), device = nil}),
			"attach layer",
		)
		testing.expect_value(t, rendered_generation(t, &map_), 2)
		testing.expect_value(t, counts[1].drawn, 1)
		testing.expect_value(t, counts[1].size, mln_gfx.Size{32, 32})
		pixels, pixels_err := map_read_pixels(&map_)
		mln_style.bitmap_image_destroy(&pixels)
		unified_expect_kind(t, pixels_err, .Unsupported)
		unified_expect_kind(t, map_set_surface(&map_, {}, surface_of(layers[1])), .Invalid_Argument)

		unified_unwrap(t, map_resize(&map_, Logical_Extent{size = SIZE, scale_factor = 2.0}))
		testing.expect_value(t, rendered_generation(t, &map_), 3)
		testing.expect_value(t, counts[1].drawn, 2)
		testing.expect_value(t, counts[1].size, mln_gfx.Size{64, 64})

		// Without a surface, nothing draws; the next one has no overlay of the
		// first.
		_, has_sync, release_err := map_release_target(&map_)
		unified_unwrap(t, release_err, "release")
		testing.expect(t, !has_sync)
		testing.expect_value(t, counts[1].dropped, 1)
		unified_render(t, &map_, .Force, .Target_Not_Ready, "render released")
		unified_unwrap(t, map_set_surface(&map_, {20, 10}, surface_of(layers[1])), "another layer")
		testing.expect_value(t, unified_extent(&map_).size, mln_style.Size{20, 10})
		testing.expect_value(t, rendered_generation(t, &map_), 5)
		testing.expect_value(t, counts[1].drawn, 2)
		map_set_overlay(&map_, counting_overlay(&counts[2]))
		unified_unwrap(t, map_set_surface(&map_, {20, 10}, surface_of(layers[0])), "the first layer")
		// The map keeps none of it.
		map_set_overlay(&map_, nil)
		testing.expect_value(t, counts[2].dropped, 0)
		testing.expect_value(t, rendered_generation(t, &map_), 6)
		testing.expect_value(t, counts[2].drawn, 1)
		testing.expect_value(t, counts[2].size, mln_gfx.Size{40, 20})

		// A surface that fails, here for another backend's overlay, leaves the
		// one before it at the new size.
		map_set_overlay(&map_, Surface_Overlay_Gl{})
		unified_expect_kind(t, map_set_surface(&map_, {30, 20}, surface_of(layers[1])), .Unsupported)
		testing.expect_value(t, rendered_generation(t, &map_), 7)
		testing.expect_value(t, counts[2].drawn, 2)
		testing.expect_value(t, counts[2].size, mln_gfx.Size{60, 40})

		map_set_overlay(&map_, counting_overlay(&counts[3]))
		map_abandon_target(&map_)
		testing.expect_value(t, counts[2].dropped, 1)
		testing.expect_value(t, counts[3].dropped, 0)
	}
}

#+build darwin
#+test
#+private file
package mln_engine

// Each kind of local target, that what a target takes is destroyed once on
// every path, and what a device's types answer.

import "core:os"
import "core:strings"
import "core:sync"
import NS "core:sys/darwin/Foundation"
import "core:sys/posix"
import "core:testing"
import mln_mtl "mln:backends/metal"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import raw_window_handle "mln:third_party/raw_window_handle"
import MTL "vendor:darwin/Metal"
import CA "vendor:darwin/QuartzCore"

// The Metal device, `ok` false where the machine has none. Free it with
// `target_device_destroy`.
test_device :: proc(t: ^testing.T, loc := #caller_location) -> (device: Target_Device, ok: bool) {
	err: mln_style.Error
	device, err = target_device_with_backend(.Metal, DEVICE_OPTIONS_DEFAULT)
	if !testkit.require_metal(t, err == nil || err.message != "No Metal device") do return
	expect_ok(t, err, loc)
	return device, err == nil
}

expect_ok :: proc(t: ^testing.T, err: mln_style.Error, loc := #caller_location) {
	testing.expect_value(t, err.message if err != nil else "", "", loc)
}

expect_error :: proc(
	t: ^testing.T,
	err: mln_style.Error,
	kind: mln_style.Error_Kind,
	message: string,
	loc := #caller_location,
) {
	if testing.expect(t, err != nil, "the call fails", loc = loc) {
		testing.expect_value(t, err.kind, kind, loc)
		testing.expect_value(t, err.message, message, loc)
	}
}

// Clears the target's frame to red; whether the target had a frame.
clear_frame :: proc(target: ^Local_Target) -> bool {
	image := local_target_begin_frame(target) or_return
	gpu := local_target_gpu(target)
	desc := mln_gfx.Pass_Desc {
		label = "clear",
		color = mln_gfx.Color_Attachment{texture = image.color, load = mln_gfx.Rgba{1, 0, 0, 1}},
	}
	return mln_gfx.gpu_begin_pass(gpu, &desc) == nil && mln_gfx.gpu_end_pass(gpu) == nil
}

// The color texture of the target's frame, which it begins unless it has one.
frame_color :: proc(target: ^Local_Target) -> Maybe(mln_gfx.Texture_Id) {
	image, begun := local_target_begin_frame(target)
	if !begun {
		return nil
	}
	return image.color
}

// Checks that the target's `Gpu` knows `texture` no more.
expect_destroyed :: proc(
	t: ^testing.T,
	target: ^Local_Target,
	texture: Maybe(mln_gfx.Texture_Id),
	loc := #caller_location,
) {
	texture_, ok := texture.?
	_, err := mln_gfx.gpu_read_texture(local_target_gpu(target), texture_, mln_gfx.texture_region_whole({1, 1}))
	_, destroyed := err.(mln_gfx.Gpu_Error_Unknown_Id)
	testing.expect(t, ok && destroyed, "the target's texture was destroyed", loc = loc)
}

// A descriptor for a value to own, and a `reader` that tells whether it is
// still open (`watched_fd_is_open`), as its number may be another's by then.
watched_fd :: proc(t: ^testing.T, loc := #caller_location) -> (fd, reader: posix.FD) {
	ends: [2]posix.FD
	testing.expect(t, posix.pipe(&ends) == .OK, "a pipe", loc = loc)
	testing.expect(t, posix.fcntl(ends[0], .SETFL, posix.O_Flags{.NONBLOCK}) != -1, "a pipe's flags", loc = loc)
	return ends[1], ends[0]
}

watched_fd_is_open :: proc(reader: posix.FD) -> bool {
	byte_: [1]u8
	return posix.read(reader, &byte_[0], 1) == -1 && posix.errno() == .EAGAIN
}

// An overlay that counts its drops into `drops`.
counting_overlay :: proc(drops: ^int) -> Surface_Overlay {
	return support.closure_create(drops, proc(env: rawptr, target: ^mln_mtl.Overlay_Target) {}, proc(env: ^^int) {
		env^^ += 1
	})
}

@(test)
port__target__local__an_offscreen_target_draws_and_reads_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	device, device_ok := test_device(t)
	if !device_ok do return
	defer target_device_destroy(&device)
	size := mln_style.Size{4, 3}
	target, err := local_target_offscreen(target_device_clone(&device), size)
	defer local_target_destroy(&target)
	expect_ok(t, err)
	if err != nil do return

	testing.expect_value(t, target_device_backend(&target.device), mln_gfx.Type.Metal)
	_, metal := local_target_backend(&target).(Backend_Ref_Metal)
	testing.expect(t, metal)
	testing.expect(t, local_target_lost(&target) == nil)
	testing.expect(t, local_target_is_offscreen(&target))
	testing.expect(t, !local_target_is_presenting(&target) && !local_target_is_borrowed(&target))
	testing.expect(t, !local_target_released(&target) && !local_target_ring_released(&target))
	testing.expect(t, local_target_renderer(&target) == nil && local_target_renderer(&target) == nil)
	testing.expect(t, local_target_tear_down_renderer(&target) == nil)
	{
		update: Update_Parameters
		_, render_err, drawn := local_target_render(&target, &update)
		testing.expect(t, render_err == nil && !drawn)
	}
	testing.expect(t, local_target_gpu(&target) != nil)

	{
		_, read_err := local_target_read_image(&target)
		expect_error(t, read_err, .Invalid_State, "the target has no frame since it was made or resized")
	}
	testing.expect(t, local_target_ready_for_frame(&target))
	for next in ([2]mln_style.Size{size, {2, 5}}) {
		local_target_resize(&target, next)
		testing.expect(t, clear_frame(&target))
		image, read_err := local_target_read_image(&target)
		defer mln_style.bitmap_image_destroy(&image)
		expect_ok(t, read_err)
		testing.expect_value(t, image.size, next)
		testing.expect_value(t, len(image.data), int(4 * next.width * next.height))
		for channel, i in image.data {
			testing.expect_value(t, channel, u8(255) if i % 4 == 0 || i % 4 == 3 else 0)
		}
	}
	local_target_resize(&target, {0, 5})
	testing.expect(t, !local_target_ready_for_frame(&target))
	testing.expect(t, !clear_frame(&target))

	NO_RING :: "the target has no ring"
	EXPORTS_NONE :: "the target exports no ring"
	expect_error(t, local_target_select_slot(&target, 0), .Unsupported, NO_RING)
	expect_error(t, local_target_discard_slot(&target, 0), .Unsupported, NO_RING)
	{
		// The sync file goes with the consumer that no ring takes.
		fd, reader := watched_fd(t)
		defer posix.close(reader)
		consumer := mln_gfx.Consumer_Sync {
			sync = {kind = .Sync_Fd},
			sync_file = fd,
		}
		expect_error(t, local_target_release_slot(&target, 0, consumer), .Unsupported, NO_RING)
		testing.expect(t, !watched_fd_is_open(reader))
	}
	{
		descriptor := MTL.TextureDescriptor.alloc()->init()
		defer descriptor->release()
		texture := device.(Target_Device_Metal).device->newTextureWithDescriptor(descriptor)
		if testing.expect(t, texture != nil) {
			references := texture->retainCount()
			ring := borrowed_ring_metal(mln_mtl.borrowed_textures_from_raw({texture}, nil, {4, 3}))
			testing.expect_value(t, texture->retainCount(), references + 1)
			_, set_err := local_target_set_ring(&target, ring)
			expect_error(t, set_err, .Unsupported, NO_RING)
			testing.expect_value(t, texture->retainCount(), references)
			texture->release()
		}
	}
	expect_error(t, local_target_restore_exported(&target, size), .Unsupported, EXPORTS_NONE)
	_, resize_err := local_target_resize_exported(&target, size, nil)
	expect_error(t, resize_err, .Unsupported, EXPORTS_NONE)
	testing.expect(t, testkit.maybe(local_target_exported_size(&target)) == nil)
	testing.expect(t, local_target_exported_texture(&target, 0) == nil)
	_, ok, release_err := local_target_release_surface(&target)
	testing.expect(t, release_err == nil && !ok)
}

@(test)
port__target__local__a_borrowed_ring_lets_go_of_its_textures_and_takes_new_ones :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	device, device_ok := test_device(t)
	if !device_ok do return
	defer target_device_destroy(&device)
	metal := &device.(Target_Device_Metal)
	size := mln_gfx.Size{4, 4}
	textures: [4]^MTL.Texture
	for &texture in textures {
		descriptor := MTL.TextureDescriptor.alloc()->init()
		defer descriptor->release()
		descriptor->setPixelFormat(.BGRA8Unorm)
		descriptor->setWidth(NS.UInteger(size.width))
		descriptor->setHeight(NS.UInteger(size.height))
		descriptor->setUsage({.RenderTarget, .ShaderRead})
		texture = metal.device->newTextureWithDescriptor(descriptor)
	}
	defer for texture in textures {
		texture->release()
	}
	references := textures[0]->retainCount()
	ring_of :: proc(textures: []^MTL.Texture, size: mln_gfx.Size) -> Borrowed_Ring {
		raw := make([]rawptr, len(textures), context.temp_allocator)
		for texture, i in textures {
			raw[i] = texture
		}
		return borrowed_ring_metal(mln_mtl.borrowed_textures_from_raw(raw, nil, size))
	}
	ring := ring_of(textures[:2], size)
	defer borrowed_ring_destroy(&ring)
	testing.expect_value(t, borrowed_ring_backend(&ring), mln_gfx.Type.Metal)
	testing.expect_value(t, borrowed_ring_depth(&ring), 2)
	testing.expect_value(t, borrowed_ring_physical_size(&ring), size)
	testing.expect(
		t,
		!borrowed_ring_has_depth(&ring) && testkit.maybe(borrowed_ring_depth_stencil_format(&ring)) == nil,
	)
	testing.expect(t, borrowed_ring_takes_depth_on(&ring, &device))
	other := ring_of(textures[1:], size)
	testing.expect(t, borrowed_ring_same_texture(&ring, 1, &other, 0))
	testing.expect(t, !borrowed_ring_same_texture(&ring, 0, &other, 0))
	testing.expect(t, !borrowed_ring_same_texture(&ring, 2, &other, 0))
	testing.expect(t, !borrowed_ring_equal(&ring, &other))
	borrowed_ring_destroy(&other)
	testing.expect(t, borrowed_ring_texture(&ring, 2, &device) == nil)
	if texture, ok := borrowed_ring_texture(&ring, 1, &device).?; testing.expect(t, ok) {
		want := Frame_Texture {
			size = size,
			kind = Frame_Texture_Kind_Metal {
				texture = u64(uintptr(textures[1])),
				device = u64(uintptr(metal.device)),
				pixel_format = u64(MTL.PixelFormat.BGRA8Unorm),
			},
		}
		testing.expect(t, frame_texture_equal(&texture, &want))
		testing.expect(t, frame_texture_native_kind(&texture) == &texture.kind)
	}
	plan, plan_err := target_device_borrowed_sync_kinds(&device, &ring)
	expect_ok(t, plan_err)
	testing.expect(t, .Cpu_Complete in plan.producer)

	{
		_, err := local_target_borrowed(
			target_device_clone(&device),
			borrowed_ring_clone(&ring),
			.Vulkan_Timeline_Semaphore,
		)
		expect_error(t, err, .Unsupported, "the Metal device can't hand frames over with VulkanTimelineSemaphore")
	}
	target, err := local_target_borrowed(target_device_clone(&device), borrowed_ring_clone(&ring), .Metal_Shared_Event)
	expect_ok(t, err)
	if err != nil do return
	consumer := mln_gfx.Consumer_Sync {
		sync = {kind = .Cpu_Complete},
	}
	testing.expect(t, local_target_is_borrowed(&target) && !local_target_released(&target))
	testing.expect(t, local_target_select_slot(&target, 1) == nil)
	testing.expect(t, clear_frame(&target))
	testing.expect(t, local_target_release_slot(&target, 1, consumer) == nil)
	expect_error(t, local_target_release_slot(&target, 2, consumer), .Invalid_Argument, "the ring has no such slot")
	testing.expect(t, local_target_discard_slot(&target, 0) == nil)
	{
		_, read_err := local_target_read_image(&target)
		expect_error(t, read_err, .Unsupported, "a ring's frames are the host's to read")
		sync_, set_err := local_target_set_ring(&target, ring_of(textures[1:3], size))
		expect_ok(t, set_err)
		testing.expect_value(t, sync_.kind, mln_gfx.Sync_Kind.Metal_Shared_Event)
		_, set_err = local_target_set_ring(&target, ring_of(textures[:3], size))
		expect_error(t, set_err, .Invalid_Argument, "a ring keeps its depth")
	}

	// The released ring keeps the event that its sync names, until a new
	// ring or its drop.
	for restore in ([2]bool{true, false}) {
		sync_, ok, release_err := local_target_release_surface(&target)
		expect_ok(t, release_err)
		testing.expect(t, ok)
		testing.expect_value(t, sync_.kind, mln_gfx.Sync_Kind.Metal_Shared_Event)
		testing.expect(t, local_target_released(&target) && local_target_ring_released(&target))
		testing.expect(t, !local_target_ready_for_frame(&target))
		expect_error(t, local_target_select_slot(&target, 0), .Invalid_State, "the ring was released")
		expect_error(t, local_target_release_slot(&target, 0, consumer), .Invalid_State, "the ring was released")
		sync_, ok, release_err = local_target_release_surface(&target)
		testing.expect(t, release_err == nil && ok)
		testing.expect_value(t, sync_.kind, mln_gfx.Sync_Kind.Cpu_Complete)
		if restore {
			set_err: mln_style.Error
			sync_, set_err = local_target_set_ring(&target, ring_of(textures[2:], size))
			expect_ok(t, set_err)
			testing.expect_value(t, sync_.kind, mln_gfx.Sync_Kind.Cpu_Complete)
			testing.expect(t, !local_target_released(&target) && clear_frame(&target))
		}
	}
	local_target_destroy(&target)
	local_target_destroy(&target)
	borrowed_ring_destroy(&ring)
	testing.expect_value(t, textures[0]->retainCount(), references)
}

@(test)
port__target__local__an_exported_ring_resizes_releases_and_restores_its_images :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	device, device_ok := test_device(t)
	if !device_ok do return
	defer target_device_destroy(&device)
	ring := mln_gfx.Exported_Ring {
		depth      = 2,
		kinds      = {.Io_Surface},
		keep_depth = true,
	}
	size := mln_style.Size{4, 4}
	testing.expect(t, target_device_export_kinds(&device) == {.Io_Surface})
	testing.expect(t, target_device_depth_export_kinds(&device) == {})
	plan, plan_err := target_device_export_plan(&device, &ring)
	expect_ok(t, plan_err)
	testing.expect_value(t, plan.kind, mln_gfx.Export_Kind.Io_Surface)
	testing.expect_value(t, target_device_export_sync_kinds(&device), plan.sync)
	{
		made, made_err := target_device_for_exported_ring(&ring)
		defer target_device_destroy(&made)
		expect_ok(t, made_err)
		opaque := ring
		opaque.kinds = {.Opaque_Fd}
		_, made_err = target_device_for_exported_ring(&opaque)
		// The last backend that was tried.
		LAST :: "Vulkan" when HAS_VULKAN else "Metal"
		expect_error(t, made_err, .Unsupported, "the " + LAST + " device exports none of the ring's kinds of image")
	}

	{
		_, err := local_target_exported(
			target_device_clone(&device),
			&ring,
			plan.kind,
			size,
			.Vulkan_Timeline_Semaphore,
		)
		expect_error(t, err, .Unsupported, "an exported IOSurface hands no frame over with VulkanTimelineSemaphore")
	}
	target, err := local_target_exported(target_device_clone(&device), &ring, plan.kind, size, .Cpu_Complete)
	defer local_target_destroy(&target)
	expect_ok(t, err)
	if err != nil do return
	testing.expect(t, testkit.maybe(local_target_exported_size(&target)) == size)
	testing.expect(t, local_target_select_slot(&target, 1) == nil && clear_frame(&target))
	texture, has_texture := local_target_exported_texture(&target, 1).?
	defer frame_texture_destroy(&texture)
	if testing.expect(t, has_texture) {
		exported, is_exported := texture.kind.(mln_gfx.Exported_Image)
		_, io_surface := exported.(mln_gfx.Exported_Image_Io_Surface)
		testing.expect(t, is_exported && io_surface)
		native := frame_texture_native_kind(&texture)
		if testing.expect(t, native != nil) {
			_, native_metal := native.(Frame_Texture_Kind_Metal)
			testing.expect(t, native_metal)
		}
		testing.expect(t, texture.depth != nil)
		_, has_fd := frame_texture_opaque_fd(&texture)
		_, has_plane := frame_texture_dma_buf_plane_fd(&texture, 0)
		testing.expect(t, !has_fd && !has_plane)
		clone := frame_texture_clone(&texture)
		defer frame_texture_destroy(&clone)
		testing.expect(t, frame_texture_equal(&clone, &texture))
	}

	renewed, resize_err := local_target_resize_exported(&target, size, nil)
	testing.expect(t, resize_err == nil && !renewed)
	renewed, resize_err = local_target_resize_exported(&target, {5, 6}, {1})
	testing.expect(t, resize_err == nil && renewed)
	// The held slot keeps its image until the host gives it back.
	for want in ([2]mln_gfx.Size{{4, 4}, {5, 6}}) {
		held, _ := local_target_exported_texture(&target, 1).?
		defer frame_texture_destroy(&held)
		testing.expect_value(t, held.size, want)
		testing.expect(t, local_target_discard_slot(&target, 1) == nil)
	}
	// Restoring keeps no image: the host holds none.
	expect_ok(t, local_target_restore_exported(&target, {7, 8}))
	restored, _ := local_target_exported_texture(&target, 0).?
	testing.expect_value(t, restored.size, mln_gfx.Size{7, 8})
	frame_texture_destroy(&restored)
	_, ok, release_err := local_target_release_surface(&target)
	testing.expect(t, release_err == nil && !ok)
	testing.expect(t, local_target_released(&target) && !local_target_ring_released(&target))
	testing.expect(t, !local_target_ready_for_frame(&target))
	expect_ok(t, local_target_restore_exported(&target, size))
	testing.expect(t, testkit.maybe(local_target_exported_size(&target)) == size && clear_frame(&target))
	consumer := mln_gfx.Consumer_Sync {
		sync = {kind = .Cpu_Complete},
	}
	expect_ok(t, local_target_release_slot(&target, 0, consumer))
	_, set_err := local_target_set_ring(&target, {})
	expect_error(t, set_err, .Unsupported, "the target has no ring")
}

// A window with the handle `raw`, or without one where that is nil.
Raw_Window :: struct {
	using arc: support.Arc,
	window:    mln_gfx.Window,
	raw:       Maybe(raw_window_handle.Raw_Window_Handle),
	drops:     ^int, // Borrowed: valid for the test.
	asked:     int, // how often its handle was asked for
}

raw_window_window_handle :: proc(
	h: ^raw_window_handle.Has_Window_Handle,
) -> (
	handle: raw_window_handle.Window_Handle,
	err: raw_window_handle.Handle_Error,
) {
	self := container_of((^mln_gfx.Window)(h), Raw_Window, "window")
	self.asked += 1
	raw, ok := self.raw.?
	if !ok {
		return {}, .Unavailable
	}
	return {raw = raw}, .None
}

@(rodata)
raw_window_vtable := mln_gfx.Window_VTable {
	has_window_handle = {window_handle = raw_window_window_handle},
}

raw_window_create :: proc(raw: Maybe(raw_window_handle.Raw_Window_Handle), drops: ^int) -> ^mln_gfx.Window {
	self := support.arc_create(
		Raw_Window{raw = raw, drops = drops},
		proc(self: ^Raw_Window) {self.drops^ += 1},
		context.allocator,
	)
	self.window = {
		owner  = &self.arc,
		vtable = &raw_window_vtable,
	}
	return &self.window
}

// A window whose handle is an X11 one, which Metal presents to no more than to
// any other but a view.
xlib_window_create :: proc(drops: ^int) -> ^mln_gfx.Window {
	return raw_window_create(raw_window_handle.Xlib_Window_Handle{window = 7}, drops)
}

@(test)
port__target__local__a_surface_target_drops_what_it_takes_once_on_every_path :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	device, device_ok := test_device(t)
	if !device_ok do return
	defer target_device_destroy(&device)
	overlays, windows := 0, 0
	size := mln_style.Size{4, 4}
	NO_XLIB :: "Metal presents to no Xlib(XlibWindowHandle { window: 7, visual_id: 0 }) window"

	xlib := device_surface_window(xlib_window_create(&windows))
	testing.expect(t, testkit.maybe(device_surface_surface_type(&xlib)) == .Xlib)
	testing.expect(
		t,
		device_surface_needs_no_device(&xlib) && testkit.maybe(device_surface_host_backend(&xlib)) == nil,
	)
	{
		_, err := local_target_surface(xlib, counting_overlay(&overlays), target_device_clone(&device), size)
		xlib = {}
		expect_error(t, err, .Unsupported, NO_XLIB)
		testing.expect_value(t, [2]int{overlays, windows}, [2]int{1, 1})
	}

	layer := CA.MetalLayer.alloc()->init()
	defer layer->release()
	layers := layer->retainCount()
	{
		// Another backend's overlay.
		surface := device_surface_metal_layer(mln_mtl.layer_from_raw(layer))
		testing.expect(t, testkit.maybe(device_surface_surface_type(&surface)) == .Metal_Layer)
		_, err := local_target_surface(surface, Surface_Overlay_D3d12{}, target_device_clone(&device), size)
		expect_error(t, err, .Unsupported, "the surface's overlay is for another backend than the session's")
		testing.expect_value(t, layer->retainCount(), layers)
	}
	{
		support.autorelease_scope() // for what the frames autorelease
		surface := device_surface_without_frame_rate_cap(device_surface_metal_layer(mln_mtl.layer_from_raw(layer)))
		target, err := local_target_surface(surface, counting_overlay(&overlays), nil, size)
		expect_ok(t, err)
		if err != nil do return
		when ODIN_PLATFORM_SUBTARGET == .Default {
			testing.expect(t, !layer->displaySyncEnabled())
		}
		testing.expect(t, local_target_is_presenting(&target) && !local_target_released(&target))
		testing.expect(t, clear_frame(&target))
		{
			_, read_err := local_target_read_image(&target)
			expect_error(t, read_err, .Unsupported, "a surface session can't read its frames back")
		}

		// A window that no backend presents to is tried on a backend of its own
		// too, and leaves the target what it had.
		new_backend, set_err := local_target_set_surface(
			&target,
			device_surface_window(xlib_window_create(&windows)),
			counting_overlay(&overlays),
			size,
		)
		expect_error(t, set_err, .Unsupported, NO_XLIB)
		testing.expect(t, !new_backend)
		testing.expect_value(t, [2]int{overlays, windows}, [2]int{2, 2})
		testing.expect(t, local_target_ready_for_frame(&target))

		color := frame_color(&target)
		new_backend, set_err = local_target_set_surface(
			&target,
			device_surface_metal_layer(mln_mtl.layer_from_raw(layer)),
			counting_overlay(&overlays),
			size,
		)
		testing.expect(t, set_err == nil && !new_backend)
		testing.expect_value(t, overlays, 3)
		expect_destroyed(t, &target, color)
		when ODIN_PLATFORM_SUBTARGET == .Default {
			testing.expect(t, layer->displaySyncEnabled())
		}

		color = frame_color(&target)
		_, ok, release_err := local_target_release_surface(&target)
		testing.expect(t, release_err == nil && !ok)
		testing.expect_value(t, overlays, 4)
		expect_destroyed(t, &target, color)
		testing.expect(t, local_target_released(&target) && !local_target_ready_for_frame(&target))
		new_backend, set_err = local_target_set_surface(
			&target,
			device_surface_metal_layer(mln_mtl.layer_from_raw(layer)),
			nil,
			size,
		)
		testing.expect(t, set_err == nil && !new_backend && clear_frame(&target))
		local_target_destroy(&target)
	}
	testing.expect_value(t, layer->retainCount(), layers)

	// Only a surface target takes another surface.
	offscreen, offscreen_err := local_target_offscreen(target_device_clone(&device), size)
	defer local_target_destroy(&offscreen)
	expect_ok(t, offscreen_err)
	if offscreen_err != nil do return
	_, set_err := local_target_set_surface(
		&offscreen,
		device_surface_window(xlib_window_create(&windows)),
		counting_overlay(&overlays),
		size,
	)
	expect_error(t, set_err, .Unsupported, "only a surface target presents to another surface")
	testing.expect_value(t, [2]int{overlays, windows}, [2]int{5, 3})
}

@(test)
port__target__device__names_what_this_build_lacks :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		_, err := target_device_with_backend(.Open_GL, DEVICE_OPTIONS_DEFAULT)
		expect_error(t, err, .Unsupported, "this build has no OpenGL backend")
		options := DEVICE_OPTIONS_DEFAULT
		options.adapter = [16]u8{}
		_, err = target_device_with_backend(.Metal, options)
		expect_error(t, err, .Unsupported, "Metal names no GPU by UUID or LUID")
		_, err = target_device_make(options)
		when HAS_VULKAN {
			// Vulkan looks for the UUID, and no GPU has it.
			if testing.expect(t, err != nil) {
				testing.expect_value(t, err.kind, mln_style.Error_Kind.Not_Found)
			}
		} else {
			expect_error(t, err, .Unsupported, "this build has no WebGPU backend")
		}
		// A GPU that isn't there is no missing backend: no other is tried.
		options.adapter = max(int)
		_, err = target_device_make(options)
		if testing.expect(t, err != nil) {
			testing.expect_value(t, err.kind, mln_style.Error_Kind.Not_Found)
		}
	}
	testing.expect(t, surface_type_presents_with(.Metal_Layer, .Metal))
	testing.expect(t, !surface_type_presents_with(.Win32, .Metal) && !surface_type_presents_with(.Win32, .Vulkan))
	testing.expect(t, surface_type_check_available(.Metal_Layer) == nil)
	testing.expect(t, surface_type_check_device(.Metal_Layer, nil) == nil)
	expect_error(
		t,
		surface_type_check_available(.D3d12_Composition),
		.Unsupported,
		"this build presents to no D3d12Composition surface",
	)
	expect_error(
		t,
		surface_type_check_device(.Android_Ndk, nil),
		.Unsupported,
		"the device presents to no AndroidNdk surface",
	)
	testing.expect(t, testkit.maybe(canvas_format_from_name("rgba16float")) == .Rgba16_Float)
	testing.expect(t, testkit.maybe(canvas_format_from_name("rgba8")) == nil)
}

@(test)
port__target__local__a_target_owns_the_renderer_that_draws_into_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	device, device_ok := test_device(t)
	if !device_ok do return
	defer target_device_destroy(&device)
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	size := mln_style.Size{8, 8}
	style_ := mln_style.shared_style_create(style_of(`{"version": 8, "sources": {}, "layers": []}`))
	transform := transform_make(.None)
	defer transform_destroy(&transform)
	testing.expect(t, transform_resize(&transform, size) == nil)
	parameters := support.arc_create(
		update_parameters(style_, view_clone(&transform.state.view), .Continuous),
		update_parameters_destroy,
	)
	defer support.arc_release(parameters)

	target, err := local_target_offscreen(target_device_clone(&device), size)
	defer local_target_destroy(&target)
	expect_ok(t, err)
	if err != nil do return
	Making :: struct {
		pool: ^Pool,
		made: int,
	}
	making := Making {
		pool = &pool_,
	}
	make_ :: proc(gpu: ^mln_gfx.Gpu, making: ^Making) -> Renderer {
		making.made += 1
		return renderer_make(
			gpu,
			1.0,
			Local_Glyphs{},
			registry(),
			support.arc_closure_from_proc(proc(env: rawptr) {}),
			making.pool,
		)
	}
	// The last renderer goes with the target.
	for made in 1 ..= 2 {
		renderer := local_target_renderer_or(&target, make_, &making)
		testing.expect(t, renderer != nil && renderer == local_target_renderer(&target))
		testing.expect(t, local_target_renderer_or(&target, make_, &making) == renderer)
		renderer_set_event_buffering(renderer, true)
		testing.expect_value(t, making.made, made)
		testing.expect(t, local_target_gpu(&target) != nil)

		handoff, render_err, drawn := local_target_render(&target, parameters)
		defer mln_gfx.handoff_destroy(&handoff)
		expect_ok(t, render_err)
		_, read_back := handoff.(mln_gfx.Handoff_Read_Back)
		testing.expect(t, drawn && read_back)
		finished := 0
		events := renderer_take_events(renderer)
		for &event in events {
			if frame, ok := event.(Renderer_Event_Render_Frame_Finished); ok {
				finished += 1
				testing.expect(t, frame.error == nil)
			}
			renderer_event_destroy(&event)
		}
		delete(events)
		testing.expect_value(t, finished, 1)
		image, read_err := local_target_read_image(&target)
		defer mln_style.bitmap_image_destroy(&image)
		expect_ok(t, read_err)
		testing.expect_value(t, image.size, size)

		// An update whose frame has nothing to draw into is dropped.
		local_target_resize(&target, {})
		_, render_err, drawn = local_target_render(&target, parameters)
		testing.expect(t, !drawn && render_err == nil)
		local_target_resize(&target, size)
		if made == 1 {
			testing.expect(t, local_target_tear_down_renderer(&target) != nil)
			testing.expect(t, local_target_renderer(&target) == nil)
		}
	}
}

@(test)
port__target__local__a_lost_device_fails_its_targets :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	device, device_ok := test_device(t)
	if !device_ok do return
	defer target_device_destroy(&device)
	target, err := local_target_offscreen(target_device_clone(&device), {4, 4})
	defer local_target_destroy(&target)
	expect_ok(t, err)
	if err != nil do return
	testing.expect(t, target_device_lost(&device) == nil && local_target_lost(&target) == nil)
	// As the handler of a command buffer that Metal rejects does.
	lost := device.(Target_Device_Metal).lost
	sync.mutex_lock(&lost.mutex)
	lost.message = strings.clone("gone", lost.allocator)
	sync.mutex_unlock(&lost.mutex)
	expect_error(t, target_device_lost(&device), .Target_Lost, "gone")
	expect_error(t, local_target_lost(&target), .Target_Lost, "gone")
}

@(test)
port__target__local__a_ring_draws_into_the_hosts_depth_textures :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	device, device_ok := test_device(t)
	if !device_ok do return
	defer target_device_destroy(&device)
	metal := &device.(Target_Device_Metal)
	size := mln_gfx.Size{4, 4}
	formats := [3]MTL.PixelFormat{.BGRA8Unorm, .Depth32Float_Stencil8, .Depth32Float}
	textures: [3]^MTL.Texture
	for &texture, i in textures {
		descriptor := MTL.TextureDescriptor.alloc()->init()
		defer descriptor->release()
		descriptor->setPixelFormat(formats[i])
		descriptor->setWidth(NS.UInteger(size.width))
		descriptor->setHeight(NS.UInteger(size.height))
		descriptor->setUsage({.RenderTarget})
		descriptor->setStorageMode(.Private)
		texture = metal.device->newTextureWithDescriptor(descriptor)
	}
	defer for texture in textures {
		texture->release()
	}
	references := textures[1]->retainCount()

	{
		ring := borrowed_ring_metal(mln_mtl.borrowed_textures_from_raw({textures[0]}, {textures[1]}, size))
		defer borrowed_ring_destroy(&ring)
		testing.expect(t, borrowed_ring_has_depth(&ring))
		testing.expect(t, testkit.maybe(borrowed_ring_depth_stencil_format(&ring)) == .Depth32_Float_Stencil8)
		testing.expect(t, borrowed_ring_takes_depth_on(&ring, &device))
		texture, _ := borrowed_ring_texture(&ring, 0, &device).?
		want := Frame_Texture {
			size = size,
			kind = native_texture(u64(uintptr(textures[0])), u64(formats[0]), metal),
			depth = mln_gfx.Frame_Depth {
				texture = mln_gfx.Native_Texture_Metal {
					texture = u64(uintptr(textures[1])),
					pixel_format = u64(formats[1]),
				},
			},
		}
		testing.expect(t, frame_texture_equal(&texture, &want))
		want.depth = nil
		testing.expect(t, !frame_texture_equal(&texture, &want))
		target, err := local_target_borrowed(target_device_clone(&device), borrowed_ring_clone(&ring), .Cpu_Complete)
		defer local_target_destroy(&target)
		expect_ok(t, err)
		testing.expect(t, err != nil || clear_frame(&target))
	}
	{
		// Another depth format is one that a session draws nothing into.
		ring := borrowed_ring_metal(mln_mtl.borrowed_textures_from_raw({textures[0]}, {textures[2]}, size))
		defer borrowed_ring_destroy(&ring)
		testing.expect(
			t,
			borrowed_ring_has_depth(&ring) && testkit.maybe(borrowed_ring_depth_stencil_format(&ring)) == nil,
		)
		testing.expect(t, !borrowed_ring_takes_depth_on(&ring, &device))
		_, err := target_device_borrowed_sync_kinds(&device, &ring)
		expect_error(t, err, .Unsupported, "a ring's depth textures must be of MTLPixelFormatDepth32Float_Stencil8")
	}
	testing.expect_value(t, textures[1]->retainCount(), references)
}

@(test)
port__target__local__a_target_lets_go_of_its_window_with_its_surface :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	device, device_ok := test_device(t)
	if !device_ok do return
	defer target_device_destroy(&device)
	size := mln_style.Size{4, 4}
	layer := CA.MetalLayer.alloc()->init()
	defer layer->release()
	overlays, windows := 0, 0

	// A failure other than `Unsupported` tries no backend of the surface's own.
	if testing.expect(t, !NS.Thread.isMainThreadStatic()) {
		surface := device_surface_window(
			raw_window_create(raw_window_handle.App_Kit_Window_Handle{ns_view = layer}, &windows),
		)
		_, err := local_target_surface(surface, counting_overlay(&overlays), nil, size)
		if testing.expect(t, err != nil) {
			testing.expect_value(t, err.kind, mln_style.Error_Kind.Invalid_State)
		}
		testing.expect_value(t, [2]int{overlays, windows}, [2]int{1, 1})
	}

	target, err := local_target_surface(
		device_surface_metal_layer(mln_mtl.layer_from_raw(layer)),
		nil,
		target_device_clone(&device),
		size,
	)
	defer local_target_destroy(&target)
	expect_ok(t, err)
	if err != nil do return
	if testing.expect(t, !NS.Thread.isMainThreadStatic()) {
		window := raw_window_create(raw_window_handle.App_Kit_Window_Handle{ns_view = layer}, &windows)
		new_backend, set_err := local_target_set_surface(
			&target,
			device_surface_window(mln_gfx.window_retain(window)),
			counting_overlay(&overlays),
			size,
		)
		testing.expect(t, set_err != nil && set_err.kind == .Invalid_State && !new_backend)
		// For its area, and for its layer.
		testing.expect_value(t, container_of(window, Raw_Window, "window").asked, 2)
		mln_gfx.window_release(window)
		testing.expect_value(t, [2]int{overlays, windows}, [2]int{2, 2})
	}

	// Only the main thread makes a window's layer, so the window that the
	// target presents to is given to it here.
	target.window = xlib_window_create(&windows)
	testing.expect(t, local_target_window_has_area(&target) && local_target_ready_for_frame(&target))
	_, set_err := local_target_set_surface(
		&target,
		device_surface_metal_layer(mln_mtl.layer_from_raw(layer)),
		nil,
		size,
	)
	expect_ok(t, set_err)
	testing.expect(t, target.window == nil)
	testing.expect_value(t, windows, 3)
	target.window = xlib_window_create(&windows)
	_, _, release_err := local_target_release_surface(&target)
	expect_ok(t, release_err)
	testing.expect(t, target.window == nil && local_target_is_presenting(&target))
	testing.expect_value(t, windows, 4)
	target.window = xlib_window_create(&windows)
	local_target_destroy(&target)
	testing.expect_value(t, windows, 5)
}

@(test)
port__target__device__a_windows_surface_names_its_type_and_shares_its_window :: proc(t: ^testing.T) {
	testkit.begin(t)
	windows := 0
	at := rawptr(uintptr(16))
	Case :: struct {
		raw:  Maybe(raw_window_handle.Raw_Window_Handle),
		want: Maybe(Surface_Type),
	}
	cases := [?]Case {
		{raw_window_handle.Win32_Window_Handle{hwnd = 1}, .Win32},
		{raw_window_handle.Xlib_Window_Handle{window = 1}, .Xlib},
		{raw_window_handle.Xcb_Window_Handle{window = 1}, .Xcb},
		{raw_window_handle.Wayland_Window_Handle{surface = at}, .Wayland},
		{raw_window_handle.Android_Ndk_Window_Handle{a_native_window = at}, .Android_Ndk},
		{raw_window_handle.Ohos_Ndk_Window_Handle{native_window = at}, .Ohos_Ndk},
		{raw_window_handle.App_Kit_Window_Handle{ns_view = at}, nil},
		{nil, nil},
	}
	for c in cases {
		surface := device_surface_window(raw_window_create(c.raw, &windows))
		defer device_surface_destroy(&surface)
		testing.expect_value(t, testkit.maybe(device_surface_surface_type(&surface)), c.want)
	}
	testing.expect_value(t, windows, len(cases))

	surface := device_surface_without_frame_rate_cap(device_surface_window(xlib_window_create(&windows)))
	testing.expect(t, device_surface_check_area(&surface) == nil)
	testing.expect(t, device_surface_check_pixel_format(&surface, nil) == nil)
	again, ok := device_surface_clone_window(&surface).?
	window := device_surface_host_window(&surface)
	testing.expect(t, ok && window != nil && !again.cap_frame_rate)
	testing.expect(t, again.kind == Surface_Kind(window) && surface.kind == Surface_Kind(window))
	device_surface_destroy(&surface)
	device_surface_destroy(&surface)
	device_surface_destroy(&again)
	testing.expect_value(t, windows, len(cases))
	mln_gfx.window_release(window)
	testing.expect_value(t, windows, len(cases) + 1)

	layer := CA.MetalLayer.alloc()->init()
	defer layer->release()
	surface = device_surface_metal_layer(mln_mtl.layer_from_raw(layer))
	defer device_surface_destroy(&surface)
	testing.expect(t, surface.cap_frame_rate && device_surface_needs_no_device(&surface))
	testing.expect(t, device_surface_clone_window(&surface) == nil && device_surface_host_window(&surface) == nil)
}

@(test)
port__target__device__a_frame_texture_lends_its_descriptors_and_owns_its_images :: proc(t: ^testing.T) {
	testkit.begin(t)
	fds, readers: [4]posix.FD
	for &fd, i in fds {
		fd, readers[i] = watched_fd(t)
	}
	defer for reader in readers {
		posix.close(reader)
	}
	size := mln_gfx.Size{3, 2}
	{
		planes := make([dynamic]mln_gfx.Export_Dma_Buf_Plane)
		append(&planes, mln_gfx.Export_Dma_Buf_Plane{fd = mln_gfx.shared_fd_create(fds[0]), offset = 1, stride = 2})
		append(&planes, mln_gfx.Export_Dma_Buf_Plane{fd = mln_gfx.shared_fd_create(fds[1]), offset = 3, stride = 4})
		// OpenGL's texture is named without a device of it, and another
		// backend's isn't.
		frame := mln_gfx.Exported_Frame {
			size = size,
			image = mln_gfx.Exported_Image_Dma_Buf{fourcc = 5, modifier = 6, planes = planes},
			texture = mln_gfx.Native_Texture_Open_Gl{texture = 7, target = 8, internal_format = 9},
			depth = mln_gfx.Frame_Depth {
				texture = mln_gfx.Native_Texture_Open_Gl{texture = 10},
				export = mln_gfx.Exported_Image_Opaque_Fd{fd = mln_gfx.shared_fd_create(fds[2]), allocation_size = 11},
			},
		}
		no_device := Target_Device(Target_Device_Vulkan{})
		texture := frame_texture_exported(frame, &no_device)
		testing.expect_value(t, texture.size, size)
		native := frame_texture_native_kind(&texture)
		testing.expect(t, native != nil && native^.(Frame_Texture_Kind_Open_Gl) == {texture = 7, target = 8})
		fd, ok := frame_texture_dma_buf_plane_fd(&texture, 1)
		testing.expect(t, ok && fd == fds[1])
		_, ok = frame_texture_dma_buf_plane_fd(&texture, 2)
		testing.expect(t, !ok)
		_, ok = frame_texture_dma_buf_plane_fd(&texture, -1)
		testing.expect(t, !ok)
		_, ok = frame_texture_opaque_fd(&texture)
		testing.expect(t, !ok)

		clone := frame_texture_clone(&texture)
		testing.expect(t, frame_texture_equal(&texture, &clone))
		frame_texture_destroy(&texture)
		frame_texture_destroy(&texture)
		testing.expect(
			t,
			watched_fd_is_open(readers[0]) && watched_fd_is_open(readers[1]) && watched_fd_is_open(readers[2]),
		)
		texture = frame_texture_clone(&clone)
		texture.size.width += 1
		testing.expect(t, !frame_texture_equal(&texture, &clone))
		texture.size = clone.size
		texture.native = nil
		testing.expect(t, !frame_texture_equal(&texture, &clone) && frame_texture_native_kind(&texture) == nil)
		texture.native = Frame_Texture_Kind(Frame_Texture_Kind_Open_Gl{texture = 7, target = 9})
		testing.expect(t, !frame_texture_equal(&texture, &clone))
		frame_texture_destroy(&texture)
		frame_texture_destroy(&clone)
		testing.expect(
			t,
			!watched_fd_is_open(readers[0]) && !watched_fd_is_open(readers[1]) && !watched_fd_is_open(readers[2]),
		)
	}
	fd := fds[3]
	device := Target_Device(Target_Device_Vulkan{})
	texture := frame_texture_exported(
		{
			image = mln_gfx.Exported_Image_Opaque_Fd{fd = mln_gfx.shared_fd_create(fd), allocation_size = 1},
			texture = mln_gfx.Native_Texture_Metal{texture = 1, pixel_format = 2},
		},
		&device,
	)
	defer frame_texture_destroy(&texture)
	lent, ok := frame_texture_opaque_fd(&texture)
	testing.expect(t, ok && lent == fd)
	_, ok = frame_texture_dma_buf_plane_fd(&texture, 0)
	testing.expect(t, !ok && texture.native == nil)

	// Each variant equals itself only.
	kinds := [?]Frame_Texture_Kind {
		Frame_Texture_Kind_Vulkan{image = 1},
		Frame_Texture_Kind_Vulkan{image = 2},
		Frame_Texture_Kind_Metal{texture = 1},
		Frame_Texture_Kind_Metal{device = 1},
		Frame_Texture_Kind_Open_Gl{texture = 1},
		Frame_Texture_Kind_Web_Gpu{},
		Frame_Texture_Kind_D3d12{resource = 1},
		Frame_Texture_Kind_D3d12{resource = 1, state = 1},
	}
	for &a, i in kinds {
		for &b, j in kinds {
			testing.expect_value(t, frame_texture_kind_equal(&a, &b), i == j)
		}
	}
}

@(test)
port__target__backend_from_env_names_each_backend :: proc(t: ^testing.T) {
	testkit.begin(t)
	// It sets a variable that the other tests read, so it runs in a process of
	// its own.
	if !testkit.in_child_run() {
		run, ok := testkit.child_run(t, {#procedure})
		if !ok do return
		testing.expectf(t, run.exited && run.exit_code == 0, "%s", run.output)
		return
	}
	NAME :: "MLN_RENDER_BACKEND"
	Case :: struct {
		name:    string,
		backend: mln_gfx.Type,
		gl_api:  Gl_Api,
	}
	cases := [?]Case {
		{"metal", .Metal, .Gles},
		{"METAL", .Metal, .Gles},
		{"vulkan", .Vulkan, .Gles},
		{"d3d12", .D3_D12, .Gles},
		{"gl", .Open_GL, .Gles},
		{"gl-desktop", .Open_GL, .Gl},
		{"WebGpu", .Web_GPU, .Gles},
	}
	for c in cases {
		testing.expect(t, os.set_env(NAME, c.name) == nil)
		backend, options, ok, err := backend_from_env()
		expect_ok(t, err)
		testing.expect(t, ok)
		testing.expect_value(t, backend, c.backend)
		testing.expect_value(t, options, Device_Options{gl_api = c.gl_api})
	}
	for name in ([2]string{"", "Glide"}) {
		testing.expect(t, os.set_env(NAME, name) == nil)
		_, _, ok, err := backend_from_env()
		testing.expect(t, !ok)
		expect_error(
			t,
			err,
			.Invalid_Argument,
			"MLN_RENDER_BACKEND names no backend: glide" if name != "" else "MLN_RENDER_BACKEND names no backend: ",
		)
	}
	{
		testing.expect(t, os.set_env(NAME, "metal\xff") == nil)
		_, _, ok, err := backend_from_env()
		testing.expect(t, !ok && err == nil)
		testing.expect(t, os.unset_env(NAME))
		_, _, ok, err = backend_from_env()
		testing.expect(t, !ok && err == nil)
	}
}

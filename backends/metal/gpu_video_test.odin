#+build darwin
#+test
#+private file
package mln_backends_metal

import "core:strings"
import CF "core:sys/darwin/CoreFoundation"
import NS "core:sys/darwin/Foundation"
import "core:testing"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"
import "mln:sys/darwin"
import raw_window_handle "mln:third_party/raw_window_handle"
import MTL "vendor:darwin/Metal"
import CA "vendor:darwin/QuartzCore"

// The default device. Not `ok` ends the test, which passes only where the
// machine has no Metal device; any other error fails it. Returns memory from
// `allocator`; free with `device_destroy`.
@(require_results)
test_device :: proc(
	t: ^testing.T,
	allocator := context.allocator,
	loc := #caller_location,
) -> (
	device: Device,
	ok: bool,
) {
	err: mln_gfx.Error
	device, err = device_make(nil, allocator)
	if !testkit.require_metal(t, err == nil || err.message != "No Metal device", loc = loc) do return {}, false
	if err != nil {
		testing.expectf(t, false, "Metal device: %s", err.message, loc = loc)
		return {}, false
	}
	return device, true
}

// A frame of an 8x8 IOSurface-backed pixel buffer of `format`. Free it with
// `mln_gfx.gpu_frame_destroy`.
frame :: proc(t: ^testing.T, format: darwin.OSType) -> mln_gfx.Gpu_Frame {
	surface := CF.DictionaryCreate(
		nil,
		nil,
		nil,
		0,
		&CF.kTypeDictionaryKeyCallBacks,
		&CF.kTypeDictionaryValueCallBacks,
	)
	defer CF.Release(CF.TypeRef(surface))
	keys := [2]rawptr{darwin.kCVPixelBufferIOSurfacePropertiesKey, darwin.kCVPixelBufferMetalCompatibilityKey}
	values := [2]rawptr{surface, CF.kBooleanTrue}
	attributes := CF.DictionaryCreate(
		nil,
		&keys[0],
		&values[0],
		CF.Index(len(keys)),
		&CF.kTypeDictionaryKeyCallBacks,
		&CF.kTypeDictionaryValueCallBacks,
	)
	defer CF.Release(CF.TypeRef(attributes))
	buffer: darwin.CVPixelBufferRef
	// The attributes map strings to CF objects.
	status := darwin.CVPixelBufferCreate(nil, 8, 8, format, attributes, &buffer)
	testing.expect_value(t, status, darwin.kCVReturnSuccess)
	if buffer == nil {
		testing.fail_now(t, "CVPixelBufferCreate made no buffer")
	}
	// The frame owns the buffer's retain: `CVPixelBufferCreate` returned one
	// owned reference.
	return mln_gfx.Gpu_Frame_Cv_Pixel_Buffer{buffer = mln_gfx.Native_Buffer(buffer), color = mln_gfx.YUV_COLOR_DEFAULT}
}

// An imported plane keeps its frame, though destroyed, while a command
// buffer that may read it hasn't finished.
@(test)
gpu__video__tests__imported_planes_keep_their_frame_until_the_gpu_is_done :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	gpu := metal_gpu_make(&device)
	defer metal_gpu_destroy(&gpu)
	g := &gpu.gpu
	image := mln_gfx.gpu_image_create(
		frame(t, darwin.kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
		mln_gfx.gpu_frame_destroy,
	)
	defer support.arc_release(image)
	held := support.arc_downgrade(image)
	defer support.weak_release(&held)
	imported, import_err := mln_gfx.gpu_import_sampled_planes(g, image)
	if !testing.expect(t, import_err == nil) do return
	defer mln_gfx.imported_planes_destroy(&imported)
	support.arc_release(image)
	image = nil
	testing.expect_value(t, imported.layout, mln_gfx.Plane_Layout.Nv12)
	testing.expect_value(t, imported.color.range, mln_gfx.Yuv_Range.Limited)
	testing.expect_value(t, len(imported.planes), 2)

	// A frame's command buffer, not yet committed, is open while the
	// planes go.
	desc := mln_gfx.Texture_Desc {
		label = "target",
		size = {4, 4},
		format = .Rgba8_Unorm,
		usage = mln_gfx.Texture_Usage{render_target = true},
		mipmapped = false,
		sample_count = 1,
	}
	target, target_err := mln_gfx.gpu_create_texture(g, &desc)
	if !testing.expect(t, target_err == nil) do return
	pass := mln_gfx.Pass_Desc {
		label = "clear",
		color = mln_gfx.Color_Attachment{texture = target, load = {0.0, 0.0, 0.0, 1.0}},
		depth_stencil = nil,
	}
	if !testing.expect(t, mln_gfx.gpu_begin_pass(g, &pass) == nil) do return
	if !testing.expect(t, mln_gfx.gpu_end_pass(g) == nil) do return
	for plane in imported.planes {
		if !testing.expect(t, mln_gfx.gpu_destroy(g, plane) == nil) do return
	}
	metal_gpu_retire(&gpu)
	uncommitted := support.weak_upgrade(held)
	testing.expect(t, uncommitted != nil, "the uncommitted frame may read the planes")
	support.arc_release(uncommitted)
	if !testing.expect(t, mln_gfx.gpu_flush(g, .Until_Done) == nil) do return
	done := support.weak_upgrade(held)
	testing.expect(t, done == nil, "the GPU is done with the planes")
	support.arc_release(done)
}

@(test)
gpu__video__tests__other_pixel_formats_are_unsupported :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	gpu := metal_gpu_make(&device)
	defer metal_gpu_destroy(&gpu)
	image := mln_gfx.gpu_image_create(frame(t, darwin.kCVPixelFormatType_422YpCbCr8), mln_gfx.gpu_frame_destroy)
	defer support.arc_release(image)
	planes, err := mln_gfx.gpu_import_sampled_planes(&gpu.gpu, image)
	defer mln_gfx.imported_planes_destroy(&planes)
	_, unsupported := err.(mln_gfx.Gpu_Error_Unsupported)
	testing.expectf(t, unsupported, "%v, %v", planes, err)
}

// The tests of borrowed_target_darwin.odin, exported_target_darwin.odin and
// surface_target_darwin.odin: what they retain and release, and a frame through
// each target.

@(test)
port__video__a_bgra_buffer_is_one_plane_and_an_attachment_names_the_matrix :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	gpu := metal_gpu_make(&device)
	defer metal_gpu_destroy(&gpu)

	bgra := frame(t, darwin.kCVPixelFormatType_32BGRA)
	image := mln_gfx.gpu_image_create(bgra, mln_gfx.gpu_frame_destroy)
	defer support.arc_release(image)
	color := mln_gfx.Yuv_Color {
		matrix_ = .Bt709,
		range   = .Full,
	}
	buffer := &bgra.(mln_gfx.Gpu_Frame_Cv_Pixel_Buffer)
	one, one_err := metal_gpu_import_pixel_buffer(&gpu, &buffer.buffer, color, image)
	defer mln_gfx.imported_planes_destroy(&one)
	testing.expect(t, one_err == nil)
	testing.expect_value(t, one.layout, mln_gfx.Plane_Layout.Rgba)
	testing.expect_value(t, one.color, color)
	testing.expect_value(t, len(one.planes), 1)
	expect_plane :: proc(
		t: ^testing.T,
		gpu: ^Metal_Gpu,
		id: mln_gfx.Texture_Id,
		format: MTL.PixelFormat,
		side: int,
		plane: int,
		loc := #caller_location,
	) {
		texture := mln_gfx.slot_map_get(&gpu.textures, id)
		if !testing.expect(t, texture != nil, loc = loc) do return
		testing.expect(t, !texture.copy_src && !texture.mipmapped, loc = loc)
		testing.expect_value(t, texture.texture->pixelFormat(), format, loc = loc)
		testing.expect(t, pixel_format(texture.format) == format, loc = loc)
		testing.expect_value(t, int(texture.texture->width()), side, loc = loc)
		testing.expect_value(t, int(texture.texture->height()), side, loc = loc)
		// The iOS simulator's textures say 0 for each plane.
		when ODIN_PLATFORM_SUBTARGET != .iPhoneSimulator {
			testing.expect_value(t, int(texture.texture->iosurfacePlane()), plane, loc = loc)
		}
		testing.expect(t, texture.texture->usage() == {.ShaderRead}, loc = loc)
		testing.expect_value(t, texture.texture->label()->odinString(), "video frame plane", loc = loc)
	}
	expect_plane(t, &gpu, one.planes[0], .BGRA8Unorm, 8, 0)

	full := frame(t, darwin.kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
	full_image := mln_gfx.gpu_image_create(full, mln_gfx.gpu_frame_destroy)
	defer support.arc_release(full_image)
	full_buffer := &full.(mln_gfx.Gpu_Frame_Cv_Pixel_Buffer)
	pixel_buffer := darwin.CVPixelBufferRef(rawptr(full_buffer.buffer))
	// Without an attachment, the matrix is the frame's.
	for matrix_ in ([2]mln_gfx.Yuv_Matrix{.Bt601, .Bt2020}) {
		two, two_err := metal_gpu_import_pixel_buffer(&gpu, &full_buffer.buffer, {matrix_, .Limited}, full_image)
		defer mln_gfx.imported_planes_destroy(&two)
		testing.expect(t, two_err == nil)
		testing.expect_value(t, two.color, mln_gfx.Yuv_Color{matrix_ = matrix_, range = .Full})
	}
	names := [3]CF.StringRef {
		darwin.kCVImageBufferYCbCrMatrix_ITU_R_601_4,
		darwin.kCVImageBufferYCbCrMatrix_ITU_R_709_2,
		darwin.kCVImageBufferYCbCrMatrix_ITU_R_2020,
	}
	matrices := [3]mln_gfx.Yuv_Matrix{.Bt601, .Bt709, .Bt2020}
	for name, i in names {
		darwin.CVBufferSetAttachment(
			pixel_buffer,
			darwin.kCVImageBufferYCbCrMatrixKey,
			CF.TypeRef(name),
			.ShouldPropagate,
		)
		two, two_err := metal_gpu_import_pixel_buffer(&gpu, &full_buffer.buffer, color, full_image)
		defer mln_gfx.imported_planes_destroy(&two)
		testing.expect(t, two_err == nil)
		testing.expect_value(t, two.color, mln_gfx.Yuv_Color{matrix_ = matrices[i], range = .Full})
		testing.expect_value(t, len(two.planes), 2)
		expect_plane(t, &gpu, two.planes[0], .R8Unorm, 8, 0)
		expect_plane(t, &gpu, two.planes[1], .RG8Unorm, 4, 1)
	}

	// What it can't import.
	packed := frame(t, darwin.kCVPixelFormatType_422YpCbCr8)
	defer mln_gfx.gpu_frame_destroy(&packed)
	_, packed_err := metal_gpu_import_pixel_buffer(
		&gpu,
		&(&packed.(mln_gfx.Gpu_Frame_Cv_Pixel_Buffer)).buffer,
		color,
		image,
	)
	text, unsupported := packed_err.(mln_gfx.Gpu_Error_Unsupported)
	testing.expect(t, unsupported)
	testing.expect_value(t, string(text), "importing CVPixelBuffers of pixel format \"2vuy\"")
	plain: darwin.CVPixelBufferRef
	status := darwin.CVPixelBufferCreate(nil, 8, 8, darwin.kCVPixelFormatType_32BGRA, nil, &plain)
	testing.expect_value(t, status, darwin.kCVReturnSuccess)
	in_memory := mln_gfx.Native_Buffer(plain)
	defer mln_gfx.native_buffer_destroy(&in_memory)
	_, plain_err := metal_gpu_import_pixel_buffer(&gpu, &in_memory, color, image)
	text, unsupported = plain_err.(mln_gfx.Gpu_Error_Unsupported)
	testing.expect(t, unsupported)
	testing.expect_value(t, string(text), "importing a CVPixelBuffer without an IOSurface")
}

// The text of `err`, "" for success.
message :: proc(err: mln_gfx.Error) -> string {
	return err.message if err != nil else ""
}

// A host's texture of `format` and `usage` on `device`. +1.
host_texture :: proc(
	device: ^Device,
	format: MTL.PixelFormat,
	width, height: u32,
	usage := MTL.TextureUsage{.ShaderRead, .RenderTarget},
) -> ^MTL.Texture {
	descriptor := texture_descriptor(format, {width, height})
	defer descriptor->release()
	descriptor->setStorageMode(.Private)
	descriptor->setUsage(usage)
	return device.device->newTextureWithDescriptor(descriptor)
}

// Clears `image` to `color` on `gpu`.
clear_to :: proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, image: mln_gfx.Texture_Id, color: mln_gfx.Rgba) {
	pass := mln_gfx.Pass_Desc {
		label = "clear",
		color = mln_gfx.Color_Attachment{texture = image, load = color},
		depth_stencil = nil,
	}
	testing.expect(t, mln_gfx.gpu_begin_pass(gpu, &pass) == nil)
	testing.expect(t, mln_gfx.gpu_end_pass(gpu) == nil)
}

@(test)
port__borrowed_target__textures_are_retained_once_by_each_copy :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	color := host_texture(&device, .BGRA8Unorm, 4, 4)
	defer color->release()
	depth := host_texture(&device, .Depth32Float_Stencil8, 4, 4)
	defer depth->release()
	colors, depths := color->retainCount(), depth->retainCount()

	ring := borrowed_textures_from_raw({color}, {depth}, {4, 4})
	testing.expect_value(t, color->retainCount(), colors + 1)
	testing.expect_value(t, depth->retainCount(), depths + 1)
	copy_ := borrowed_textures_clone(&ring)
	testing.expect_value(t, color->retainCount(), colors + 2)
	testing.expect_value(t, depth->retainCount(), depths + 2)
	testing.expect(t, borrowed_textures_equal(&ring, &copy_))
	copy_.size.width = 5
	testing.expect(t, !borrowed_textures_equal(&ring, &copy_))
	copy_.size.width = 4
	other := borrowed_textures_from_raw({color}, {color}, {4, 4})
	testing.expect(t, !borrowed_textures_equal(&ring, &other))
	borrowed_textures_destroy(&other)
	other = borrowed_textures_from_raw({color}, {}, {4, 4})
	testing.expect(t, !borrowed_textures_equal(&ring, &other))
	borrowed_textures_destroy(&other)
	borrowed_textures_destroy(&ring)
	borrowed_textures_destroy(&ring)
	testing.expect_value(t, color->retainCount(), colors + 1)
	borrowed_textures_destroy(&copy_)
	testing.expect_value(t, color->retainCount(), colors)
	testing.expect_value(t, depth->retainCount(), depths)
}

@(test)
port__borrowed_target__check_refuses_what_a_ring_cannot_hold :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	bgra := host_texture(&device, .BGRA8Unorm, 4, 4)
	defer bgra->release()
	rgba := host_texture(&device, .RGBA8Unorm, 4, 4)
	defer rgba->release()
	sampled := host_texture(&device, .BGRA8Unorm, 4, 4, {.ShaderRead})
	defer sampled->release()
	depth := host_texture(&device, .Depth32Float_Stencil8, 4, 4)
	defer depth->release()
	small_depth := host_texture(&device, .Depth32Float_Stencil8, 2, 2)
	defer small_depth->release()
	sampled_depth := host_texture(&device, .Depth32Float_Stencil8, 4, 4, {.ShaderRead})
	defer sampled_depth->release()

	made :: proc(device: ^Device, format: MTL.PixelFormat, type: MTL.TextureType, memoryless: bool) -> ^MTL.Texture {
		descriptor := texture_descriptor(format, {4, 4})
		defer descriptor->release()
		descriptor->setStorageMode(.Memoryless if memoryless else .Private)
		descriptor->setUsage({.RenderTarget})
		descriptor->setTextureType(type)
		return device.device->newTextureWithDescriptor(descriptor)
	}
	array := made(&device, .BGRA8Unorm, ._2DArray, false)
	defer array->release()
	depth_array := made(&device, .Depth32Float_Stencil8, ._2DArray, false)
	defer depth_array->release()
	// Only Apple's GPUs have memoryless textures.
	tiled := bool(device.device->supportsFamily(.Apple1))
	memoryless := made(&device, .Depth32Float_Stencil8, ._2D, tiled)
	defer memoryless->release()

	NOT_2D :: "each texture must be 2D with one sample"
	NOT_STORED :: "each depth texture must be 2D with one sample, render-target usage, and memory to store into"
	Case :: struct {
		textures, depth_textures: []rawptr,
		width:                    u32,
		kind:                     mln_gfx.Error_Kind,
		message:                  string, // "" for a ring that passes
	}
	cases := [?]Case {
		{{bgra, bgra}, {depth, depth}, 4, {}, ""},
		{{bgra}, {}, 4, {}, ""},
		{{}, {}, 4, .Invalid_Argument, "a ring needs at least one texture"},
		{{bgra}, {}, 5, .Invalid_Argument, "each texture's size must match the ring's physical size"},
		{{array}, {}, 4, .Invalid_Argument, NOT_2D},
		{{bgra}, {depth_array}, 4, .Invalid_Argument, NOT_STORED},
		{{bgra}, {memoryless}, 4, .Invalid_Argument, NOT_STORED if tiled else ""},
		{
			{bgra, rgba},
			{},
			4,
			.Invalid_Argument,
			"the ring's textures must share the device's MTLDevice and a pixel format",
		},
		{{sampled}, {}, 4, .Invalid_Argument, "each texture needs MTLTextureUsageRenderTarget"},
		{{bgra, bgra}, {depth}, 4, .Invalid_Argument, "a ring's depth textures must be one for each of its textures"},
		{{bgra}, {rgba}, 4, .Unsupported, "a ring's depth textures must be of MTLPixelFormatDepth32Float_Stencil8"},
		{
			{bgra},
			{small_depth},
			4,
			.Invalid_Argument,
			"the ring's depth textures must have its size, a pixel format, and the device's MTLDevice",
		},
		{
			{bgra},
			{sampled_depth},
			4,
			.Invalid_Argument,
			"each depth texture must be 2D with one sample, render-target usage, and memory to store into",
		},
	}
	for &c in cases {
		ring := borrowed_textures_from_raw(c.textures, c.depth_textures, {c.width, 4})
		defer borrowed_textures_destroy(&ring)
		err := borrowed_textures_check(&ring, &device)
		testing.expect_value(t, message(err), c.message)
		if err != nil {
			testing.expect_value(t, err.kind, c.kind)
		}
	}
	ring := borrowed_textures_from_raw({bgra}, {}, {4, 5})
	defer borrowed_textures_destroy(&ring)
	testing.expect_value(
		t,
		message(borrowed_textures_check(&ring, &device)),
		"each texture's size must match the ring's physical size",
	)
	// The textures of another device than the ring's.
	ring.size.height = 4
	dummy := NS.Object.alloc()->init()
	defer dummy->release()
	other := device
	other.device = (^MTL.Device)(dummy)
	testing.expect_value(
		t,
		message(borrowed_textures_check(&ring, &other)),
		"the ring's textures must share the device's MTLDevice and a pixel format",
	)
}

// Drops a wait that no slot of a ring holds.
metal_ring_wait_release :: proc(wait: Metal_Ring_Wait) {
	wait := wait
	metal_ring_type.vtable.destroy_wait(&wait)
}

// What a ring keeps through a replacement, and what its backend draws into.
@(test)
port__borrowed_target__a_ring_keeps_its_formats_and_waits_for_its_host :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	hosts, hosts_err := device_from_raw(device.device, device.queue)
	if !testing.expect(t, hosts_err == nil) do return
	defer device_destroy(&hosts)
	own, shared := borrowed_textures_sync_kinds(&device), borrowed_textures_sync_kinds(&hosts)
	testing.expect_value(t, own.producer, mln_gfx.Sync_Kinds{.Cpu_Complete, .Metal_Shared_Event})
	testing.expect_value(t, shared.producer, mln_gfx.Sync_Kinds{.Cpu_Complete, .Metal_Shared_Event, .Queue_Order})
	testing.expect(t, own.consumer == own.producer && shared.consumer == shared.producer)

	textures: [6]^MTL.Texture
	for format, i in ([6]MTL.PixelFormat{.BGRA8Unorm, .BGRA8Unorm, .RGBA8Unorm, .Depth32Float_Stencil8, .Depth32Float_Stencil8, .BGR10A2Unorm}) {
		textures[i] = host_texture(&device, format, 4, 4)
	}
	defer for texture in textures {
		texture->release()
	}
	size := mln_gfx.Size{4, 4}
	backend := renderer_backend_make(&hosts)
	defer renderer_backend_destroy(&backend)
	gpu := &backend.gpu.gpu
	_, targets_err := mln_gfx.borrowed_target_make(
		metal_ring_type,
		&backend.renderer_backend,
		borrowed_textures_from_raw({textures[5]}, {}, size),
		.Cpu_Complete,
	)
	testing.expect_value(t, message(targets_err), "the Metal target draws into no MTLPixelFormat(94)")
	target, target_err := mln_gfx.borrowed_target_make(
		metal_ring_type,
		&backend.renderer_backend,
		borrowed_textures_from_raw({textures[0]}, {textures[3]}, size),
		.Queue_Order,
	)
	if !testing.expectf(t, target_err == nil, "%s", message(target_err)) do return
	defer mln_gfx.borrowed_target_destroy(&target)
	testing.expect(t, target.ring.event == nil)

	// The host's depth texture is the frame's.
	image, begun := mln_gfx.frame_target_begin_frame(&target.frame_target, gpu)
	if !testing.expect(t, begun) do return
	native :: proc(backend: ^Renderer_Backend, id: mln_gfx.Texture_Id) -> ^MTL.Texture {
		texture := mln_gfx.slot_map_get(&backend.gpu.textures, id)
		return nil if texture == nil else texture.texture
	}
	testing.expect(t, native(&backend, image.color) == textures[0])
	testing.expect(t, native(&backend, image.depth_stencil.? or_else {}) == textures[3])
	testing.expect_value(t, image.targets.depth_stencil, mln_gfx.Texture_Format.Depth32_Float_Stencil8)
	clear_to(t, gpu, image.color, {1.0, 0.0, 0.0, 1.0})
	handoff, end_err := mln_gfx.frame_target_end_frame(&target.frame_target, gpu)
	defer mln_gfx.handoff_destroy(&handoff)
	testing.expect(t, end_err == nil)

	Case :: struct {
		textures, depth_textures: []rawptr,
		width:                    u32,
		message:                  string,
	}
	KEEPS_DEPTH :: "a ring keeps its depth textures' pixel format, or their lack"
	cases := [4]Case {
		{{textures[2]}, {textures[4]}, 4, "a ring keeps its pixel format"},
		{{textures[1]}, {}, 4, KEEPS_DEPTH},
		{{textures[1]}, {textures[2]}, 4, KEEPS_DEPTH},
		{{textures[1]}, {textures[4]}, 5, "each texture's size must match the ring's physical size"},
	}
	for &c in cases {
		next := borrowed_textures_from_raw(c.textures, c.depth_textures, {c.width, 4})
		_, replace_err := mln_gfx.borrowed_target_replace(&target, gpu, next)
		testing.expect_value(t, message(replace_err), c.message)
	}
	_, replaced_err := mln_gfx.borrowed_target_replace(
		&target,
		gpu,
		borrowed_textures_from_raw({textures[1]}, {textures[4]}, size),
	)
	testing.expect_value(t, message(replaced_err), "")

	// The backend's part of the ring alone.
	rb := metal_ring_type
	ring_textures := borrowed_textures_from_raw({textures[0]}, {textures[3]}, size)
	defer borrowed_textures_destroy(&ring_textures)
	for depth in ([2]bool{false, true}) {
		_, slot_err := mln_gfx.ring_backend_import(rb, gpu, &ring_textures, 1, depth)
		invalid, ok := slot_err.(mln_gfx.Gpu_Error_Invalid)
		testing.expect(t, ok && string(invalid) == "the ring has no slot 1")
	}
	odd := borrowed_textures_from_raw({textures[5]}, {}, size)
	defer borrowed_textures_destroy(&odd)
	_, odd_err := mln_gfx.ring_backend_import(rb, gpu, &odd, 0, false)
	unsupported, ok := odd_err.(mln_gfx.Gpu_Error_Unsupported)
	testing.expect(t, ok && string(unsupported) == "a texture of MTLPixelFormat(94)")
	event := device.device->newSharedEvent()
	defer event->release()
	events := event->retainCount()
	for kind in ([2]mln_gfx.Sync_Kind{.Cpu_Complete, .Queue_Order}) {
		none, none_err := mln_gfx.ring_backend_wait_for(
			rb,
			&target.ring,
			gpu,
			mln_gfx.Consumer_Sync{sync = {kind = kind}},
		)
		testing.expect(t, none == nil && none_err == nil)
	}
	wait, wait_err := mln_gfx.ring_backend_wait_for(
		rb,
		&target.ring,
		gpu,
		mln_gfx.Consumer_Sync{sync = {kind = .Metal_Shared_Event, handle = u64(uintptr(event)), value = 7}},
	)
	testing.expect(t, wait_err == nil)
	texture, import_err := mln_gfx.ring_backend_import(rb, gpu, &ring_textures, 0, true)
	testing.expect(t, import_err == nil)
	entry := mln_gfx.slot_map_get(&backend.gpu.textures, texture)
	testing.expect_value(t, entry.format, mln_gfx.Texture_Format.Depth32_Float_Stencil8)
	if held, waits := wait.?; testing.expect(t, waits) {
		for forget in ([2]bool{true, false}) {
			testing.expect(t, mln_gfx.ring_backend_wait_before_using(rb, gpu, texture, &held) == nil)
			testing.expect_value(t, len(entry.waits), 1)
			testing.expect(t, entry.waits[0].event == (^MTL.Event)(event))
			testing.expect_value(t, entry.waits[0].value, 7)
			if forget {
				testing.expect(t, mln_gfx.ring_backend_forget_waits(rb, gpu, texture))
				testing.expect(t, !mln_gfx.ring_backend_forget_waits(rb, gpu, texture))
			} else {
				mln_gfx.ring_backend_take_waits_into_next_submit(rb, gpu, texture)
				testing.expect_value(t, len(backend.gpu.waits), 1)
				testing.expect_value(t, len(entry.waits), 0)
			}
		}
		metal_ring_wait_release(held)
	}
	event->setSignaledValue(7)
	testing.expect(t, mln_gfx.gpu_flush(gpu, .Until_Done) == nil)
	testing.expect_value(t, event->retainCount(), events)
	mln_gfx.frame_target_tear_down(&target.frame_target, gpu)
}

// Two frames of a ring of one texture, each signaled on the target's shared
// event, the second waiting for the host's event; then every reference that
// the target and its frames took is gone.
@(test)
port__borrowed_target__frames_signal_and_wait_and_the_target_drops_its_references :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	color := host_texture(&device, .BGRA8Unorm, 4, 4)
	defer color->release()
	host_event := device.device->newSharedEvent()
	defer host_event->release()
	colors, events := color->retainCount(), host_event->retainCount()
	{
		backend := renderer_backend_make(&device)
		defer renderer_backend_destroy(&backend)
		testing.expect(t, backend.device.device == device.device)
		size := mln_gfx.Size{4, 4}

		_, unsupported := mln_gfx.borrowed_target_make(
			metal_ring_type,
			&backend.renderer_backend,
			borrowed_textures_from_raw({color}, {}, size),
			.Queue_Order,
		)
		testing.expect_value(t, message(unsupported), "the Metal device can't hand frames over with QueueOrder")

		target, target_err := mln_gfx.borrowed_target_make(
			metal_ring_type,
			&backend.renderer_backend,
			borrowed_textures_from_raw({color}, {}, size),
			.Metal_Shared_Event,
		)
		if !testing.expectf(t, target_err == nil, "%s", message(target_err)) do return
		defer mln_gfx.borrowed_target_destroy(&target)
		gpu := &backend.gpu.gpu
		for value in u64(1) ..= 2 {
			image, begun := mln_gfx.frame_target_begin_frame(&target.frame_target, gpu)
			if !testing.expect(t, begun) do return
			testing.expect_value(t, image.targets.color, mln_gfx.Texture_Format.Bgra8_Unorm)
			clear_to(t, gpu, image.color, {1.0, 0.0, 0.0, 1.0})
			handoff, end_err := mln_gfx.frame_target_end_frame(&target.frame_target, gpu)
			defer mln_gfx.handoff_destroy(&handoff)
			if !testing.expectf(t, end_err == nil, "%s", message(end_err)) do return
			given, ok := &handoff.(mln_gfx.Handoff_Given_Back)
			if !testing.expect(t, ok) do return
			sync_ := mln_gfx.producer_sync_gpu_sync(&given.sync)
			testing.expect_value(t, sync_.kind, mln_gfx.Sync_Kind.Metal_Shared_Event)
			testing.expect_value(t, sync_.value, value)
			frames := (^MTL.SharedEvent)(uintptr(sync_.handle))
			// The second frame waits for the host's reads.
			if value == 2 {
				testing.expect(t, frames->signaledValue() < value)
				host_event->setSignaledValue(7)
			}
			testing.expect(t, frames->waitUntilSignaledValue(value, 60_000))

			release_err := mln_gfx.borrowed_target_release(
				&target,
				gpu,
				0,
				mln_gfx.Consumer_Sync {
					sync = {kind = .Metal_Shared_Event, handle = u64(uintptr(host_event)), value = 7},
				},
			)
			testing.expect(t, release_err == nil)
		}
		none := mln_gfx.borrowed_target_release(
			&target,
			gpu,
			0,
			mln_gfx.Consumer_Sync{sync = {kind = .Metal_Shared_Event}},
		)
		testing.expect_value(t, message(none), "a shared event release names no event")
		other := mln_gfx.borrowed_target_release(&target, gpu, 0, mln_gfx.Consumer_Sync{sync = {kind = .Sync_Fd}})
		testing.expect_value(t, message(other), "the Metal target waits for no SyncFd")
		mln_gfx.frame_target_tear_down(&target.frame_target, gpu)
	}
	testing.expect_value(t, color->retainCount(), colors)
	testing.expect_value(t, host_event->retainCount(), events)
}

// A frame of an exported ring reaches the host's view of its IOSurface.
@(test)
port__exported_target__a_frame_is_in_the_io_surface_the_host_acquires :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	testing.expect_value(t, probe(&device), mln_gfx.Export_Kinds{.Io_Surface})
	ring := mln_gfx.Exported_Ring {
		depth      = 2,
		kinds      = {.Io_Surface, .Dma_Buf},
		keep_depth = true,
	}
	kind, plan_err := plan(&device, &ring)
	testing.expect(t, plan_err == nil)
	testing.expect_value(t, kind, mln_gfx.Export_Kind.Io_Surface)
	no_kind := mln_gfx.Exported_Ring {
		depth = 2,
		kinds = {.Dma_Buf},
	}
	_, none_err := plan(&device, &no_kind)
	testing.expect_value(t, message(none_err), "the Metal device exports none of the ring's kinds of image")

	backend := renderer_backend_make(&device)
	defer renderer_backend_destroy(&backend)
	Refused :: struct {
		kind:     mln_gfx.Export_Kind,
		producer: mln_gfx.Sync_Kind,
		message:  string,
	}
	for refused in ([2]Refused{{.Dma_Buf, .Cpu_Complete, "the Metal device exports no DmaBuf"}, {.Io_Surface, .Queue_Order, "an exported IOSurface hands no frame over with QueueOrder"}}) {
		_, refused_err := mln_gfx.exported_target_make(
			metal_exporter_type,
			&backend.renderer_backend,
			&ring,
			refused.kind,
			{3, 2},
			refused.producer,
		)
		if !testing.expect(t, refused_err != nil) do return
		testing.expect_value(t, message(refused_err), refused.message)
		testing.expect_value(t, refused_err.kind, mln_gfx.Error_Kind.Unsupported)
	}
	// A ring that keeps no depth has no textures for it, and its surfaces go
	// with it.
	kept: darwin.IOSurfaceRef
	{
		support.autorelease_scope()
		ring := ring
		ring.keep_depth = false
		target, target_err := mln_gfx.exported_target_make(
			metal_exporter_type,
			&backend.renderer_backend,
			&ring,
			kind,
			{3, 2},
			.Cpu_Complete,
		)
		if !testing.expect(t, target_err == nil) do return
		defer mln_gfx.exported_target_destroy(&target)
		gpu := &backend.gpu.gpu
		image, begun := mln_gfx.frame_target_begin_frame(&target.frame_target, gpu)
		testing.expect(t, begun && !image.keeps_depth)
		exported, has_image := mln_gfx.exported_target_image(&target, 0)
		testing.expect(t, has_image && exported.depth == nil)
		io, _ := exported.image.(mln_gfx.Exported_Image_Io_Surface)
		kept = darwin.IOSurfaceRef(uintptr(io.surface))
		if !testing.expect(t, kept != nil) do return
		CF.Retain(CF.TypeRef(kept))
		mln_gfx.exported_frame_destroy(&exported)
		_, has_third := mln_gfx.exported_target_image(&target, 2)
		testing.expect(t, !has_third)
		mln_gfx.frame_target_tear_down(&target.frame_target, gpu)
	}
	testing.expect_value(t, CF.GetRetainCount(CF.TypeRef(kept)), 1)
	CF.Release(CF.TypeRef(kept))
	target, target_err := mln_gfx.exported_target_make(
		metal_exporter_type,
		&backend.renderer_backend,
		&ring,
		kind,
		{3, 2},
		.Cpu_Complete,
	)
	if !testing.expectf(t, target_err == nil, "%s", message(target_err)) do return
	defer mln_gfx.exported_target_destroy(&target)
	gpu := &backend.gpu.gpu
	mln_gfx.exported_target_select(&target, 1)
	image, begun := mln_gfx.frame_target_begin_frame(&target.frame_target, gpu)
	if !testing.expect(t, begun) do return
	testing.expect(t, image.keeps_depth)
	clear_to(t, gpu, image.color, {1.0, 0.0, 0.0, 1.0})
	handoff, end_err := mln_gfx.frame_target_end_frame(&target.frame_target, gpu)
	defer mln_gfx.handoff_destroy(&handoff)
	testing.expect(t, end_err == nil)
	exported, has_image := mln_gfx.exported_target_image(&target, 1)
	defer mln_gfx.exported_frame_destroy(&exported)
	if !testing.expect(t, has_image) do return
	depth, has_depth := exported.depth.?
	testing.expect(t, has_depth && depth.export == nil)
	testing.expect_value(t, exported.size, {3, 2})
	expect_native :: proc(
		t: ^testing.T,
		backend: ^Renderer_Backend,
		native: mln_gfx.Native_Texture,
		id: mln_gfx.Texture_Id,
		format: MTL.PixelFormat,
		loc := #caller_location,
	) {
		metal, ok := native.(mln_gfx.Native_Texture_Metal)
		if !testing.expect(t, ok, loc = loc) do return
		texture := mln_gfx.slot_map_get(&backend.gpu.textures, id)
		testing.expect(t, metal.texture == u64(uintptr(texture.texture)), loc = loc)
		testing.expect_value(t, metal.pixel_format, u64(format), loc = loc)
	}
	expect_native(t, &backend, exported.texture.? or_else {}, image.color, .BGRA8Unorm)
	expect_native(t, &backend, depth.texture, image.depth_stencil.? or_else {}, .Depth32Float_Stencil8)
	io, ok := exported.image.(mln_gfx.Exported_Image_Io_Surface)
	if !testing.expect(t, ok) do return
	surface := darwin.IOSurfaceRef(uintptr(io.surface))
	_, bgra_err := io_surface_image_make(surface)
	testing.expect_value(t, message(bgra_err), "expected an RGBA8 ('RGBA') IOSurface")
	testing.expect_value(t, darwin.IOSurfaceGetWidth(surface), 3)
	testing.expect_value(t, darwin.IOSurfaceGetHeight(surface), 2)
	testing.expect_value(t, darwin.IOSurfaceGetPixelFormat(surface), 0x4247_5241)
	testing.expect_value(t, darwin.IOSurfaceLock(surface, {.ReadOnly}, nil), 0)
	pixel := (^[4]u8)(darwin.IOSurfaceGetBaseAddress(surface))^
	testing.expect_value(t, darwin.IOSurfaceUnlock(surface, {.ReadOnly}, nil), 0)
	testing.expect_value(t, pixel, [4]u8{0, 0, 255, 255})
	mln_gfx.frame_target_tear_down(&target.frame_target, gpu)
}

// What an overlay of the surface tests counts: its draws and its destroys.
Overlay_Counts :: struct {
	draws, destroys: int,
	size:            mln_gfx.Size,
}

counting_overlay :: proc(counts: ^Overlay_Counts) -> Overlay {
	return support.closure_create(counts, proc(env: rawptr, target: ^Overlay_Target) {
		counts := (^^Overlay_Counts)(env)^
		counts.draws += 1
		counts.size = target.size
	}, proc(env: ^^Overlay_Counts) {env^.destroys += 1})
}

@(test)
port__surface_target__a_frame_is_drawn_over_read_back_and_presented :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	backend := renderer_backend_make(&device)
	defer renderer_backend_destroy(&backend)
	gpu := &backend.gpu.gpu
	layer := CA.MetalLayer.alloc()->init()
	defer layer->release()
	layers := layer->retainCount()
	counts: Overlay_Counts
	{
		support.autorelease_scope() // for what the frames autorelease
		target := surface_target_make(&backend, layer_from_raw(layer), {5, 3}, true)
		defer surface_target_destroy(&target)
		testing.expect_value(t, layer->retainCount(), layers + 1)
		testing.expect_value(t, target.size, {5, 3})
		testing.expect(t, layer->framebufferOnly())
		when ODIN_PLATFORM_SUBTARGET == .Default {
			testing.expect(t, layer->displaySyncEnabled())
		}
		testing.expect(t, layer->device() == device.device)
		testing.expect_value(t, layer->pixelFormat(), COLOR_FORMAT)
		surface_target_set_overlay(&target, counting_overlay(&counts))

		// No frame was begun.
		dropped, dropped_err := mln_gfx.frame_target_end_frame(&target.frame_target, gpu)
		_, was_dropped := dropped.(mln_gfx.Handoff_Dropped)
		testing.expect(t, was_dropped && dropped_err == nil)

		// A drawable taken before the request can't be read, and is given
		// back.
		early, begun := mln_gfx.frame_target_begin_frame(&target.frame_target, gpu)
		if !testing.expect(t, begun) do return
		surface_target_request_readback(&target, &backend.gpu)
		testing.expect(t, target.frame == nil)
		testing.expect(t, mln_gfx.slot_map_get(&backend.gpu.textures, early.color) == nil)
		image, begun_again := mln_gfx.frame_target_begin_frame(&target.frame_target, gpu)
		if !testing.expect(t, begun_again) do return
		testing.expect(t, !layer->framebufferOnly())
		surface_target_request_readback(&target, &backend.gpu)
		testing.expect(t, target.frame != nil, "a drawable that can be read stays")
		again, _ := mln_gfx.frame_target_begin_frame(&target.frame_target, gpu)
		testing.expect_value(t, again, image)
		clear_to(t, gpu, image.color, {1.0, 0.0, 0.2, 1.0})
		handoff, end_err := mln_gfx.frame_target_end_frame(&target.frame_target, gpu)
		if !testing.expectf(t, end_err == nil, "%s", message(end_err)) do return
		_, presented := handoff.(mln_gfx.Handoff_Presented)
		testing.expect(t, presented)
		testing.expect(t, layer->framebufferOnly() && !target.readback_requested)
		testing.expect(t, mln_gfx.slot_map_get(&backend.gpu.textures, image.color) == nil)
		testing.expect_value(t, counts.draws, 1)
		testing.expect_value(t, counts.size, {5, 3})
		pixels, has_pixels := surface_target_take_readback(&target)
		defer mln_gfx.frame_pixels_destroy(&pixels)
		if !testing.expect(t, has_pixels) do return
		_, has_pixels = surface_target_take_readback(&target)
		testing.expect(t, !has_pixels)
		testing.expect_value(t, len(pixels.data), 5 * 3 * 4)
		testing.expect_value(
			t,
			[4]u8{pixels.data[56], pixels.data[57], pixels.data[58], pixels.data[59]},
			[4]u8{255, 0, 51, 255},
		)

		// A frame read back that nobody took gives way to the next.
		for red in ([2]f32{0, 1}) {
			surface_target_request_readback(&target, &backend.gpu)
			next, begun_next := mln_gfx.frame_target_begin_frame(&target.frame_target, gpu)
			if !testing.expect(t, begun_next) do return
			clear_to(t, gpu, next.color, {red, 0.0, 0.0, 1.0})
			_, next_err := mln_gfx.frame_target_end_frame(&target.frame_target, gpu)
			testing.expect(t, next_err == nil)
		}
		latest, has_latest := surface_target_take_readback(&target)
		defer mln_gfx.frame_pixels_destroy(&latest)
		testing.expect(t, has_latest && latest.data[0] == 255)
		counts.draws = 1

		// Each overlay is dropped once: replaced, torn down, or with the
		// target.
		surface_target_set_overlay(&target, counting_overlay(&counts))
		testing.expect_value(t, counts.destroys, 1)
		mln_gfx.frame_target_resize(&target.frame_target, gpu, {6, 4})
		resized, begun_resized := mln_gfx.frame_target_begin_frame(&target.frame_target, gpu)
		if !testing.expect(t, begun_resized) do return
		testing.expect_value(t, resized.size, {6, 4})
		depth_of :: proc(gpu: ^Metal_Gpu, image: mln_gfx.Frame_Image) -> ^Texture {
			return mln_gfx.slot_map_get(&gpu.textures, image.depth_stencil.? or_else {})
		}
		testing.expect(t, depth_of(&backend.gpu, image) == nil, "the old size's depth went")
		depth := depth_of(&backend.gpu, resized)
		if !testing.expect(t, depth != nil) do return
		testing.expect_value(t, depth.texture->width(), 6)
		testing.expect_value(t, depth.texture->height(), 4)
		// No drawables of no pixels.
		mln_gfx.frame_target_resize(&target.frame_target, gpu, {0, 9})
		testing.expect_value(t, target.size, {0, 9})
		testing.expect_value(t, layer->drawableSize().height, 4)
		mln_gfx.frame_target_tear_down(&target.frame_target, gpu)
		testing.expect(t, mln_gfx.slot_map_get(&backend.gpu.textures, resized.color) == nil)
		testing.expect(t, depth_of(&backend.gpu, resized) == nil)
		testing.expect_value(t, counts.destroys, 2)
		testing.expect(t, target.frame == nil && target.depth_stencil == nil)
		surface_target_set_overlay(&target, counting_overlay(&counts))
	}
	testing.expect_value(t, counts.destroys, 3)
	testing.expect_value(t, counts.draws, 1)
	testing.expect_value(t, layer->retainCount(), layers)
}

@(test)
port__surface_target__only_a_made_layer_leaves_its_superlayer :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	device, device_ok := test_device(t)
	if !device_ok do return
	defer device_destroy(&device)
	backend := renderer_backend_make(&device)
	defer renderer_backend_destroy(&backend)
	for made in ([2]bool{false, true}) {
		root := CA.Layer.alloc()->init()
		defer root->release()
		sublayer := CA.MetalLayer.alloc()->init()
		defer sublayer->release()
		root->addSublayer(sublayer)
		layer := layer_from_raw(sublayer)
		layer.made = made
		target := surface_target_make(&backend, layer, {4, 4}, false)
		testing.expect(t, sublayer->superlayer() == root)
		when ODIN_PLATFORM_SUBTARGET == .Default {
			testing.expect(t, !sublayer->displaySyncEnabled())
		}
		surface_target_destroy(&target)
		surface_target_destroy(&target)
		testing.expect(t, sublayer->superlayer() == (nil if made else root))
	}
}

// A window of a fixed handle, or of a failure to give one.
Handle_Window :: struct {
	window: mln_gfx.Window,
	handle: raw_window_handle.Raw_Window_Handle,
	err:    raw_window_handle.Handle_Error,
}

handle_window_window_handle :: proc(
	h: ^raw_window_handle.Has_Window_Handle,
) -> (
	handle: raw_window_handle.Window_Handle,
	err: raw_window_handle.Handle_Error,
) {
	self := container_of((^mln_gfx.Window)(h), Handle_Window, "window")
	return raw_window_handle.Window_Handle{raw = self.handle}, self.err
}

@(test)
port__surface_target__of_window_refuses_other_windows_and_other_threads :: proc(t: ^testing.T) {
	testkit.begin(t)
	vtable: mln_gfx.Window_VTable
	vtable.window_handle = handle_window_window_handle
	Case :: struct {
		handle:  raw_window_handle.Raw_Window_Handle,
		err:     raw_window_handle.Handle_Error,
		kind:    mln_gfx.Error_Kind,
		message: string,
	}
	cases := [?]Case {
		{
			raw_window_handle.App_Kit_Window_Handle{ns_view = rawptr(uintptr(1))},
			.Unavailable,
			.Failed,
			"the window has no handle: the underlying handle is not available",
		},
		{
			raw_window_handle.Xlib_Window_Handle{window = 7},
			.None,
			.Unsupported,
			"Metal presents to no Xlib(XlibWindowHandle { window: 7, visual_id: 0 }) window",
		},
		// The test runner's threads aren't the main one.
		{
			raw_window_handle.App_Kit_Window_Handle{ns_view = rawptr(uintptr(1))},
			.None,
			.Invalid_State,
			"a window's Metal layer is made on the main thread: attach the window with Driver::CallerThread serviced there, or present to a CAMetalLayer of your own",
		},
	}
	for &c in cases {
		window := Handle_Window {
			window = {vtable = &vtable},
			handle = c.handle,
			err = c.err,
		}
		layer, err := layer_of_window(&window.window)
		testing.expect(t, layer == {})
		testing.expect_value(t, message(err), c.message)
		if err != nil {
			testing.expect_value(t, err.kind, c.kind)
		}
	}
	layer: Layer
	b := strings.builder_make(context.temp_allocator)
	layer_debug_format(&b, &layer)
	testing.expect_value(t, strings.to_string(b), "Layer(..)")
}

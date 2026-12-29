#+test
#+private file
package mln_ffi_c

@(require) import "base:intrinsics" // feature: metal
import "core:fmt"
@(require) import "core:slice" // feature: metal
import "core:testing"
@(require) import mln_mtl "mln:backends/metal" // feature: metal
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

target :: proc(kind: mln_render_target_kind, data: mln_render_target_data) -> mln_render_target {
	return mln_render_target{size = size_of(mln_render_target), kind = kind, data = data}
}

// `err` is `.OK` with a `value`, which the caller destroys.
read :: proc(target: mln_render_target, scale_factor: Maybe(f64)) -> (value: Target, err: mln_status) {
	target := target
	error: Error
	value, error = read_target(&target, scale_factor)
	return value, error_status(error) if error != nil else .OK
}

expect_invalid_argument :: proc(
	t: ^testing.T,
	target: mln_render_target,
	scale_factor: Maybe(f64),
	loc := #caller_location,
) {
	value, err := read(target, scale_factor)
	defer target_destroy(&value)
	testing.expect_value(t, err, mln_status.INVALID_ARGUMENT, loc = loc)
}

// A ring of Vulkan images, which only a build with Vulkan borrows. Reading it leaves the
// images alone.
expect_vulkan_ring :: proc(t: ^testing.T, target: mln_render_target, loc := #caller_location) {
	when BACKEND_VULKAN {
		value, err := read(target, nil)
		defer target_destroy(&value)
		_, is_borrowed := value.(Target_Borrowed)
		testing.expect(t, err == .OK && is_borrowed, loc = loc)
	} else {
		expect_unsupported(t, target, nil, loc)
	}
}

expect_unsupported :: proc(
	t: ^testing.T,
	target: mln_render_target,
	scale_factor: Maybe(f64),
	loc := #caller_location,
) {
	value, err := read(target, scale_factor)
	defer target_destroy(&value)
	testing.expect_value(t, err, mln_status.OK, loc = loc)
	_, is_unsupported := value.(string)
	testing.expect(t, is_unsupported, "the target is not unsupported", loc = loc)
}

wayland :: proc(display, surface: rawptr) -> mln_render_target {
	logical_size := mln_logical_size {
		width  = 64,
		height = 32,
	}
	data := mln_wayland_surface_target {
		logical_size = logical_size,
		display      = display,
		surface      = surface,
	}
	return target(.WAYLAND_SURFACE, mln_render_target_data{wayland_surface = data})
}

@(test)
render_target__tests__targets_check_their_kind_size_and_objects :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A pointer that nothing reads.
	fake := rawptr(uintptr(1))
	{
		value, err := read(wayland(fake, fake), 2.0)
		defer target_destroy(&value)
		surface, is_surface := &value.(Target_Surface)
		if !testing.expect(t, err == .OK && is_surface, "a Wayland surface is a surface target") {
			return
		}
		testing.expect_value(t, surface.size, {64, 32})
		testing.expect_value(t, surface.kind, mln_engine.Surface_Type.Wayland)
	}
	expect_invalid_argument(t, wayland(nil, fake), nil)
	expect_invalid_argument(t, wayland(fake, nil), nil)

	offscreen :: proc(width, height: u32) -> mln_render_target {
		logical_size := mln_logical_size {
			width  = width,
			height = height,
		}
		data := mln_render_target_data {
			offscreen = mln_offscreen_target{logical_size = logical_size},
		}
		return target(.OFFSCREEN, data)
	}
	{
		value, err := read(offscreen(8, 8), 1.0)
		defer target_destroy(&value)
		size, is_offscreen := value.(mln_style.Size)
		testing.expect(t, err == .OK && is_offscreen)
		testing.expect_value(t, size, {8, 8})
	}
	expect_invalid_argument(t, offscreen(0, 8), nil)
	// Only a scale factor makes the size too large.
	{
		value, err := read(offscreen(max(u32), 8), nil)
		defer target_destroy(&value)
		testing.expect_value(t, err, mln_status.OK)
	}
	expect_invalid_argument(t, offscreen(max(u32), 8), 2.0)
	unknown := offscreen(8, 8)
	unknown.kind = mln_render_target_kind(99)
	expect_invalid_argument(t, unknown, nil)
	undersized := offscreen(8, 8)
	undersized.size -= 1
	expect_invalid_argument(t, undersized, nil)

	LOGICAL_SIZE :: mln_logical_size {
		width  = 8,
		height = 8,
	}
	android :: proc(window: rawptr) -> mln_render_target {
		data := mln_render_target_data {
			android_window = mln_android_window_target{logical_size = LOGICAL_SIZE, window = window},
		}
		return target(.ANDROID_WINDOW, data)
	}
	when ODIN_PLATFORM_SUBTARGET != .Android {
		expect_unsupported(t, android(fake), nil)
	}
	expect_invalid_argument(t, android(nil), nil)

	// Reading a layer target leaves the layer alone: the call retains it
	// once its handles check out.
	metal :: proc(layer: rawptr) -> mln_render_target {
		data := mln_render_target_data {
			metal_layer = mln_metal_layer_target{logical_size = LOGICAL_SIZE, layer = layer},
		}
		return target(.METAL_LAYER, data)
	}
	when BACKEND_METAL {
		{
			value, err := read(metal(fake), nil)
			defer target_destroy(&value)
			surface, is_surface := &value.(Target_Surface)
			testing.expect(t, err == .OK && is_surface && surface.kind == .Metal_Layer)
		}
	} else {
		expect_unsupported(t, metal(fake), nil)
	}
	expect_invalid_argument(t, metal(nil), nil)

	// Nor does reading a ring of Metal textures retain them.
	textures := [?]rawptr{fake}
	ring := mln_metal_borrowed_textures_target {
		logical_size        = LOGICAL_SIZE,
		physical_width      = 8,
		physical_height     = 8,
		textures            = &textures[0],
		texture_count       = len(textures),
		depth_textures      = nil,
		depth_texture_count = 0,
	}
	ring_target := target(.METAL_BORROWED_TEXTURES, mln_render_target_data{metal_borrowed_textures = ring})
	when BACKEND_METAL {
		{
			value, err := read(ring_target, nil)
			defer target_destroy(&value)
			_, is_borrowed := &value.(Target_Borrowed)
			testing.expect(t, err == .OK && is_borrowed)
		}
	} else {
		expect_unsupported(t, ring_target, nil)
	}

	// OpenHarmony takes only its own windows.
	expect_unsupported(t, ohos(8, 8, fake), nil)
	expect_invalid_argument(t, ohos(8, 8, nil), nil)
}

// An `OpenHarmony` target of `window`, `width` by `height` logical pixels.
ohos :: proc(width: u32, height: u32, window: rawptr) -> mln_render_target {
	logical_size := mln_logical_size {
		width  = width,
		height = height,
	}
	data := mln_render_target_data {
		ohos_window = mln_ohos_window_target{logical_size = logical_size, window = window},
	}
	return target(.OHOS_WINDOW, data)
}

// The targets of the backends and platforms that this build lacks: their
// descriptors are checked, then named as unsupported.
@(test)
port__render_target__other_backends_targets_are_checked_then_unsupported :: proc(t: ^testing.T) {
	testkit.begin(t)
	fake := rawptr(uintptr(1))
	LOGICAL_SIZE :: mln_logical_size {
		width  = 8,
		height = 8,
	}
	images := [?]mln_vulkan_borrowed_texture{{image = 1, image_view = 2}, {image = 3, image_view = 4}}
	names := [?]u32{1, 2}
	objects := [?]mln_web_object{1, 2}
	resources := [?]rawptr{fake, rawptr(uintptr(2))}
	vulkan := mln_vulkan_borrowed_textures_target {
		logical_size    = LOGICAL_SIZE,
		physical_width  = 8,
		physical_height = 8,
		textures        = &images[0],
		texture_count   = len(images),
		format          = 37,
		final_layout    = 5,
	}
	gl := mln_open_gl_borrowed_textures_target {
		logical_size    = LOGICAL_SIZE,
		physical_width  = 8,
		physical_height = 8,
		textures        = &names[0],
		texture_count   = len(names),
		target          = 0x0DE1, // GL_TEXTURE_2D
	}
	web_gl := mln_web_gl_borrowed_textures_target {
		logical_size    = LOGICAL_SIZE,
		physical_width  = 8,
		physical_height = 8,
		textures        = &objects[0],
		texture_count   = len(objects),
	}
	d3d12 := mln_d3d12_borrowed_textures_target {
		logical_size    = LOGICAL_SIZE,
		physical_width  = 8,
		physical_height = 8,
		textures        = &resources[0],
		texture_count   = len(resources),
	}
	supported_by_others := [?]struct {
		kind:    mln_render_target_kind,
		data:    mln_render_target_data,
		message: string,
	} {
		{
			.WIN32_WINDOW,
			{win32_window = {logical_size = LOGICAL_SIZE, window = fake}},
			"this platform has no Win32 windows",
		},
		{
			.ANDROID_WINDOW,
			{android_window = {logical_size = LOGICAL_SIZE, window = fake}},
			"this platform has no Android windows",
		},
		{
			.OHOS_WINDOW,
			{ohos_window = {logical_size = LOGICAL_SIZE, window = fake}},
			"this platform has no OpenHarmony windows",
		},
		{
			.WEB_CANVAS,
			{web_canvas = {logical_size = LOGICAL_SIZE, canvas = 1}},
			"only the browser build presents to a canvas",
		},
		{
			.OPEN_GL_SURFACE,
			{open_gl_surface = {logical_size = LOGICAL_SIZE, surface = fake}},
			"OpenGL surfaces of the host's are not supported by this build",
		},
		{
			.OPEN_GL_BORROWED_TEXTURES,
			{open_gl_borrowed_textures = gl},
			"OpenGL textures of the host's are not supported by this build",
		},
		{
			.WEB_GL_BORROWED_TEXTURES,
			{web_gl_borrowed_textures = web_gl},
			"WebGL2 textures of the host's are not supported by this build",
		},
		{
			.D3D12_BORROWED_TEXTURES,
			{d3d12_borrowed_textures = d3d12},
			"D3D12 textures are not supported by this build",
		},
		{
			.D3D12_COMPOSITION,
			{d3d12_composition = {logical_size = LOGICAL_SIZE, kind = .VISUAL, object = fake}},
			"D3D12 composition swap chains are not supported by this build",
		},
	}
	for c in supported_by_others {
		if ODIN_OS == .Windows && c.kind == .WIN32_WINDOW do continue
		if BACKEND_D3D12 && (c.kind == .D3D12_BORROWED_TEXTURES || c.kind == .D3D12_COMPOSITION) do continue
		if BACKEND_GL && (c.kind == .OPEN_GL_SURFACE || c.kind == .OPEN_GL_BORROWED_TEXTURES) do continue
		if ODIN_PLATFORM_SUBTARGET == .Android && c.kind == .ANDROID_WINDOW do continue
		value, err := read(target(c.kind, c.data), 1.0)
		defer target_destroy(&value)
		message, is_unsupported := value.(string)
		testing.expectf(t, err == .OK && is_unsupported, "%v", c.kind)
		testing.expect_value(t, message, c.message)
	}
	// Reading a surface of the host's leaves it alone.
	surface, surface_err := read(
		target(.VULKAN_SURFACE, {vulkan_surface = {logical_size = LOGICAL_SIZE, surface = 1}}),
		1.0,
	)
	defer target_destroy(&surface)
	testing.expect_value(t, surface_err, mln_status.OK)
	when BACKEND_VULKAN {
		host, is_host := &surface.(Target_Host_Surface)
		testing.expect(t, is_host && host.size == {8, 8})
	} else {
		message, is_unsupported := surface.(string)
		testing.expect(t, is_unsupported)
		testing.expect_value(t, message, "Vulkan targets are not supported by this build")
	}
	expect_vulkan_ring(t, target(.VULKAN_BORROWED_TEXTURES, {vulkan_borrowed_textures = vulkan}))


	expect_error :: proc(
		t: ^testing.T,
		kind: mln_render_target_kind,
		data: mln_render_target_data,
		message: string,
		loc := #caller_location,
	) {
		target_ := target(kind, data)
		value, err := read_target(&target_, nil)
		defer target_destroy(&value)
		if !testing.expect(t, err != nil, message, loc = loc) {
			return
		}
		testing.expect_value(t, error_status(err), mln_status.INVALID_ARGUMENT, loc = loc)
		testing.expect_value(t, err.message, message, loc = loc)
	}
	expect_error(
		t,
		.VULKAN_SURFACE,
		{vulkan_surface = {logical_size = LOGICAL_SIZE}},
		"mln_vulkan_surface_target.surface must not be null",
	)
	expect_error(
		t,
		.WEB_CANVAS,
		{web_canvas = {logical_size = LOGICAL_SIZE}},
		"mln_web_canvas_target.canvas must not be 0",
	)
	format := "bgr\"8"
	expect_error(
		t,
		.WEB_CANVAS,
		{
			web_canvas = {
				logical_size = LOGICAL_SIZE,
				canvas = 1,
				format = {data = raw_data(format), size = len(format)},
			},
		},
		`mln_web_canvas_target.format "bgr\"8" isn't a format that a canvas takes`,
	)
	expect_error(
		t,
		.D3D12_COMPOSITION,
		{d3d12_composition = {logical_size = LOGICAL_SIZE, object = fake}},
		"mln_d3d12_composition_target.kind is invalid",
	)
	vulkan.owner = mln_vulkan_image_owner(3)
	expect_error(
		t,
		.VULKAN_BORROWED_TEXTURES,
		{vulkan_borrowed_textures = vulkan},
		"mln_vulkan_borrowed_textures_target.owner is invalid",
	)
	vulkan.final_layout = 8
	expect_error(
		t,
		.VULKAN_BORROWED_TEXTURES,
		{vulkan_borrowed_textures = vulkan},
		"mln_vulkan_borrowed_textures_target needs a format and final_layout",
	)
	images[1] = images[0]
	expect_error(
		t,
		.VULKAN_BORROWED_TEXTURES,
		{vulkan_borrowed_textures = vulkan},
		"mln_vulkan_borrowed_textures_target must name distinct textures",
	)
	gl.target = 0x8513 // GL_TEXTURE_CUBE_MAP
	expect_error(
		t,
		.OPEN_GL_BORROWED_TEXTURES,
		{open_gl_borrowed_textures = gl},
		"mln_open_gl_borrowed_textures_target.target must be GL_TEXTURE_2D",
	)
	web_gl.depth_textures = &objects[0]
	web_gl.depth_texture_count = 1
	expect_error(
		t,
		.WEB_GL_BORROWED_TEXTURES,
		{web_gl_borrowed_textures = web_gl},
		"mln_web_gl_borrowed_textures_target needs one depth texture for each texture, or none",
	)
	d3d12.texture_count = MLN_TEXTURE_RING_MAX_DEPTH + 1
	expect_error(
		t,
		.D3D12_BORROWED_TEXTURES,
		{d3d12_borrowed_textures = d3d12},
		"mln_d3d12_borrowed_textures_target has more textures than MLN_TEXTURE_RING_MAX_DEPTH",
	)
}

// An exported ring's target, which owns a copy of the caller's formats, and
// the kinds' three forms.
@(test)
port__render_target__an_exported_ring_copies_its_kinds_and_formats :: proc(t: ^testing.T) {
	testkit.begin(t)
	formats := [?]mln_dma_buf_format{{fourcc = 1, modifier = 2}, {fourcc = 3, modifier = 4}}
	ring := mln_exported_ring_target {
		logical_size = {width = 8, height = 4},
		texture_count = 3,
		export_kinds = {.IO_SURFACE, .DMA_BUF},
		dma_buf_formats = &formats[0],
		dma_buf_format_count = len(formats),
		android_hardware_buffer_usage = 5,
	}
	{
		value, err := read(target(.EXPORTED_RING, {exported_ring = ring}), 1.0)
		defer target_destroy(&value)
		exported, is_exported := &value.(Target_Exported)
		if !testing.expect(t, err == .OK && is_exported) {
			return
		}
		testing.expect_value(t, exported.size, {8, 4})
		testing.expect_value(t, exported.ring.depth, 3)
		testing.expect_value(t, exported.ring.kinds, mln_gfx.Export_Kinds{.Io_Surface, .Dma_Buf})
		testing.expect_value(t, exported.ring.android_hardware_buffer_usage, 5)
		testing.expect(t, !exported.ring.keep_depth)
		if testing.expect_value(t, len(exported.ring.dma_buf_formats), 2) {
			for format, i in formats {
				testing.expect_value(t, exported.ring.dma_buf_formats[i].fourcc, format.fourcc)
				testing.expect_value(t, exported.ring.dma_buf_formats[i].modifier, format.modifier)
			}
		}
	}

	expect_error :: proc(t: ^testing.T, ring: mln_exported_ring_target, message: string, loc := #caller_location) {
		target_ := target(.EXPORTED_RING, {exported_ring = ring})
		value, err := read_target(&target_, nil)
		defer target_destroy(&value)
		if testing.expect(t, err != nil, message, loc = loc) {
			testing.expect_value(t, err.message, message, loc = loc)
		}
	}
	bad := ring
	bad.texture_count = MLN_TEXTURE_RING_MAX_DEPTH + 1
	expect_error(t, bad, "mln_exported_ring_target.texture_count must be from 1 to MLN_TEXTURE_RING_MAX_DEPTH")
	bad = ring
	bad.export_kinds = {}
	expect_error(t, bad, "mln_exported_ring_target.export_kinds must name known kinds of image")
	bad.export_kinds = transmute(mln_gpu_export_kind_flags)u32(1 << 5)
	expect_error(t, bad, "mln_exported_ring_target.export_kinds must name known kinds of image")
	bad = ring
	bad.dma_buf_formats = nil
	expect_error(t, bad, "mln_exported_ring_target.dma_buf_formats must not be null")
	bad.dma_buf_format_count = 0
	expect_error(t, bad, "mln_exported_ring_target needs dma_buf_formats to export dmabufs")

	for kind in mln_gfx.Export_Kind {
		flags := export_flags({kind})
		testing.expect_value(t, export_kinds(flags), mln_gfx.Export_Kinds{kind})
		testing.expect_value(t, transmute(u32)flags, 1 << (u32(export_kind_value(kind)) - 1))
	}
	testing.expect_value(t, export_flags({}), mln_gpu_export_kind_flags{})
}

// Every check of a target's descriptor that the tests above don't reach, by its
// message.
@(test)
port__render_target__each_malformed_target_names_its_fault :: proc(t: ^testing.T) {
	testkit.begin(t)
	fake := rawptr(uintptr(1))
	other := rawptr(uintptr(2))
	LOGICAL_SIZE :: mln_logical_size {
		width  = 8,
		height = 8,
	}

	expect_error :: proc(
		t: ^testing.T,
		kind: mln_render_target_kind,
		data: mln_render_target_data,
		message_: string,
		loc := #caller_location,
	) {
		target_ := target(kind, data)
		value, err := read_target(&target_, nil)
		defer target_destroy(&value)
		if testing.expect(t, err != nil, message_, loc = loc) {
			testing.expect_value(t, error_status(err), mln_status.INVALID_ARGUMENT, loc = loc)
			testing.expect_value(t, err.message, message_, loc = loc)
		}
	}

	// A target of zeros has no size, which is checked before all else.
	names := [?]struct {
		kind: mln_render_target_kind,
		name: string,
	} {
		{.OFFSCREEN, "mln_offscreen_target"},
		{.METAL_LAYER, "mln_metal_layer_target"},
		{.WIN32_WINDOW, "mln_win32_window_target"},
		{.XLIB_WINDOW, "mln_xlib_window_target"},
		{.WAYLAND_SURFACE, "mln_wayland_surface_target"},
		{.ANDROID_WINDOW, "mln_android_window_target"},
		{.OHOS_WINDOW, "mln_ohos_window_target"},
		{.WEB_CANVAS, "mln_web_canvas_target"},
		{.VULKAN_SURFACE, "mln_vulkan_surface_target"},
		{.OPEN_GL_SURFACE, "mln_open_gl_surface_target"},
		{.METAL_BORROWED_TEXTURES, "mln_metal_borrowed_textures_target"},
		{.VULKAN_BORROWED_TEXTURES, "mln_vulkan_borrowed_textures_target"},
		{.OPEN_GL_BORROWED_TEXTURES, "mln_open_gl_borrowed_textures_target"},
		{.WEB_GL_BORROWED_TEXTURES, "mln_web_gl_borrowed_textures_target"},
		{.EXPORTED_RING, "mln_exported_ring_target"},
		{.D3D12_BORROWED_TEXTURES, "mln_d3d12_borrowed_textures_target"},
		{.D3D12_COMPOSITION, "mln_d3d12_composition_target"},
	}
	for c in names {
		expect_error(t, c.kind, {}, fmt.tprintf("%s.logical_size dimensions must be positive", c.name))
	}
	expect_error(t, mln_render_target_kind(0), {}, "mln_render_target.kind is invalid")

	// The handles of the windows and surfaces.
	{
		data := mln_render_target_data {
			xlib_window = {logical_size = LOGICAL_SIZE, display = fake, window = 7},
		}
		value, err := read(target(.XLIB_WINDOW, data), 1.0)
		defer target_destroy(&value)
		surface, is_surface := &value.(Target_Surface)
		if testing.expect(t, err == .OK && is_surface, "an Xlib window is a surface target") {
			testing.expect_value(t, surface.kind, mln_engine.Surface_Type.Xlib)
			testing.expect_value(t, surface.size, {8, 8})
		}
	}
	expect_error(
		t,
		.XLIB_WINDOW,
		{xlib_window = {logical_size = LOGICAL_SIZE, window = 7}},
		"mln_xlib_window_target.display must not be null",
	)
	expect_error(
		t,
		.XLIB_WINDOW,
		{xlib_window = {logical_size = LOGICAL_SIZE, display = fake}},
		"mln_xlib_window_target.window must not be null",
	)
	expect_error(
		t,
		.WAYLAND_SURFACE,
		{wayland_surface = {logical_size = LOGICAL_SIZE, surface = fake}},
		"mln_wayland_surface_target.display must not be null",
	)
	expect_error(
		t,
		.WAYLAND_SURFACE,
		{wayland_surface = {logical_size = LOGICAL_SIZE, display = fake}},
		"mln_wayland_surface_target.surface must not be null",
	)
	expect_error(
		t,
		.METAL_LAYER,
		{metal_layer = {logical_size = LOGICAL_SIZE}},
		"mln_metal_layer_target.layer must not be null",
	)
	expect_error(
		t,
		.WIN32_WINDOW,
		{win32_window = {logical_size = LOGICAL_SIZE}},
		"mln_win32_window_target.window must not be null",
	)
	expect_error(
		t,
		.ANDROID_WINDOW,
		{android_window = {logical_size = LOGICAL_SIZE}},
		"mln_android_window_target.window must not be null",
	)
	expect_error(
		t,
		.OHOS_WINDOW,
		{ohos_window = {logical_size = LOGICAL_SIZE}},
		"mln_ohos_window_target.window must not be null",
	)
	expect_error(
		t,
		.OPEN_GL_SURFACE,
		{open_gl_surface = {logical_size = LOGICAL_SIZE}},
		"mln_open_gl_surface_target.surface must not be null",
	)
	expect_error(
		t,
		.D3D12_COMPOSITION,
		{d3d12_composition = {logical_size = LOGICAL_SIZE, kind = .VISUAL}},
		"mln_d3d12_composition_target.object must not be null",
	)

	// The checks that every ring shares.
	textures := [?]rawptr{fake, other}
	depth := [?]rawptr{other, fake}
	metal := mln_metal_borrowed_textures_target {
		logical_size    = LOGICAL_SIZE,
		physical_width  = 8,
		physical_height = 9,
		textures        = &textures[0],
		texture_count   = len(textures),
	}
	bad := metal
	bad.textures = nil
	NO_TEXTURE :: "mln_metal_borrowed_textures_target needs at least one texture"
	expect_error(t, .METAL_BORROWED_TEXTURES, {metal_borrowed_textures = bad}, NO_TEXTURE)
	bad = metal
	bad.texture_count = 0
	expect_error(t, .METAL_BORROWED_TEXTURES, {metal_borrowed_textures = bad}, NO_TEXTURE)
	NO_SIZE :: "mln_metal_borrowed_textures_target physical texture dimensions must be positive"
	bad = metal
	bad.physical_width = 0
	expect_error(t, .METAL_BORROWED_TEXTURES, {metal_borrowed_textures = bad}, NO_SIZE)
	bad = metal
	bad.physical_height = 0
	expect_error(t, .METAL_BORROWED_TEXTURES, {metal_borrowed_textures = bad}, NO_SIZE)
	NO_DEPTH :: "mln_metal_borrowed_textures_target needs one depth texture for each texture, or none"
	bad = metal
	bad.depth_texture_count = len(depth)
	expect_error(t, .METAL_BORROWED_TEXTURES, {metal_borrowed_textures = bad}, NO_DEPTH)
	bad.depth_textures = &depth[0]
	bad.depth_texture_count = 1
	expect_error(t, .METAL_BORROWED_TEXTURES, {metal_borrowed_textures = bad}, NO_DEPTH)
	{
		nulls := [?]rawptr{fake, nil}
		NULL_TEXTURE :: "mln_metal_borrowed_textures_target textures must not be null"
		bad = metal
		bad.textures = &nulls[0]
		expect_error(t, .METAL_BORROWED_TEXTURES, {metal_borrowed_textures = bad}, NULL_TEXTURE)
		bad = metal
		bad.depth_textures = &nulls[0]
		bad.depth_texture_count = len(nulls)
		expect_error(t, .METAL_BORROWED_TEXTURES, {metal_borrowed_textures = bad}, NULL_TEXTURE)
		same := [?]rawptr{fake, fake}
		bad = metal
		bad.textures = &same[0]
		expect_error(
			t,
			.METAL_BORROWED_TEXTURES,
			{metal_borrowed_textures = bad},
			"mln_metal_borrowed_textures_target must name distinct textures",
		)
	}
	// The longest ring is one.
	{
		many: [MLN_TEXTURE_RING_MAX_DEPTH]rawptr
		for &texture, i in many {
			texture = rawptr(uintptr(i + 1))
		}
		bad = metal
		bad.textures = &many[0]
		bad.texture_count = len(many)
		value, err := read(target(.METAL_BORROWED_TEXTURES, {metal_borrowed_textures = bad}), nil)
		defer target_destroy(&value)
		testing.expect_value(t, err, mln_status.OK)
	}
	when BACKEND_METAL {
		metal.depth_textures = &depth[0]
		metal.depth_texture_count = len(depth)
		value, err := read(target(.METAL_BORROWED_TEXTURES, {metal_borrowed_textures = metal}), nil)
		defer target_destroy(&value)
		borrowed, is_borrowed := &value.(Target_Borrowed)
		if testing.expect(t, err == .OK && is_borrowed) {
			testing.expect_value(t, borrowed.size, {8, 8})
			// Copies of the caller's lists, each in its order.
			ring := &borrowed.ring.(Pending_Ring_Metal)
			textures[0], depth[0] = nil, nil
			testing.expect(t, slice.equal(ring.textures[:], []rawptr{fake, other}))
			testing.expect(t, slice.equal(ring.depth[:], []rawptr{other, fake}))
			testing.expect_value(t, ring.physical, {8, 9})
		}
		textures[0], depth[0] = fake, other
	}

	images := [?]mln_vulkan_borrowed_texture{{image = 1, image_view = 2}, {image = 3, image_view = 4}}
	depth_images := [?]mln_vulkan_borrowed_texture{{image = 5, image_view = 6}, {image = 7, image_view = 8}}
	vulkan := mln_vulkan_borrowed_textures_target {
		logical_size        = LOGICAL_SIZE,
		physical_width      = 8,
		physical_height     = 8,
		textures            = &images[0],
		texture_count       = len(images),
		format              = 37,
		final_layout        = 5,
		depth_textures      = &depth_images[0],
		depth_texture_count = len(depth_images),
		depth_format        = 129,
		depth_final_layout  = 3,
	}
	for owner in ([?]mln_vulkan_image_owner{.GRAPHICS_QUEUE, .EXTERNAL, .FOREIGN}) {
		vulkan.owner = owner
		expect_vulkan_ring(t, target(.VULKAN_BORROWED_TEXTURES, {vulkan_borrowed_textures = vulkan}))
	}
	images[1].image_view = 0
	IMAGE :: "mln_vulkan_borrowed_textures_target textures need an image and an image view"
	expect_error(t, .VULKAN_BORROWED_TEXTURES, {vulkan_borrowed_textures = vulkan}, IMAGE)
	images[1] = {
		image      = 0,
		image_view = 4,
	}
	expect_error(t, .VULKAN_BORROWED_TEXTURES, {vulkan_borrowed_textures = vulkan}, IMAGE)
	images[1].image = 3
	FORMAT :: "mln_vulkan_borrowed_textures_target needs a format and final_layout"
	vulkan.format = 0
	expect_error(t, .VULKAN_BORROWED_TEXTURES, {vulkan_borrowed_textures = vulkan}, FORMAT)
	vulkan.format = 37
	vulkan.final_layout = 0
	expect_error(t, .VULKAN_BORROWED_TEXTURES, {vulkan_borrowed_textures = vulkan}, FORMAT)
	vulkan.final_layout = 5
	DEPTH_IMAGE :: "mln_vulkan_borrowed_textures_target depth textures need an image and an image view"
	depth_images[0].image = 0
	expect_error(t, .VULKAN_BORROWED_TEXTURES, {vulkan_borrowed_textures = vulkan}, DEPTH_IMAGE)
	depth_images[0] = {
		image      = 5,
		image_view = 0,
	}
	expect_error(t, .VULKAN_BORROWED_TEXTURES, {vulkan_borrowed_textures = vulkan}, DEPTH_IMAGE)
	depth_images[0].image_view = 6
	DEPTH_FORMAT :: "mln_vulkan_borrowed_textures_target needs a depth_format and depth_final_layout"
	vulkan.depth_format = 0
	expect_error(t, .VULKAN_BORROWED_TEXTURES, {vulkan_borrowed_textures = vulkan}, DEPTH_FORMAT)
	vulkan.depth_format = 129
	for layout in ([?]u32{0, 8}) {
		vulkan.depth_final_layout = layout
		expect_error(t, .VULKAN_BORROWED_TEXTURES, {vulkan_borrowed_textures = vulkan}, DEPTH_FORMAT)
	}
	// Without depth textures, neither is needed.
	vulkan.depth_texture_count = 0
	expect_vulkan_ring(t, target(.VULKAN_BORROWED_TEXTURES, {vulkan_borrowed_textures = vulkan}))

	gl_names := [?]u32{1, 0}
	gl_whole := [?]u32{1, 2}
	gl := mln_open_gl_borrowed_textures_target {
		logical_size    = LOGICAL_SIZE,
		physical_width  = 8,
		physical_height = 8,
		textures        = &gl_names[0],
		texture_count   = len(gl_names),
		target          = 0x0DE1, // GL_TEXTURE_2D
	}
	ZERO_NAME :: "mln_open_gl_borrowed_textures_target textures must not be zero"
	expect_error(t, .OPEN_GL_BORROWED_TEXTURES, {open_gl_borrowed_textures = gl}, ZERO_NAME)
	gl.textures = &gl_whole[0]
	gl.depth_textures = &gl_names[0]
	gl.depth_texture_count = len(gl_names)
	expect_error(t, .OPEN_GL_BORROWED_TEXTURES, {open_gl_borrowed_textures = gl}, ZERO_NAME)

	objects := [?]mln_web_object{1, 0}
	objects_whole := [?]mln_web_object{1, 2}
	objects_same := [?]mln_web_object{3, 3}
	web_gl := mln_web_gl_borrowed_textures_target {
		logical_size    = LOGICAL_SIZE,
		physical_width  = 8,
		physical_height = 8,
		textures        = &objects[0],
		texture_count   = len(objects),
	}
	ZERO_OBJECT :: "mln_web_gl_borrowed_textures_target textures must not be 0"
	expect_error(t, .WEB_GL_BORROWED_TEXTURES, {web_gl_borrowed_textures = web_gl}, ZERO_OBJECT)
	web_gl.textures = &objects_whole[0]
	web_gl.depth_textures = &objects[0]
	web_gl.depth_texture_count = len(objects)
	expect_error(t, .WEB_GL_BORROWED_TEXTURES, {web_gl_borrowed_textures = web_gl}, ZERO_OBJECT)
	web_gl.depth_textures = &objects_same[0]
	expect_error(
		t,
		.WEB_GL_BORROWED_TEXTURES,
		{web_gl_borrowed_textures = web_gl},
		"mln_web_gl_borrowed_textures_target must name distinct depth textures",
	)

	resources := [?]rawptr{fake, nil}
	d3d12 := mln_d3d12_borrowed_textures_target {
		logical_size    = LOGICAL_SIZE,
		physical_width  = 8,
		physical_height = 8,
		textures        = &resources[0],
		texture_count   = len(resources),
	}
	NULL_RESOURCE :: "mln_d3d12_borrowed_textures_target textures must not be null"
	expect_error(t, .D3D12_BORROWED_TEXTURES, {d3d12_borrowed_textures = d3d12}, NULL_RESOURCE)
	d3d12.textures = &textures[0]
	d3d12.depth_textures = &resources[0]
	d3d12.depth_texture_count = len(resources)
	expect_error(t, .D3D12_BORROWED_TEXTURES, {d3d12_borrowed_textures = d3d12}, NULL_RESOURCE)
	when BACKEND_D3D12 {
		d3d12.depth_textures = &depth[0]
		d3d12.state, d3d12.depth_state = 4, 16
		value, err := read(target(.D3D12_BORROWED_TEXTURES, {d3d12_borrowed_textures = d3d12}), nil)
		defer target_destroy(&value)
		borrowed, is_borrowed := &value.(Target_Borrowed)
		if testing.expect(t, err == .OK && is_borrowed) {
			testing.expect_value(t, borrowed.size, {8, 8})
			// Copies of the caller's lists, each in its order.
			ring := &borrowed.ring.(Pending_Ring_D3d12)
			textures[0], depth[0] = nil, nil
			testing.expect(t, slice.equal(ring.textures[:], []rawptr{fake, other}))
			testing.expect(t, slice.equal(ring.depth[:], []rawptr{other, fake}))
			testing.expect_value(t, ring.physical, {8, 8})
			testing.expect_value(t, [2]u32{ring.state, ring.depth_state}, [2]u32{4, 16})
		}
	}

	// An exported ring needs a texture.
	expect_error(
		t,
		.EXPORTED_RING,
		{exported_ring = {logical_size = LOGICAL_SIZE, export_kinds = {.IO_SURFACE}}},
		"mln_exported_ring_target.texture_count must be from 1 to MLN_TEXTURE_RING_MAX_DEPTH",
	)
}

// `mln_map_set_target()` checks the target before it looks the map up, and
// leaves the completion with a caller whose call fails.
@(test)
port__render_target__a_replacement_is_checked_before_the_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	out := diagnostic()
	defer free(out)
	expect_refused :: proc(
		t: ^testing.T,
		out: ^mln_diagnostic,
		target_: mln_render_target,
		status_: mln_status,
		message_: string,
		loc := #caller_location,
	) {
		target_ := target_
		waiter := waiter_make()
		testing.expect_value(
			t,
			_export_mln_map_set_target(NULL, &target_, &waiter.descriptor, out),
			status_,
			loc = loc,
		)
		testing.expect_value(t, message(out), message_, loc = loc)
		waiter_unused(waiter)
	}
	expect_refused(t, out, offscreen_target(8, 8), .UNSUPPORTED, "an offscreen target replaces no window")
	expect_refused(
		t,
		out,
		offscreen_target(0, 8),
		.INVALID_ARGUMENT,
		"mln_offscreen_target.logical_size dimensions must be positive",
	)
	// One that this build doesn't render to is refused once the map is found.
	expect_refused(t, out, ohos(8, 8, rawptr(uintptr(1))), .INVALID_ARGUMENT, "mln_map handle must not be null")
	waiter := waiter_make()
	target_ := offscreen_target(8, 8)
	options := tests_attach_options()
	testing.expect_value(
		t,
		_export_mln_map_attach_target(NULL, &target_, NULL, &options, &waiter.descriptor, out),
		mln_status.INVALID_ARGUMENT,
	)
	testing.expect_value(t, message(out), "mln_map handle must not be null")
	waiter_unused(waiter)
}

// What a map refuses to attach or to swap in, with the completion left to the
// caller, and the map as it was.
@(test)
port__render_target__a_map_refuses_the_targets_it_cannot_render :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	out := diagnostic()
	defer free(out)
	runtime_ := create()
	map_options := tests_options(1.0)
	map_ := create_map(runtime_, &map_options)

	expect_refused :: proc(
		t: ^testing.T,
		out: ^mln_diagnostic,
		map_: mln_map,
		target_: mln_render_target,
		options: mln_render_attach_options,
		status_: mln_status,
		message_: string,
		loc := #caller_location,
	) {
		target_, options := target_, options
		waiter := waiter_make()
		testing.expect_value(
			t,
			_export_mln_map_attach_target(map_, &target_, NULL, &options, &waiter.descriptor, out),
			status_,
			loc = loc,
		)
		testing.expect_value(t, message(out), message_, loc = loc)
		waiter_unused(waiter)
	}
	fake := rawptr(uintptr(1))
	keeping := tests_attach_options()
	keeping.keep_depth = true
	expect_refused(
		t,
		out,
		map_,
		offscreen_target(8, 8),
		keeping,
		.UNSUPPORTED,
		"only an exported ring keeps depth for the host",
	)
	host := tests_attach_options()
	host.driver = .CALLER_GRAPHICS_THREAD
	expect_refused(
		t,
		out,
		map_,
		offscreen_target(8, 8),
		host,
		.UNSUPPORTED,
		"an offscreen target renders on a core worker",
	)
	ring := mln_exported_ring_target {
		logical_size = {width = 8, height = 8},
		texture_count = 1,
		export_kinds = {.IO_SURFACE},
	}
	expect_refused(
		t,
		out,
		map_,
		target(.EXPORTED_RING, {exported_ring = ring}),
		host,
		.UNSUPPORTED,
		"an exported ring renders on a library thread, which owns its images",
	)
	expect_refused(
		t,
		out,
		map_,
		ohos(8, 8, fake),
		tests_attach_options(),
		.UNSUPPORTED,
		"this platform has no OpenHarmony windows",
	)
	// Where a device presents to one, the fake would reach the driver.
	when ODIN_OS == .Darwin || !BACKEND_VULKAN {
		expect_refused(
			t,
			out,
			map_,
			wayland(fake, fake),
			tests_attach_options(),
			.UNSUPPORTED,
			"the device presents to no Wayland surface",
		)
	}
	when BACKEND_METAL {
		// The textures aren't touched: there is no device to render with.
		textures := [?]rawptr{fake}
		metal := mln_metal_borrowed_textures_target {
			logical_size = {width = 8, height = 8},
			physical_width = 8,
			physical_height = 8,
			textures = &textures[0],
			texture_count = len(textures),
		}
		expect_refused(
			t,
			out,
			map_,
			target(.METAL_BORROWED_TEXTURES, {metal_borrowed_textures = metal}),
			tests_attach_options(),
			.UNSUPPORTED,
			"a borrowed ring renders on the device of its textures",
		)
	}

	// A map without a target has none to replace.
	replacement := wayland(fake, fake)
	waiter := waiter_make()
	testing.expect(
		t,
		_export_mln_map_set_target(map_, &replacement, &waiter.descriptor, out) != .OK,
		"a map without a target has none to replace",
	)
	waiter_unused(waiter)
	release_map(map_)
	release(runtime_)
}

when BACKEND_METAL {
	// What a replacement completed with.
	Replaced :: struct {
		status:      mln_status,
		generation:  u64,
		value_size:  u32,
		value_count: uint,
		sync:        Maybe(mln_gpu_sync), // nil: no value.
	}

	send_replaced :: proc "c" (user_data: rawptr, result: ^mln_completion_result) {
		context = library_context()
		replaced := Replaced {
			status      = result.status,
			generation  = result.generation,
			value_size  = result.value_size,
			value_count = result.value_count,
		}
		if result.value != nil {
			replaced.sync = (^mln_gpu_sync)(result.value)^
		}
		// The sender that `channel_completion` boxed.
		support.sender_send((^support.Sender(Replaced))(user_data)^, replaced)
	}

	// Replaces `map_`'s target, which must be accepted, and waits for it.
	replace :: proc(map_: mln_map, target_: mln_render_target, loc := #caller_location) -> Replaced {
		target_ := target_
		completion, receiver := channel_completion(Replaced, send_replaced)
		defer support.receiver_destroy(&receiver)
		status_ := _export_mln_map_set_target(map_, &target_, &completion, nil)
		fmt.assertf(status_ == .OK, "mln_map_set_target(): %v", status_, loc = loc)
		replaced, ok := support.receiver_recv(receiver)
		fmt.assertf(ok, "the replacement never completed", loc = loc)
		return replaced
	}

	expect_replacement_refused :: proc(
		t: ^testing.T,
		map_: mln_map,
		target_: mln_render_target,
		status_: mln_status,
		message_: string,
		loc := #caller_location,
	) {
		target_ := target_
		out := diagnostic()
		defer free(out)
		waiter := waiter_make()
		testing.expect_value(
			t,
			_export_mln_map_set_target(map_, &target_, &waiter.descriptor, out),
			status_,
			loc = loc,
		)
		testing.expect_value(t, message(out), message_, loc = loc)
		waiter_unused(waiter)
	}

	// A map that `target_` is attached to, on `device`.
	@(require_results)
	attached_map :: proc(
		runtime_: mln_runtime_,
		target_: mln_render_target,
		device: mln_gpu_device,
		loc := #caller_location,
	) -> mln_map {
		map_options := tests_options(2.0)
		map_ := create_map(runtime_, &map_options)
		target_ := target_
		options := tests_attach_options()
		waiter := waiter_make()
		status_ := _export_mln_map_attach_target(map_, &target_, device, &options, &waiter.descriptor, nil)
		fmt.assertf(status_ == .OK, "mln_map_attach_target(): %v", status_, loc = loc)
		status_ = waiter_status(waiter)
		fmt.assertf(status_ == .OK, "the attach: %v", status_, loc = loc)
		return map_
	}

	metal_gpu_device :: proc(loc := #caller_location) -> mln_gpu_device {
		options := sized(mln_gpu_device_options)
		options.fields = {.BACKEND}
		options.backend = .METAL
		device := mln_gpu_device(NULL)
		status_ := _export_mln_gpu_device_create(&options, &device, nil)
		fmt.assertf(status_ == .OK, "mln_gpu_device_create(): %v", status_, loc = loc)
		return device
	}

	// Draws a frame, and releases it as read: its info and the texture of `kind`.
	drawn_frame :: proc(
		map_: mln_map,
		kind: mln_acquired_frame_texture_kind,
		loc := #caller_location,
	) -> (
		info: mln_acquired_frame_info,
		texture: mln_acquired_frame_texture,
	) {
		status_ := demand(map_, {.FORCE}, 1)
		fmt.assertf(status_ == .OK, "mln_map_demand_frame(): %v", status_, loc = loc)
		result := wait_for_result(map_)
		fmt.assertf(result.disposition == .RENDERED, "%v", result.disposition, loc = loc)
		frame := mln_acquired_frame(NULL)
		status_ = _export_mln_map_acquire_frame(map_, &frame, nil)
		fmt.assertf(status_ == .OK && frame != NULL, "mln_map_acquire_frame(): %v", status_, loc = loc)
		info, texture = sized(mln_acquired_frame_info), sized(mln_acquired_frame_texture)
		status_ = _export_mln_acquired_frame_get_info(frame, &info, nil)
		fmt.assertf(status_ == .OK, "mln_acquired_frame_get_info(): %v", status_, loc = loc)
		status_ = _export_mln_acquired_frame_get_texture(frame, kind, &texture, nil)
		fmt.assertf(status_ == .OK, "mln_acquired_frame_get_texture(): %v", status_, loc = loc)
		read := sized(mln_gpu_sync)
		status_ = _export_mln_acquired_frame_release(frame, &read, nil)
		fmt.assertf(status_ == .OK, "mln_acquired_frame_release(): %v", status_, loc = loc)
		return info, texture
	}

	// A ring of the host's textures draws into them, and into those that replace
	// them, whose replacement completes with a sync for the old ones.
	@(test)
	port__render_target__a_borrowed_ring_takes_new_textures :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_device(t, has_device()) do return
		support.autorelease_scope()
		context.allocator = support.process_allocator()
		device := metal_gpu_device()
		native, native_err := get(device)
		if !testing.expect(t, native_err == nil) {
			return
		}
		defer mln_engine.target_device_destroy(&native)
		metal := native.(mln_engine.Target_Device_Metal).device

		// Two rings of two textures, the second of twice the size.
		images: [4]mln_mtl.Metal_Image
		defer for &image in images {
			mln_mtl.metal_image_destroy(&image)
		}
		textures: [4]rawptr
		for &image, i in images {
			allocated: mln_gfx.Error
			scale := u32(1) if i < 2 else 2
			image, allocated = mln_mtl.metal_image_allocate(metal, {32 * scale, 16 * scale})
			if !testing.expect(t, allocated == nil) {
				return
			}
			textures[i] = image.texture
		}
		first := mln_metal_borrowed_textures_target {
			logical_size = {width = 16, height = 8},
			physical_width = 32,
			physical_height = 16,
			textures = &textures[0],
			texture_count = 2,
		}
		second := mln_metal_borrowed_textures_target {
			logical_size = {width = 32, height = 16},
			physical_width = 64,
			physical_height = 32,
			textures = &textures[2],
			texture_count = 2,
		}

		runtime_ := create()
		map_ := attached_map(runtime_, target(.METAL_BORROWED_TEXTURES, {metal_borrowed_textures = first}), device)
		info, texture := drawn_frame(map_, .METAL)
		testing.expect_value(t, info.width, 32)
		testing.expect_value(t, info.height, 16)
		testing.expect(t, slice.contains(textures[:2], texture.data.metal.texture))
		testing.expect(t, texture.data.metal.device == rawptr(metal))

		replaced := replace(map_, target(.METAL_BORROWED_TEXTURES, {metal_borrowed_textures = second}))
		testing.expect_value(t, replaced.status, mln_status.OK)
		testing.expect(t, replaced.generation != 0)
		testing.expect_value(t, replaced.value_size, size_of(mln_gpu_sync))
		testing.expect_value(t, replaced.value_count, 1)
		if sync_, ok := replaced.sync.?; testing.expect(t, ok, "a replaced ring gives a sync") {
			testing.expect_value(t, sync_.size, size_of(mln_gpu_sync))
			testing.expectf(t, sync_.kind == .CPU_COMPLETE || sync_.kind == .METAL_SHARED_EVENT, "%v", sync_.kind)
		}
		info, texture = drawn_frame(map_, .METAL)
		testing.expect_value(t, info.width, 64)
		testing.expect_value(t, info.height, 32)
		testing.expect(t, slice.contains(textures[2:], texture.data.metal.texture))

		ring := mln_exported_ring_target {
			logical_size = {width = 8, height = 8},
			texture_count = 2,
			export_kinds = {.IO_SURFACE},
		}
		expect_replacement_refused(
			t,
			map_,
			target(.EXPORTED_RING, {exported_ring = ring}),
			.UNSUPPORTED,
			"only an exported ring target restores exported images",
		)
		second.texture_count = 1
		expect_replacement_refused(
			t,
			map_,
			target(.METAL_BORROWED_TEXTURES, {metal_borrowed_textures = second}),
			.INVALID_ARGUMENT,
			"replacement ring depth must match the attached ring depth",
		)
		expect_replacement_refused(
			t,
			map_,
			wayland(rawptr(uintptr(1)), rawptr(uintptr(1))),
			.UNSUPPORTED,
			"this build presents to no Wayland surface",
		)
		expect_replacement_refused(
			t,
			map_,
			ohos(8, 8, rawptr(uintptr(1))),
			.UNSUPPORTED,
			"this platform has no OpenHarmony windows",
		)
		release_map(map_)
		tests_dispose(device)
		release(runtime_)
	}

	// An exported ring allocates images of the size that replaces its own, and a
	// size that only the map's scale factor makes too large is refused.
	@(test)
	port__render_target__an_exported_ring_takes_a_new_size :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_device(t, has_device()) do return
		context.allocator = support.process_allocator()
		device := metal_gpu_device()
		runtime_ := create()
		ring := mln_exported_ring_target {
			logical_size = {width = 16, height = 8},
			texture_count = 2,
			export_kinds = {.IO_SURFACE},
		}
		map_ := attached_map(runtime_, target(.EXPORTED_RING, {exported_ring = ring}), device)
		tests_dispose(device)
		info, _ := drawn_frame(map_, .IO_SURFACE)
		testing.expect_value(t, info.width, 32)
		testing.expect_value(t, info.height, 16)

		ring.logical_size = {
			width  = 24,
			height = 12,
		}
		replaced := replace(map_, target(.EXPORTED_RING, {exported_ring = ring}))
		testing.expect_value(t, replaced.status, mln_status.OK)
		testing.expect(t, replaced.generation != 0)
		testing.expect(t, replaced.sync == nil && replaced.value_count == 0, "only a borrowed ring gives a sync")
		info, _ = drawn_frame(map_, .IO_SURFACE)
		testing.expect_value(t, info.width, 48)
		testing.expect_value(t, info.height, 24)

		ring.logical_size.width = max(u32)
		out := diagnostic()
		defer free(out)
		too_large := target(.EXPORTED_RING, {exported_ring = ring})
		testing.expect_value(t, _export_mln_map_set_target(map_, &too_large, nil, out), mln_status.INVALID_ARGUMENT)
		ring.logical_size.width = 8
		ring.texture_count = 1
		expect_replacement_refused(
			t,
			map_,
			target(.EXPORTED_RING, {exported_ring = ring}),
			.INVALID_ARGUMENT,
			"an exported ring takes the depth and kinds that it attached with",
		)
		release_map(map_)
		release(runtime_)
	}

	@(objc_class = "CAMetalLayer")
	Metal_Layer :: struct {
		using _: intrinsics.objc_object,
	}

	// A map attaches to a layer, and moves to another.
	@(test)
	port__render_target__a_map_moves_from_one_layer_to_another :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_device(t, has_device()) do return
		support.autorelease_scope()
		context.allocator = support.process_allocator()
		layers: [2]rawptr
		for &layer in layers {
			// Autoreleased; what presents to it retains it.
			layer = intrinsics.objc_send(rawptr, Metal_Layer, "layer")
		}
		layer_target :: proc(layer: rawptr, width, height: u32) -> mln_render_target {
			return target(
				.METAL_LAYER,
				{metal_layer = {logical_size = {width = width, height = height}, layer = layer}},
			)
		}
		runtime_ := create()
		map_ := attached_map(runtime_, layer_target(layers[0], 16, 8), NULL)
		replaced := replace(map_, layer_target(layers[1], 32, 16))
		testing.expect_value(t, replaced.status, mln_status.OK)
		testing.expect(t, replaced.sync == nil && replaced.value_count == 0, "a layer gives no sync")
		snapshot_, status_ := snapshot(map_)
		testing.expect_value(t, status_, mln_status.OK)
		testing.expect_value(t, snapshot_.extent.width, 32)
		testing.expect_value(t, snapshot_.extent.height, 16)
		release_map(map_)
		release(runtime_)
	}
}

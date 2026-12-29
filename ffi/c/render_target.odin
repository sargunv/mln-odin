package mln_ffi_c

@(require) import "base:runtime" // feature: vulkan
import "core:c"
import "core:fmt"
import "core:slice"
import "core:strings"
@(require) import mln_d3d12 "mln:backends/d3d12" // feature: d3d12
@(require) import mln_gl "mln:backends/gl" // feature: gl
@(require) import mln_mtl "mln:backends/metal" // feature: metal
@(require) import mln_vulkan "mln:backends/vulkan" // feature: vulkan
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import raw_window_handle "mln:third_party/raw_window_handle"
@(require) import vk "vendor:vulkan" // feature: vulkan

// `render_target.h`: the targets that sessions render into, and what every
// render target shares.

// Targets

// A caller's checked `mln_render_target`.
//
// Free it with `target_destroy`.
@(private)
Target :: union #no_nil {
	// An offscreen target.
	mln_style.Size,
	// A window or layer, of a type that this library presents to.
	Target_Surface,
	// The host's surface, which only a device of the host's instance or
	// share group presents to. Apple builds have neither kind.
	Target_Host_Surface,
	// A ring of the host's textures. WebGPU-only builds take none yet.
	Target_Borrowed,
	// A ring of the library's images, which it exports.
	Target_Exported,
	// What shows a D3D12 composition swap chain.
	Target_Composition,
	// Why this library doesn't render to the target. A constant.
	string,
}

@(private)
Target_Surface :: struct {
	size:    mln_style.Size,
	kind:    mln_engine.Surface_Type,
	surface: Window_Surface, // Owned.
}

@(private)
Target_Host_Surface :: struct {
	size:    mln_style.Size,
	surface: mln_engine.Device_Surface, // Owned.
}

@(private)
Target_Borrowed :: struct {
	size: mln_style.Size,
	ring: Pending_Ring, // Owned.
}

@(private)
Target_Exported :: struct {
	size: mln_style.Size,
	ring: mln_gfx.Exported_Ring, // Owned.
}

@(private)
Target_Composition :: struct {
	size:   mln_style.Size,
	kind:   mln_d3d12_composition_kind,
	// The visual or panel, which the surface references once the call's handles
	// check out. Borrowed: valid until the call returns; never nil.
	object: rawptr,
}

@(private)
target_destroy :: proc(self: ^Target) {
	#partial switch &target in self {
	case Target_Surface:
		window_surface_destroy(&target.surface)
	case Target_Host_Surface:
		mln_engine.device_surface_destroy(&target.surface)
	case Target_Borrowed:
		pending_ring_destroy(&target.ring)
	case Target_Exported:
		mln_gfx.exported_ring_destroy(&target.ring)
	}
	self^ = {}
}

// A window or layer target's surface, which the call makes once the handles
// it names check out: until then, a window that a stale handle's call would
// never use may be no window at all.
@(private = "file")
Window_Surface :: union #no_nil {
	// A surface that is made already.
	mln_engine.Device_Surface, // Owned.
	// A `CAMetalLayer`, which the surface retains. Only in a build with Metal.
	Window_Surface_Metal_Layer,
	// An `ANativeWindow`, which the surface acquires. Only on Android.
	Window_Surface_Android,
}

@(private = "file")
Window_Surface_Metal_Layer :: distinct rawptr // Borrowed: valid until the call returns; never nil.

@(private = "file")
Window_Surface_Android :: distinct rawptr // Borrowed: valid until the call returns; never nil.

@(private = "file")
window_surface_destroy :: proc(self: ^Window_Surface) {
	#partial switch &surface in self {
	case mln_engine.Device_Surface:
		mln_engine.device_surface_destroy(&surface)
	}
	self^ = {}
}

// The surface, which the caller owns. Takes ownership of `self`. It never fails
// here: only `OpenHarmony` checks its window.
//
// A Metal layer and an Android window are the host's live objects, which the
// header's contract keeps alive through the call.
@(private = "file")
window_surface_into_surface :: proc(self: Window_Surface) -> (surface: mln_engine.Device_Surface, err: Error) {
	switch window in self {
	case mln_engine.Device_Surface:
		return window, nil
	case Window_Surface_Metal_Layer:
		when BACKEND_METAL {
			return mln_engine.device_surface_metal_layer(mln_mtl.layer_from_raw(rawptr(window))), nil
		}
	case Window_Surface_Android:
		when ODIN_PLATFORM_SUBTARGET == .Android {
			return mln_engine.device_surface_window(android_window_create(rawptr(window))), nil
		}
	}
	return {}, nil
}

// A borrowed ring, which the call takes once the handles it names check
// out: until then, textures that a stale handle's call would never use may
// be no textures at all.
@(private = "file")
Pending_Ring :: union #no_nil {
	// A ring of Vulkan images or OpenGL/WebGL2 textures, which are handles
	// rather than native refcounted objects.
	mln_engine.Borrowed_Ring, // Owned.
	// Metal textures, which the ring retains. Only in a build with Metal.
	Pending_Ring_Metal,
	// D3D12 resources, which the ring references, and their states. Only in a
	// build with D3D12.
	Pending_Ring_D3d12,
}

@(private)
Pending_Ring_Metal :: struct {
	// Owned. Each Borrowed: valid until the call returns; never nil.
	textures: [dynamic]rawptr,
	// As `textures`.
	depth:    [dynamic]rawptr,
	physical: mln_gfx.Size,
}

@(private)
Pending_Ring_D3d12 :: struct {
	// Owned. Each Borrowed: valid until the call returns; never nil.
	textures:    [dynamic]rawptr,
	// As `textures`.
	depth:       [dynamic]rawptr,
	physical:    mln_gfx.Size,
	state:       u32,
	depth_state: u32,
}

@(private = "file")
pending_ring_destroy :: proc(self: ^Pending_Ring) {
	#partial switch &ring in self {
	case mln_engine.Borrowed_Ring:
		mln_engine.borrowed_ring_destroy(&ring)
	case Pending_Ring_Metal:
		delete(ring.textures)
		delete(ring.depth)
	case Pending_Ring_D3d12:
		delete(ring.textures)
		delete(ring.depth)
	}
	self^ = {}
}

// The ring. Takes ownership of `self`. Returns memory from `allocator`; free it
// with `mln_engine.borrowed_ring_destroy`.
//
// Metal textures are the host's live `id<MTLTexture>`s, and D3D12 ones its
// `ID3D12Resource`s, which the header's contract keeps alive through the call.
@(private = "file", require_results)
pending_ring_into_ring :: proc(self: Pending_Ring, allocator := context.allocator) -> mln_engine.Borrowed_Ring {
	self := self
	#partial switch ring in self {
	case mln_engine.Borrowed_Ring:
		return ring
	case Pending_Ring_Metal:
		defer pending_ring_destroy(&self)
		when BACKEND_METAL {
			// The ring keeps its own references from here on.
			return mln_engine.borrowed_ring_metal(
				mln_mtl.borrowed_textures_from_raw(ring.textures[:], ring.depth[:], ring.physical, allocator),
			)
		}
	case Pending_Ring_D3d12:
		defer pending_ring_destroy(&self)
		when BACKEND_D3D12 {
			// The ring keeps its own references from here on.
			return d3d12_borrowed_ring(
				ring.textures[:],
				ring.depth[:],
				ring.physical,
				ring.state,
				ring.depth_state,
				allocator,
			)
		}
	}
	return {}
}

// The surface of a composition swap chain that the target's object shows, which
// the caller owns.
//
// Fails with an invalid argument for a `SwapChainPanel` that isn't one. The
// object is the host's live COM object, which the header's contract keeps alive
// through the call.
@(private = "file", require_results)
composition_surface :: proc(target: ^Target_Composition) -> (surface: mln_engine.Device_Surface, err: Error) {
	when BACKEND_D3D12 {
		composition: mln_d3d12.Composition
		composition_err: mln_gfx.Error
		if target.kind == .VISUAL {
			composition, composition_err = mln_d3d12.composition_from_visual(target.object)
		} else {
			composition, composition_err = mln_d3d12.composition_from_swap_chain_panel(target.object)
		}
		error_from_error(composition_err) or_return
		return mln_engine.device_surface_d3d12_composition(composition), nil
	} else {
		return {}, unsupported("D3D12 composition swap chains are not supported by this build")
	}
}

// nil: a target that this library doesn't render to.
@(private = "file", require_results)
target_size :: proc(self: ^Target) -> Maybe(mln_style.Size) {
	switch &target in self {
	case mln_style.Size:
		return target
	case Target_Surface:
		return target.size
	case Target_Host_Surface:
		return target.size
	case Target_Borrowed:
		return target.size
	case Target_Exported:
		return target.size
	case Target_Composition:
		return target.size
	case string:
	}
	return nil
}

// A borrowed ring's textures: `count` of them at `textures`, from one to
// `MLN_TEXTURE_RING_MAX_DEPTH`, distinct by `key`, of a positive size.
// Borrowed: valid while the caller's are.
//
// `textures` is null or points to `count` readable entries.
@(private = "file")
ring_textures :: proc(
	textures: ^$T,
	count: uint,
	width: u32,
	height: u32,
	name: string,
	key: proc(texture: ^T) -> $K,
) -> (
	value: []T,
	err: Error,
) {
	if textures == nil || count == 0 {
		return nil, error_invalid_argumentf("%s needs at least one texture", name)
	}
	if count > MLN_TEXTURE_RING_MAX_DEPTH {
		return nil, error_invalid_argumentf("%s has more textures than MLN_TEXTURE_RING_MAX_DEPTH", name)
	}
	if width == 0 || height == 0 {
		return nil, error_invalid_argumentf("%s physical texture dimensions must be positive", name)
	}
	list := slice.from_ptr(textures, int(count))
	for &texture, index in list {
		for &earlier in list[:index] {
			if key(&earlier) == key(&texture) {
				return nil, error_invalid_argumentf("%s must name distinct textures", name)
			}
		}
	}
	return list, nil
}

// A borrowed ring's depth textures: none, or `count` at `textures`, one for
// each of `colors`. Borrowed: valid while the caller's are.
//
// `textures` is null or points to `count` readable entries.
@(private = "file")
depth_textures :: proc(textures: ^$T, count: uint, colors: []$C, name: string) -> (value: []T, err: Error) {
	if count == 0 {
		return nil, nil
	}
	if textures == nil || count != uint(len(colors)) {
		return nil, error_invalid_argumentf("%s needs one depth texture for each texture, or none", name)
	}
	return slice.from_ptr(textures, int(count)), nil
}

// The ring of a caller's Vulkan images. Returns memory from `allocator`; free it
// with `target_destroy`.
@(private = "file")
vulkan_ring :: proc(
	target: ^mln_vulkan_borrowed_textures_target,
	name: string,
	allocator := context.allocator,
) -> (
	value: Target,
	err: Error,
) {
	textures := ring_textures(
		target.textures,
		target.texture_count,
		target.physical_width,
		target.physical_height,
		name,
		proc(texture: ^mln_vulkan_borrowed_texture) -> mln_vulkan_non_dispatchable_handle {return texture.image},
	) or_return
	for texture in textures {
		if texture.image == 0 || texture.image_view == 0 {
			return {}, error_invalid_argumentf("%s textures need an image and an image view", name)
		}
	}
	// VK_IMAGE_LAYOUT_UNDEFINED and VK_IMAGE_LAYOUT_PREINITIALIZED aren't
	// layouts that a render pass leaves.
	if target.format == 0 || target.final_layout == 0 || target.final_layout == 8 {
		return {}, error_invalid_argumentf("%s needs a format and final_layout", name)
	}
	#partial switch target.owner {
	case .GRAPHICS_QUEUE, .EXTERNAL, .FOREIGN:
	case:
		return {}, error_invalid_argumentf("%s.owner is invalid", name)
	}
	depth := depth_textures(target.depth_textures, target.depth_texture_count, textures, name) or_return
	for texture in depth {
		if texture.image == 0 || texture.image_view == 0 {
			return {}, error_invalid_argumentf("%s depth textures need an image and an image view", name)
		}
	}
	if len(depth) != 0 &&
	   (target.depth_format == 0 || target.depth_final_layout == 0 || target.depth_final_layout == 8) {
		return {}, error_invalid_argumentf("%s needs a depth_format and depth_final_layout", name)
	}
	when BACKEND_VULKAN {
		borrowed :: proc(
			textures: []mln_vulkan_borrowed_texture,
			allocator: runtime.Allocator,
		) -> [dynamic]mln_vulkan.Borrowed_Image {
			images := make([dynamic]mln_vulkan.Borrowed_Image, 0, len(textures), allocator)
			for texture in textures {
				image, view := vk.Image(texture.image), vk.ImageView(texture.image_view)
				append(&images, mln_vulkan.Borrowed_Image{image = image, view = view})
			}
			return images
		}
		owner: mln_vulkan.Image_Owner
		#partial switch target.owner {
		case .EXTERNAL:
			owner = .External
		case .FOREIGN:
			owner = .Foreign
		case:
			owner = .Graphics_Queue
		}
		images := mln_vulkan.Borrowed_Images {
			images       = borrowed(textures, allocator),
			size         = {target.physical_width, target.physical_height},
			format       = vk.Format(target.format),
			final_layout = vk.ImageLayout(target.final_layout),
			owner        = owner,
		}
		if len(depth) != 0 {
			images.depth = mln_vulkan.Borrowed_Depth {
				images       = borrowed(depth, allocator),
				format       = vk.Format(target.depth_format),
				final_layout = vk.ImageLayout(target.depth_final_layout),
			}
		}
		size := mln_style.Size{target.logical_size.width, target.logical_size.height}
		return Target_Borrowed{size = size, ring = mln_engine.borrowed_ring_vulkan(images)}, nil
	} else {
		return "Vulkan targets are not supported by this build", nil
	}
}

// A caller's canvas: one of the browser build's, which presents to it.
@(private = "file")
web_canvas :: proc(size: mln_style.Size, target: ^mln_web_canvas_target, name: string) -> (value: Target, err: Error) {
	format := buffer_text(target.format, fmt.tprintf("%s.format", name)) or_return
	if _, known := mln_engine.canvas_format_from_name(format); format != "" && !known {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, name)
		strings.write_string(&b, ".format ")
		support.write_rust_debug_str(&b, format)
		strings.write_string(&b, " isn't a format that a canvas takes")
		return {}, error_invalid_argument(strings.to_string(b))
	}
	if target.canvas == 0 {
		return {}, error_invalid_argumentf("%s.canvas must not be 0", name)
	}
	return "only the browser build presents to a canvas", nil
}

// A window by its handles, which the host keeps valid while a session uses
// them, as the header's `mln_render_target` says.
//
// Crosses threads: the handles name the host's window and display, which the
// backends use from the session's thread as the platforms allow; the host's
// contract keeps them alive.
@(private = "file")
Host_Window :: struct {
	using arc:  support.Arc,
	// The interface that the backends take. Not named `window`, which is the
	// handle.
	gfx_window: mln_gfx.Window,
	window:     raw_window_handle.Raw_Window_Handle,
	display:    raw_window_handle.Raw_Display_Handle,
}

@(private = "file", rodata)
host_window_vtable := mln_gfx.Window_VTable {
	window_handle  = host_window_window_handle,
	display_handle = host_window_display_handle,
}

// A new strong reference, in memory from `allocator`, which any thread may free
// to.
@(private, require_results)
host_window_create :: proc(
	window: raw_window_handle.Raw_Window_Handle,
	display: raw_window_handle.Raw_Display_Handle,
	allocator := context.allocator,
) -> ^mln_gfx.Window {
	self := support.arc_create(Host_Window{window = window, display = display}, allocator)
	self.gfx_window = {
		owner  = &self.arc,
		vtable = &host_window_vtable,
	}
	return &self.gfx_window
}

// The host keeps the window alive while the session uses it.
@(private = "file")
host_window_window_handle :: proc(
	h: ^raw_window_handle.Has_Window_Handle,
) -> (
	handle: raw_window_handle.Window_Handle,
	err: raw_window_handle.Handle_Error,
) {
	// The slot takes the `^Window` as its interface pointer (see
	// `mln_gfx.Window`).
	self := container_of((^mln_gfx.Window)(h), Host_Window, "gfx_window")
	return {raw = self.window}, .None
}

// The host keeps the display alive while the session uses it.
@(private = "file")
host_window_display_handle :: proc(
	h: ^raw_window_handle.Has_Display_Handle,
) -> (
	handle: raw_window_handle.Display_Handle,
	err: raw_window_handle.Handle_Error,
) {
	// As `host_window_window_handle`.
	self := container_of((^mln_gfx.Window)(h), Host_Window, "gfx_window")
	return {raw = self.display}, .None
}

@(private = "file")
validated_logical_size :: proc(
	size: mln_logical_size,
	scale_factor: Maybe(f64),
	name: string,
) -> (
	value: mln_style.Size,
	err: Error,
) {
	if size.width == 0 || size.height == 0 {
		return {}, error_invalid_argumentf("%s.logical_size dimensions must be positive", name)
	}
	if scale, ok := scale_factor.?; ok {
		_, physical_err := mln_engine.physical_size({size.width, size.height}, scale)
		error_from_error(physical_err) or_return
	}
	return {size.width, size.height}, nil
}

// Each array of `ring` is null or points to as many readable entries as its
// count says. Returns memory from `allocator`; free it with `target_destroy`.
@(private = "file")
read_metal_borrowed_ring :: proc(
	size: mln_style.Size,
	ring: mln_metal_borrowed_textures_target,
	name: string,
	allocator := context.allocator,
) -> (
	value: Target,
	err: Error,
) {
	textures := ring_textures(
		ring.textures,
		ring.texture_count,
		ring.physical_width,
		ring.physical_height,
		name,
		proc(texture: ^rawptr) -> rawptr {return texture^},
	) or_return
	depth := depth_textures(ring.depth_textures, ring.depth_texture_count, textures, name) or_return
	if slice.contains(textures, nil) || slice.contains(depth, nil) {
		return {}, error_invalid_argumentf("%s textures must not be null", name)
	}
	when BACKEND_METAL {
		pending := Pending_Ring_Metal {
			textures = slice.clone_to_dynamic(textures, allocator),
			depth    = slice.clone_to_dynamic(depth, allocator),
			physical = {ring.physical_width, ring.physical_height},
		}
		return Target_Borrowed{size = size, ring = pending}, nil
	} else {
		return "Metal textures are not supported by this build", nil
	}
}

// As `read_metal_borrowed_ring`.
@(private = "file")
read_gl_borrowed_ring :: proc(
	size: mln_style.Size,
	ring: mln_open_gl_borrowed_textures_target,
	name: string,
	allocator := context.allocator,
) -> (
	value: Target,
	err: Error,
) {
	textures := ring_textures(
		ring.textures,
		ring.texture_count,
		ring.physical_width,
		ring.physical_height,
		name,
		proc(texture: ^u32) -> u32 {return texture^},
	) or_return
	depth := depth_textures(ring.depth_textures, ring.depth_texture_count, textures, name) or_return
	if slice.contains(textures, 0) || slice.contains(depth, 0) {
		return {}, error_invalid_argumentf("%s textures must not be zero", name)
	}
	// GL_TEXTURE_2D.
	if ring.target != 0x0DE1 {
		return {}, error_invalid_argumentf("%s.target must be GL_TEXTURE_2D", name)
	}
	when BACKEND_GL {
		borrowed := mln_gl.Borrowed_Textures {
			textures       = slice.clone_to_dynamic(textures, allocator),
			size           = {ring.physical_width, ring.physical_height},
			depth_textures = slice.clone_to_dynamic(depth, allocator),
		}
		return Target_Borrowed{size = size, ring = mln_engine.borrowed_ring_gl(borrowed)}, nil
	} else {
		return "OpenGL textures of the host's are not supported by this build", nil
	}
}

// As `read_metal_borrowed_ring`.
@(private = "file")
read_webgl_borrowed_ring :: proc(
	size: mln_style.Size,
	ring: mln_web_gl_borrowed_textures_target,
	name: string,
) -> (
	value: Target,
	err: Error,
) {
	textures := ring_textures(
		ring.textures,
		ring.texture_count,
		ring.physical_width,
		ring.physical_height,
		name,
		proc(texture: ^mln_web_object) -> mln_web_object {return texture^},
	) or_return
	depth := depth_textures(ring.depth_textures, ring.depth_texture_count, textures, name) or_return
	if slice.contains(textures, 0) || slice.contains(depth, 0) {
		return {}, error_invalid_argumentf("%s textures must not be 0", name)
	}
	for texture, index in depth {
		if slice.contains(depth[:index], texture) {
			return {}, error_invalid_argumentf("%s must name distinct depth textures", name)
		}
	}
	return "WebGL2 textures of the host's are not supported by this build", nil
}

// As `read_metal_borrowed_ring`.
@(private = "file")
read_d3d12_borrowed_ring :: proc(
	size: mln_style.Size,
	ring: mln_d3d12_borrowed_textures_target,
	name: string,
	allocator := context.allocator,
) -> (
	value: Target,
	err: Error,
) {
	textures := ring_textures(
		ring.textures,
		ring.texture_count,
		ring.physical_width,
		ring.physical_height,
		name,
		proc(texture: ^rawptr) -> rawptr {return texture^},
	) or_return
	depth := depth_textures(ring.depth_textures, ring.depth_texture_count, textures, name) or_return
	if slice.contains(textures, nil) || slice.contains(depth, nil) {
		return {}, error_invalid_argumentf("%s textures must not be null", name)
	}
	when BACKEND_D3D12 {
		return Target_Borrowed {
				size = size,
				ring = Pending_Ring_D3d12 {
					textures = slice.clone_to_dynamic(textures, allocator),
					depth = slice.clone_to_dynamic(depth, allocator),
					physical = {ring.physical_width, ring.physical_height},
					state = ring.state,
					depth_state = ring.depth_state,
				},
			},
			nil
	} else {
		return "D3D12 textures are not supported by this build", nil
	}
}

@(private = "file")
read_d3d12_composition :: proc(
	size: mln_style.Size,
	composition: mln_d3d12_composition_target,
	name: string,
) -> (
	value: Target,
	err: Error,
) {
	require_non_null(composition.object, fmt.tprintf("%s.object", name)) or_return
	#partial switch composition.kind {
	case .VISUAL, .SWAP_CHAIN_PANEL:
	case:
		return {}, error_invalid_argumentf("%s.kind is invalid", name)
	}
	when BACKEND_D3D12 {
		return Target_Composition{size = size, kind = composition.kind, object = composition.object}, nil
	} else {
		return "D3D12 composition swap chains are not supported by this build", nil
	}
}

// Checks a caller's target, whose size `scale_factor` scales, and makes the
// runtime's surface of a window that the library presents to. Returns memory
// from `allocator`, which any thread may free to; free it with
// `target_destroy`.
//
// `target` is null or points to a readable struct of the size it declares,
// whose buffer views are readable.
@(private)
read_target :: proc(
	target: ^mln_render_target,
	scale_factor: Maybe(f64),
	allocator := context.allocator,
) -> (
	value: Target,
	err: Error,
) {
	descriptor := read_sized(target) or_return
	data := &descriptor.data
	// Each arm reads the union variant named by `descriptor.kind`.
	#partial switch descriptor.kind {
	case .OFFSCREEN:
		size := validated_logical_size(data.offscreen.logical_size, scale_factor, "mln_offscreen_target") or_return
		return size, nil
	case .METAL_LAYER:
		name := "mln_metal_layer_target"
		size := validated_logical_size(data.metal_layer.logical_size, scale_factor, name) or_return
		require_non_null(data.metal_layer.layer, fmt.tprintf("%s.layer", name)) or_return
		return metal_layer(size, data.metal_layer.layer), nil
	case .WIN32_WINDOW:
		name := "mln_win32_window_target"
		size := validated_logical_size(data.win32_window.logical_size, scale_factor, name) or_return
		require_non_null(data.win32_window.window, fmt.tprintf("%s.window", name)) or_return
		return win32_window(size, data.win32_window.window, allocator), nil
	case .XLIB_WINDOW:
		name := "mln_xlib_window_target"
		xlib := data.xlib_window
		size := validated_logical_size(xlib.logical_size, scale_factor, name) or_return
		require_non_null(xlib.display, fmt.tprintf("%s.display", name)) or_return
		if xlib.window == 0 {
			return {}, error_invalid_argumentf("%s.window must not be null", name)
		}
		window := host_window_create(
			raw_window_handle.Xlib_Window_Handle{window = c.ulong(xlib.window)},
			raw_window_handle.Xlib_Display_Handle{display = xlib.display},
			allocator,
		)
		return Target_Surface{size = size, kind = .Xlib, surface = mln_engine.device_surface_window(window)}, nil
	case .WAYLAND_SURFACE:
		name := "mln_wayland_surface_target"
		wayland := data.wayland_surface
		size := validated_logical_size(wayland.logical_size, scale_factor, name) or_return
		require_non_null(wayland.display, fmt.tprintf("%s.display", name)) or_return
		require_non_null(wayland.surface, fmt.tprintf("%s.surface", name)) or_return
		window := host_window_create(
			raw_window_handle.Wayland_Window_Handle{surface = wayland.surface},
			raw_window_handle.Wayland_Display_Handle{display = wayland.display},
			allocator,
		)
		return Target_Surface{size = size, kind = .Wayland, surface = mln_engine.device_surface_window(window)}, nil
	case .ANDROID_WINDOW:
		name := "mln_android_window_target"
		size := validated_logical_size(data.android_window.logical_size, scale_factor, name) or_return
		require_non_null(data.android_window.window, fmt.tprintf("%s.window", name)) or_return
		when ODIN_PLATFORM_SUBTARGET == .Android {
			window := Window_Surface_Android(data.android_window.window)
			return Target_Surface{size = size, kind = .Android_Ndk, surface = window}, nil
		} else {
			_ = size
			return "this platform has no Android windows", nil
		}
	case .OHOS_WINDOW:
		name := "mln_ohos_window_target"
		_ = validated_logical_size(data.ohos_window.logical_size, scale_factor, name) or_return
		require_non_null(data.ohos_window.window, fmt.tprintf("%s.window", name)) or_return
		return "this platform has no OpenHarmony windows", nil
	case .WEB_CANVAS:
		name := "mln_web_canvas_target"
		size := validated_logical_size(data.web_canvas.logical_size, scale_factor, name) or_return
		return web_canvas(size, &data.web_canvas, name)
	case .VULKAN_SURFACE:
		name := "mln_vulkan_surface_target"
		size := validated_logical_size(data.vulkan_surface.logical_size, scale_factor, name) or_return
		if data.vulkan_surface.surface == 0 {
			return {}, error_invalid_argumentf("%s.surface must not be null", name)
		}
		return vulkan_surface(size, data.vulkan_surface.surface), nil
	case .OPEN_GL_SURFACE:
		name := "mln_open_gl_surface_target"
		size := validated_logical_size(data.open_gl_surface.logical_size, scale_factor, name) or_return
		require_non_null(data.open_gl_surface.surface, fmt.tprintf("%s.surface", name)) or_return
		return gl_surface(size, data.open_gl_surface.surface), nil
	case .METAL_BORROWED_TEXTURES:
		name := "mln_metal_borrowed_textures_target"
		size := validated_logical_size(data.metal_borrowed_textures.logical_size, scale_factor, name) or_return
		return read_metal_borrowed_ring(size, data.metal_borrowed_textures, name, allocator)
	case .VULKAN_BORROWED_TEXTURES:
		name := "mln_vulkan_borrowed_textures_target"
		_ = validated_logical_size(data.vulkan_borrowed_textures.logical_size, scale_factor, name) or_return
		return vulkan_ring(&data.vulkan_borrowed_textures, name, allocator)
	case .OPEN_GL_BORROWED_TEXTURES:
		name := "mln_open_gl_borrowed_textures_target"
		size := validated_logical_size(data.open_gl_borrowed_textures.logical_size, scale_factor, name) or_return
		return read_gl_borrowed_ring(size, data.open_gl_borrowed_textures, name, allocator)
	case .WEB_GL_BORROWED_TEXTURES:
		name := "mln_web_gl_borrowed_textures_target"
		size := validated_logical_size(data.web_gl_borrowed_textures.logical_size, scale_factor, name) or_return
		return read_webgl_borrowed_ring(size, data.web_gl_borrowed_textures, name)
	case .EXPORTED_RING:
		name := "mln_exported_ring_target"
		size := validated_logical_size(data.exported_ring.logical_size, scale_factor, name) or_return
		return exported_ring(size, &data.exported_ring, name, allocator)
	case .D3D12_BORROWED_TEXTURES:
		name := "mln_d3d12_borrowed_textures_target"
		size := validated_logical_size(data.d3d12_borrowed_textures.logical_size, scale_factor, name) or_return
		return read_d3d12_borrowed_ring(size, data.d3d12_borrowed_textures, name, allocator)
	case .D3D12_COMPOSITION:
		name := "mln_d3d12_composition_target"
		size := validated_logical_size(data.d3d12_composition.logical_size, scale_factor, name) or_return
		return read_d3d12_composition(size, data.d3d12_composition, name)
	}
	return {}, error_invalid_argument("mln_render_target.kind is invalid")
}

// The export kinds of a set of `mln_gpu_export_kind_flag` bits.
@(private, require_results)
export_kinds :: proc(flags: mln_gpu_export_kind_flags) -> mln_gfx.Export_Kinds {
	Flag_Kind :: struct {
		flag: mln_gpu_export_kind_flag,
		kind: mln_gfx.Export_Kind,
	}
	entries := [?]Flag_Kind {
		{.IO_SURFACE, .Io_Surface},
		{.DMA_BUF, .Dma_Buf},
		{.ANDROID_HARDWARE_BUFFER, .Android_Hardware_Buffer},
		{.DXGI_SHARED_HANDLE, .Dxgi_Shared_Handle},
		{.OPAQUE_FD, .Opaque_Fd},
	}
	kinds := mln_gfx.EXPORT_KINDS_NONE
	for entry in entries {
		if entry.flag in flags {
			kinds += {entry.kind}
		}
	}
	return kinds
}

// The `mln_gpu_export_kind_flag` bits of `kinds`.
@(private, require_results)
export_flags :: proc(kinds: mln_gfx.Export_Kinds) -> mln_gpu_export_kind_flags {
	flags: mln_gpu_export_kind_flags
	for kind in kinds {
		flags += {mln_gpu_export_kind_flag(u32(export_kind_value(kind)) - 1)}
	}
	return flags
}

// The `mln_gpu_export_kind` of `kind`.
@(private, require_results)
export_kind_value :: proc(kind: mln_gfx.Export_Kind) -> mln_gpu_export_kind {
	switch kind {
	case .Io_Surface:
		return .IO_SURFACE
	case .Dma_Buf:
		return .DMA_BUF
	case .Android_Hardware_Buffer:
		return .ANDROID_HARDWARE_BUFFER
	case .Dxgi_Shared_Handle:
		return .DXGI_SHARED_HANDLE
	case .Opaque_Fd:
		return .OPAQUE_FD
	}
	return {}
}

// A caller's exported ring. Returns memory from `allocator`; free it with
// `target_destroy`.
//
// `ring.dma_buf_formats` is null or points to `dma_buf_format_count`
// readable entries.
@(private = "file")
exported_ring :: proc(
	size: mln_style.Size,
	ring: ^mln_exported_ring_target,
	name: string,
	allocator := context.allocator,
) -> (
	value: Target,
	err: Error,
) {
	if ring.texture_count == 0 || ring.texture_count > MLN_TEXTURE_RING_MAX_DEPTH {
		return {}, error_invalid_argumentf("%s.texture_count must be from 1 to MLN_TEXTURE_RING_MAX_DEPTH", name)
	}
	kinds := export_kinds(ring.export_kinds)
	if ring.export_kinds == {} || export_flags(kinds) != ring.export_kinds {
		return {}, error_invalid_argumentf("%s.export_kinds must name known kinds of image", name)
	}
	formats: []mln_dma_buf_format
	if ring.dma_buf_format_count != 0 {
		if ring.dma_buf_formats == nil {
			return {}, error_invalid_argumentf("%s.dma_buf_formats must not be null", name)
		}
		formats = slice.from_ptr(ring.dma_buf_formats, int(ring.dma_buf_format_count))
	}
	if .DMA_BUF in ring.export_kinds && len(formats) == 0 {
		return {}, error_invalid_argumentf("%s needs dma_buf_formats to export dmabufs", name)
	}
	dma_buf_formats := make([dynamic]mln_gfx.Dma_Buf_Format, 0, len(formats), allocator)
	for format in formats {
		append(&dma_buf_formats, mln_gfx.Dma_Buf_Format{fourcc = format.fourcc, modifier = format.modifier})
	}
	exported := mln_gfx.Exported_Ring {
		depth                         = int(ring.texture_count),
		kinds                         = kinds,
		dma_buf_formats               = dma_buf_formats,
		android_hardware_buffer_usage = ring.android_hardware_buffer_usage,
	}
	return Target_Exported{size = size, ring = exported}, nil
}

// The target of the host's `EGLSurface`, in a build with OpenGL.
@(private = "file", require_results)
gl_surface :: proc(size: mln_style.Size, surface: rawptr) -> Target {
	when BACKEND_GL {
		return Target_Host_Surface{size = size, surface = mln_engine.device_surface_gl(mln_gl.Host_Surface(surface))}
	} else {
		return "OpenGL surfaces of the host's are not supported by this build"
	}
}

// The target of the host's `VkSurfaceKHR`, in a build with Vulkan.
@(private = "file", require_results)
vulkan_surface :: proc(size: mln_style.Size, surface: mln_vulkan_non_dispatchable_handle) -> Target {
	when BACKEND_VULKAN {
		return Target_Host_Surface {
			size = size,
			surface = mln_engine.device_surface_vulkan(mln_vulkan.Host_Surface(surface)),
		}
	} else {
		return "Vulkan targets are not supported by this build"
	}
}

// A `CAMetalLayer`'s target, on the platforms that have one.
@(private = "file", require_results)
metal_layer :: proc(size: mln_style.Size, layer: rawptr) -> Target {
	when BACKEND_METAL {
		return Target_Surface{size = size, kind = .Metal_Layer, surface = Window_Surface_Metal_Layer(layer)}
	} else {
		return "this build has no Metal layers"
	}
}

@(private = "file", require_results)
unsupported :: proc(message: string) -> Error {
	return error_make(.Unsupported, message)
}

// Leaves it nil.
@(private = "file")
maybe_target_device_destroy :: proc(self: ^Maybe(mln_engine.Target_Device)) {
	if device, ok := &self.?; ok {
		mln_engine.target_device_destroy(device)
	}
	self^ = nil
}

// Leaves it nil.
@(private = "file")
maybe_pending_completion_destroy :: proc(self: ^Maybe(Pending_Completion)) {
	if pending, ok := &self.?; ok {
		pending_completion_destroy(pending)
	}
	self^ = nil
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_attach_target :: proc(
	map_: mln_map,
	target: ^mln_render_target,
	device: mln_gpu_device,
	options: ^mln_render_attach_options,
	completion: ^mln_completion,
) -> Error {
	object := map_resolve(map_) or_return
	defer support.arc_release(object)
	checked := read_target(target, mln_runtime.map_scale_factor(&object.map_)) or_return
	defer target_destroy(&checked)
	target_device := gpu_device_resolve(device) or_return
	defer maybe_target_device_destroy(&target_device)
	request := render_session_attach_options(options) or_return
	defer attach_request_destroy(&request)
	pending := pending_completion_make(completion) or_return
	defer pending_completion_destroy(&pending)
	if _, exports := checked.(Target_Exported); request.keep_depth && !exports {
		return unsupported("only an exported ring keeps depth for the host")
	}
	map_target: mln_engine.Map_Target
	switch &variant in checked {
	case mln_style.Size:
		attach_request_require_core_worker(&request, "an offscreen target renders on a core worker") or_return
		map_target = mln_engine.Map_Target_Offscreen {
			size   = variant,
			device = target_device,
		}
	case Target_Surface:
		host_device, _ := &target_device.? // nil without one
		error_from_error(mln_engine.surface_type_check_device(variant.kind, host_device)) or_return
		// A layer is the host's to present to from its own thread,
		// and a window the library's.
		if variant.kind != .Metal_Layer {
			attach_request_require_core_worker(&request, "a window target renders on a core worker") or_return
		}
		window := variant.surface
		variant.surface = {}
		map_target = mln_engine.Map_Target_Surface {
			size    = variant.size,
			surface = window_surface_into_surface(window) or_return,
			device  = target_device,
		}
	case Target_Host_Surface:
		map_target = mln_engine.Map_Target_Surface {
			size    = variant.size,
			surface = variant.surface,
			device  = target_device,
		}
		variant.surface = {}
	case Target_Borrowed:
		textures_device, ok := target_device.?
		if !ok {
			return unsupported("a borrowed ring renders on the device of its textures")
		}
		pending_ring := variant.ring
		variant.ring = {}
		map_target = mln_engine.Map_Target_Borrowed {
			size                = variant.size,
			ring                = pending_ring_into_ring(pending_ring),
			device              = textures_device,
			producer_sync_kinds = request.producer_sync_kinds,
		}
	case Target_Exported:
		attach_request_require_core_worker(
			&request,
			"an exported ring renders on a library thread, which owns its images",
		) or_return
		ring := variant.ring
		variant.ring = {}
		ring.keep_depth = request.keep_depth
		map_target = mln_engine.Map_Target_Exported {
			size                = variant.size,
			ring                = ring,
			device              = target_device,
			producer_sync_kinds = request.producer_sync_kinds,
		}
	case Target_Composition:
		host_device, _ := &target_device.? // nil without one
		error_from_error(mln_engine.surface_type_check_device(.D3d12_Composition, host_device)) or_return
		surface := composition_surface(&variant) or_return
		defer mln_engine.device_surface_destroy(&surface) // empty once the target has it
		if variant.kind == .SWAP_CHAIN_PANEL {
			attach_request_require_caller_thread(
				&request,
				"a SwapChainPanel takes its swap chain on its UI thread, which drives the target",
			) or_return
		} else {
			attach_request_require_core_worker(
				&request,
				"a DirectComposition visual renders on a core worker",
			) or_return
		}
		map_target = mln_engine.Map_Target_Surface {
			size    = variant.size,
			surface = surface,
			device  = target_device,
		}
		surface = {}
	case string:
		return unsupported(variant)
	}
	// `map_target` owns the device from here on.
	target_device = nil
	accepted := pending
	pending = {}
	reply_ := command_reply(accepted)
	attached := request
	request = {}
	return attach(map_, object, map_target, attached, reply_)
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_set_target :: proc(map_: mln_map, target: ^mln_render_target, completion: ^mln_completion) -> Error {
	// A stale map has no scale factor to check the target's size with:
	// we check it once the map and target are found.
	checked := read_target(target, nil) or_return
	defer target_destroy(&checked)
	if _, ok := checked.(mln_style.Size); ok {
		return unsupported("an offscreen target replaces no window")
	}
	pending := pending_completion_optional(completion) or_return
	defer maybe_pending_completion_destroy(&pending)
	object := map_resolve(map_) or_return
	defer support.arc_release(object)
	error_from_error(mln_runtime.map_check_target_replacement(&object.map_, target_size(&checked))) or_return
	size: mln_style.Size
	surface: mln_engine.Device_Surface
	switch &variant in checked {
	case Target_Surface:
		error_from_error(mln_engine.surface_type_check_available(variant.kind)) or_return
		window := variant.surface
		variant.surface = {}
		size = variant.size
		surface = window_surface_into_surface(window) or_return
	case Target_Host_Surface:
		size = variant.size
		surface = variant.surface
		variant.surface = {}
	case Target_Borrowed:
		pending_ring := variant.ring
		variant.ring = {}
		ring := pending_ring_into_ring(pending_ring)
		reply_: mln_runtime.Reply(mln_runtime.Map_Set_Ring_Reply)
		if pending == nil {
			reply_ = discard_reply(mln_runtime.Map_Set_Ring_Reply)
		} else {
			accepted := pending
			pending = nil
			reply_ = reply(
				accepted,
				support.task_make(
					mln_runtime.map_clone(&object.map_),
					proc(map_: ^mln_runtime.Map, call: ^Reply_Call(mln_runtime.Map_Set_Ring_Reply)) {
						applied: ^mln_runtime.Applied
						if call.result_err == nil {
							applied = &call.result.applied
						}
						call.generations = generations(map_, applied)
						if call.result_err != nil {
							call.err = error_from_error(call.result_err)
							return
						}
						call.value = plain_completion_value(c_sync(call.result.release_sync))
					},
					mln_runtime.map_destroy,
				),
			)
		}
		return error_from_error(mln_runtime.map_set_ring(&object.map_, variant.size, ring, reply_))
	case Target_Exported:
		accepted := pending
		pending = nil
		return error_from_error(
			mln_runtime.map_set_exported(
				&object.map_,
				variant.size,
				&variant.ring,
				map_object_command_reply(object, accepted),
			),
		)
	case string:
		return unsupported(variant)
	case mln_style.Size:
		return unsupported("an offscreen target replaces no window")
	case Target_Composition:
		size = variant.size
		surface = composition_surface(&variant) or_return
	}
	accepted := pending
	pending = nil
	return error_from_error(
		mln_runtime.map_set_surface(&object.map_, size, surface, map_object_command_reply(object, accepted)),
	)
}

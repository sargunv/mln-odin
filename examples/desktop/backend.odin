package mln_examples_desktop

// The window's render target: Metal on macOS, Vulkan elsewhere, OpenGL ES on Linux
// and Direct3D 12 on Windows, picked with --backend and switched in the controls where there are
// several. Without --backend, the map renders on the device that the library picks
// (`mln_engine.target_device_make`). Each backend renders on a device of its own
// on the render thread so that the controls' overlay (overlay.odin) draws over
// each frame on that thread. On macOS the backend presents to the window's one
// CAMetalLayer (metal_layer_darwin.odin). Elsewhere each makes its own surface of
// the window, which takes one target's frames at a time: the target that goes
// gives it up before the next one takes it.
//
// OpenGL ES is Linux's only: EGL is no system library on Windows, and macOS has
// neither it nor OpenGL ES.

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:time"

@(require) import mln_d3d12 "mln:backends/d3d12" // feature: d3d12
@(require) import mln_mtl "mln:backends/metal" // feature: metal
@(require) import mln_vulkan "mln:backends/vulkan" // feature: vulkan
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

// A backend --backend names.
@(private)
Kind :: enum {
	Metal,
	Vulkan,
	Open_Gl,
	D3d12,
}

// The backend of a --backend value. The error text lives in temp memory.
@(private, require_results)
kind_parse :: proc(name: string) -> (kind: Kind, err: Maybe(string)) {
	when ODIN_OS == .Darwin {
		if name == "metal" {
			return .Metal, nil
		}
	} else {
		if name == "vulkan" {
			return .Vulkan, nil
		}
	}
	when ODIN_OS == .Linux {
		if name == "opengl" {
			return .Open_Gl, nil
		}
	}
	when ODIN_OS == .Windows {
		if name == "d3d12" {
			return .D3d12, nil
		}
	}
	return {}, fmt.tprintf("Unknown backend '%s' (available: %s)", name, KIND_NAMES)
}

// The names of `KIND_ALL`, and the backends this platform has.
when ODIN_OS == .Darwin {
	@(private)
	KIND_NAMES :: "metal"
	@(private)
	KIND_ALL :: [?]Kind{.Metal}
} else when ODIN_OS == .Linux {
	@(private)
	KIND_NAMES :: "vulkan, opengl"
	@(private)
	KIND_ALL :: [?]Kind{.Vulkan, .Open_Gl}
} else when ODIN_OS == .Windows {
	@(private)
	KIND_NAMES :: "vulkan, d3d12"
	@(private)
	KIND_ALL :: [?]Kind{.Vulkan, .D3d12}
} else {
	@(private)
	KIND_NAMES :: "vulkan"
	@(private)
	KIND_ALL :: [?]Kind{.Vulkan}
}

// The backend after this one in `KIND_ALL`, around to the first.
@(private, require_results)
kind_next :: proc(self: Kind) -> Kind {
	kinds := KIND_ALL
	index := slice.linear_search(kinds[:], self) or_else 0
	return kinds[(index + 1) % len(kinds)]
}

// The backend's name in the controls.
@(private, require_results)
kind_name :: proc(self: Kind) -> string {
	switch self {
	case .Metal:
		return "Metal"
	case .Vulkan:
		return "Vulkan"
	case .Open_Gl:
		return "OpenGL ES"
	case .D3d12:
		return "D3D12"
	}
	return ""
}

// The kind of a device of `backend`, if the app renders with it.
@(private = "file", require_results)
kind_of :: proc(backend: mln_gfx.Type) -> (kind: Kind, ok: bool) {
	for candidate in KIND_ALL {
		if kind_backend_type(candidate) == backend {
			return candidate, true
		}
	}
	return {}, false
}

@(private = "file", require_results)
kind_backend_type :: proc(self: Kind) -> mln_gfx.Type {
	switch self {
	case .Metal:
		return .Metal
	case .Vulkan:
		return .Vulkan
	case .Open_Gl:
		return .Open_GL
	case .D3d12:
		return .D3_D12
	}
	return {}
}

// The overlay that paints the controls' `paint` over each frame. Takes
// ownership of `paint`, a strong reference. Free the result with
// `mln_engine.surface_overlay_destroy`.
@(private = "file", require_results)
kind_overlay :: proc(self: Kind, paint: Shared_Paint, allocator := context.allocator) -> mln_engine.Surface_Overlay {
	switch self {
	case .Metal:
		return mln_engine.Surface_Overlay_Metal(metal_overlay(paint, allocator))
	case .Vulkan:
		when mln_engine.HAS_VULKAN {
			return mln_engine.Surface_Overlay_Vulkan(vulkan_overlay(paint, allocator))
		}
	case .Open_Gl:
		when mln_engine.HAS_GL_WINDOW {
			return mln_engine.Surface_Overlay_Gl(gl_overlay(paint, allocator))
		}
	case .D3d12:
		when mln_engine.HAS_D3D12 {
			return mln_engine.Surface_Overlay_D3d12(d3d12_overlay(paint, allocator))
		}
	}
	support.arc_release(paint)
	return {}
}

// The device that the library picks when the host names no backend, and
// its kind. Fails when the app has no overlay for its backend.
//
// The device is the caller's (`mln_engine.target_device_destroy`); the error's
// text lives in temp memory.
@(private, require_results)
default_device :: proc(
	allocator := context.allocator,
) -> (
	kind: Kind,
	device: mln_engine.Target_Device,
	err: mln_style.Error,
) {
	made := mln_engine.target_device_make(mln_engine.DEVICE_OPTIONS_DEFAULT, allocator) or_return
	backend := mln_engine.target_device_backend(&made)
	found, ok := kind_of(backend)
	if !ok {
		mln_engine.target_device_destroy(&made)
		err = mln_style.error_unsupportedf(
			"The library picked %s, which this app doesn't render with (available: %s)",
			mln_gfx.type_debug_names[backend],
			KIND_NAMES,
		)
		return
	}
	return found, made, nil
}

// Makes the window's surfaces: on macOS through the window's thread, which
// makes the window's Metal layer, and elsewhere from the window's handles.
//
// Free it with `window_surfaces_destroy`.
@(private)
Window_Surfaces :: struct {
	proxy:          Event_Loop_Proxy, // Owned.
	window:         ^Window, // Strong; nil on macOS, whose window is its thread's.
	// Whether the sessions present a frame per refresh of the display:
	// off in benchmark mode, which measures frame times.
	cap_frame_rate: bool,
}

@(private)
window_surfaces_destroy :: proc(self: ^Window_Surfaces) {
	event_loop_proxy_destroy(&self.proxy)
	if self.window != nil {
		support.arc_release(self.window)
	}
	self^ = {}
}

// A surface of the window that a session of `kind` on `device` presents to.
// Waits for the window's thread, so it runs on another. Free the surface with
// `mln_engine.device_surface_destroy`; the error's text lives in temp memory.
@(private = "file", require_results)
window_surfaces_surface :: proc(
	self: ^Window_Surfaces,
	kind: Kind,
	device: ^mln_engine.Target_Device,
) -> (
	surface: mln_engine.Device_Surface,
	err: mln_style.Error,
) {
	closed :: proc() -> mln_style.Error {
		return mln_style.error_cancelled("The window closed before it had a surface")
	}
	when ODIN_OS != .Darwin {
		if kind != .Metal {
			window := window_gfx_window(self.window)
			if window == nil {
				return {}, closed()
			}
			return mln_engine.device_surface_window(window), nil
		}
	}
	reply, layers := support.channel_make(Metal_Layer_Result, metal_layer_result_destroy, support.process_allocator())
	defer support.receiver_destroy(&layers)
	if !event_loop_proxy_send_event(&self.proxy, User_Event_Make_Layer(reply)) {
		return {}, closed()
	}
	result, received := support.receiver_recv(layers)
	if !received {
		return {}, closed()
	}
	defer metal_layer_result_destroy(&result)
	if message, failed := result.err.?; failed {
		return {}, mln_style.error_failed(message)
	}
	when ODIN_OS == .Darwin && mln_engine.HAS_METAL {
		layer := metal_layer_into_layer(result.value)
		result.value = {}
		return mln_engine.device_surface_metal_layer(mln_mtl.Layer{layer = layer}), nil
	} else {
		return {}, mln_style.error_unsupported("this build has no Metal backend")
	}
}

// Attaches a surface target of `kind` to `map_`, on `device` or a new device
// of the backend, presenting to the window at `size` logical pixels with the
// controls' `paint` over each frame.
//
// Takes ownership of `device` and of `paint`, a strong reference, on every
// path.
@(private)
attach_surface :: proc(
	map_: ^mln_engine.Map,
	kind: Kind,
	device: Maybe(mln_engine.Target_Device),
	surfaces: ^Window_Surfaces,
	size: mln_style.Size,
	paint: Shared_Paint,
) -> mln_style.Error {
	paint := paint
	defer support.arc_release(paint)
	target_device, given := device.?
	if !given {
		target_device = mln_engine.target_device_with_backend(
			kind_backend_type(kind),
			mln_engine.DEVICE_OPTIONS_DEFAULT,
		) or_return
	}
	surface, surface_err := window_surfaces_surface(surfaces, kind, &target_device)
	if surface_err != nil {
		mln_engine.target_device_destroy(&target_device)
		return surface_err
	}
	if !surfaces.cap_frame_rate {
		surface = mln_engine.device_surface_without_frame_rate_cap(surface)
	}
	mln_engine.map_set_overlay(map_, kind_overlay(kind, paint))
	paint = nil
	return mln_engine.map_set_target(
		map_,
		mln_engine.Map_Target_Surface{size = size, surface = surface, device = target_device},
	)
}

// The GPU and how the map renders on it, for the status line. OpenGL names
// its GPU only in a context, which the controls' overlay has. Returns memory
// from `allocator`.
@(private, require_results)
adapter_name :: proc(
	kind: Kind,
	device: ^mln_engine.Target_Device,
	paint: ^Paint,
	allocator := context.allocator,
) -> string {
	#partial switch &device in device {
	case mln_engine.Target_Device_Metal:
		when mln_engine.HAS_METAL {
			name := mln_mtl.device_name(&device, context.temp_allocator)
			return fmt.aprintf("%s (Metal)", name, allocator = allocator)
		}
	case mln_engine.Target_Device_Vulkan:
		when mln_engine.HAS_VULKAN {
			return fmt.aprintf("%s (Vulkan)", mln_vulkan.device_name(&device), allocator = allocator)
		}
	case mln_engine.Target_Device_D3d12:
		when mln_engine.HAS_D3D12 {
			return fmt.aprintf("%s (D3D12)", mln_d3d12.device_adapter_name(&device), allocator = allocator)
		}
	}
	if renderer, ok := paint.renderer.?; ok {
		return fmt.aprintf("%s (%s)", renderer, kind_name(kind), allocator = allocator)
	}
	return strings.clone(kind_name(kind), allocator)
}

// Renders `map_` at `size` logical pixels into an offscreen target on `device`
// once everything it shows has loaded or `timeout` passed, reads the frame's
// pixels, and detaches the offscreen target.
//
// Takes ownership of `device` on every path. The image is from `allocator`:
// free it with `mln_style.bitmap_image_destroy`.
@(private, require_results)
read_offscreen :: proc(
	map_: ^mln_engine.Map,
	device: mln_engine.Target_Device,
	size: mln_style.Size,
	timeout: time.Duration,
	allocator := context.allocator,
) -> (
	image: mln_style.Premultiplied_Image,
	err: mln_style.Error,
) {
	mln_engine.map_set_target(map_, mln_engine.Map_Target_Offscreen{size = size, device = device}) or_return
	defer mln_engine.map_clear_target(map_)
	deadline := time.tick_add(mln_style.clock_now(nil), timeout)
	// The first frame draws what the renderer has; subsequent iterations wait
	// for updates or label fades to settle.
	mode := mln_engine.Demand_Mode.Force
	for {
		mln_engine.map_process_events(map_)
		result := mln_engine.map_render(map_, mode) or_return
		defer mln_engine.frame_result_destroy(&result)
		if result.disposition == .Rendered {
			// Labels fade in after the frame that has everything loaded.
			if result.mode == .Full && !result.needs_repaint {
				break
			}
			mode = .If_Changed
		}
		if time.tick_diff(deadline, mln_style.clock_now(nil)) >= 0 {
			break
		}
		if !mln_engine.map_has_pending_update(map_) {
			time.sleep(time.Millisecond)
		}
	}
	return mln_engine.map_read_pixels(map_, allocator)
}

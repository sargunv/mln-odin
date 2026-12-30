package mln_examples_common

// Renders all 18 animated weather icons plus a seamlessly tileable ocean wave
// pattern into one shared GPU texture sheet. Metal, Vulkan, Direct3D 12 and OpenGL
// have a painter.

import "base:runtime"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import "mln:support"

@(private)
GPU_SIDE :: u32(128)
@(private)
COLS :: u32(5)
@(private)
ROWS :: u32(4)
@(private)
SHEET_WIDTH :: COLS * GPU_SIDE
@(private)
SHEET_HEIGHT :: ROWS * GPU_SIDE
@(private)
PATTERN_CELL :: int(18)

#assert(PATTERN_CELL < int(COLS * ROWS) && SHEET_WIDTH == COLS * GPU_SIDE && SHEET_HEIGHT == ROWS * GPU_SIDE)

// Free it with `gpu_painter_destroy`.
@(private)
Gpu_Painter :: struct {
	inner:     Backend_Painter, // Owned.
	allocator: runtime.Allocator, // That of `inner`'s box and of the images it makes.
}

@(private)
gpu_painter_destroy :: proc(self: ^Gpu_Painter) {
	backend_painter_destroy(&self.inner, self.allocator)
	self^ = {}
}

// The painter of the backend that a map uses, one variant for each backend. The
// ones that this build does not have are never made.
@(private = "file")
Backend_Painter :: union #no_nil {
	Backend_Painter_Metal, // Owned.
	Backend_Painter_Wgpu,
	Backend_Painter_Gl, // Owned.
	Backend_Painter_Vulkan, // Owned.
	Backend_Painter_D3d12, // Owned.
	// The only one of a build without backends.
	Backend_Painter_Disabled,
}

when HAS_METAL {
	@(private = "file")
	Backend_Painter_Metal :: ^Metal_Painter
} else {
	@(private = "file")
	Backend_Painter_Metal :: struct {} // placeholder: has_metal
}
@(private = "file")
Backend_Painter_Wgpu :: struct {} // placeholder: webgpu
when HAS_NATIVE_GL {
	@(private = "file")
	Backend_Painter_Gl :: ^Gl_Painter
} else {
	@(private = "file")
	Backend_Painter_Gl :: struct {} // placeholder: gl
}
when HAS_VULKAN {
	@(private = "file")
	Backend_Painter_Vulkan :: ^Vulkan_Painter
} else {
	@(private = "file")
	Backend_Painter_Vulkan :: struct {} // placeholder: vulkan
}
when HAS_D3D12 {
	@(private = "file")
	Backend_Painter_D3d12 :: ^D3d12_Painter
} else {
	@(private = "file")
	Backend_Painter_D3d12 :: struct {} // placeholder: d3d12
}
@(private = "file")
Backend_Painter_Disabled :: struct {}

// Frees the painter and its block, which came from `allocator`.
@(private = "file")
backend_painter_destroy :: proc(self: ^Backend_Painter, allocator := context.allocator) {
	switch painter in self {
	case Backend_Painter_Metal:
		when HAS_METAL {
			metal_painter_destroy(painter)
			free(painter, allocator)
		}
	case Backend_Painter_Vulkan:
		when HAS_VULKAN {
			vulkan_painter_destroy(painter)
			free(painter, allocator)
		}
	case Backend_Painter_D3d12:
		when HAS_D3D12 {
			d3d12_painter_destroy(painter)
			free(painter, allocator)
		}
	case Backend_Painter_Gl:
		when HAS_NATIVE_GL {
			gl_painter_destroy(painter)
			free(painter, allocator)
		}
	case Backend_Painter_Wgpu:
	case Backend_Painter_Disabled:
	}
	self^ = {}
}

// Creates a GPU sheet painter matching `map_`'s attached backend; `ok` is false
// when `map_` has no GPU target (such as a headless unit test).
//
// Returns memory from `allocator`, which must be thread-safe, as the renderer
// lets go of the painter's images on its own thread; free it with
// `gpu_painter_destroy`.
@(private, require_results)
gpu_painter_make :: proc(map_: ^mln_engine.Map, allocator := context.allocator) -> (painter: Gpu_Painter, ok: bool) {
	device := mln_engine.map_device(map_)
	if device == nil {
		return {}, false
	}
	#partial switch &dev in device {
	case mln_engine.Target_Device_Metal:
		when HAS_METAL {
			made := metal_painter_make(&dev, allocator) or_return
			return {inner = new_clone(made, allocator), allocator = allocator}, true
		}
	case mln_engine.Target_Device_Vulkan:
		when HAS_VULKAN {
			made := vulkan_painter_make(&dev, allocator) or_return
			return {inner = new_clone(made, allocator), allocator = allocator}, true
		}
	case mln_engine.Target_Device_D3d12:
		when HAS_D3D12 {
			made := d3d12_painter_make(&dev, allocator) or_return
			return {inner = new_clone(made, allocator), allocator = allocator}, true
		}
	case mln_engine.Target_Device_Gl:
		when HAS_NATIVE_GL {
			made := gl_painter_make(&dev, allocator) or_return
			return {inner = new_clone(made, allocator), allocator = allocator}, true
		}
	}
	return {}, false
}

@(private, require_results)
gpu_painter_matches :: proc(self: ^Gpu_Painter, map_: ^mln_engine.Map) -> bool {
	device := mln_engine.map_device(map_)
	if device == nil {
		return false
	}
	#partial switch painter in self.inner {
	case Backend_Painter_Metal:
		when HAS_METAL {
			if dev, ok := &device.(mln_engine.Target_Device_Metal); ok {
				return metal_painter_matches(painter, dev)
			}
		}
	case Backend_Painter_Vulkan:
		when HAS_VULKAN {
			if dev, ok := &device.(mln_engine.Target_Device_Vulkan); ok {
				return vulkan_painter_matches(painter, dev)
			}
		}
	case Backend_Painter_D3d12:
		when HAS_D3D12 {
			if dev, ok := &device.(mln_engine.Target_Device_D3d12); ok {
				return d3d12_painter_matches(painter, dev)
			}
		}
	case Backend_Painter_Gl:
		when HAS_NATIVE_GL {
			if dev, ok := &device.(mln_engine.Target_Device_Gl); ok {
				return gl_painter_matches(painter, dev)
			}
		}
	}
	return false
}

// The sheet rendered for `seconds`: a new strong reference, freed with
// `mln_gfx.gpu_image_destroy`.
@(private = "file")
gpu_painter_render_source :: proc(
	self: ^Gpu_Painter,
	map_: ^mln_engine.Map,
	seconds: f32,
) -> (
	image: ^mln_gfx.Gpu_Image,
	ok: bool,
) {
	switch painter in self.inner {
	case Backend_Painter_Metal:
		when HAS_METAL {
			return metal_painter_render(painter, seconds)
		}
	case Backend_Painter_Vulkan:
		when HAS_VULKAN {
			return vulkan_painter_render(painter, seconds)
		}
	case Backend_Painter_D3d12:
		when HAS_D3D12 {
			return d3d12_painter_render(painter, seconds)
		}
	case Backend_Painter_Gl:
		when HAS_NATIVE_GL {
			return gl_painter_render(painter, seconds, self.allocator)
		}
	case Backend_Painter_Wgpu:
	case Backend_Painter_Disabled:
	}
	return {}, false
}

// What `mln_engine.map_update_style_images` takes a list of.
@(private)
Gpu_Painter_Render_Frames_Result :: mln_engine.Map_Update_Style_Images_Frame

// Renders all cells of the sheet for `seconds` and returns one
// `mln_engine.Image_Frame` per icon ID plus the animated water pattern, all
// sharing the same `mln_gfx.Gpu_Image`.
//
// The list is from `allocator`, its frames the caller's; its IDs borrow `ids`
// and `pattern_id`.
@(private, require_results)
gpu_painter_render_frames :: proc(
	self: ^Gpu_Painter,
	map_: ^mln_engine.Map,
	ids: []string,
	pattern_id: string,
	seconds: f32,
	allocator := context.allocator,
) -> (
	frames: []Gpu_Painter_Render_Frames_Result,
	ok: bool,
) {
	source := gpu_painter_render_source(self, map_, seconds) or_return
	cell :: proc(i: int) -> mln_gfx.Texture_Region {
		return {x = (u32(i) % COLS) * GPU_SIDE, y = (u32(i) / COLS) * GPU_SIDE, size = {GPU_SIDE, GPU_SIDE}}
	}
	list := make([dynamic]Gpu_Painter_Render_Frames_Result, 0, len(ids) + 1, allocator)
	for id, i in ids {
		frame := mln_engine.Image_Frame_Texture {
			source = support.arc_clone(source),
			region = cell(i),
		}
		append(&list, Gpu_Painter_Render_Frames_Result{id, frame})
	}
	append(
		&list,
		Gpu_Painter_Render_Frames_Result {
			pattern_id,
			mln_engine.Image_Frame_Texture{source = source, region = cell(PATTERN_CELL)},
		},
	)
	return list[:], true
}

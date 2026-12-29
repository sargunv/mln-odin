#+build !linux, linux:android
#+build !js
package mln_backends_gl

import "base:runtime"
import mln_gfx "mln:gfx"

// The systems whose GL renders into no images that it shares: no source loads, so nothing
// here makes a memory.

@(private)
EXPORT_KIND :: mln_gfx.Export_Kind.Dma_Buf

@(private)
Memory_Source :: struct {}
@(private)
Export_Layout :: struct {}
@(private)
Exported_Memory :: struct {}

@(private)
memory_source_destroy :: proc(self: ^Memory_Source) {}

@(private)
export_layout_destroy :: proc(self: ^Export_Layout) {}

@(private)
exported_memory_destroy :: proc(self: ^Exported_Memory) {}

@(private)
@(require_results)
memory_source_load :: proc(images: ^Egl_Images) -> (source: Memory_Source, ok: bool) {
	return {}, false
}

@(private)
@(require_results)
memory_source_probe_layout :: proc(
	self: ^Memory_Source,
	images: ^Egl_Images,
	allocator: runtime.Allocator,
) -> (
	layout: Export_Layout,
	ok: bool,
) {
	return {}, false
}

@(private)
@(require_results)
memory_source_layout :: proc(
	self: ^Memory_Source,
	images: ^Egl_Images,
	ring: ^mln_gfx.Exported_Ring,
	allocator: runtime.Allocator,
) -> (
	layout: Export_Layout,
	ok: bool,
) {
	return {}, false
}

@(private)
@(require_results)
memory_source_allocate :: proc(
	self: ^Memory_Source,
	images: ^Egl_Images,
	size: mln_gfx.Size,
	layout: ^Export_Layout,
	allocator: runtime.Allocator,
) -> (
	memory: Exported_Memory,
	image: Egl_Image,
	err: mln_gfx.Error,
) {
	return {}, nil, mln_gfx.error_unsupported("this system's OpenGL shares no memory")
}

@(private)
@(require_results)
exported_memory_image :: proc(
	self: ^Exported_Memory,
	layout: ^Export_Layout,
	allocator: runtime.Allocator,
) -> mln_gfx.Exported_Image {
	return {}
}

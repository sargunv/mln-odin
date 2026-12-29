#+build !linux:android
package mln_backends_gl// lint: os-token (a browser has no EGL, whose images this makes)

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sys/linux"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:sys/platform"

// The dmabufs of an exported ring on Linux. GL renders into memory that it
// imports rather than exports: the ring allocates each buffer on the display's GPU through
// GBM, or, for a renderer on the CPU, which has no GPU to allocate on, in shared memory
// through the kernel's udmabuf, then imports it with
// `EGL_EXT_image_dma_buf_import_modifiers`.

// The kind of image that the ring shares.
@(private)
EXPORT_KIND :: mln_gfx.Export_Kind.Dma_Buf

// The fd, offset, pitch, and low and high halves of the modifier of each plane of an image,
// as `EGL_EXT_image_dma_buf_import(_modifiers)` names them.
@(private = "file", rodata)
plane_attributes := [mln_gfx.DMA_BUF_MAX_PLANES][5]i32 {
	{0x3272, 0x3273, 0x3274, 0x3443, 0x3444},
	{0x3275, 0x3276, 0x3277, 0x3445, 0x3446},
	{0x3278, 0x3279, 0x327A, 0x3447, 0x3448},
	{0x3440, 0x3441, 0x3442, 0x3449, 0x344A},
}
// `EGL_EXT_device_query` and `EGL_EXT_device_drm_render_node`.
@(private = "file")
EGL_DEVICE_EXT :: 0x322C
@(private = "file")
EGL_DRM_RENDER_NODE_FILE_EXT :: 0x3377

// The functions of libgbm, which is loaded at run time so that the library runs without it:
// a field is `gbm_<field>`.
@(private = "file")
Gbm :: struct {
	create_device:                          proc "c" (fd: c.int) -> rawptr,
	device_destroy:                         proc "c" (device: rawptr),
	device_get_format_modifier_plane_count: proc "c" (device: rawptr, format: u32, modifier: u64) -> c.int,
	bo_create_with_modifiers:               proc "c" (
		device: rawptr,
		width, height, format: u32,
		modifiers: [^]u64,
		count: c.uint,
	) -> rawptr,
	bo_get_plane_count:                     proc "c" (buffer: rawptr) -> c.int,
	bo_get_fd_for_plane:                    proc "c" (buffer: rawptr, plane: c.int) -> c.int,
	bo_get_modifier:                        proc "c" (buffer: rawptr) -> u64,
	bo_get_offset:                          proc "c" (buffer: rawptr, plane: c.int) -> u32,
	bo_get_stride_for_plane:                proc "c" (buffer: rawptr, plane: c.int) -> u32,
	bo_destroy:                             proc "c" (buffer: rawptr),
}

// GBM on the display's GPU, through its render node.
@(private = "file")
Gbm_Allocator :: struct {
	library: platform.Library, // Owned.
	gbm:     Gbm,
	node:    platform.FD, // Owned.
	device:  rawptr, // Owned.
}

// What allocates a display's dmabufs.
@(private)
Memory_Source :: union #no_nil {
	Gbm_Allocator,
	// Linear buffers in shared memory, for a renderer on the CPU: `/dev/udmabuf`. Owned.
	Udmabuf_Device,
}

@(private)
Udmabuf_Device :: distinct platform.FD

@(private)
memory_source_destroy :: proc(self: ^Memory_Source) {
	switch &source in self {
	case Gbm_Allocator:
		source.gbm.device_destroy(source.device)
		platform.fd_close(source.node)
		platform.library_close(source.library)
	case Udmabuf_Device:
		platform.fd_close(platform.FD(source))
	}
	self^ = {}
}

// A dmabuf that an allocator made.
@(private)
Exported_Memory :: struct {
	modifier: u64,
	// Planes of one file share a `mln_gfx.Shared_Fd`.
	planes:   [dynamic]mln_gfx.Export_Dma_Buf_Plane, // Owned.
}

@(private)
exported_memory_destroy :: proc(self: ^Exported_Memory) {
	support.destroy_list(&self.planes, mln_gfx.export_dma_buf_plane_destroy)
	self^ = {}
}

// The dmabuf, as the host imports it. Returns memory from `allocator`; free with
// `mln_gfx.exported_image_destroy`.
@(private)
@(require_results)
exported_memory_image :: proc(
	self: ^Exported_Memory,
	layout: ^Export_Layout,
	allocator: runtime.Allocator,
) -> mln_gfx.Exported_Image {
	planes := make([dynamic]mln_gfx.Export_Dma_Buf_Plane, 0, len(self.planes), allocator)
	for &plane in self.planes {
		append(&planes, mln_gfx.export_dma_buf_plane_clone(&plane))
	}
	return mln_gfx.Exported_Image_Dma_Buf{fourcc = layout.fourcc, modifier = self.modifier, planes = planes}
}

// The fourcc and the modifiers that a ring's dmabufs have.
@(private)
Export_Layout :: mln_gfx.Dma_Buf_Choice

@(private)
export_layout_destroy :: proc(self: ^Export_Layout) {
	mln_gfx.dma_buf_choice_destroy(self)
}

// What allocates the dmabufs of `images`'s display; not `ok` where the display imports none
// with a modifier or the system allocates none. Free it with `memory_source_destroy`.
@(private)
@(require_results)
memory_source_load :: proc(images: ^Egl_Images) -> (source: Memory_Source, ok: bool) {
	if images.query_modifiers == nil {
		return {}, false
	}
	if node := render_node(images); node != nil {
		return gbm_allocator_make(node)
	}
	return udmabuf_device_open()
}

// The DRM render node of the display's GPU, or nil for a display without one, such as a
// renderer's on the CPU. Borrowed: valid while the display is.
@(private = "file")
render_node :: proc(images: ^Egl_Images) -> cstring {
	Query_Display :: proc "c" (display: Egl_Display, attribute: i32, value: ^int) -> b32
	Query_Device :: proc "c" (device: rawptr, name: i32) -> cstring
	query_display := Query_Display(images.egl.GetProcAddress("eglQueryDisplayAttribEXT"))
	query_device := Query_Device(images.egl.GetProcAddress("eglQueryDeviceStringEXT"))
	device: int
	if query_display == nil ||
	   query_device == nil ||
	   !query_display(images.display, EGL_DEVICE_EXT, &device) ||
	   device == 0 {
		return nil
	}
	return query_device(rawptr(uintptr(device)), EGL_DRM_RENDER_NODE_FILE_EXT)
}

@(private = "file")
gbm_allocator_make :: proc(node: cstring) -> (source: Memory_Source, ok: bool) {
	self: Gbm_Allocator
	self.library, _ = platform.library_open("libgbm.so.1")
	if self.library == nil {
		return {}, false
	}
	defer if !ok {
		platform.library_close(self.library)
	}
	if problem := platform.library_table(self.library, &self.gbm, "gbm_"); problem != "" {
		return {}, false
	}
	descriptor, open_err := linux.open(node, {.RDWR, .CLOEXEC})
	if open_err != nil {
		return {}, false
	}
	self.node = platform.FD(descriptor)
	self.device = self.gbm.create_device(c.int(self.node))
	if self.device == nil {
		platform.fd_close(self.node)
		return {}, false
	}
	return self, true
}

// Whether the allocator makes and shares a buffer of `format`, in every plane that its
// modifier gives it.
@(private = "file")
memory_source_allocates :: proc(self: ^Memory_Source, format: ^mln_gfx.Dma_Buf_Format) -> bool {
	switch &source in self {
	case Gbm_Allocator:
		planes := source.gbm.device_get_format_modifier_plane_count(source.device, format.fourcc, format.modifier)
		return planes >= 1 && planes <= mln_gfx.DMA_BUF_MAX_PLANES
	case Udmabuf_Device:
		return format.modifier == mln_gfx.DRM_FORMAT_MOD_LINEAR
	}
	return false
}

// Of the host's `formats`, those that the display imports and the allocator makes. Returns
// memory from `allocator`; free with `export_layout_destroy`.
@(private = "file")
memory_source_choice :: proc(
	self: ^Memory_Source,
	images: ^Egl_Images,
	formats: []mln_gfx.Dma_Buf_Format,
	allocator: runtime.Allocator,
) -> (
	layout: Export_Layout,
	ok: bool,
) {
	Display :: struct {
		source: ^Memory_Source,
		images: ^Egl_Images,
	}
	return mln_gfx.choose_dma_buf_format(formats, proc(format: ^mln_gfx.Dma_Buf_Format, display: Display) -> bool {
			return(
				memory_source_allocates(display.source, format) &&
				slice.contains(egl_images_modifiers(display.images, format.fourcc), format.modifier) \
			)
		}, Display{self, images}, allocator)
}

// A layout to probe the display with: the modifiers of ABGR8888 that the display imports and
// the allocator makes. Returns memory from `allocator`; free with `export_layout_destroy`.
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
	formats := make([dynamic]mln_gfx.Dma_Buf_Format, context.temp_allocator)
	for modifier in egl_images_modifiers(images, mln_gfx.DRM_FORMAT_ABGR8888) {
		append(&formats, mln_gfx.Dma_Buf_Format{mln_gfx.DRM_FORMAT_ABGR8888, modifier})
	}
	return memory_source_choice(self, images, formats[:], allocator)
}

// The layout of `ring`'s dmabufs: of the host's formats, those that the display imports and
// the allocator makes. Returns memory from `allocator`; free with `export_layout_destroy`.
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
	return memory_source_choice(self, images, ring.dma_buf_formats[:], allocator)
}

// A dmabuf of `size` pixels in `layout`, and an `EGLImage` over every plane of it. Returns
// memory from `allocator`; free the dmabuf with `exported_memory_destroy` and the image with
// `egl_images_destroy`.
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
	switch &source in self {
	case Gbm_Allocator:
		memory = gbm_allocate(&source, size, layout, allocator) or_return
	case Udmabuf_Device:
		memory = udmabuf_allocate(source, size, allocator) or_return
	}
	attributes := make([dynamic]i32, context.temp_allocator)
	append(&attributes, EGL_WIDTH, i32(size.width), EGL_HEIGHT, i32(size.height))
	append(&attributes, EGL_LINUX_DRM_FOURCC, i32(layout.fourcc))
	for plane, i in memory.planes {
		names := plane_attributes[i]
		append(&attributes, names[0], i32(plane.fd.raw), names[1], i32(plane.offset), names[2], i32(plane.stride))
		append(
			&attributes,
			names[3],
			i32(u32(memory.modifier & 0xffff_ffff)),
			names[4],
			i32(u32(memory.modifier >> 32)),
		)
	}
	append(&attributes, EGL_NONE)
	image = egl_images_create(images, EGL_LINUX_DMA_BUF, nil, attributes[:])
	if image == nil {
		error := images.egl.GetError()
		exported_memory_destroy(&memory)
		return {}, nil, mln_gfx.error_failedf("EGL can't make an image of the dmabuf: %s", egl_error_text(error))
	}
	return memory, image, nil
}

// The descriptors keep the memory once the buffer object goes.
@(private = "file")
gbm_allocate :: proc(
	self: ^Gbm_Allocator,
	size: mln_gfx.Size,
	layout: ^Export_Layout,
	allocator: runtime.Allocator,
) -> (
	memory: Exported_Memory,
	err: mln_gfx.Error,
) {
	gbm := &self.gbm
	buffer := gbm.bo_create_with_modifiers(
		self.device,
		size.width,
		size.height,
		layout.fourcc,
		raw_data(layout.modifiers),
		c.uint(len(layout.modifiers)),
	)
	if buffer == nil {
		return {}, mln_gfx.error_failed("GBM can't allocate the dmabuf")
	}
	defer gbm.bo_destroy(buffer)
	memory.modifier = gbm.bo_get_modifier(buffer)
	if !slice.contains(layout.modifiers[:], memory.modifier) {
		return {}, mln_gfx.error_failedf("GBM chose the modifier %#x, which the host doesn't import", memory.modifier)
	}
	count := gbm.bo_get_plane_count(buffer)
	if count < 1 || count > mln_gfx.DMA_BUF_MAX_PLANES {
		return {}, mln_gfx.error_failed("GBM made a dmabuf of too many planes")
	}
	memory.planes = make([dynamic]mln_gfx.Export_Dma_Buf_Plane, 0, int(count), allocator)
	for index in 0 ..< count {
		fd := platform.FD(gbm.bo_get_fd_for_plane(buffer, index))
		if fd < 0 {
			exported_memory_destroy(&memory)
			return {}, mln_gfx.error_failed("GBM can't export the dmabuf")
		}
		plane := mln_gfx.Export_Dma_Buf_Plane {
			offset = gbm.bo_get_offset(buffer, index),
			stride = gbm.bo_get_stride_for_plane(buffer, index),
		}
		// GBM exports each plane as a descriptor of its own, even of one dmabuf: such planes
		// share the first.
		for &earlier in memory.planes {
			if same_file(earlier.fd.raw, fd) {
				plane.fd = support.arc_clone(earlier.fd)
				platform.fd_close(fd)
				break
			}
		}
		if plane.fd == nil {
			plane.fd = mln_gfx.shared_fd_create(fd, support.process_allocator())
		}
		append(&memory.planes, plane)
	}
	return memory, nil
}

@(private = "file")
same_file :: proc(a, b: platform.FD) -> bool {
	first, first_err := platform.fd_identity(a)
	second, second_err := platform.fd_identity(b)
	return first_err == platform.NO_ERROR && second_err == platform.NO_ERROR && first == second
}

@(private)
udmabuf_device_open :: proc() -> (source: Memory_Source, ok: bool) {
	device, err := linux.open("/dev/udmabuf", {.RDWR, .CLOEXEC})
	return Udmabuf_Device(device), err == nil
}

// A linear buffer of `size` pixels in a sealed memfd that udmabuf shares as a dmabuf, with
// rows of a multiple of 256 bytes, which GPUs that import linear buffers take. Returns
// memory from `allocator`; free with `exported_memory_destroy`.
@(private)
@(require_results)
udmabuf_allocate :: proc(
	device: Udmabuf_Device,
	size: mln_gfx.Size,
	allocator: runtime.Allocator,
) -> (
	memory: Exported_Memory,
	err: mln_gfx.Error,
) {
	// `struct udmabuf_create`.
	Create :: struct {
		memfd:  u32,
		flags:  u32,
		offset: u64,
		size:   u64,
	}
	// `_IOW('u', 0x42, struct udmabuf_create)`.
	UDMABUF_CREATE :: 0x4018_7542
	UDMABUF_FLAGS_CLOEXEC :: 1
	ROW :: 256
	// A multiple of every page size of Linux's: a dmabuf is of whole pages.
	PAGE :: 65536
	stride := (size.width * 4 + ROW - 1) / ROW * ROW
	bytes := (u64(stride) * u64(size.height) + PAGE - 1) / PAGE * PAGE
	memfd, memfd_err := linux.memfd_create("mln-dma-buf", {.ALLOW_SEALING, .CLOEXEC})
	if memfd_err != nil {
		return {}, mln_gfx.error_failedf("allocating the dmabuf's memory failed: %v", memfd_err)
	}
	defer linux.close(memfd)
	// udmabuf takes memory that can't shrink.
	sized := linux.ftruncate(memfd, i64(bytes))
	if sized == nil {
		sized = linux.fcntl(memfd, linux.F_ADD_SEALS, linux.Seal{.SHRINK})
	}
	if sized != nil {
		return {}, mln_gfx.error_failedf("sizing the dmabuf's memory failed: %v", sized)
	}
	create := Create {
		memfd = u32(memfd),
		flags = UDMABUF_FLAGS_CLOEXEC,
		size  = bytes,
	}
	// The kernel returns the descriptor, or the negated error.
	result := int(linux.ioctl(linux.Fd(device), UDMABUF_CREATE, uintptr(&create)))
	if result < 0 {
		return {}, mln_gfx.error_failedf("udmabuf can't share the dmabuf's memory: %v", linux.Errno(-result))
	}
	memory = {
		modifier = mln_gfx.DRM_FORMAT_MOD_LINEAR,
		planes   = make([dynamic]mln_gfx.Export_Dma_Buf_Plane, 0, 1, allocator),
	}
	fd := mln_gfx.shared_fd_create(platform.FD(result), support.process_allocator())
	append(&memory.planes, mln_gfx.Export_Dma_Buf_Plane{fd = fd, stride = stride})
	return memory, nil
}

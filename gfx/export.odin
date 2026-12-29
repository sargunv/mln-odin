package mln_gfx

import "base:runtime"
import "core:slice"
import "mln:support"

// Rings of images that a target allocates and shares with the host: the
// ways a texture's memory crosses to another API or process, how a ring
// picks one of those that the host imports, and what each frame hands over.

// A way to share a texture's memory with another API or process.
// derive(Debug)
Export_Kind :: enum u8 {
	// An `IOSurfaceRef`.
	Io_Surface,
	// A Linux dmabuf: file descriptors with a DRM format and modifier.
	Dma_Buf,
	// An `AHardwareBuffer*`.
	Android_Hardware_Buffer,
	// A DXGI shared texture's NT handle.
	Dxgi_Shared_Handle,
	// The memory of a Vulkan image, as an opaque file descriptor that only
	// APIs of the same driver import.
	Opaque_Fd,
}

// Every kind, in the order a ring prefers them: each platform's own
// interchange first, and last the opaque file descriptor, which crosses
// only between the APIs of one driver.
EXPORT_KIND_BY_PREFERENCE :: [5]Export_Kind {
	.Io_Surface,
	.Android_Hardware_Buffer,
	.Dxgi_Shared_Handle,
	.Dma_Buf,
	.Opaque_Fd,
}

// How a ring that a device allocates shares its images: the way their
// memory crosses to the host, and the sync of their frames.
Export_Plan :: struct {
	kind: Export_Kind,
	sync: Sync_Plan,
}

Export_Kinds :: bit_set[Export_Kind;u8]

EXPORT_KINDS_NONE :: Export_Kinds{}

// `DRM_FORMAT_ABGR8888`: red in the lowest byte, as Vulkan's
// `R8G8B8A8_UNORM` lays it out. The fourcc `AB24`.
DRM_FORMAT_ABGR8888 :: u32(0x34324241)
// `DRM_FORMAT_ARGB8888`: blue in the lowest byte, as Vulkan's
// `B8G8R8A8_UNORM` lays it out. The fourcc `AR24`.
DRM_FORMAT_ARGB8888 :: u32(0x34325241)
// `DRM_FORMAT_MOD_LINEAR`.
DRM_FORMAT_MOD_LINEAR :: u64(0)
// The most planes that a dmabuf has.
DMA_BUF_MAX_PLANES :: 4

// A DRM format and modifier that the host imports.
Dma_Buf_Format :: struct {
	fourcc:   u32,
	modifier: u64,
}

// The fourcc that a ring renders, with the modifiers of it that both the
// host and the device take, most preferred first.
Dma_Buf_Choice :: struct {
	fourcc:    u32,
	modifiers: [dynamic]u64, // Owned.
}

dma_buf_choice_destroy :: proc(choice: ^Dma_Buf_Choice) {
	delete(choice.modifiers)
	choice^ = {}
}

dma_buf_choice_equal :: proc(a, b: ^Dma_Buf_Choice) -> bool {
	return a.fourcc == b.fourcc && slice.equal(a.modifiers[:], b.modifiers[:])
}

// The first of the host's fourccs, in its order, that the renderers draw
// (ABGR8888 or ARGB8888) and for which `supported` takes one of the host's
// modifiers, with each such modifier. Not `ok` when no fourcc has one.
//
// Returns memory from `allocator`; free with `dma_buf_choice_destroy`.
choose_dma_buf_format :: proc(
	formats: []Dma_Buf_Format,
	supported: proc(format: ^Dma_Buf_Format, data: $D) -> bool,
	data: D,
	allocator := context.allocator,
) -> (
	choice: Dma_Buf_Choice,
	ok: bool,
) {
	for &candidate in formats {
		if candidate.fourcc != DRM_FORMAT_ABGR8888 && candidate.fourcc != DRM_FORMAT_ARGB8888 {
			continue
		}
		modifiers := make([dynamic]u64, allocator)
		for &format in formats {
			if format.fourcc == candidate.fourcc && supported(&format, data) {
				append(&modifiers, format.modifier)
			}
		}
		if len(modifiers) != 0 {
			return Dma_Buf_Choice{fourcc = candidate.fourcc, modifiers = modifiers}, true
		}
		delete(modifiers)
	}
	return {}, false
}

// A ring of images that the target allocates, as the host asks for it:
// `depth` images, shared in a kind of `kinds`.
Exported_Ring :: struct {
	depth:                         int,
	// The kinds that the host imports.
	kinds:                         Export_Kinds,
	// The dmabuf formats and modifiers that the host imports, most
	// preferred first.
	dma_buf_formats:               [dynamic]Dma_Buf_Format, // Owned.
	// More `AHARDWAREBUFFER_USAGE_*` bits that the host's reads need.
	android_hardware_buffer_usage: u64,
	// Whether each frame keeps its depth and stencil for the host, in a
	// texture of the target's own beside each image.
	keep_depth:                    bool,
}

exported_ring_destroy :: proc(ring: ^Exported_Ring) {
	delete(ring.dma_buf_formats)
	ring^ = {}
}

// Where one plane of a dmabuf keeps its data.
//
// `fd` is a `Shared_Fd` that stays open while the target or any clone of
// this plane is alive; borrow `fd.raw` (or
// `acquired_frame_dma_buf_plane_fd`) and duplicate it when an importing API
// takes ownership. Do not close it. `Exported_Image` says how long it lives
// and when a slot's descriptor changes.
Export_Dma_Buf_Plane :: struct {
	// The dmabuf's file descriptor.
	fd:     ^Shared_Fd, // Owned.
	offset: u32,
	stride: u32,
}

// Shares the descriptor. Destroy the result with
// `export_dma_buf_plane_destroy`.
export_dma_buf_plane_clone :: proc(plane: ^Export_Dma_Buf_Plane) -> Export_Dma_Buf_Plane {
	return Export_Dma_Buf_Plane{fd = support.arc_clone(plane.fd), offset = plane.offset, stride = plane.stride}
}

export_dma_buf_plane_destroy :: proc(plane: ^Export_Dma_Buf_Plane) {
	support.arc_release(plane.fd)
	plane^ = {}
}

export_dma_buf_plane_equal :: proc(a, b: ^Export_Dma_Buf_Plane) -> bool {
	return shared_fd_equal(a.fd, b.fd) && a.offset == b.offset && a.stride == b.stride
}

// The shared memory of a frame's image.
//
// The target owns every underlying OS object (`IOSurfaceRef`,
// `AHardwareBuffer*`, Unix fd, or Windows NT `HANDLE`); do not close or
// release raw values read from this union.
//
// **Lifetime:** A `Shared_Fd` keeps the underlying OS descriptor open until
// the target and every frame or clone have released it, so its `raw` remains
// open even across target teardown; duplicate it when an importing API takes
// ownership. GPU-side access to the frame's contents and raw native
// pointers (`IOSurfaceRef`, `AHardwareBuffer*`) follow the acquired-frame
// contract: valid until the frame is released or discarded, or until the
// target is cleared, replaced, abandoned, or destroyed. Resizing an exported
// ring retires in-flight slots so held frames keep their previous
// generation's objects until released or discarded.
//
// **Slot reuse:** Within one ring generation (between resizes,
// `release_target`/`restore_exported`, or target replacement), a given slot
// keeps the same backing image and fd/handle across frames, so hosts may
// cache imports per `(frame.result().generation, frame.slot())` within a
// map. `frame.result().generation` advances on every reallocation,
// including a same-size `restore_exported` or target replacement, where the
// OS may recycle closed fd numbers or handles.
Exported_Image :: union #no_nil {
	// An `IOSurfaceRef`, of the pixel format `'BGRA'`.
	Exported_Image_Io_Surface,
	// A dmabuf of `fourcc` with `modifier`, and its planes in order.
	Exported_Image_Dma_Buf,
	// An `AHardwareBuffer*` of the format
	// `AHARDWAREBUFFER_FORMAT_R8G8B8A8_UNORM`.
	Exported_Image_Android_Hardware_Buffer,
	// A Vulkan image's memory: `allocation_size` bytes, the image's own
	// when `dedicated`, holding an image of the `VkFormat` `format` with
	// optimal tiling.
	Exported_Image_Opaque_Fd,
	// A D3D11 or D3D12 texture's NT `HANDLE`, of the `DXGI_FORMAT` `format`.
	Exported_Image_Dxgi_Shared_Texture,
}

Exported_Image_Io_Surface :: struct {
	surface: u64,
}

Exported_Image_Dma_Buf :: struct {
	fourcc:   u32,
	modifier: u64,
	planes:   [dynamic]Export_Dma_Buf_Plane, // Owned.
}

Exported_Image_Android_Hardware_Buffer :: struct {
	buffer: u64,
}

Exported_Image_Opaque_Fd :: struct {
	fd:              ^Shared_Fd, // Owned.
	allocation_size: u64,
	dedicated:       bool,
	format:          u32,
}

Exported_Image_Dxgi_Shared_Texture :: struct {
	handle: Shared_Handle,
	format: u32,
}

// Shares the descriptors. Returns memory from `allocator`; free with
// `exported_image_destroy`.
exported_image_clone :: proc(image: ^Exported_Image, allocator := context.allocator) -> Exported_Image {
	switch &image in image {
	case Exported_Image_Io_Surface:
		return image
	case Exported_Image_Dma_Buf:
		planes := make([dynamic]Export_Dma_Buf_Plane, 0, len(image.planes), allocator)
		for &plane in image.planes {
			append(&planes, export_dma_buf_plane_clone(&plane))
		}
		return Exported_Image_Dma_Buf{fourcc = image.fourcc, modifier = image.modifier, planes = planes}
	case Exported_Image_Android_Hardware_Buffer:
		return image
	case Exported_Image_Opaque_Fd:
		return Exported_Image_Opaque_Fd {
			fd = support.arc_clone(image.fd),
			allocation_size = image.allocation_size,
			dedicated = image.dedicated,
			format = image.format,
		}
	case Exported_Image_Dxgi_Shared_Texture:
		return image
	}
	return {}
}

exported_image_destroy :: proc(image: ^Exported_Image) {
	switch &variant in image {
	case Exported_Image_Io_Surface:
	case Exported_Image_Dma_Buf:
		support.destroy_list(&variant.planes, export_dma_buf_plane_destroy)
	case Exported_Image_Android_Hardware_Buffer:
	case Exported_Image_Opaque_Fd:
		support.arc_release(variant.fd)
	case Exported_Image_Dxgi_Shared_Texture:
	}
	image^ = {}
}

exported_image_equal :: proc(a, b: ^Exported_Image) -> bool {
	switch &x in a {
	case Exported_Image_Io_Surface:
		y, ok := b.(Exported_Image_Io_Surface)
		return ok && x.surface == y.surface
	case Exported_Image_Dma_Buf:
		y, ok := &b.(Exported_Image_Dma_Buf)
		if !ok || x.fourcc != y.fourcc || x.modifier != y.modifier || len(x.planes) != len(y.planes) {
			return false
		}
		for &plane, i in x.planes {
			if !export_dma_buf_plane_equal(&plane, &y.planes[i]) {
				return false
			}
		}
		return true
	case Exported_Image_Android_Hardware_Buffer:
		y, ok := b.(Exported_Image_Android_Hardware_Buffer)
		return ok && x.buffer == y.buffer
	case Exported_Image_Opaque_Fd:
		y, ok := &b.(Exported_Image_Opaque_Fd)
		return(
			ok &&
			shared_fd_equal(x.fd, y.fd) &&
			x.allocation_size == y.allocation_size &&
			x.dedicated == y.dedicated &&
			x.format == y.format \
		)
	case Exported_Image_Dxgi_Shared_Texture:
		y, ok := &b.(Exported_Image_Dxgi_Shared_Texture)
		return ok && x.handle == y.handle && x.format == y.format
	}
	return false
}

// A format of depth and stencil textures.
Depth_Stencil_Format :: enum u8 {
	// 24-bit normalized depth and 8-bit stencil.
	Depth24_Stencil8,
	// 32-bit float depth and 8-bit stencil.
	Depth32_Float_Stencil8,
}

// Every format, the one that a target prefers first.
DEPTH_STENCIL_FORMAT_BY_PREFERENCE :: [2]Depth_Stencil_Format{.Depth24_Stencil8, .Depth32_Float_Stencil8}

Depth_Stencil_Formats :: bit_set[Depth_Stencil_Format;u8]

DEPTH_STENCIL_FORMATS_NONE :: Depth_Stencil_Formats{}

// A texture as the API of the device that drew into it names it.
Native_Texture :: union #no_nil {
	// A `VkImage` and a `VkImageView` of it, in a `VkFormat`, left in a
	// `VkImageLayout`.
	Native_Texture_Vulkan,
	// An `id<MTLTexture>`, in an `MTLPixelFormat`.
	Native_Texture_Metal,
	// An OpenGL texture name, of a texture target, with an internal format,
	// or zero where the target doesn't know it.
	Native_Texture_Open_Gl,
	// A WebGPU texture, which the host gave.
	Native_Texture_Web_Gpu,
	// An `ID3D12Resource*`, in a `DXGI_FORMAT`, left in a
	// `D3D12_RESOURCE_STATES`.
	Native_Texture_D3d12,
}

Native_Texture_Vulkan :: struct {
	image:  u64,
	view:   u64,
	format: i32,
	layout: i32,
}

Native_Texture_Metal :: struct {
	texture:      u64,
	pixel_format: u64,
}

Native_Texture_Open_Gl :: struct {
	texture:         u32,
	target:          u32,
	internal_format: u32,
}

Native_Texture_Web_Gpu :: struct {}

Native_Texture_D3d12 :: struct {
	resource: u64,
	format:   u32,
	state:    u32,
}

// An exported ring's frame: the shared memory of its image, and its
// textures on the device that drew it. The objects it names stay the
// target's until the host gives the frame back.
Exported_Frame :: struct {
	size:    Size,
	image:   Exported_Image, // Owned.
	// The image, on the device, when it can be read directly on the
	// device's API while acquired.
	texture: Maybe(Native_Texture),
	// The frame's depth and stencil, when the ring keeps them.
	depth:   Maybe(Frame_Depth), // Owned.
}

exported_frame_destroy :: proc(frame: ^Exported_Frame) {
	exported_image_destroy(&frame.image)
	if depth, ok := &frame.depth.?; ok {
		frame_depth_destroy(depth)
	}
	frame^ = {}
}

// The texture that holds a frame's depth and stencil.
Frame_Depth :: struct {
	// The texture, on the device.
	texture: Native_Texture,
	// Its memory, as an opaque file descriptor, when the ring shares its
	// images so.
	export:  Maybe(Exported_Image), // Owned.
}

// Shares the memory of `export`. Returns memory from `allocator`; free with
// `frame_depth_destroy`.
frame_depth_clone :: proc(depth: ^Frame_Depth, allocator := context.allocator) -> Frame_Depth {
	export: Maybe(Exported_Image)
	if image, ok := &depth.export.?; ok {
		export = exported_image_clone(image, allocator)
	}
	return Frame_Depth{texture = depth.texture, export = export}
}

frame_depth_destroy :: proc(depth: ^Frame_Depth) {
	if image, ok := &depth.export.?; ok {
		exported_image_destroy(image)
	}
	depth^ = {}
}

frame_depth_equal :: proc(a, b: ^Frame_Depth) -> bool {
	if a.texture != b.texture {
		return false
	}
	x, x_ok := &a.export.?
	y, y_ok := &b.export.?
	if x_ok != y_ok {
		return false
	}
	return !x_ok || exported_image_equal(x, y)
}

// A target's generations of images: the ones it renders into now, and the
// older ones that frames the host held at a resize keep alive, each with
// the slots still held. A generation goes once the host gives back each of
// its held slots. A target that let go of its images has no current one.
//
// It owns its generations: `destroy_g` (nil when `G` owns nothing) destroys
// each one that it doesn't hand out.
Generations :: struct($G: typeid) {
	current:   Maybe(G), // Owned.
	retired:   [dynamic]Generations_Retired(G), // Owned.
	destroy_g: proc(generation: ^G),
	allocator: runtime.Allocator,
}

// An older generation, and the slots of it that the host still holds.
@(private = "file")
Generations_Retired :: struct($G: typeid) {
	generation: G, // Owned.
	held:       [dynamic]int, // Owned.
}

// Takes ownership of `current`. Returns memory from `allocator`; free with
// `generations_destroy`.
generations_make :: proc(
	current: $G,
	destroy_g: proc(generation: ^G),
	allocator := context.allocator,
) -> Generations(G) {
	return Generations(G) {
		current = current,
		retired = make([dynamic]Generations_Retired(G), allocator),
		destroy_g = destroy_g,
		allocator = allocator,
	}
}

// Destroys the current generation, then the older ones.
generations_destroy :: proc(self: ^Generations($G)) {
	if current, ok := &self.current.?; ok && self.destroy_g != nil {
		self.destroy_g(current)
	}
	for &retired in self.retired {
		if self.destroy_g != nil {
			self.destroy_g(&retired.generation)
		}
		delete(retired.held)
	}
	delete(self.retired)
	self^ = {}
}

// The current generation; nil when there is none. Borrowed: valid until
// `self` changes.
generations_current :: proc(self: ^Generations($G)) -> ^G {
	current, _ := &self.current.?
	return current
}

// Renders into `next` from now on. The current generation stays while
// the host holds one of the `held` slots, and goes to the caller, who owns
// it, otherwise. Takes ownership of `next`.
@(require_results)
generations_replace :: proc(self: ^Generations($G), next: G, held: []int) -> (released: G, ok: bool) {
	previous, had := self.current.?
	self.current = next
	if !had {
		return {}, false
	}
	// A slot that the host held already in an older generation isn't
	// the previous one's.
	kept := make([dynamic]int, 0, len(held), self.allocator)
	for slot in held {
		if _, holding := generations_retired_holding(self, slot); !holding {
			append(&kept, slot)
		}
	}
	if len(kept) == 0 {
		delete(kept)
		return previous, true
	}
	append(&self.retired, Generations_Retired(G){generation = previous, held = kept})
	return {}, false
}

// Lets go of the current generation, which the host holds no slot of, and
// renders into none until `generations_replace`. The caller owns the result.
@(require_results)
generations_take_current :: proc(self: ^Generations($G)) -> (released: G, ok: bool) {
	released = self.current.? or_return
	self.current = nil
	return released, true
}

// The index into `retired` of the older generation that holds `slot`.
@(private = "file")
generations_retired_holding :: proc(self: ^Generations($G), slot: int) -> (index: int, ok: bool) {
	for &retired, i in self.retired {
		if slice.contains(retired.held[:], slot) {
			return i, true
		}
	}
	return 0, false
}

// The image of an older generation that the host holds at `slot`; nil
// when none holds it. Borrowed: valid until `self` changes.
generations_retired :: proc(self: ^Generations($G), slot: int) -> ^G {
	index, ok := generations_retired_holding(self, slot)
	if !ok {
		return nil
	}
	return &self.retired[index].generation
}

// The host gave `slot` back: `retired` when an older generation held it,
// which goes to the caller, who owns it, once it holds no slot. Otherwise
// the slot is the current generation's, which the caller gives back.
@(require_results)
generations_give_back :: proc(self: ^Generations($G), slot: int) -> (released: Maybe(G), retired: bool) {
	index := generations_retired_holding(self, slot) or_return
	held := &self.retired[index].held
	kept := 0
	for h in held {
		if h != slot {
			held[kept] = h
			kept += 1
		}
	}
	resize(held, kept)
	if len(held) == 0 {
		removed := self.retired[index]
		ordered_remove(&self.retired, index)
		delete(removed.held)
		return removed.generation, true
	}
	return nil, true
}

// Lets go of every generation's images: `release` takes each, the
// older ones first, and the older ones go.
generations_clear :: proc(self: ^Generations($G), release: proc(generation: ^G, data: $D), data: D) {
	for &retired in self.retired {
		release(&retired.generation, data)
	}
	for &retired in self.retired {
		if self.destroy_g != nil {
			self.destroy_g(&retired.generation)
		}
		delete(retired.held)
	}
	clear(&self.retired)
	if current, ok := &self.current.?; ok {
		release(current, data)
	}
}

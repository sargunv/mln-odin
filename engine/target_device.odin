package mln_engine

@(require) import mln_d3d12 "mln:backends/d3d12" // feature: d3d12
@(require) import mln_gl "mln:backends/gl" // feature: gl
@(require) import mln_mtl "mln:backends/metal" // feature: metal
@(require) import mln_vulkan "mln:backends/vulkan" // feature: vulkan
@(require) import mln_webgpu "mln:backends/webgpu" // feature: webgpu
import mln_gfx "mln:gfx"
import mln_style "mln:style"
@(require) import "mln:support" // feature: metal
import "mln:sys/platform"
@(require) import web "mln:sys/web" // feature: webgpu
import raw_window_handle "mln:third_party/raw_window_handle"

// GPU devices, surfaces, and texture rings for rendering targets.
//
// The unions of the backends' types keep a variant for each backend: the
// payload of one that this build has, and an empty placeholder for the others.
// A value of a placeholder is never made.

// A ring of the host's textures, of one backend.
//
// Compare two with `borrowed_ring_equal`; free one with
// `borrowed_ring_destroy`. Crosses threads.
Borrowed_Ring :: struct {
	kind: Ring_Kind, // Owned.
}

// A ring of the same textures. Returns memory from `allocator`; free with
// `borrowed_ring_destroy`.
@(require_results)
borrowed_ring_clone :: proc(self: ^Borrowed_Ring, allocator := context.allocator) -> Borrowed_Ring {
	return {kind = ring_kind_clone(&self.kind, allocator)}
}

borrowed_ring_destroy :: proc(self: ^Borrowed_Ring) {
	ring_kind_destroy(&self.kind)
}

@(require_results)
borrowed_ring_equal :: proc(a, b: ^Borrowed_Ring) -> bool {
	return ring_kind_equal(&a.kind, &b.kind)
}

@(private)
Ring_Kind :: union #no_nil {
	Ring_Kind_Vulkan, // Owned.
	Ring_Kind_Metal, // Owned.
	Ring_Kind_Gl, // Owned.
	Ring_Kind_Web_Gpu, // Owned.
	Ring_Kind_D3d12, // Owned.
}

when HAS_VULKAN {
	@(private)
	Ring_Kind_Vulkan :: mln_vulkan.Borrowed_Images
} else {
	@(private)
	Ring_Kind_Vulkan :: struct {} // placeholder: has_vulkan
}
when HAS_METAL {
	@(private)
	Ring_Kind_Metal :: mln_mtl.Borrowed_Textures
} else {
	@(private)
	Ring_Kind_Metal :: struct {} // placeholder: has_metal
}
when HAS_GL {
	@(private)
	Ring_Kind_Gl :: mln_gl.Borrowed_Textures
} else {
	@(private)
	Ring_Kind_Gl :: struct {} // placeholder: has_gl
}
when HAS_WEBGPU {
	@(private)
	Ring_Kind_Web_Gpu :: mln_webgpu.Borrowed_Textures
} else {
	@(private)
	Ring_Kind_Web_Gpu :: struct {} // placeholder: webgpu
}
when HAS_D3D12 {
	@(private)
	Ring_Kind_D3d12 :: mln_d3d12.Borrowed_Textures
} else {
	@(private)
	Ring_Kind_D3d12 :: struct {} // placeholder: has_d3d12
}

// Returns memory from `allocator`; free with `ring_kind_destroy`.
@(private, require_results)
ring_kind_clone :: proc(self: ^Ring_Kind, allocator := context.allocator) -> Ring_Kind {
	#partial switch &textures in self {
	case Ring_Kind_Metal:
		when HAS_METAL {
			return mln_mtl.borrowed_textures_clone(&textures, allocator)
		}
	case Ring_Kind_Vulkan:
		when HAS_VULKAN {
			return mln_vulkan.borrowed_images_clone(&textures, allocator)
		}
	case Ring_Kind_D3d12:
		when HAS_D3D12 {
			return mln_d3d12.borrowed_textures_clone(&textures, allocator)
		}
	case Ring_Kind_Gl:
		when HAS_GL {
			return mln_gl.borrowed_textures_clone(&textures, allocator)
		}
	case Ring_Kind_Web_Gpu:
		when HAS_WEBGPU {
			return mln_webgpu.borrowed_textures_clone(&textures, allocator)
		}
	}
	return self^
}

@(private)
ring_kind_destroy :: proc(self: ^Ring_Kind) {
	#partial switch &textures in self {
	case Ring_Kind_Metal:
		when HAS_METAL {
			mln_mtl.borrowed_textures_destroy(&textures)
		}
	case Ring_Kind_Vulkan:
		when HAS_VULKAN {
			mln_vulkan.borrowed_images_destroy(&textures)
		}
	case Ring_Kind_D3d12:
		when HAS_D3D12 {
			mln_d3d12.borrowed_textures_destroy(&textures)
		}
	case Ring_Kind_Gl:
		when HAS_GL {
			mln_gl.borrowed_textures_destroy(&textures)
		}
	case Ring_Kind_Web_Gpu:
		when HAS_WEBGPU {
			mln_webgpu.borrowed_textures_destroy(&textures)
		}
	}
	self^ = {}
}

@(private, require_results)
ring_kind_equal :: proc(a, b: ^Ring_Kind) -> bool {
	#partial switch &x in a {
	case Ring_Kind_Metal:
		when HAS_METAL {
			y, ok := &b.(Ring_Kind_Metal)
			return ok && mln_mtl.borrowed_textures_equal(&x, y)
		}
	case Ring_Kind_Vulkan:
		when HAS_VULKAN {
			y, ok := &b.(Ring_Kind_Vulkan)
			return ok && mln_vulkan.borrowed_images_equal(&x, y)
		}
	case Ring_Kind_D3d12:
		when HAS_D3D12 {
			y, ok := &b.(Ring_Kind_D3d12)
			return ok && mln_d3d12.borrowed_textures_equal(&x, y)
		}
	case Ring_Kind_Gl:
		when HAS_GL {
			y, ok := &b.(Ring_Kind_Gl)
			return ok && mln_gl.borrowed_textures_equal(&x, y)
		}
	case Ring_Kind_Web_Gpu:
		when HAS_WEBGPU {
			y, ok := &b.(Ring_Kind_Web_Gpu)
			return ok && mln_webgpu.borrowed_textures_equal(&x, y)
		}
	}
	return false
}

// The texture or exported image that an acquired frame was rendered into, of
// `size` pixels.
//
// For an exported ring, see `mln_gfx.Exported_Image` for ownership, lifetime,
// and per-generation slot-reuse guarantees.
//
// Compare two with `frame_texture_equal`; free one with
// `frame_texture_destroy`.
Frame_Texture :: struct {
	size:   mln_gfx.Size,
	kind:   Frame_Texture_Kind, // Owned.
	// An exported ring's image as the API of the session's device names it,
	// for a host on the device, or nil for a borrowed ring's texture.
	native: Maybe(Frame_Texture_Kind), // Owned.
	// The texture that holds the frame's depth and stencil: a borrowed
	// ring's depth texture, or an exported ring's that keeps depth.
	depth:  Maybe(mln_gfx.Frame_Depth), // Owned.
}

// Returns memory from `allocator`; free with `frame_texture_destroy`.
@(require_results)
frame_texture_clone :: proc(self: ^Frame_Texture, allocator := context.allocator) -> Frame_Texture {
	clone := Frame_Texture {
		size = self.size,
		kind = frame_texture_kind_clone(&self.kind, allocator),
	}
	if native, ok := &self.native.?; ok {
		clone.native = frame_texture_kind_clone(native, allocator)
	}
	if depth, ok := &self.depth.?; ok {
		clone.depth = mln_gfx.frame_depth_clone(depth, allocator)
	}
	return clone
}

frame_texture_destroy :: proc(self: ^Frame_Texture) {
	frame_texture_kind_destroy(&self.kind)
	if native, ok := &self.native.?; ok {
		frame_texture_kind_destroy(native)
	}
	if depth, ok := &self.depth.?; ok {
		mln_gfx.frame_depth_destroy(depth)
	}
	self^ = {}
}

@(require_results)
frame_texture_equal :: proc(a, b: ^Frame_Texture) -> bool {
	if a.size != b.size || !frame_texture_kind_equal(&a.kind, &b.kind) {
		return false
	}
	a_native, a_has_native := &a.native.?
	b_native, b_has_native := &b.native.?
	if a_has_native != b_has_native || (a_has_native && !frame_texture_kind_equal(a_native, b_native)) {
		return false
	}
	a_depth, a_has_depth := &a.depth.?
	b_depth, b_has_depth := &b.depth.?
	return a_has_depth == b_has_depth && (!a_has_depth || mln_gfx.frame_depth_equal(a_depth, b_depth))
}

// The frame's texture as the API of the session's device names it: a borrowed
// ring's, or an exported ring's on its device, or nil when there is none.
// Borrowed: valid while `self` lives.
@(require_results)
frame_texture_native_kind :: proc(self: ^Frame_Texture) -> ^Frame_Texture_Kind {
	if _, ok := self.kind.(mln_gfx.Exported_Image); !ok {
		return &self.kind
	}
	native, _ := &self.native.?
	return native
}

// Borrows the file descriptor of dmabuf `plane`, when this frame holds an
// `mln_gfx.Exported_Image_Dma_Buf`; `ok` is false otherwise, and for a plane
// it doesn't have.
//
// Duplicate it (`dup`) if your importing API takes ownership of the
// descriptor.
@(require_results)
frame_texture_dma_buf_plane_fd :: proc(self: ^Frame_Texture, plane: int) -> (fd: platform.FD, ok: bool) {
	exported := (&self.kind.(mln_gfx.Exported_Image)) or_return
	image := (&exported.(mln_gfx.Exported_Image_Dma_Buf)) or_return
	if plane < 0 || plane >= len(image.planes) {
		return {}, false
	}
	return image.planes[plane].fd.raw, true
}

// Borrows the opaque memory file descriptor, when this frame holds an
// `mln_gfx.Exported_Image_Opaque_Fd`; `ok` is false otherwise.
//
// Duplicate it (`dup`) if your importing API takes ownership of the
// descriptor.
@(require_results)
frame_texture_opaque_fd :: proc(self: ^Frame_Texture) -> (fd: platform.FD, ok: bool) {
	exported := (&self.kind.(mln_gfx.Exported_Image)) or_return
	image := (&exported.(mln_gfx.Exported_Image_Opaque_Fd)) or_return
	return image.fd.raw, true
}

// An exported ring's frame, of the session's `device`. Takes ownership of
// `frame`.
@(private, require_results)
frame_texture_exported :: proc(frame: mln_gfx.Exported_Frame, device: ^Target_Device) -> Frame_Texture {
	native: Maybe(Frame_Texture_Kind)
	if texture, ok := frame.texture.?; ok {
		native = native_kind(texture, device)
	}
	return {size = frame.size, kind = frame.image, native = native, depth = frame.depth}
}

// `texture`, which `device` drew into, with the device.
@(private = "file")
native_kind :: proc(texture: mln_gfx.Native_Texture, device: ^Target_Device) -> Maybe(Frame_Texture_Kind) {
	#partial switch x in texture {
	case mln_gfx.Native_Texture_Metal:
		when HAS_METAL {
			if metal, ok := &device.(Target_Device_Metal); ok {
				return native_texture(x.texture, x.pixel_format, metal)
			}
		}
	case mln_gfx.Native_Texture_Vulkan:
		when HAS_VULKAN {
			if vulkan, ok := &device.(Target_Device_Vulkan); ok {
				return vulkan_native_texture(x, vulkan)
			}
		}
	case mln_gfx.Native_Texture_D3d12:
		when HAS_D3D12 {
			if d3d12, ok := &device.(Target_Device_D3d12); ok {
				return d3d12_native_texture(x, d3d12)
			}
		}
	case mln_gfx.Native_Texture_Open_Gl:
		return Frame_Texture_Kind_Open_Gl{texture = x.texture, target = x.target}
	}
	return nil
}

// A `Frame_Texture`'s backend objects.
//
// Every build has every variant. Free it with `frame_texture_kind_destroy`.
Frame_Texture_Kind :: union #no_nil {
	// A `VkImage` and its `VkImageView` of a `VkDevice`, in a `VkFormat`,
	// left in a `VkImageLayout`.
	Frame_Texture_Kind_Vulkan,
	// An `id<MTLTexture>` of an `id<MTLDevice>`, in an `MTLPixelFormat`.
	Frame_Texture_Kind_Metal,
	// An OpenGL texture name, of a texture target.
	Frame_Texture_Kind_Open_Gl,
	// A `WebGLTexture` of a texture target: the host's.
	Frame_Texture_Kind_Web_Gl, // Owned.
	// A WebGPU texture: the host's at the frame's slot of its ring.
	Frame_Texture_Kind_Web_Gpu,
	// An `ID3D12Resource*` of an `ID3D12Device*`, in a `DXGI_FORMAT`, left
	// in a `D3D12_RESOURCE_STATES`.
	Frame_Texture_Kind_D3d12,
	// An image of an exported ring, and its shared memory.
	mln_gfx.Exported_Image, // Owned.
}

Frame_Texture_Kind_Vulkan :: struct {
	image:  u64,
	view:   u64,
	device: u64,
	format: i32,
	layout: i32,
}

Frame_Texture_Kind_Metal :: struct {
	texture:      u64,
	device:       u64,
	pixel_format: u64,
}

Frame_Texture_Kind_Open_Gl :: struct {
	texture: u32,
	target:  u32,
}

Frame_Texture_Kind_Web_Gl :: struct {
	texture: web.Object, // Owned.
	target:  u32,
	// The host's depth texture at the slot, or none.
	depth:   web.Object, // Owned.
}

Frame_Texture_Kind_Web_Gpu :: struct {}

Frame_Texture_Kind_D3d12 :: struct {
	resource: u64,
	device:   u64,
	format:   u32,
	state:    u32,
}

// Returns memory from `allocator`; free with `frame_texture_kind_destroy`.
@(require_results)
frame_texture_kind_clone :: proc(self: ^Frame_Texture_Kind, allocator := context.allocator) -> Frame_Texture_Kind {
	if exported, ok := &self.(mln_gfx.Exported_Image); ok {
		return mln_gfx.exported_image_clone(exported, allocator)
	}
	when ODIN_OS == .JS {
		if webgl, ok := self.(Frame_Texture_Kind_Web_Gl); ok {
			return Frame_Texture_Kind_Web_Gl {
				texture = web.object_clone(webgl.texture),
				target = webgl.target,
				depth = web.object_clone(webgl.depth),
			}
		}
	}
	return self^
}

frame_texture_kind_destroy :: proc(self: ^Frame_Texture_Kind) {
	if exported, ok := &self.(mln_gfx.Exported_Image); ok {
		mln_gfx.exported_image_destroy(exported)
	}
	when ODIN_OS == .JS {
		if webgl, ok := &self.(Frame_Texture_Kind_Web_Gl); ok {
			web.object_destroy(&webgl.texture)
			web.object_destroy(&webgl.depth)
		}
	}
	self^ = {}
}

@(require_results)
frame_texture_kind_equal :: proc(a, b: ^Frame_Texture_Kind) -> bool {
	switch &x in a {
	case Frame_Texture_Kind_Vulkan:
		y, ok := b.(Frame_Texture_Kind_Vulkan)
		return ok && x == y
	case Frame_Texture_Kind_Metal:
		y, ok := b.(Frame_Texture_Kind_Metal)
		return ok && x == y
	case Frame_Texture_Kind_Open_Gl:
		y, ok := b.(Frame_Texture_Kind_Open_Gl)
		return ok && x == y
	case Frame_Texture_Kind_Web_Gl:
		when ODIN_OS == .JS {
			y, ok := b.(Frame_Texture_Kind_Web_Gl)
			return(
				ok &&
				web.object_equal(x.texture, y.texture) &&
				x.target == y.target &&
				web.object_equal(x.depth, y.depth) \
			)
		}
	case Frame_Texture_Kind_Web_Gpu:
		_, ok := b.(Frame_Texture_Kind_Web_Gpu)
		return ok
	case Frame_Texture_Kind_D3d12:
		y, ok := b.(Frame_Texture_Kind_D3d12)
		return ok && x == y
	case mln_gfx.Exported_Image:
		y, ok := &b.(mln_gfx.Exported_Image)
		return ok && mln_gfx.exported_image_equal(&x, y)
	}
	return false
}

// The backend whose device renders into the ring.
@(require_results)
borrowed_ring_backend :: proc(self: ^Borrowed_Ring) -> mln_gfx.Type {
	#partial switch _ in self.kind {
	case Ring_Kind_Metal:
		when HAS_METAL {
			return .Metal
		}
	case Ring_Kind_Vulkan:
		when HAS_VULKAN {
			return .Vulkan
		}
	case Ring_Kind_D3d12:
		when HAS_D3D12 {
			return .D3_D12
		}
	case Ring_Kind_Gl:
		when HAS_GL {
			return .Open_GL
		}
	}
	// A WebGPU ring; a build without a backend renders into none.
	return .Web_GPU
}

// How many textures the ring has.
@(require_results)
borrowed_ring_depth :: proc(self: ^Borrowed_Ring) -> int {
	#partial switch &textures in self.kind {
	case Ring_Kind_Metal:
		when HAS_METAL {
			return len(textures.textures)
		}
	case Ring_Kind_Vulkan:
		when HAS_VULKAN {
			return len(textures.images)
		}
	case Ring_Kind_D3d12:
		when HAS_D3D12 {
			return len(textures.textures)
		}
	case Ring_Kind_Gl:
		when HAS_GL {
			return len(textures.textures)
		}
	case Ring_Kind_Web_Gpu:
		when HAS_WEBGPU {
			return len(textures.textures)
		}
	}
	return 0
}

// The textures' size in pixels.
@(require_results)
borrowed_ring_physical_size :: proc(self: ^Borrowed_Ring) -> mln_gfx.Size {
	#partial switch &textures in self.kind {
	case Ring_Kind_Metal:
		when HAS_METAL {
			return textures.size
		}
	case Ring_Kind_Vulkan:
		when HAS_VULKAN {
			return textures.size
		}
	case Ring_Kind_D3d12:
		when HAS_D3D12 {
			return textures.size
		}
	case Ring_Kind_Gl:
		when HAS_GL {
			return textures.size
		}
	case Ring_Kind_Web_Gpu:
		when HAS_WEBGPU {
			return textures.size
		}
	}
	return {}
}

// Whether `device` draws into the ring's depth textures: true for a ring
// without them, or of OpenGL textures, whose names say no format, and
// otherwise whether their format is one of the device's
// `target_device_depth_stencil_formats`.
@(require_results)
borrowed_ring_takes_depth_on :: proc(self: ^Borrowed_Ring, device: ^Target_Device) -> bool {
	if !borrowed_ring_has_depth(self) || borrowed_ring_backend(self) == .Open_GL {
		return true
	}
	format, ok := borrowed_ring_depth_stencil_format(self)
	return ok && format in target_device_depth_stencil_formats(device)
}

// The format of the ring's depth textures, when it has them and their
// format is a depth and stencil one that an API names.
@(require_results)
borrowed_ring_depth_stencil_format :: proc(self: ^Borrowed_Ring) -> (format: mln_gfx.Depth_Stencil_Format, ok: bool) {
	#partial switch &textures in self.kind {
	case Ring_Kind_Metal:
		when HAS_METAL {
			return ring_depth_stencil_format(&textures)
		}
	case Ring_Kind_Vulkan:
		when HAS_VULKAN {
			return vulkan_ring_depth_stencil_format(&textures)
		}
	case Ring_Kind_D3d12:
		when HAS_D3D12 {
			return d3d12_ring_depth_stencil_format(&textures)
		}
	case Ring_Kind_Web_Gpu:
		when HAS_WEBGPU {
			return webgpu_ring_depth_stencil_format(&textures)
		}
	}
	return
}

// Whether the ring has depth textures.
@(require_results)
borrowed_ring_has_depth :: proc(self: ^Borrowed_Ring) -> bool {
	#partial switch &textures in self.kind {
	case Ring_Kind_Metal:
		when HAS_METAL {
			return len(textures.depth_textures) != 0
		}
	case Ring_Kind_Vulkan:
		when HAS_VULKAN {
			return textures.depth != nil
		}
	case Ring_Kind_D3d12:
		when HAS_D3D12 {
			return len(textures.depth_textures) != 0
		}
	case Ring_Kind_Gl:
		when HAS_GL {
			return len(textures.depth_textures) != 0
		}
	case Ring_Kind_Web_Gpu:
		when HAS_WEBGPU {
			return len(textures.depth_textures) != 0
		}
	}
	return false
}

// Whether the texture at `slot` is the one at `other`'s `other_slot`.
//
// Not part of the documented API.
@(require_results)
borrowed_ring_same_texture :: proc(self: ^Borrowed_Ring, slot: int, other: ^Borrowed_Ring, other_slot: int) -> bool {
	#partial switch &textures in self.kind {
	case Ring_Kind_Metal:
		when HAS_METAL {
			if others, ok := &other.kind.(Ring_Kind_Metal); ok {
				return ring_same_texture(&textures, slot, others, other_slot)
			}
		}
	case Ring_Kind_Vulkan:
		when HAS_VULKAN {
			if others, ok := &other.kind.(Ring_Kind_Vulkan); ok {
				return vulkan_ring_same_texture(&textures, slot, others, other_slot)
			}
		}
	case Ring_Kind_D3d12:
		when HAS_D3D12 {
			if others, ok := &other.kind.(Ring_Kind_D3d12); ok {
				return d3d12_ring_same_texture(&textures, slot, others, other_slot)
			}
		}
	case Ring_Kind_Gl:
		when HAS_GL {
			if others, ok := &other.kind.(Ring_Kind_Gl); ok {
				return gl_ring_same_texture(&textures, slot, others, other_slot)
			}
		}
	case Ring_Kind_Web_Gpu:
		when HAS_WEBGPU {
			if others, ok := &other.kind.(Ring_Kind_Web_Gpu); ok {
				return webgpu_ring_same_texture(&textures, slot, others, other_slot)
			}
		}
	}
	return false
}

// The texture at `slot`, which sessions on `device` render into. It names the
// host's objects and owns nothing.
@(require_results)
borrowed_ring_texture :: proc(self: ^Borrowed_Ring, slot: int, device: ^Target_Device) -> Maybe(Frame_Texture) {
	#partial switch &textures in self.kind {
	case Ring_Kind_Metal:
		when HAS_METAL {
			if metal, ok := &device.(Target_Device_Metal); ok {
				return ring_texture(&textures, slot, metal)
			}
		}
	case Ring_Kind_Vulkan:
		when HAS_VULKAN {
			if vulkan, ok := &device.(Target_Device_Vulkan); ok {
				return vulkan_ring_texture(&textures, slot, vulkan)
			}
		}
	case Ring_Kind_D3d12:
		when HAS_D3D12 {
			if d3d12, ok := &device.(Target_Device_D3d12); ok {
				return d3d12_ring_texture(&textures, slot, d3d12)
			}
		}
	case Ring_Kind_Gl:
		when HAS_GL {
			if _, ok := device.(Target_Device_Gl); ok {
				return gl_ring_texture(&textures, slot)
			}
		}
	case Ring_Kind_Web_Gpu:
		when HAS_WEBGPU {
			if _, ok := device.(Target_Device_Web_Gpu); ok {
				return webgpu_ring_texture(&textures, slot)
			}
		}
	}
	return nil
}

// What a surface target presents to.
//
// Free it with `device_surface_destroy`. Crosses threads.
Device_Surface :: struct {
	kind:           Surface_Kind, // Owned.
	// Whether presenting waits for the display: see
	// `device_surface_without_frame_rate_cap`.
	cap_frame_rate: bool,
}

device_surface_destroy :: proc(self: ^Device_Surface) {
	surface_kind_destroy(&self.kind)
	self^ = {}
}

// What a host draws over each frame that a surface target presents, after
// the map and before the frame is presented (and read back): the overlay
// of the backend that the target presents with.
//
// Free it with `surface_overlay_destroy`. Crosses threads.
Surface_Overlay :: union #no_nil {
	Surface_Overlay_Web_Gpu, // Owned.
	Surface_Overlay_Metal, // Owned.
	Surface_Overlay_Vulkan, // Owned.
	Surface_Overlay_D3d12, // Owned.
	Surface_Overlay_Gl, // Owned.
}

when HAS_WEBGPU {
	Surface_Overlay_Web_Gpu :: mln_webgpu.Overlay
} else {
	Surface_Overlay_Web_Gpu :: struct {} // placeholder: webgpu
}
when HAS_METAL {
	Surface_Overlay_Metal :: mln_mtl.Overlay
} else {
	Surface_Overlay_Metal :: struct {} // placeholder: has_metal
}
when HAS_VULKAN {
	Surface_Overlay_Vulkan :: ^mln_vulkan.Overlay
} else {
	Surface_Overlay_Vulkan :: struct {} // placeholder: has_vulkan
}
when HAS_D3D12 {
	Surface_Overlay_D3d12 :: ^mln_d3d12.Overlay
} else {
	Surface_Overlay_D3d12 :: struct {} // placeholder: has_d3d12
}
when HAS_GL_WINDOW {
	Surface_Overlay_Gl :: mln_gl.Overlay
} else {
	Surface_Overlay_Gl :: struct {} // placeholder: has_gl_window
}

surface_overlay_destroy :: proc(self: ^Surface_Overlay) {
	#partial switch &overlay in self {
	case Surface_Overlay_Metal:
		when HAS_METAL {
			support.closure_destroy(&overlay)
		}
	case Surface_Overlay_Vulkan:
		when HAS_VULKAN {
			overlay.vtable.destroy(overlay, nil)
		}
	case Surface_Overlay_D3d12:
		when HAS_D3D12 {
			overlay.vtable.destroy(overlay, nil)
		}
	case Surface_Overlay_Web_Gpu:
		when HAS_WEBGPU {
			support.closure_destroy(&overlay)
		}
	case Surface_Overlay_Gl:
		when HAS_GL_WINDOW {
			support.closure_destroy(&overlay)
		}
	}
	self^ = {}
}

// Leaves it nil.
@(private)
maybe_overlay_destroy :: proc(self: ^Maybe(Surface_Overlay)) {
	if overlay, ok := &self.?; ok {
		surface_overlay_destroy(overlay)
	}
	self^ = nil
}

@(private)
Surface_Kind :: union #no_nil {
	^mln_gfx.Window, // Strong.
	// The host's `CAMetalLayer`.
	Surface_Kind_Metal_Layer, // Owned.
	Surface_Kind_Wgpu,
	// The host's `VkSurfaceKHR`, of the instance of the session's device.
	Surface_Kind_Vulkan,
	// The host's `EGLSurface`, of the display of the session's device.
	Surface_Kind_Gl,
	// What shows a D3D12 composition swap chain: a `DirectComposition`
	// visual or a XAML `SwapChainPanel`, and the thread that made the
	// surface, which a `SwapChainPanel` takes its swap chain on.
	Surface_Kind_D3d12_Composition, // Owned.
	// In the browser, an `OffscreenCanvas` or an `HTMLCanvasElement`.
	Surface_Kind_Web_Canvas, // Owned.
}

when HAS_METAL {
	@(private)
	Surface_Kind_Metal_Layer :: mln_mtl.Layer
} else {
	@(private)
	Surface_Kind_Metal_Layer :: struct {} // placeholder: has_metal
}
@(private)
Surface_Kind_Wgpu :: struct {} // placeholder: has_native_webgpu
when HAS_VULKAN {
	@(private)
	Surface_Kind_Vulkan :: mln_vulkan.Host_Surface
} else {
	@(private)
	Surface_Kind_Vulkan :: struct {} // placeholder: has_vulkan
}
when HAS_D3D12 {
	@(private)
	Surface_Kind_D3d12_Composition :: struct {
		composition: mln_d3d12.Composition, // Owned.
		thread:      int,
	}
} else {
	@(private)
	Surface_Kind_D3d12_Composition :: struct {} // placeholder: has_d3d12
}
when HAS_NATIVE_GL {
	@(private)
	Surface_Kind_Gl :: mln_gl.Host_Surface
} else {
	@(private)
	Surface_Kind_Gl :: struct {} // placeholder: has_native_gl
}
when HAS_WEBGPU || HAS_WEBGL {
	@(private)
	Surface_Kind_Web_Canvas :: struct {
		canvas: web.Object, // Owned.
		// nil for the format that the browser prefers.
		format: Maybe(Canvas_Format),
	}
} else {
	@(private)
	Surface_Kind_Web_Canvas :: struct {} // placeholder: webgpu
}

@(private)
surface_kind_destroy :: proc(self: ^Surface_Kind) {
	#partial switch &kind in self {
	case ^mln_gfx.Window:
		mln_gfx.window_release(kind)
	case Surface_Kind_Metal_Layer:
		when HAS_METAL {
			mln_mtl.layer_destroy(&kind)
		}
	case Surface_Kind_D3d12_Composition:
		when HAS_D3D12 {
			mln_d3d12.composition_destroy(&kind.composition)
		}
	case Surface_Kind_Web_Canvas:
		when HAS_WEBGPU || HAS_WEBGL {
			web.object_destroy(&kind.canvas)
		}
	}
	self^ = {}
}

// A `GPUTextureFormat` that a WebGPU canvas takes.
Canvas_Format :: enum {
	// `bgra8unorm`.
	Bgra8_Unorm,
	// `rgba8unorm`.
	Rgba8_Unorm,
	// `rgba16float`.
	Rgba16_Float,
}

// The format by its `GPUTextureFormat` name, if a canvas takes it.
@(require_results)
canvas_format_from_name :: proc(name: string) -> (format: Canvas_Format, ok: bool) {
	switch name {
	case "bgra8unorm":
		return .Bgra8_Unorm, true
	case "rgba8unorm":
		return .Rgba8_Unorm, true
	case "rgba16float":
		return .Rgba16_Float, true
	}
	return
}

@(private, require_results)
device_surface_surface_type :: proc(self: ^Device_Surface) -> (type: Surface_Type, ok: bool) {
	#partial switch kind in self.kind {
	case ^mln_gfx.Window:
		// The window is its own `Has_Window_Handle` (see `mln_gfx.Window`).
		handle, handle_err := kind.vtable.window_handle((^raw_window_handle.Has_Window_Handle)(kind))
		if handle_err != .None {
			return
		}
		#partial switch _ in handle.raw {
		case raw_window_handle.Win32_Window_Handle:
			return .Win32, true
		case raw_window_handle.Xlib_Window_Handle:
			return .Xlib, true
		case raw_window_handle.Xcb_Window_Handle:
			return .Xcb, true
		case raw_window_handle.Wayland_Window_Handle:
			return .Wayland, true
		case raw_window_handle.Android_Ndk_Window_Handle:
			return .Android_Ndk, true
		case raw_window_handle.Ohos_Ndk_Window_Handle:
			return .Ohos_Ndk, true
		}
		return
	case Surface_Kind_Metal_Layer:
		when HAS_METAL {
			return .Metal_Layer, true
		}
	case Surface_Kind_D3d12_Composition:
		when HAS_D3D12 {
			return .D3d12_Composition, true
		}
	}
	return
}

// Takes ownership of `kind`.
@(private, require_results)
device_surface_of :: proc(kind: Surface_Kind) -> Device_Surface {
	return {kind = kind, cap_frame_rate = true}
}

// The surface, presenting frames as they finish instead of one per
// refresh of the display, where the backend and the surface can: a
// benchmark's way to measure frame times. Metal on macOS, Vulkan,
// WebGPU outside the browser and OpenGL on a window take it; the
// others keep the display's pace. Takes ownership of `self`.
@(require_results)
device_surface_without_frame_rate_cap :: proc(self: Device_Surface) -> Device_Surface {
	return {kind = self.kind}
}

// A window, which the target makes its surface on. The window must
// outlive the target's use of it.
//
// On Apple platforms, the target presents to a `CAMetalLayer` that it puts in
// the window's view, which only the main thread may do: attach the window with
// a driver on the caller's thread, serviced there, or make the layer yourself
// and attach `device_surface_metal_layer`.
//
// Takes ownership of `window`, a strong reference.
@(require_results)
device_surface_window :: proc(window: ^mln_gfx.Window) -> Device_Surface {
	return device_surface_of(window)
}

// The backend of the device whose instance or share group a host's
// surface is of; `ok` is false for a window or layer.
@(require_results)
device_surface_host_backend :: proc(self: ^Device_Surface) -> (backend: mln_gfx.Type, ok: bool) {
	#partial switch _ in self.kind {
	case Surface_Kind_Vulkan:
		return .Vulkan, true
	case Surface_Kind_Gl:
		return .Open_GL, true
	}
	return
}

// The surface again, if it is a window, or a surface that a new
// backend presents to. Free it with `device_surface_destroy`.
@(private, require_results)
device_surface_clone_window :: proc(self: ^Device_Surface) -> Maybe(Device_Surface) {
	#partial switch window in self.kind {
	case ^mln_gfx.Window:
		return Device_Surface{kind = mln_gfx.window_retain(window), cap_frame_rate = self.cap_frame_rate}
	case Surface_Kind_Gl:
		return self^
	}
	return nil
}

// Fails with `mln_style.Error_Kind.Invalid_State` for a
// window that has no area to present to: a minimized Win32 window, or
// one whose client area is empty (`mln_gfx.has_area`).
//
// Not part of the documented API.
device_surface_check_area :: proc(self: ^Device_Surface) -> mln_style.Error {
	if window, ok := self.kind.(^mln_gfx.Window); ok && !mln_gfx.has_area(window) {
		return mln_style.error_invalid_state("the window is minimized or has no client area")
	}
	return nil
}

// Fails with `mln_style.Error_Kind.Invalid_Argument` for a
// Win32 window whose pixel format isn't the library's when OpenGL
// presents to it: on `device`, or without a device (nil), in a build whose
// first backend is OpenGL. Windows doesn't let a pixel format change.
// A session that falls back to OpenGL because Vulkan and D3D12 are
// missing finds out as it starts.
//
// Not part of the documented API.
device_surface_check_pixel_format :: proc(self: ^Device_Surface, device: ^Target_Device) -> mln_style.Error {
	// Only OpenGL on Windows checks the window's pixel format.
	return nil
}

// The window, for a surface of one, or nil. A new strong reference: release it
// with `mln_gfx.window_release`.
@(private, require_results)
device_surface_host_window :: proc(self: ^Device_Surface) -> ^mln_gfx.Window {
	if window, ok := self.kind.(^mln_gfx.Window); ok {
		return mln_gfx.window_retain(window)
	}
	return nil
}

// Whether the target can make the surface without the host's device.
//
// Not part of the documented API.
@(require_results)
device_surface_needs_no_device :: proc(self: ^Device_Surface) -> bool {
	switch _ in self.kind {
	case ^mln_gfx.Window, Surface_Kind_Metal_Layer, Surface_Kind_D3d12_Composition, Surface_Kind_Web_Canvas:
		return true
	case Surface_Kind_Wgpu, Surface_Kind_Vulkan, Surface_Kind_Gl:
	}
	return false
}

// A GPU that targets on many maps and threads share: one backend's device.
// Sessions on it keep working after the last handle is destroyed, until they
// detach.
//
// Clones (`target_device_clone`) share the GPU; free each with
// `target_device_destroy`. Crosses threads.
Target_Device :: union #no_nil {
	// A WebGPU device: the library's or the host's. In the browser, the
	// browser's.
	Target_Device_Web_Gpu, // Owned.
	// A Metal device and command queue.
	Target_Device_Metal, // Owned.
	// A Vulkan GPU.
	Target_Device_Vulkan, // Owned.
	// A D3D12 device and its direct queue.
	Target_Device_D3d12, // Owned.
	// An OpenGL share group, or the one context that its sessions take
	// turns in. In the browser, WebGL2: each session renders with the
	// host's `WebGL2RenderingContext` (`target_device_web_gl`), or else with
	// the context of its canvas.
	Target_Device_Gl, // Owned.
}

when HAS_WEBGPU {
	Target_Device_Web_Gpu :: mln_webgpu.Device
} else {
	Target_Device_Web_Gpu :: struct {} // placeholder: webgpu
}
when HAS_METAL {
	Target_Device_Metal :: mln_mtl.Device
} else {
	Target_Device_Metal :: struct {} // placeholder: has_metal
}
when HAS_VULKAN {
	Target_Device_Vulkan :: mln_vulkan.Device
} else {
	Target_Device_Vulkan :: struct {} // placeholder: has_vulkan
}
when HAS_D3D12 {
	Target_Device_D3d12 :: mln_d3d12.Device
} else {
	Target_Device_D3d12 :: struct {} // placeholder: has_d3d12
}
when HAS_GL {
	Target_Device_Gl :: mln_gl.Device
} else {
	Target_Device_Gl :: struct {} // placeholder: has_gl
}

// Another handle of the same GPU. Free it with `target_device_destroy`.
@(require_results)
target_device_clone :: proc(self: ^Target_Device) -> Target_Device {
	#partial switch &device in self {
	case Target_Device_Metal:
		when HAS_METAL {
			return mln_mtl.device_clone(&device)
		}
	case Target_Device_Vulkan:
		when HAS_VULKAN {
			return mln_vulkan.device_clone(&device)
		}
	case Target_Device_Web_Gpu:
		when HAS_WEBGPU {
			return mln_webgpu.device_clone(&device)
		}
	case Target_Device_D3d12:
		when HAS_D3D12 {
			return mln_d3d12.device_clone(&device)
		}
	case Target_Device_Gl:
		when HAS_GL {
			return mln_gl.device_clone(&device)
		}
	}
	return self^
}

target_device_destroy :: proc(self: ^Target_Device) {
	#partial switch &device in self {
	case Target_Device_Metal:
		when HAS_METAL {
			mln_mtl.device_destroy(&device)
		}
	case Target_Device_Vulkan:
		when HAS_VULKAN {
			mln_vulkan.device_destroy(&device)
		}
	case Target_Device_Web_Gpu:
		when HAS_WEBGPU {
			mln_webgpu.device_destroy(&device)
		}
	case Target_Device_D3d12:
		when HAS_D3D12 {
			mln_d3d12.device_destroy(&device)
		}
	case Target_Device_Gl:
		when HAS_GL {
			mln_gl.device_destroy(&device)
		}
	}
	self^ = {}
}

// How to create a `Target_Device`. `DEVICE_OPTIONS_DEFAULT` is the default of
// each option.
Device_Options :: struct {
	// The GPU to use. nil picks the default one.
	adapter:           Maybe(Adapter),
	// The API that an OpenGL device renders with. Only Linux's and
	// FreeBSD's EGL renders desktop OpenGL, and Windows' WGL renders it
	// only. Other backends ignore it.
	gl_api:            Gl_Api,
	// Whether the sessions of an OpenGL device take turns in one context
	// instead of having one each. Other backends ignore it.
	gl_single_context: bool,
	// Which GPU the device renders on when `adapter` names none. A native
	// OpenGL device ignores it, and renders on the GPU that the platform
	// picks.
	power_preference:  mln_gfx.Power_Preference,
}

// The defaults of every option.
DEVICE_OPTIONS_DEFAULT :: Device_Options {
	gl_api = GL_API_DEFAULT,
}

// The OpenGL API that an OpenGL device renders with. By default
// (`GL_API_DEFAULT`) the platform's: desktop OpenGL on Windows, and OpenGL ES
// elsewhere.
Gl_Api :: enum {
	// OpenGL ES 3.0 or later.
	Gles,
	// Desktop OpenGL 3.3 or later.
	Gl,
}

GL_API_DEFAULT :: Gl_Api.Gl when ODIN_OS == .Windows else Gl_Api.Gles

// A GPU, by what names it to a backend.
Adapter :: union #no_nil {
	// An index into the backend's list of GPUs.
	int,
	// The GPU's 16-byte UUID, as Vulkan's
	// `VkPhysicalDeviceIDProperties.deviceUUID` reports it.
	[16]u8,
	// The GPU's 8-byte LUID, as Vulkan's
	// `VkPhysicalDeviceIDProperties.deviceLUID` reports it: on Windows, its
	// DXGI adapter's.
	[8]u8,
}

// A kind of window or layer that a target presents to.
// derive(Debug)
Surface_Type :: enum {
	// A `CAMetalLayer`.
	Metal_Layer,
	// A `DirectComposition` visual or XAML swap chain panel.
	D3d12_Composition,
	// A Win32 window.
	Win32,
	// An X11 window, through Xlib.
	Xlib,
	// An X11 window, through XCB.
	Xcb,
	// A Wayland surface.
	Wayland,
	// An Android `ANativeWindow`.
	Android_Ndk,
	// An `OpenHarmony` `OHNativeWindow`.
	Ohos_Ndk,
}

// Check compatibility before a host transfers a window or layer: with `device`,
// or without the host's device when it is nil.
//
// Not part of the documented API.
surface_type_check_device :: proc(self: Surface_Type, device: ^Target_Device) -> mln_style.Error {
	presents :=
		surface_type_presents_without_device(self) if device == nil else target_device_presents_to(device, self)
	if presents {
		return nil
	}
	return mln_style.error_unsupportedf("the device presents to no %s surface", surface_type_debug_names[self])
}

// Whether a device of `backend` presents to the surfaces of this type
// on this platform, in this build.
@(require_results)
surface_type_presents_with :: proc(self: Surface_Type, backend: mln_gfx.Type) -> bool {
	windowing: bool
	switch self {
	case .Metal_Layer, .D3d12_Composition:
		windowing = false
	case .Win32:
		windowing = ODIN_OS == .Windows
	case .Xlib, .Xcb, .Wayland:
		windowing =
			(ODIN_OS == .Linux || ODIN_OS == .FreeBSD || ODIN_OS == .OpenBSD || ODIN_OS == .NetBSD) &&
			ODIN_PLATFORM_SUBTARGET != .Android
	case .Android_Ndk:
		windowing = ODIN_PLATFORM_SUBTARGET == .Android
	case .Ohos_Ndk:
		// Odin has no OpenHarmony target.
		windowing = false
	}
	switch backend {
	case .Metal:
		return HAS_METAL && self == .Metal_Layer
	case .Vulkan:
		return HAS_VULKAN && windowing
	case .Open_GL:
		// EGL presents to these windows, and on Windows WGL to Win32
		// windows.
		#partial switch self {
		case .Win32, .Xlib, .Wayland, .Android_Ndk, .Ohos_Ndk:
			return HAS_GL_WINDOW && windowing
		}
		return false
	case .Web_GPU:
		// wgpu's Vulkan backend makes no OpenHarmony surface, and this
		// build has no wgpu GLES backend.
		return HAS_NATIVE_WEBGPU && windowing && self != .Ohos_Ndk
	case .D3_D12:
		return HAS_D3D12 && (self == .Win32 || self == .D3d12_Composition)
	}
	return false
}

// Check availability before adopting a replacement window or layer.
//
// Not part of the documented API.
surface_type_check_available :: proc(self: Surface_Type) -> mln_style.Error {
	if surface_type_presents_with_any(self) {
		return nil
	}
	return mln_style.error_unsupportedf("this build presents to no %s surface", surface_type_debug_names[self])
}

// Whether a device of any backend of this build presents to the
// surfaces of this type.
@(require_results)
surface_type_presents_with_any :: proc(self: Surface_Type) -> bool {
	for backend in ([5]mln_gfx.Type{.Metal, .Vulkan, .D3_D12, .Open_GL, .Web_GPU}) {
		if surface_type_presents_with(self, backend) {
			return true
		}
	}
	return false
}

// Whether a session of this build presents to the surfaces of this
// type without the host's device: on the device that a surface session
// makes when it gets none.
@(require_results)
surface_type_presents_without_device :: proc(self: Surface_Type) -> bool {
	if self == .Metal_Layer {
		return surface_type_presents_with(self, .Metal)
	}
	for backend in ([4]mln_gfx.Type{.Vulkan, .D3_D12, .Open_GL, .Web_GPU}) {
		if surface_type_presents_with(self, backend) {
			return true
		}
	}
	return false
}

// Whether a backend that failed with `error` is missing, so the next one
// may take its place.
@(private = "file")
missing :: proc(error: mln_style.Error) -> bool {
	return error.kind == .Unsupported
}

// A session's hold on what its `Target_Device` shares with the host: a Vulkan
// device's hold on the host's queue lock. `device_lease_revoke` ends it. Free it with
// `device_lease_destroy`, which doesn't end the hold.
//
// Not part of the documented API.
Device_Lease :: struct {
	queue: Lease_Queue, // Owned.
}

when HAS_VULKAN {
	@(private)
	Lease_Queue :: mln_vulkan.Queue_Lease
} else {
	@(private)
	Lease_Queue :: struct {} // placeholder: has_vulkan
}

// Ends the hold: the leased device calls the host's queue lock no more,
// and lets go of it.
//
// Not part of the documented API.
device_lease_revoke :: proc(self: ^Device_Lease) {
	// Only a Vulkan device holds the host's queue lock.
	when HAS_VULKAN {
		mln_vulkan.queue_lease_revoke(&self.queue)
	}
}

// Not part of the documented API.
device_lease_destroy :: proc(self: ^Device_Lease) {
	when HAS_VULKAN {
		mln_vulkan.queue_lease_destroy(&self.queue)
	}
	self^ = {}
}

// The device for one session, and the session's lease on it, which
// ends the session's hold on what the device shares with the host when
// the session lets go of the device without dropping it: an abandon
// that keeps its graphics objects. Takes ownership of `self`, which moves to
// `device`.
//
// Not part of the documented API.
@(require_results)
target_device_lease :: proc(self: Target_Device) -> (device: Target_Device, lease: Device_Lease) {
	when HAS_VULKAN {
		if vulkan, ok := self.(Target_Device_Vulkan); ok {
			defer mln_vulkan.device_destroy(&vulkan)
			leased, queue := mln_vulkan.device_lease(&vulkan)
			return leased, {queue = queue}
		}
	}
	return self, {}
}

// Why the device was lost, once it is, or nil: the failure of the sessions
// that render on it. OpenGL devices and a browser's WebGPU device never
// report one. The error lives in temp memory.
//
// Not part of the documented API.
@(require_results)
target_device_lost :: proc(self: ^Target_Device) -> mln_style.Error {
	#partial switch &device in self {
	case Target_Device_Metal:
		when HAS_METAL {
			if message, ok := mln_mtl.device_lost(&device).?; ok {
				return mln_style.error_target_lost(message)
			}
		}
	case Target_Device_Vulkan:
		when HAS_VULKAN {
			if message, ok := mln_vulkan.device_lost(&device).?; ok {
				return mln_style.error_target_lost(message)
			}
		}
	case Target_Device_D3d12:
		when HAS_D3D12 {
			if reason, removed := mln_d3d12.device_removed_reason(&device).?; removed {
				return mln_style.error_target_lost(reason)
			}
		}
	case Target_Device_Web_Gpu:
		when HAS_WEBGPU {
			if reason, lost := mln_webgpu.device_lost(&device); lost {
				return mln_style.error_target_lost(reason)
			}
		}
	}
	return nil
}

// Whether an abandon keeps a session's graphics objects on the device
// until the process exits, which only a detach frees: OpenGL's and
// WebGPU's, as the C API promises, since only the session's own thread
// may destroy them, and the host's graphics objects behind them may be
// going away.
//
// Not part of the documented API.
@(require_results)
target_device_abandon_keeps_graphics :: proc(self: ^Target_Device) -> bool {
	switch _ in self {
	case Target_Device_Web_Gpu, Target_Device_Gl:
		return true
	case Target_Device_Metal, Target_Device_Vulkan, Target_Device_D3d12:
	}
	return false
}

// The library's device, on the platform's native backend: Metal on
// Apple's platforms, and Vulkan elsewhere, then D3D12 on Windows, or
// OpenGL where there is neither, and last WebGPU (wgpu) in a build with
// the `webgpu` feature. With no adapter specified, Android prefers
// OpenGL ES on GPUs known to lose the Vulkan device.
//
// A backend that can't name the GPU that
// `options` names is skipped: only Vulkan names one by UUID, and only
// Vulkan and D3D12 by LUID. OpenGL lists one GPU, the one its
// display renders on, at index 0.
// So is OpenGL where it can't render with `options.gl_api`.
//
// Fails with `mln_style.Error_Kind.Not_Found` when
// the options name no GPU, with
// `mln_style.Error_Kind.Unsupported` when no backend has a
// GPU or in the browser, where a session renders on the page's device,
// and with `mln_style.Error_Kind.Failed` when the GPU
// can't create the device.
//
// Returns memory from `allocator`; free with `target_device_destroy`.
target_device_make :: proc(
	options: Device_Options,
	allocator := context.allocator,
) -> (
	device: Target_Device,
	err: mln_style.Error,
) {
	err = mln_style.error_unsupported("this build has no backend")
	for backend in target_device_native_order(options) {
		made, made_err := target_device_with_backend(backend, options, allocator)
		if made_err == nil {
			return made, nil
		}
		if !missing(made_err) {
			return {}, made_err
		}
		err = made_err
	}
	return {}, err
}

// The library's device on `backend`.
//
// Fails as `target_device_make` does, and with
// `mln_style.Error_Kind.Unsupported` for a backend that
// isn't in this build or on this platform.
//
// In the browser, only OpenGL's: the browser makes a WebGPU device
// asynchronously.
//
// Returns memory from `allocator`; free with `target_device_destroy`.
target_device_with_backend :: proc(
	backend: mln_gfx.Type,
	options: Device_Options,
	allocator := context.allocator,
) -> (
	device: Target_Device,
	err: mln_style.Error,
) {
	#partial switch backend {
	case .Metal:
		when HAS_METAL {
			return create_device(options.adapter, options.power_preference, allocator)
		}
	case .Vulkan:
		when HAS_VULKAN {
			return vulkan_create_device(options.adapter, options.power_preference, allocator)
		}
	case .D3_D12:
		when HAS_D3D12 {
			return d3d12_create_device(options.adapter, options.power_preference, allocator)
		}
	case .Open_GL:
		when HAS_GL_DEVICE {
			return gl_create_device(options, allocator)
		} else when HAS_WEBGL {
			if options.adapter == nil {
				return mln_gl.device_make(options.power_preference), nil
			}
		}
	}
	return {}, mln_style.error_unsupportedf("this build has no %s backend", mln_gfx.type_debug_names[backend])
}

// The kinds of sync with which the host can wait for a frame of `ring`
// on the device, and with which a session waits for the host's reads.
//
// Fails with `mln_style.Error_Kind.Unsupported` when the
// device can't render into the ring: one of another backend, or one the
// device lacks a feature for.
target_device_borrowed_sync_kinds :: proc(
	self: ^Target_Device,
	ring: ^Borrowed_Ring,
) -> (
	plan: mln_gfx.Sync_Plan,
	err: mln_style.Error,
) {
	#partial switch &device in self {
	case Target_Device_Metal:
		when HAS_METAL {
			if textures, ok := &ring.kind.(Ring_Kind_Metal); ok {
				return borrowed_sync_kinds(&device, textures)
			}
		}
	case Target_Device_Vulkan:
		when HAS_VULKAN {
			if images, ok := &ring.kind.(Ring_Kind_Vulkan); ok {
				return vulkan_borrowed_sync_kinds(&device, images)
			}
		}
	case Target_Device_D3d12:
		when HAS_D3D12 {
			if textures, ok := &ring.kind.(Ring_Kind_D3d12); ok {
				return d3d12_borrowed_sync_kinds(&device, textures)
			}
		}
	case Target_Device_Web_Gpu:
		when HAS_WEBGPU {
			if textures, ok := &ring.kind.(Ring_Kind_Web_Gpu); ok {
				return webgpu_borrowed_sync_kinds(textures)
			}
		}
	case Target_Device_Gl:
		when HAS_GL {
			if _, ok := ring.kind.(Ring_Kind_Gl); ok {
				return gl_borrowed_sync_kinds(&device)
			}
		}
	}
	err = mln_style.error_unsupportedf(
		"a %s device renders into no ring of %s textures",
		mln_gfx.type_debug_names[target_device_backend(self)],
		mln_gfx.type_debug_names[borrowed_ring_backend(ring)],
	)
	return {}, err
}

// The formats of the depth textures that a borrowed ring takes on the
// device.
@(require_results)
target_device_depth_stencil_formats :: proc(self: ^Target_Device) -> mln_gfx.Depth_Stencil_Formats {
	#partial switch &device in self {
	case Target_Device_Metal:
		when HAS_METAL {
			return mln_mtl.BORROWED_TEXTURES_DEPTH_STENCIL_FORMATS
		}
	case Target_Device_Vulkan:
		when HAS_VULKAN {
			return mln_vulkan.device_depth_stencil_formats(&device)
		}
	case Target_Device_D3d12:
		when HAS_D3D12 {
			return mln_d3d12.BORROWED_TEXTURES_DEPTH_STENCIL_FORMATS
		}
	case Target_Device_Web_Gpu:
		when HAS_WEBGPU {
			return mln_webgpu.borrowed_textures_depth_stencil_formats(&device)
		}
	case Target_Device_Gl:
		when HAS_GL {
			if !HAS_WEBGL || mln_gl.device_is_host(&device) {
				return mln_gl.BORROWED_TEXTURES_DEPTH_STENCIL_FORMATS
			}
		}
	}
	return mln_gfx.DEPTH_STENCIL_FORMATS_NONE
}

// The kinds of `target_device_export_kinds` whose rings also
// share each frame's depth texture, when they keep depth: only
// `mln_gfx.Export_Kind.Opaque_Fd`, since an `IOSurface`, a dmabuf or an
// Android hardware buffer holds no depth format. A ring of those keeps its
// depth on the device.
@(require_results)
target_device_depth_export_kinds :: proc(self: ^Target_Device) -> mln_gfx.Export_Kinds {
	#partial switch &device in self {
	case Target_Device_Vulkan:
		when HAS_VULKAN {
			return mln_vulkan.device_depth_export_kinds(&device)
		}
	}
	return mln_gfx.EXPORT_KINDS_NONE
}

// The kinds of exported ring that sessions on the device share their
// images in: those that the device has exported an image of.
@(require_results)
target_device_export_kinds :: proc(self: ^Target_Device) -> mln_gfx.Export_Kinds {
	#partial switch &device in self {
	case Target_Device_Metal:
		when HAS_METAL {
			return mln_mtl.export_kinds(&device)
		}
	case Target_Device_Vulkan:
		when HAS_VULKAN {
			return mln_vulkan.device_export_kinds(&device)
		}
	case Target_Device_D3d12:
		when HAS_D3D12 {
			return mln_d3d12.device_export_kinds(&device)
		}
	case Target_Device_Gl:
		when HAS_NATIVE_GL {
			return mln_gl.export_kinds(&device)
		}
	}
	return mln_gfx.EXPORT_KINDS_NONE
}

// The kind that a session on the device shares `ring`'s images in, and
// the kinds of sync with which the host can wait for a frame and a
// session for the host's reads.
//
// Fails with `mln_style.Error_Kind.Unsupported` when the
// device exports none of the ring's kinds.
target_device_export_plan :: proc(
	self: ^Target_Device,
	ring: ^mln_gfx.Exported_Ring,
) -> (
	plan: mln_gfx.Export_Plan,
	err: mln_style.Error,
) {
	#partial switch &device in self {
	case Target_Device_Metal:
		when HAS_METAL {
			return export_plan(&device, ring)
		}
	case Target_Device_Vulkan:
		when HAS_VULKAN {
			return vulkan_export_plan(&device, ring)
		}
	case Target_Device_D3d12:
		when HAS_D3D12 {
			return d3d12_export_plan(&device, ring)
		}
	case Target_Device_Gl:
		when HAS_NATIVE_GL {
			return gl_export_plan(&device, ring)
		}
	}
	err = mln_style.error_unsupportedf(
		"a %s device exports no ring",
		mln_gfx.type_debug_names[target_device_backend(self)],
	)
	return {}, err
}

// The kinds of sync with which the host can wait for an exported
// ring's frame and a session for the host's reads, on a device that
// exports a ring.
@(require_results)
target_device_export_sync_kinds :: proc(self: ^Target_Device) -> mln_gfx.Sync_Plan {
	if target_device_export_kinds(self) == {} {
		return {}
	}
	#partial switch &device in self {
	case Target_Device_Metal:
		when HAS_METAL {
			return mln_mtl.sync_kinds(&device)
		}
	case Target_Device_Vulkan:
		when HAS_VULKAN {
			return mln_vulkan.sync_kinds(&device)
		}
	case Target_Device_D3d12:
		when HAS_D3D12 {
			return mln_d3d12.sync_kinds()
		}
	case Target_Device_Gl:
		when HAS_NATIVE_GL {
			return mln_gl.sync_kinds(&device)
		}
	}
	return {}
}

// The library's device for `ring`: on the first of `target_device_make`'s
// backends whose device exports one of the ring's kinds.
//
// Fails with `mln_style.Error_Kind.Unsupported` when no
// backend's device does, and as `target_device_make` does.
//
// Returns memory from `allocator`; free with `target_device_destroy`.
target_device_for_exported_ring :: proc(
	ring: ^mln_gfx.Exported_Ring,
	allocator := context.allocator,
) -> (
	device: Target_Device,
	err: mln_style.Error,
) {
	err = mln_style.error_unsupported("no backend of this build exports the ring's kinds of image")
	options := DEVICE_OPTIONS_DEFAULT
	for backend in target_device_native_order(options) {
		made, made_err := target_device_with_backend(backend, options, allocator)
		if made_err != nil {
			if missing(made_err) {
				continue
			}
			return {}, made_err
		}
		_, plan_err := target_device_export_plan(&made, ring)
		if plan_err == nil {
			return made, nil
		}
		err = plan_err
		target_device_destroy(&made)
	}
	return {}, err
}

// Whether sessions on the device present to the host's own surfaces:
// a Vulkan device's `VkSurfaceKHR`s, or the `EGLSurface`s of an OpenGL
// device that wraps the host's context.
@(require_results)
target_device_presents_to_host_surfaces :: proc(self: ^Target_Device) -> bool {
	#partial switch &device in self {
	case Target_Device_Vulkan:
		when HAS_VULKAN {
			return mln_vulkan.device_presents(&device)
		}
	case Target_Device_Gl:
		when HAS_NATIVE_GL {
			return mln_gl.device_is_host(&device)
		}
	}
	return false
}

// Whether sessions on the device present to the surfaces of
// `surface`'s type: a Vulkan device's instance needs the type's surface
// extension, which the loader may lack.
@(require_results)
target_device_presents_to :: proc(self: ^Target_Device, surface: Surface_Type) -> bool {
	if !surface_type_presents_with(surface, target_device_backend(self)) {
		return false
	}
	#partial switch &device in self {
	case Target_Device_Vulkan:
		when HAS_VULKAN {
			extension, ok := vulkan_surface_extension(surface)
			return ok && mln_vulkan.device_presents_through(&device, extension)
		}
	}
	return true
}

// The backends `target_device_make` tries, in order. Vulkan comes before
// D3D12 on Windows, as it renders frames faster on the GPUs measured. Static.
@(private = "file")
target_device_native_order :: proc(options: Device_Options) -> []mln_gfx.Type {
	when ODIN_PLATFORM_SUBTARGET == .Android && HAS_VULKAN && HAS_GL_DEVICE {
		if options.adapter == nil && options.gl_api == .Gles && mln_vulkan.prefers_gles(options.power_preference) {
			@(static, rodata)
			gles_first := [?]mln_gfx.Type{.Open_GL, .Vulkan, .Web_GPU}
			return gles_first[:]
		}
	}
	when ODIN_OS == .Darwin && ODIN_PLATFORM_SUBTARGET == .Default {
		@(static, rodata)
		order := [?]mln_gfx.Type{.Metal, .Vulkan, .Open_GL, .Web_GPU}
	} else when ODIN_OS == .Darwin {
		@(static, rodata)
		order := [?]mln_gfx.Type{.Metal, .Web_GPU}
	} else when ODIN_OS == .Windows {
		@(static, rodata)
		order := [?]mln_gfx.Type{.Vulkan, .D3_D12, .Open_GL, .Web_GPU}
	} else {
		@(static, rodata)
		order := [?]mln_gfx.Type{.Vulkan, .Open_GL, .Web_GPU}
	}
	return order[:]
}

// The backend the device is of.
@(require_results)
target_device_backend :: proc(self: ^Target_Device) -> mln_gfx.Type {
	switch _ in self {
	case Target_Device_Web_Gpu:
		return .Web_GPU
	case Target_Device_Metal:
		return .Metal
	case Target_Device_Vulkan:
		return .Vulkan
	case Target_Device_D3d12:
		return .D3_D12
	case Target_Device_Gl:
		return .Open_GL
	}
	return {}
}

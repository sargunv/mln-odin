package mln_gfx

import "base:intrinsics"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "mln:support"

// The interface a GPU backend implements: resources the backend owns and
// the caller names by id, objects prepared from them, and draws.
//
// A `Gpu` keeps each kind of resource in a slot map keyed by its id, so a
// resource holds no pointer back to the backend, and the caller decides
// when one goes. What a draw reads is prepared ahead of it, and checked
// then: a `Shader_Id`'s pipelines (`gpu_create_pipeline`), the buffers
// and textures it binds (`gpu_create_bindings`) and its vertex and
// index buffers (`gpu_create_geometry`). A `Draw` names one of each,
// between `gpu_begin_pass` and `gpu_end_pass`, and the backend
// records it at once.
//
// Bindings use the shaders' own numbering: a buffer binds at the id the
// program declares it at, or the engine's (shaders_bindings.odin), and a
// texture and a vertex attribute at the slot and location the program
// declares them at (`Program`). Each backend maps them to its own slots,
// groups, descriptor sets or shader locations.
//
// `Gpu` itself is in gpu_2.odin.

// Why a `Gpu` call failed; nil is success. The text of `Unsupported`,
// `Invalid` and `Out_Of_Memory` lives in temp memory: a keeper
// clones the error with `gpu_error_clone`.
Gpu_Error :: union {
	// The call named a resource this backend doesn't have: one another
	// backend made, or one already destroyed.
	Gpu_Error_Unknown_Id,
	// A destroy of a resource that live pipelines, bindings or geometry
	// were made of, which debug builds refuse.
	Gpu_Error_In_Use,
	// The backend can't make what the descriptor asks for, such as a
	// texture format the device lacks.
	Gpu_Error_Unsupported,
	// The backend rejected the call: a shader that doesn't compile, a
	// descriptor its API refuses, bindings missing a buffer their shader
	// reads, or a draw past its geometry.
	Gpu_Error_Invalid,
	// The device ran out of memory for the call. The same call may succeed
	// once memory is freed.
	Gpu_Error_Out_Of_Memory,
}
// The resource kind (`resource_id_kind`). Borrowed: static.
Gpu_Error_Unknown_Id :: distinct string
// The resource kind (`resource_id_kind`). Borrowed: static.
Gpu_Error_In_Use :: distinct string
Gpu_Error_Unsupported :: distinct string
Gpu_Error_Invalid :: distinct string
Gpu_Error_Out_Of_Memory :: distinct string

// A copy of `err` whose text lives in `allocator` (nil stays nil; a kind name
// stays static). Free it with `gpu_error_destroy`.
gpu_error_clone :: proc(err: Gpu_Error, allocator := context.allocator) -> Gpu_Error {
	switch e in err {
	case Gpu_Error_Unknown_Id:
		return e
	case Gpu_Error_In_Use:
		return e
	case Gpu_Error_Unsupported:
		return Gpu_Error_Unsupported(strings.clone(string(e), allocator))
	case Gpu_Error_Invalid:
		return Gpu_Error_Invalid(strings.clone(string(e), allocator))
	case Gpu_Error_Out_Of_Memory:
		return Gpu_Error_Out_Of_Memory(strings.clone(string(e), allocator))
	}
	return nil
}

// Frees an error `gpu_error_clone` made in `allocator` and leaves it nil.
gpu_error_destroy :: proc(err: ^Gpu_Error, allocator := context.allocator) {
	switch e in err^ {
	case Gpu_Error_Unknown_Id, Gpu_Error_In_Use:
	case Gpu_Error_Unsupported:
		delete(string(e), allocator)
	case Gpu_Error_Invalid:
		delete(string(e), allocator)
	case Gpu_Error_Out_Of_Memory:
		delete(string(e), allocator)
	}
	err^ = nil
}

// Writes the message for people; nothing for nil.
gpu_error_format :: proc(b: ^strings.Builder, err: Gpu_Error) {
	switch e in err {
	case Gpu_Error_Unknown_Id:
		strings.write_string(b, "no such ")
		strings.write_string(b, string(e))
	case Gpu_Error_In_Use:
		strings.write_string(b, "the ")
		strings.write_string(b, string(e))
		strings.write_string(b, " is in use by pipelines, bindings or geometry")
	case Gpu_Error_Unsupported:
		strings.write_string(b, "unsupported: ")
		strings.write_string(b, string(e))
	case Gpu_Error_Invalid:
		strings.write_string(b, string(e))
	case Gpu_Error_Out_Of_Memory:
		strings.write_string(b, "out of memory: ")
		strings.write_string(b, string(e))
	}
}

// Writes the error as a log field shows it: its kind and its quoted text,
// `Invalid("text")`; nothing for nil.
gpu_error_debug_format :: proc(b: ^strings.Builder, err: Gpu_Error) {
	variant, text: string
	switch e in err {
	case Gpu_Error_Unknown_Id:
		variant, text = "UnknownId", string(e)
	case Gpu_Error_In_Use:
		variant, text = "InUse", string(e)
	case Gpu_Error_Unsupported:
		variant, text = "Unsupported", string(e)
	case Gpu_Error_Invalid:
		variant, text = "Invalid", string(e)
	case Gpu_Error_Out_Of_Memory:
		variant, text = "OutOfMemory", string(e)
	case:
		return
	}
	strings.write_string(b, variant)
	strings.write_byte(b, '(')
	support.write_rust_debug_str(b, text)
	strings.write_byte(b, ')')
}

// A number of samples per pixel, its member's value the power of two.
Sample_Count :: enum u8 {
	One,
	Two,
	Four,
	Eight,
	Sixteen,
}

// The numbers of samples that a backend's render targets support.
Sample_Counts :: distinct bit_set[Sample_Count;u8]

// Whether `count` samples per pixel are in this set.
@(require_results)
sample_counts_contains :: proc(self: Sample_Counts, count: u8) -> bool {
	return intrinsics.count_ones(count) == 1 && transmute(u8)self & count != 0
}

// The highest count in this set that is no more than `requested`, or 1 where
// there is none.
@(require_results)
sample_counts_resolve :: proc(self: Sample_Counts, requested: u32) -> u8 {
	#reverse for count in self {
		if 1 << u32(count) <= requested {
			return 1 << u8(count)
		}
	}
	return 1
}

// What a backend's device allows, and how the renderer draws on it.
Caps :: struct {
	// The alignment of the offset a uniform or storage buffer binds at.
	buffer_offset_alignment:   u32,
	// The widest and tallest texture.
	max_texture_size:          u32,
	// Whether passes draw into textures of `Rgba16_Float`.
	half_float_render_targets: bool,
	clip_depth:                Clip_Depth_Range,
	// Where texel `(0, 0)` of a render target lies in NDC.
	framebuffer_origin:        Framebuffer_Origin,
	// How the renderer clears the stencil inside a pass.
	stencil_clear:             Stencil_Clear_Method,
	// Whether the device rasterizes on the CPU, as Mesa's llvmpipe and
	// lavapipe do. Their vertex pipeline runs once per instance, so an
	// instanced draw costs about as much as a draw of each instance.
	cpu_rasterizer:            bool,
	// The widest line in pixels that a pipeline of line primitives draws
	// (`Dynamic_State.line_width`): 1 on a device without wide lines.
	max_line_width:            f32,
	// Whether bindings bind `Vertex` buffers too, which shaders read as
	// storage buffers. The renderer draws the walls of fill extrusions there
	// as quads whose vertex shader reads the bucket's vertices by vertex
	// index, rather than as instances.
	binds_vertex_buffers:      bool,
	// Whether flat 2D fill and line layers clip disjoint tiles in their
	// fragment shader rather than against per-tile stencil masks. WebGPU sets
	// this so consecutive tile draws share stencil state and can be recorded
	// into `RenderBundle`s (`GPURenderBundleEncoder` cannot change stencil
	// reference values), and WebGL2 so that a frame draws no clip masks and
	// calls no `stencilFunc` for each tile; native backends keep hardware
	// stencil clipping so mobile TBDR GPUs retain full early-Z/HSR.
	shader_tile_clip:          bool,
	// The numbers of samples that color and depth-stencil render targets support.
	sample_counts:             Sample_Counts,
}

// How the renderer clears the stencil of an open pass's depth attachment.
Stencil_Clear_Method :: enum {
	// By drawing zero over every mask it drew.
	Draw,
	// With `gpu_clear_stencil`, which keeps the pass open.
	Command,
	// By ending the pass and beginning one that loads its depth and clears
	// its stencil.
	New_Pass,
}

// How a graphics API's clip space holds depth.
// derive(Debug)
Clip_Depth_Range :: enum {
	// Clip z from 0 to w: Metal, Vulkan, D3D12 and WebGPU.
	Zero_To_One,
	// Clip z from -w to w: OpenGL.
	Negative_One_To_One,
}

// Where texel `(0, 0)` of a rendered texture lies when sampled back.
Framebuffer_Origin :: enum {
	// Top-left (NDC y = +1 maps to v = 0): Metal, Vulkan, D3D12 and WebGPU.
	Top_Left,
	// Bottom-left (NDC y = -1 maps to v = 0): OpenGL and WebGL.
	Bottom_Left,
}

// How a buffer is bound.
// derive(Debug)
Buffer_Usage :: enum {
	Vertex,
	// 16-bit indices.
	Index,
	Uniform,
	Storage,
}

Buffer_Desc :: struct {
	label: string, // Borrowed: valid for the call.
	usage: Buffer_Usage,
	// The size in bytes, which the backend may round up.
	size:  u64,
}

// The texel formats of textures and render targets.
// derive(Debug)
Texture_Format :: enum {
	R8_Unorm,
	// Two 8-bit channels, red and green: the interleaved chroma of an NV12
	// video frame.
	Rg8_Unorm,
	R16_Float,
	R32_Float,
	Rgba8_Unorm,
	Rgba8_Unorm_Srgb,
	Bgra8_Unorm,
	Bgra8_Unorm_Srgb,
	Rgb10a2_Unorm,
	Rgba16_Float,
	Rgba32_Float,
	Depth16_Unorm,
	Depth32_Float,
	Depth24_Plus_Stencil8,
	Depth32_Float_Stencil8,
}

// Every format.
TEXTURE_FORMAT_ALL :: [15]Texture_Format {
	.R8_Unorm,
	.Rg8_Unorm,
	.R16_Float,
	.R32_Float,
	.Rgba8_Unorm,
	.Rgba8_Unorm_Srgb,
	.Bgra8_Unorm,
	.Bgra8_Unorm_Srgb,
	.Rgb10a2_Unorm,
	.Rgba16_Float,
	.Rgba32_Float,
	.Depth16_Unorm,
	.Depth32_Float,
	.Depth24_Plus_Stencil8,
	.Depth32_Float_Stencil8,
}

// The bytes a texel of a color format takes in `gpu_write_texture`'s data;
// not `ok` for a depth format.
@(require_results)
texture_format_bytes_per_texel :: proc(self: Texture_Format) -> (size: u32, ok: bool) {
	switch self {
	case .R8_Unorm:
		return 1, true
	case .R16_Float, .Rg8_Unorm:
		return 2, true
	case .R32_Float, .Rgba8_Unorm, .Rgba8_Unorm_Srgb, .Bgra8_Unorm, .Bgra8_Unorm_Srgb, .Rgb10a2_Unorm:
		return 4, true
	case .Rgba16_Float:
		return 8, true
	case .Rgba32_Float:
		return 16, true
	case .Depth16_Unorm, .Depth32_Float, .Depth24_Plus_Stencil8, .Depth32_Float_Stencil8:
		return {}, false
	}
	return {}, false
}

@(require_results)
texture_format_is_depth :: proc(self: Texture_Format) -> bool {
	#partial switch self {
	case .Depth16_Unorm, .Depth32_Float, .Depth24_Plus_Stencil8, .Depth32_Float_Stencil8:
		return true
	}
	return false
}

@(require_results)
texture_format_has_stencil :: proc(self: Texture_Format) -> bool {
	return self == .Depth24_Plus_Stencil8 || self == .Depth32_Float_Stencil8
}

// Whether a texture of the format can be `mipmapped`: a color format that
// every backend filters and draws into, as making its mips takes. (A
// backend may still lack a format, as GL lacks the BGRA ones.)
@(require_results)
texture_format_mipmappable :: proc(self: Texture_Format) -> bool {
	return !texture_format_is_depth(self) && !(self == .R32_Float || self == .Rgba32_Float)
}

// What a texture is used for.
Texture_Usage :: struct {
	// Shaders sample it, and `gpu_write_texture` fills it.
	sampled:       bool,
	// Passes draw into it.
	render_target: bool,
	// Its texels are copied out after a pass, for a readback.
	copy_src:      bool,
	// Its contents live only within a render pass: every pass over the
	// texture clears it when it begins and discards it when it ends, after any
	// resolve. A backend may keep it in on-chip tile memory instead of RAM.
	transient:     bool,
}

Texture_Desc :: struct {
	label:        string, // Borrowed: valid for the call.
	size:         Size,
	format:       Texture_Format,
	usage:        Texture_Usage,
	// Whether the texture has a full chain of mip levels, each half the
	// size of the one before, rounded down, to 1×1, which
	// `gpu_generate_mipmaps` fills from level 0. Passes, writes and
	// readbacks reach level 0 only. `check_mips` (gpu_validation.odin) says
	// what such a texture is.
	mipmapped:    bool,
	// Samples per pixel: 1 for a regular texture, or a count of
	// `Caps.sample_counts` for a multisampled attachment, which is a render
	// target only: neither sampled, copied from nor with mips.
	sample_count: u8,
}

// The number of mip levels of the texture: 1 without mips.
@(require_results)
texture_desc_mip_level_count :: proc(self: ^Texture_Desc) -> u32 {
	if !self.mipmapped {
		return 1
	}
	longest := max(self.size.width, self.size.height, 1)
	// The bits up to the highest set one.
	return 32 - u32(intrinsics.count_leading_zeros(longest))
}

// A shared, immutable backend-native GPU texture, which its holders name by
// its address.
//
// It is reference-counted, so that multiple style images can reference regions
// of one texture and release it (along with any attached ownership guard)
// together once no consumer holds it or has an in-flight GPU copy. Make one
// with `gpu_image_create`; share it with `support.arc_clone`; drop a reference
// with `support.arc_release`. Crosses threads.
Gpu_Image :: struct {
	using arc: support.Arc,
	source:    ^support.Arc_Erased, // Strong.
	mutex:     sync.Mutex,
	// Owners attached via `gpu_image_with_owner`, released after `source`.
	owners:    [dynamic]^support.Arc_Erased, // guarded by mutex; each Strong.
}

// Releases `source`, then each owner, in order.
@(private = "file")
gpu_image_destroy :: proc(self: ^Gpu_Image) {
	support.arc_release(self.source)
	for owner in self.owners {
		support.arc_release(owner)
	}
	delete(self.owners)
}

// Wraps a backend-native image so it can be shared across frames. Takes
// ownership of `source`: `destroy_source` (nil when `T` owns nothing) destroys
// it once the last reference goes. Returns memory from `allocator`; free with
// `support.arc_release`.
@(require_results)
gpu_image_create :: proc(
	source: $T,
	destroy_source: proc(source: ^T) = nil,
	allocator := context.allocator,
) -> ^Gpu_Image {
	source_arc := support.arc_erased_create(support.erased_make(source, destroy_source, allocator), allocator)
	return support.arc_create(
		Gpu_Image{source = source_arc, owners = make([dynamic]^support.Arc_Erased, allocator)},
		gpu_image_destroy,
		allocator,
	)
}

// Keeps `owner` alive until the last reference to this image (including any
// in-flight GPU copy submission) goes. Calling this several times keeps every
// owner; they are released after the source. A weak reference to the image
// stays valid. Takes ownership of `self` and `owner`; returns `self`.
@(require_results)
gpu_image_with_owner :: proc(self: ^Gpu_Image, owner: ^support.Arc_Erased) -> ^Gpu_Image {
	sync.mutex_lock(&self.mutex)
	append(&self.owners, owner)
	sync.mutex_unlock(&self.mutex)
	return self
}

// Borrows the underlying backend image when it has type `T`; nil otherwise.
@(require_results)
gpu_image_downcast :: proc(self: ^Gpu_Image, $T: typeid) -> ^T {
	source, _ := support.arc_erased_get(self.source, T)
	return source
}

// Non-owning reference to a `Gpu_Image`, for producer texture pools: from
// `support.arc_downgrade`; dropped with `support.weak_release`. The zero value
// never upgrades.
Weak_Gpu_Image :: support.Weak(Gpu_Image)

// Whether any consumer or in-flight GPU copy still holds the image, so that a
// producer can tell when its texture is free for reuse.
@(require_results)
weak_gpu_image_is_live :: proc(self: ^Weak_Gpu_Image) -> bool {
	return self.header != nil && support.arc_strong_count(self.header) > 0
}

// One unscaled level-zero copy between textures.
Texture_Copy :: struct {
	source: Texture_Region,
	x:      u32,
	y:      u32,
}

// What a copy reads: a texture of the same `Gpu`, whose first row is the top one
// if passes drew it, or a native image, for which the copy waits as the image
// says. The image is borrowed: valid for the call.
Copy_Source :: union #no_nil {
	Texture_Id,
	^Gpu_Image,
}

// Checks both rectangles before encoding a copy of an RGBA8 image.
texture_copy_validate :: proc(self: ^Texture_Copy, source: Size, destination: Size) -> Gpu_Error {
	if size_is_empty(self.source.size) {
		return Gpu_Error_Invalid("empty image region")
	}
	_ = texture_region_bytes_per_row(&self.source, source, .Rgba8_Unorm) or_return
	destination_region := Texture_Region {
		x    = self.x,
		y    = self.y,
		size = self.source.size,
	}
	_ = texture_region_bytes_per_row(&destination_region, destination, .Rgba8_Unorm) or_return
	return nil
}

// The texels at `x`, `y` of `size` that a write replaces.
Texture_Region :: struct {
	x:    u32,
	y:    u32,
	size: Size,
}

// Writes the region as messages show it:
// `TextureRegion { x: 0, y: 0, size: Size { width: 1, height: 1 } }`.
texture_region_debug_format :: proc(b: ^strings.Builder, region: Texture_Region) {
	strings.write_string(b, "TextureRegion { x: ")
	strings.write_uint(b, uint(region.x))
	strings.write_string(b, ", y: ")
	strings.write_uint(b, uint(region.y))
	strings.write_string(b, ", size: ")
	size_debug_format(b, region.size)
	strings.write_string(b, " }")
}

// The whole of a texture of `size`.
@(require_results)
texture_region_whole :: proc(size: Size) -> Texture_Region {
	return Texture_Region{x = 0, y = 0, size = size}
}

// The bytes in each row of this region of a texture of `size` and `format`,
// as `gpu_write_texture` takes them and `gpu_take_readback` returns them.
// Fails for a depth format, or a region past the texture's edges.
texture_region_bytes_per_row :: proc(
	self: ^Texture_Region,
	size: Size,
	format: Texture_Format,
) -> (
	bytes_per_row: int,
	err: Gpu_Error,
) {
	bytes_per_texel, has_texels := texture_format_bytes_per_texel(format)
	if !has_texels {
		return 0, Gpu_Error_Invalid(
			fmt.tprintf("%s textures have no texels to copy", texture_format_debug_names[format]),
		)
	}
	past :: proc(start: u32, length: u32, limit: u32) -> bool {
		return u64(start) + u64(length) > u64(limit)
	}
	if past(self.x, self.size.width, size.width) || past(self.y, self.size.height, size.height) {
		b := strings.builder_make(context.temp_allocator)
		texture_region_debug_format(&b, self^)
		strings.write_string(&b, " of a texture of ")
		size_debug_format(&b, size)
		return 0, Gpu_Error_Invalid(strings.to_string(b))
	}
	return int(self.size.width) * int(bytes_per_texel), nil
}

// The bytes in each row of `data` that `gpu_write_texture` writes to this
// region of a texture of `size` and `format`. Fails as
// `texture_region_bytes_per_row` does, and for `data` of another length.
texture_region_write_bytes_per_row :: proc(
	self: ^Texture_Region,
	size: Size,
	format: Texture_Format,
	data: []u8,
) -> (
	bytes_per_row: int,
	err: Gpu_Error,
) {
	bytes_per_row = texture_region_bytes_per_row(self, size, format) or_return
	expected := bytes_per_row * int(self.size.height)
	if len(data) != expected {
		return 0, Gpu_Error_Invalid(fmt.tprintf("a write of %d bytes to a region of %d", len(data), expected))
	}
	return bytes_per_row, nil
}

// Whether a vertex buffer advances per vertex or per instance.
// derive(Debug)
Vertex_Step :: enum {
	Vertex,
	Instance,
}

// An attribute of a vertex buffer: the program's attribute at `location`
// (`program_location`) reads `format` from `offset` bytes into each
// element. It is one of the program's per-vertex attributes in a
// `Vertex_Step.Vertex` buffer, and of its per-instance ones in a
// `Vertex_Step.Instance` buffer.
Vertex_Attribute :: struct {
	location: u32,
	format:   Attribute_Data_Type,
	offset:   u32,
}

// The layout of the vertex buffer in one slot. It owns `attributes`: copy it
// with `vertex_buffer_layout_clone`, free it with
// `vertex_buffer_layout_destroy`, and key a map by it through
// `vertex_buffer_layout_equal` and `vertex_buffer_layout_hash`.
Vertex_Buffer_Layout :: struct {
	// The bytes between elements.
	stride:     u32,
	step:       Vertex_Step,
	attributes: [dynamic]Vertex_Attribute, // Owned.
}

// Returns memory from `allocator`; free with `vertex_buffer_layout_destroy`.
@(require_results)
vertex_buffer_layout_clone :: proc(
	self: ^Vertex_Buffer_Layout,
	allocator := context.allocator,
) -> Vertex_Buffer_Layout {
	return Vertex_Buffer_Layout {
		stride = self.stride,
		step = self.step,
		attributes = slice.clone_to_dynamic(self.attributes[:], allocator),
	}
}

vertex_buffer_layout_destroy :: proc(self: ^Vertex_Buffer_Layout) {
	delete(self.attributes)
	self^ = {}
}

@(require_results)
vertex_buffer_layout_equal :: proc(a, b: ^Vertex_Buffer_Layout) -> bool {
	return a.stride == b.stride && a.step == b.step && slice.equal(a.attributes[:], b.attributes[:])
}

vertex_buffer_layout_hash :: proc(self: ^Vertex_Buffer_Layout, h: ^support.Hasher) {
	support.hasher_write_u32(h, self.stride)
	support.hasher_write_u64(h, u64(self.step))
	support.hasher_write_u64(h, u64(len(self.attributes)))
	for attribute in self.attributes {
		support.hasher_write_u32(h, attribute.location)
		support.hasher_write_u8(h, u8(attribute.format))
		support.hasher_write_u32(h, attribute.offset)
	}
}

// A variant of a program: what its shaders are compiled with, from the
// source the backend has registered for the program. Two keys are equal
// (`shader_key_equal`) where they compile the same shaders.
//
// It holds a reference to its named defines: copy it with
// `shader_key_clone` and free it with `shader_key_destroy`. `==` compares the
// named defines by address: a map keyed by it interns them first, or keys by
// `shader_key_hash` and `shader_key_equal`.
Shader_Key :: struct {
	program:    ^Program, // Borrowed: static.
	projection: Projection_Variant,
	uniforms:   Property_Set,
	// The program's `defines` it has, a bit by index.
	defines:    u8,
	// The defines given by name (`shader_key_with_named_define`), each
	// once, in name order; nil is none.
	named:      ^Named_Defines, // Strong.
}

// The defines given by name, which the clones of a `Shader_Key` share.
@(private)
Named_Defines :: struct {
	using arc:     support.Arc,
	named_defines: []Named_Define, // Owned, from the Arc's allocator.
}

// A define given by name, with its value (`""` for none).
@(private = "file")
Named_Define :: struct {
	name:  string, // Owned.
	value: string, // Owned.
}

// Returns memory from `allocator`; free with `named_define_destroy`.
@(private = "file")
named_define_clone :: proc(self: ^Named_Define, allocator := context.allocator) -> Named_Define {
	return Named_Define{name = strings.clone(self.name, allocator), value = strings.clone(self.value, allocator)}
}

// Frees the strings, which live in `allocator`.
@(private = "file")
named_define_destroy :: proc(self: ^Named_Define, allocator := context.allocator) {
	delete(self.name, allocator)
	delete(self.value, allocator)
	self^ = {}
}

@(private = "file")
named_define_equal :: proc(a, b: ^Named_Define) -> bool {
	return a.name == b.name && a.value == b.value
}

@(private = "file")
named_define_hash :: proc(self: ^Named_Define, h: ^support.Hasher) {
	support.hasher_write_string(h, self.name)
	support.hasher_write_string(h, self.value)
}

// What an `Invalid_Define` points at.
Invalid_Define_Data :: struct {
	// The define's name. Owned by the memory the error lives in.
	name:   string,
	// Borrowed: static.
	reason: string,
}

// Why `shader_key_with_named_define` refused a define; nil is success. The
// error lives in temp memory.
Invalid_Define :: distinct ^Invalid_Define_Data

// Writes the message for people, `invalid define "name": reason`; nothing for
// nil.
invalid_define_format :: proc(b: ^strings.Builder, err: Invalid_Define) {
	if err == nil {
		return
	}
	strings.write_string(b, "invalid define ")
	support.write_rust_debug_str(b, err.name)
	strings.write_string(b, ": ")
	strings.write_string(b, err.reason)
}

// The variant with `define` too, where the program declares it. Takes
// ownership of `self`.
@(require_results)
shader_key_with_define :: proc(self: Shader_Key, define: Define) -> Shader_Key {
	key := self
	shader_key_set_define(&key, define, true)
	return key
}

// Adds `define` if `enabled`, and removes it otherwise, where the program
// declares it. Whether the key changed.
shader_key_set_define :: proc(self: ^Shader_Key, define: Define, enabled: bool) -> bool {
	index := program_define_index(self.program, string(define)) or_return
	bit := u8(1) << uint(index)
	defines := self.defines | bit if enabled else self.defines & ~bit
	changed := defines != self.defines
	self.defines = defines
	return changed
}

// The variant with the define `name` of `value` (`""` for none) too: one
// the program declares, which has no value, or another that none of the
// engine's defines name, for a program made at run time. Giving the same
// name two different values is an error. Takes ownership of `self`, which an
// error destroys. The named defines it adds live in `allocator`.
shader_key_with_named_define :: proc(
	self: Shader_Key,
	name: string,
	value: string,
	allocator := context.allocator,
) -> (
	key: Shader_Key,
	err: Invalid_Define,
) {
	self := self
	invalid :: proc(self: ^Shader_Key, name: string, reason: string) -> Invalid_Define {
		shader_key_destroy(self)
		data := new(Invalid_Define_Data, context.temp_allocator)
		data^ = {
			name   = strings.clone(name, context.temp_allocator),
			reason = reason,
		}
		return Invalid_Define(data)
	}
	// ASCII letters, digits and `_`, not starting with a digit.
	is_identifier :: proc(name: string) -> bool {
		for i in 0 ..< len(name) {
			switch name[i] {
			case 'a' ..= 'z', 'A' ..= 'Z', '_':
			case '0' ..= '9':
				if i == 0 {
					return false
				}
			case:
				return false
			}
		}
		return name != ""
	}
	if !is_identifier(name) {
		return {}, invalid(&self, name, "not an identifier")
	}
	engine_defines := ENGINE_DEFINES
	if slice.contains(engine_defines[:], name) || strings.has_prefix(name, UNIFORM_DEFINE_PREFIX) {
		return {}, invalid(&self, name, "the engine sets it")
	}
	if strings.contains_any(value, "\n\r") {
		return {}, invalid(&self, name, "its value spans lines")
	}
	if index, declared := program_define_index(self.program, name); declared {
		if len(value) != 0 {
			return {}, invalid(&self, name, "the program declares it without a value")
		}
		self.defines |= u8(1) << uint(index)
		return self, nil
	}
	// These borrow the strings of `self` and of the arguments; the key's new
	// list copies them.
	named := make([dynamic]Named_Define, context.temp_allocator)
	if self.named != nil {
		append(&named, ..self.named.named_defines)
	}
	at, found := slice.binary_search_by(named[:], name, proc(other: Named_Define, name: string) -> slice.Ordering {
		return slice.Ordering(strings.compare(other.name, name))
	})
	if found {
		if named[at].value != value {
			return {}, invalid(&self, name, "already has a different value")
		}
		return self, nil
	}
	inject_at(&named, at, Named_Define{name = name, value = value})
	shared := support.arc_create(
		Named_Defines{named_defines = make([]Named_Define, len(named), allocator)},
		named_defines_destroy,
		allocator,
	)
	for &define, i in named {
		shared.named_defines[i] = named_define_clone(&define, allocator)
	}
	support.arc_release(self.named)
	self.named = shared
	return self, nil
}

// The properties read from uniforms, one bit per property in declaration
// order.
@(require_results)
shader_key_uniform_mask :: proc(self: ^Shader_Key) -> u32 {
	return u32(u16(self.uniforms))
}

// A define a shader compiles with, and its value: `""` for none.
Define_Value :: struct {
	name:  string,
	value: string,
}

// Each define it compiles with, by name with its value (`""` for none), in
// the order of their `NAME` or `NAME=value` text. Returns memory from
// `allocator`; free it with `delete`. Each name and value borrows the key or
// its program, or lives in temp memory.
@(require_results)
shader_key_define_values :: proc(self: ^Shader_Key, allocator := context.allocator) -> []Define_Value {
	bare :: proc(name: string) -> Define_Value {
		return {name, ""}
	}
	program := self.program
	defines := make([dynamic]Define_Value, allocator)
	if program.clip_layer_depth {
		append(&defines, bare(CLIP_LAYER_DEPTH_DEFINE))
	}
	for property, index in program.properties {
		if property_set_contains(self.uniforms, index) {
			name := strings.concatenate({UNIFORM_DEFINE_PREFIX, string(property)}, context.temp_allocator)
			append(&defines, Define_Value{name, ""})
		}
	}
	if projection_variant_is_globe(self.projection) {
		append(&defines, bare(GLOBE_DEFINE))
	}
	if projection_variant_stands(self.projection) {
		append(&defines, bare(TERRAIN_DEFINE))
	}
	for name, index in program.defines {
		if index >= DEFINE_CAPACITY {
			break
		}
		if self.defines & (u8(1) << uint(index)) != 0 {
			append(&defines, bare(name))
		}
	}
	if self.named != nil {
		for define in self.named.named_defines {
			append(&defines, Define_Value{define.name, define.value})
		}
	}
	slice.sort_by_cmp(defines[:], proc(a, b: Define_Value) -> slice.Ordering {
		a_text := define_text(a.name, a.value)
		b_text := define_text(b.name, b.value)
		for {
			x, x_ok := define_text_next(&a_text)
			y, y_ok := define_text_next(&b_text)
			switch {
			case !x_ok && !y_ok:
				return .Equal
			case !x_ok:
				return .Less
			case !y_ok:
				return .Greater
			case x != y:
				return .Less if x < y else .Greater
			}
		}
	})
	// Removes each define equal to the one before it.
	kept := 0
	for define, i in defines {
		if i > 0 && define == defines[kept - 1] {
			continue
		}
		defines[kept] = define
		kept += 1
	}
	return defines[:kept]
}

// Whether the variant reads the program's property `name` from its
// uniform.
@(private = "file")
shader_key_reads_uniform :: proc(self: ^Shader_Key, name: string) -> bool {
	index, found := program_property_index(self.program, name)
	return found && property_set_contains(self.uniforms, index)
}

// Whether the variant is one of `variants`.
@(require_results)
shader_key_includes :: proc(self: ^Shader_Key, variants: Variants) -> bool {
	switch v in variants {
	case Variants_All:
		return true
	case Variants_Standing:
		return projection_variant_stands(self.projection)
	case Variants_Per_Vertex:
		properties := len(self.program.properties)
		if properties == 0 {
			return true
		}
		for index in 0 ..< properties {
			if !property_set_contains(self.uniforms, index) {
				return true
			}
		}
		return false
	case string:
		return shader_key_defines_name(self, v)
	}
	return false
}

// Whether the variant compiles with a define of `name`
// (`shader_key_define_values`).
@(private = "file")
shader_key_defines_name :: proc(self: ^Shader_Key, name: string) -> bool {
	engine: bool
	switch name {
	case GLOBE_DEFINE:
		engine = projection_variant_is_globe(self.projection)
	case TERRAIN_DEFINE:
		engine = projection_variant_stands(self.projection)
	case CLIP_LAYER_DEPTH_DEFINE:
		engine = self.program.clip_layer_depth
	case:
		engine =
			strings.has_prefix(name, UNIFORM_DEFINE_PREFIX) &&
			shader_key_reads_uniform(self, name[len(UNIFORM_DEFINE_PREFIX):])
	}
	if engine {
		return true
	}
	if index, declared := program_define_index(self.program, name);
	   declared && self.defines & (u8(1) << uint(index)) != 0 {
		return true
	}
	if self.named != nil {
		for define in self.named.named_defines {
			if define.name == name {
				return true
			}
		}
	}
	return false
}

Shader_Key_Buffers_Iter :: struct {
	key:     ^Shader_Key, // Borrowed: valid until the iteration ends.
	buffers: Program_All_Buffers_Iter,
}

// The buffers declared by this variant, including engine blocks.
@(require_results)
shader_key_buffers :: proc(self: ^Shader_Key) -> Shader_Key_Buffers_Iter {
	return Shader_Key_Buffers_Iter{key = self, buffers = program_all_buffers(self.program)}
}

shader_key_buffers_next :: proc(it: ^Shader_Key_Buffers_Iter) -> (buffer: Program_Buffer, ok: bool) {
	for {
		buffer = program_all_buffers_next(&it.buffers) or_return
		if shader_key_includes(it.key, buffer.variants) {
			return buffer, true
		}
	}
}

Shader_Key_Textures_Iter :: struct {
	key:  ^Shader_Key, // Borrowed: valid until the iteration ends.
	// The next slot to look at.
	slot: Texture_Slot,
}

// The textures declared by this variant, at their original slots.
@(require_results)
shader_key_textures :: proc(self: ^Shader_Key) -> Shader_Key_Textures_Iter {
	return Shader_Key_Textures_Iter{key = self}
}

// The next texture, at its slot. `texture` is Borrowed: static.
shader_key_textures_next :: proc(
	it: ^Shader_Key_Textures_Iter,
) -> (
	slot: Texture_Slot,
	texture: ^Program_Texture,
	ok: bool,
) {
	textures := it.key.program.textures
	for int(it.slot) < min(MAX_TEXTURES, len(textures)) {
		slot = it.slot
		it.slot += 1
		texture = &textures[slot]
		if !program_texture_is_unused(texture) && shader_key_includes(it.key, texture.variants) {
			return slot, texture, true
		}
	}
	return {}, nil, false
}

// Whether the variant's shaders declare the program's `attribute`: not
// where it reads the property of the attribute's name from its uniform, nor
// outside the attribute's variants.
@(require_results)
shader_key_reads :: proc(self: ^Shader_Key, attribute: ^Attribute) -> bool {
	return shader_key_includes(self, attribute.variants) && !shader_key_reads_uniform(self, attribute.name)
}

// Shares the named defines. Free the result with `shader_key_destroy`.
@(require_results)
shader_key_clone :: proc(self: ^Shader_Key) -> Shader_Key {
	key := self^
	key.named = support.arc_clone(self.named)
	return key
}

shader_key_destroy :: proc(self: ^Shader_Key) {
	named := self.named
	self^ = {}
	support.arc_release(named)
}

// Compares the programs by address and the named defines by value.
@(require_results)
shader_key_equal :: proc(a, b: ^Shader_Key) -> bool {
	if a.program != b.program || a.projection != b.projection || a.uniforms != b.uniforms || a.defines != b.defines {
		return false
	}
	if a.named == nil || b.named == nil {
		return a.named == b.named
	}
	if len(a.named.named_defines) != len(b.named.named_defines) {
		return false
	}
	for &define, i in a.named.named_defines {
		if !named_define_equal(&define, &b.named.named_defines[i]) {
			return false
		}
	}
	return true
}

// Equal keys (`shader_key_equal`) hash alike.
shader_key_hash :: proc(self: ^Shader_Key, h: ^support.Hasher) {
	program_hash(self.program, h)
	support.hasher_write_u8(h, u8(self.projection))
	uniforms := u16le(u16(self.uniforms))
	support.hasher_write_bytes(h, ([^]u8)(&uniforms)[:size_of(uniforms)])
	support.hasher_write_u8(h, self.defines)
	if self.named == nil {
		support.hasher_write_u64(h, 0)
	} else {
		support.hasher_write_u64(h, 1)
		support.hasher_write_u64(h, u64(len(self.named.named_defines)))
		for &define in self.named.named_defines {
			named_define_hash(&define, h)
		}
	}
}

// Writes the key as logs show it: its fields by name, the program as its name.
shader_key_debug_format :: proc(b: ^strings.Builder, self: ^Shader_Key) {
	strings.write_string(b, "ShaderKey { program: ")
	program_debug_format(b, self.program)
	fmt.sbprintf(
		b,
		", projection: %s, uniforms: PropertySet(%d), defines: %d, named: ",
		projection_variant_debug_names[self.projection],
		u16(self.uniforms),
		self.defines,
	)
	if self.named == nil {
		strings.write_string(b, "None }")
		return
	}
	strings.write_string(b, "Some([")
	for define, i in self.named.named_defines {
		if i > 0 {
			strings.write_string(b, ", ")
		}
		strings.write_string(b, "NamedDefine { name: ")
		support.write_rust_debug_str(b, define.name)
		strings.write_string(b, ", value: ")
		support.write_rust_debug_str(b, define.value)
		strings.write_string(b, " }")
	}
	strings.write_string(b, "]) }")
}

// Iterates the bytes of `name`, then `=` and those of `value` when it isn't
// empty.
@(private = "file")
Define_Text_Iter :: struct {
	name:   string, // Borrowed: valid until the iteration ends.
	equals: string,
	value:  string, // Borrowed: valid until the iteration ends.
	index:  int,
}

// The text of the define `name` of `value`: `NAME`, or `NAME=value`.
@(private = "file")
define_text :: proc(name: string, value: string) -> Define_Text_Iter {
	equals := "" if len(value) == 0 else "="
	return Define_Text_Iter{name = name, equals = equals, value = value, index = 0}
}

@(private = "file")
define_text_next :: proc(it: ^Define_Text_Iter) -> (value: u8, ok: bool) {
	index := it.index
	switch {
	case index < len(it.name):
		value = it.name[index]
	case index < len(it.name) + len(it.equals):
		value = it.equals[index - len(it.name)]
	case index < len(it.name) + len(it.equals) + len(it.value):
		value = it.value[index - len(it.name) - len(it.equals)]
	case:
		return 0, false
	}
	it.index += 1
	return value, true
}

// The depth test and write of a pipeline. Its depth range is each draw's
// (`Dynamic_State.depth_range`).
Depth_State :: struct {
	compare: Compare_Function,
	write:   bool,
}

@(require_results)
depth_state_from_depth_mode :: proc(mode: ^Depth_Mode) -> Depth_State {
	return Depth_State{compare = mode.func, write = mode.mask == .Read_Write}
}

// The stencil test and operations of a pipeline, on both faces. The
// reference value is each draw's (`Dynamic_State.stencil_reference`).
Stencil_State :: struct {
	// The comparison, and the mask it reads through.
	test:       Test,
	write_mask: u32,
	fail:       Stencil_Op_Type,
	depth_fail: Stencil_Op_Type,
	pass:       Stencil_Op_Type,
}

// Whether the state leaves the stencil buffer alone: it always passes and
// writes nothing.
@(require_results)
stencil_state_is_disabled :: proc(self: ^Stencil_State) -> bool {
	_, always := self.test.(Test_Always)
	return always && self.write_mask == 0 && self.fail == .Keep && self.depth_fail == .Keep && self.pass == .Keep
}

@(require_results)
stencil_state_from_stencil_mode :: proc(mode: ^Stencil_Mode) -> Stencil_State {
	return Stencil_State {
		test = mode.test,
		write_mask = mode.mask,
		fail = mode.fail,
		depth_fail = mode.depth_fail,
		pass = mode.pass,
	}
}

// The fixed-function state of a pipeline.
Fixed_State :: struct {
	primitive:  Draw_Mode_Type,
	cull:       Cull_Face_Mode,
	// The blend of both color and alpha. Its constant is each draw's
	// (`Dynamic_State.blend_constant`).
	blend:      Blend_Function,
	color_mask: Mask,
	depth:      Depth_State,
	stencil:    Stencil_State,
}

// The formats and the sample count of the attachments a pipeline draws into.
Target_Formats :: struct {
	// nil for a pass without a color attachment, which only tests and
	// writes depth and stencil.
	color:         Maybe(Texture_Format),
	depth_stencil: Maybe(Texture_Format),
	// Samples per pixel of the pass's attachments, 1 without multisampling.
	sample_count:  u8,
}

// The work of a compile that a backend hands its caller to run on another
// thread (`gpu_prepare_shader`, `gpu_prepare_pipeline`). Crosses threads.
Compile_Job :: support.Job

// What `gpu_create_pipeline` makes a pipeline of.
Pipeline_Desc :: struct {
	shader:         Shader_Id,
	// The layout of each vertex buffer slot, from slot 0.
	vertex_buffers: []Vertex_Buffer_Layout, // Borrowed: valid for the call.
	state:          Fixed_State,
	targets:        Target_Formats,
}

// An owned `Pipeline_Key` equal to this descriptor. Returns memory from
// `allocator`; free with `pipeline_key_destroy`.
@(require_results)
pipeline_desc_to_key :: proc(self: Pipeline_Desc, allocator := context.allocator) -> Pipeline_Key {
	vertex_buffers := make([dynamic]Vertex_Buffer_Layout, 0, len(self.vertex_buffers), allocator)
	for &layout in self.vertex_buffers {
		append(&vertex_buffers, vertex_buffer_layout_clone(&layout, allocator))
	}
	return Pipeline_Key {
		shader = self.shader,
		vertex_buffers = vertex_buffers,
		state = self.state,
		targets = self.targets,
	}
}

// A `Pipeline_Desc` that owns its layouts. Equal keys make interchangeable
// pipelines, so a caller keeps one pipeline per key. A map keyed by it
// interns the layouts first, or keys by `pipeline_key_hash` and
// `pipeline_key_equal`.
Pipeline_Key :: struct {
	shader:         Shader_Id,
	vertex_buffers: [dynamic]Vertex_Buffer_Layout, // Owned.
	state:          Fixed_State,
	targets:        Target_Formats,
}

// The descriptor of the key. Borrowed: valid until the key changes.
@(require_results)
pipeline_key_desc :: proc(self: ^Pipeline_Key) -> Pipeline_Desc {
	return Pipeline_Desc {
		shader = self.shader,
		vertex_buffers = self.vertex_buffers[:],
		state = self.state,
		targets = self.targets,
	}
}

// Returns memory from `allocator`; free with `pipeline_key_destroy`.
@(require_results)
pipeline_key_clone :: proc(self: ^Pipeline_Key, allocator := context.allocator) -> Pipeline_Key {
	return pipeline_desc_to_key(pipeline_key_desc(self), allocator)
}

pipeline_key_destroy :: proc(self: ^Pipeline_Key) {
	support.destroy_list(&self.vertex_buffers, vertex_buffer_layout_destroy)
	self^ = {}
}

@(require_results)
pipeline_key_equal :: proc(a, b: ^Pipeline_Key) -> bool {
	if a.shader != b.shader || len(a.vertex_buffers) != len(b.vertex_buffers) {
		return false
	}
	for &layout, i in a.vertex_buffers {
		if !vertex_buffer_layout_equal(&layout, &b.vertex_buffers[i]) {
			return false
		}
	}
	return a.state == b.state && a.targets == b.targets
}

// Equal keys (`pipeline_key_equal`) hash alike.
pipeline_key_hash :: proc(self: ^Pipeline_Key, h: ^support.Hasher) {
	support.hasher_write_u32(h, self.shader.slot.idx)
	support.hasher_write_u32(h, self.shader.slot.gen)
	support.hasher_write_u32(h, self.shader.map_)
	support.hasher_write_u64(h, u64(len(self.vertex_buffers)))
	for &layout in self.vertex_buffers {
		vertex_buffer_layout_hash(&layout, h)
	}
	fixed_state_hash(self.state, h)
	texture_format_option_hash(self.targets.color, h)
	texture_format_option_hash(self.targets.depth_stencil, h)
	support.hasher_write_u8(h, self.targets.sample_count)
}

// Writes the key as logs show it: its fields by name.
pipeline_key_debug_format :: proc(b: ^strings.Builder, self: ^Pipeline_Key) {
	strings.write_string(b, "PipelineKey { shader: ")
	id_debug_format(b, "ShaderId", Id_Data(self.shader))
	strings.write_string(b, ", vertex_buffers: [")
	for &layout, i in self.vertex_buffers {
		if i > 0 {
			strings.write_string(b, ", ")
		}
		vertex_buffer_layout_debug_format(b, &layout)
	}
	strings.write_string(b, "], state: ")
	fixed_state_debug_format(b, self.state)
	strings.write_string(b, ", targets: ")
	target_formats_debug_format(b, self.targets)
	strings.write_string(b, " }")
}

// What bindings bind at one of the shaders' ids.
Bind_Group_Entry :: union #no_nil {
	// `size` bytes of `buffer` from `offset`, at uniform or storage buffer
	// id `id`. A shader reads a `Vertex` buffer as a storage buffer
	// (`Caps.binds_vertex_buffers`).
	Bind_Group_Entry_Buffer,
	// `texture`, sampled with `sampler`, at the program's texture slot
	// `slot` (`program_texture_slot`).
	Bind_Group_Entry_Texture,
}
Bind_Group_Entry_Buffer :: struct {
	id:     Buffer_Binding,
	buffer: Buffer_Id,
	offset: u64,
	size:   u64,
}
Bind_Group_Entry_Texture :: struct {
	slot:    Texture_Slot,
	texture: Texture_Id,
	sampler: Sampler_Id,
}

// What `gpu_create_bindings` makes bindings of.
Bindings_Desc :: struct {
	label:   string, // Borrowed: valid for the call.
	// The shader whose draws bind them.
	shader:  Shader_Id,
	// Everything the shader reads, each id once, and possibly more, which
	// the bindings leave out: the frame's, the layer's and the draw's
	// buffers and textures together.
	entries: []Bind_Group_Entry, // Borrowed: valid for the call.
}

// `size` bytes of `buffer` from `offset`.
Buffer_Range :: struct {
	buffer: Buffer_Id,
	offset: u64,
	size:   u64,
}

// `buffer` from `offset` to its end.
Buffer_Slice :: struct {
	buffer: Buffer_Id,
	offset: u64,
}

// The range of the buffer bound at `id`; not `ok` if none is.
@(require_results)
bindings_desc_buffer :: proc(self: ^Bindings_Desc, id: Buffer_Binding) -> (range: Buffer_Range, ok: bool) {
	for entry in self.entries {
		if buffer, is_buffer := entry.(Bind_Group_Entry_Buffer); is_buffer && buffer.id == id {
			return Buffer_Range{buffer = buffer.buffer, offset = buffer.offset, size = buffer.size}, true
		}
	}
	return {}, false
}

// The texture and sampler bound at `slot`; false if none are.
@(require_results)
bindings_desc_texture :: proc(
	self: ^Bindings_Desc,
	slot: Texture_Slot,
) -> (
	texture: Texture_Id,
	sampler: Sampler_Id,
	ok: bool,
) {
	for entry in self.entries {
		if bound, is_texture := entry.(Bind_Group_Entry_Texture); is_texture && bound.slot == slot {
			return bound.texture, bound.sampler, true
		}
	}
	return {}, {}, false
}

// A vertex buffer slot of geometry: the slice its elements start at, and
// their layout, as the pipelines that draw the geometry have it. Compare the
// layouts with `vertex_buffer_layout_equal`, not by address.
Vertex_Buffer_Binding :: struct {
	layout: ^Vertex_Buffer_Layout, // Borrowed: valid for the call.
	slice:  Buffer_Slice,
}

// What `gpu_create_geometry` makes geometry of.
Geometry_Desc :: struct {
	// The shader whose draws read it.
	shader:         Shader_Id,
	// Each vertex buffer slot, from slot 0.
	vertex_buffers: []Vertex_Buffer_Binding, // Borrowed: valid for the call.
	// The 16-bit indices, from the buffer's start.
	index_buffer:   Buffer_Id,
}

// What a pass does with an attachment's contents before it draws: keeps
// them (`Load_Op_Load`), or clears them to the value.
Load_Op :: union($T: typeid) #no_nil {
	// Keeps them.
	Load_Op_Load,
	// Clears them to the value.
	T,
}
Load_Op_Load :: struct {}

Color_Attachment :: struct {
	texture:        Texture_Id,
	load:           Load_Op(Rgba),
	// What the pass does with the texture's contents when it ends.
	store:          Store_Op,
	// The color render target of one sample that a multisampled `texture`
	// resolves into when the pass ends.
	resolve_target: Maybe(Texture_Id),
}

// What a pass does with an attachment's contents when it ends.
// derive(Debug)
Store_Op :: enum {
	// Keeps them, for what reads the attachment or loads it next.
	Store,
	// Leaves them undefined, which spares a tiled GPU writing them out to
	// memory. A pass that loads the attachment next reads undefined
	// contents.
	Discard,
}

Depth_Stencil_Attachment :: struct {
	texture:       Texture_Id,
	depth:         Load_Op(f32),
	// Ignored for a format without stencil.
	stencil:       Load_Op(u32),
	depth_store:   Store_Op,
	// Ignored for a format without stencil.
	stencil_store: Store_Op,
}

// The attachment of `texture` that clears its depth to 1 and its stencil
// to 0, and does with both as `store` says when the pass ends.
@(require_results)
depth_stencil_attachment_cleared :: proc(texture: Texture_Id, store: Store_Op) -> Depth_Stencil_Attachment {
	return Depth_Stencil_Attachment {
		texture = texture,
		depth = f32(1.0),
		stencil = u32(0),
		depth_store = store,
		stencil_store = store,
	}
}

// The attachment of `texture` that loads its depth and stencil as they are,
// and stores them when the pass ends.
@(require_results)
depth_stencil_attachment_loaded :: proc(texture: Texture_Id) -> Depth_Stencil_Attachment {
	return Depth_Stencil_Attachment {
		texture = texture,
		depth = Load_Op_Load{},
		stencil = Load_Op_Load{},
		depth_store = .Store,
		stencil_store = .Store,
	}
}

// A render pass: the attachments its draws draw into, of one size and sample
// count. Color, depth and stencil are stored or discarded as their
// `Store_Op`s say.
Pass_Desc :: struct {
	label:         string, // Borrowed: valid for the call.
	color:         Maybe(Color_Attachment),
	depth_stencil: Maybe(Depth_Stencil_Attachment),
}

// The area of the attachments that draws may write to, in pixels from the
// top left.
Scissor :: struct {
	x:      u32,
	y:      u32,
	width:  u32,
	height: u32,
}

// The whole of an attachment of `size`.
@(require_results)
scissor_whole :: proc(size: Size) -> Scissor {
	return Scissor{x = 0, y = 0, width = size.width, height = size.height}
}

// Whether the area covers no pixels.
@(require_results)
scissor_is_empty :: proc(self: Scissor) -> bool {
	return self.width == 0 || self.height == 0
}

// This area clipped to an attachment of `size`.
@(require_results)
scissor_clamp :: proc(self: Scissor, size: Size) -> Scissor {
	x := min(self.x, size.width)
	y := min(self.y, size.height)
	return Scissor{x = x, y = y, width = min(self.width, size.width - x), height = min(self.height, size.height - y)}
}

// The state of a draw that its pipeline leaves to it. Draws map clip space
// to the pass's whole attachments.
Dynamic_State :: struct {
	// The depths that clip z maps to, from near to far.
	depth_range:       Depth_Range,
	scissor:           Scissor,
	stencil_reference: u8,
	// The constant the pipeline's `Constant*` blend factors read.
	blend_constant:    Rgba,
	// The width in pixels of the lines that a pipeline of line primitives
	// draws, up to `Caps.max_line_width`.
	line_width:        f32,
}

// A draw of `index_count` of the geometry's indices from `first_index`,
// offset by `base_vertex`, for each of `instance_count` instances from
// `first_instance`. A vertex's index, as a shader reads it, includes
// `base_vertex`.
Draw :: struct {
	pipeline:       Pipeline_Id,
	bindings:       Bindings_Id,
	geometry:       Geometry_Id,
	first_index:    u32,
	index_count:    u32,
	// Apple's paravirtual GPU, that of macOS virtual machines, draws
	// nothing at a base vertex past `max(u16)`.
	base_vertex:    u16,
	first_instance: u32,
	instance_count: u32,
	// The value shaders read as `globalIndex`: the index of the draw's
	// elements in the storage buffers its bindings bind.
	global_index:   u32,
	dynamic_:       Dynamic_State `debug:"dynamic"`,
}

// Its base vertex and first instance.
@(require_results)
draw_offsets :: proc(self: ^Draw) -> Draw_Offsets {
	return Draw_Offsets{base_vertex = self.base_vertex, first_instance = self.first_instance}
}

// The vertex and the instance that a `Draw` reads its per-vertex and
// per-instance buffers from.
Draw_Offsets :: struct {
	base_vertex:    u16,
	first_instance: u32,
}

// Whether a GPU submission or readback blocks the calling thread until the
// GPU has finished the work.
// derive(Debug)
Wait :: enum {
	// Submit or poll without blocking.
	No,
	// Block until the GPU has finished, on a backend that can block.
	Until_Done,
}

@(private = "file")
named_defines_destroy :: proc(named: ^Named_Defines) {
	support.destroy_all(named.named_defines[:], named_define_destroy, named.allocator)
	delete(named.named_defines, named.allocator)
}

// Writes `Size { width: 4, height: 2 }`.
@(private = "file")
size_debug_format :: proc(b: ^strings.Builder, size: Size) {
	strings.write_string(b, "Size { width: ")
	strings.write_uint(b, uint(size.width))
	strings.write_string(b, ", height: ")
	strings.write_uint(b, uint(size.height))
	strings.write_string(b, " }")
}

// Writes `Some(<format>)`, or `None` for nil.
@(private = "file")
texture_format_option_debug_format :: proc(b: ^strings.Builder, format: Maybe(Texture_Format)) {
	support.write_rust_debug_maybe(b, format, proc(b: ^strings.Builder, format: Texture_Format) {
		strings.write_string(b, texture_format_debug_names[format])
	})
}

@(private)
target_formats_debug_format :: proc(b: ^strings.Builder, targets: Target_Formats) {
	strings.write_string(b, "TargetFormats { color: ")
	texture_format_option_debug_format(b, targets.color)
	strings.write_string(b, ", depth_stencil: ")
	texture_format_option_debug_format(b, targets.depth_stencil)
	fmt.sbprintf(b, ", sample_count: %d }", targets.sample_count)
}

@(private = "file")
vertex_buffer_layout_debug_format :: proc(b: ^strings.Builder, layout: ^Vertex_Buffer_Layout) {
	fmt.sbprintf(
		b,
		"VertexBufferLayout {{ stride: %d, step: %s, attributes: [",
		layout.stride,
		vertex_step_debug_names[layout.step],
	)
	for attribute, i in layout.attributes {
		if i > 0 {
			strings.write_string(b, ", ")
		}
		fmt.sbprintf(
			b,
			"VertexAttribute {{ location: %d, format: %s, offset: %d }}",
			attribute.location,
			attribute_data_type_debug_names[attribute.format],
			attribute.offset,
		)
	}
	strings.write_string(b, "] }")
}

@(private = "file")
fixed_state_debug_format :: proc(b: ^strings.Builder, state: Fixed_State) {
	fmt.sbprintf(
		b,
		"FixedState {{ primitive: %s, cull: CullFaceMode {{ enabled: %t, side: %s, winding: %s }}, blend: ",
		draw_mode_type_debug_names[state.primitive],
		state.cull.enabled,
		cull_face_side_type_debug_names[state.cull.side],
		cull_face_winding_type_debug_names[state.cull.winding],
	)
	write_linear_blend :: proc(b: ^strings.Builder, variant: string, blend: Linear_Blend) {
		fmt.sbprintf(
			b,
			"%s(LinearBlend {{ src_factor: %s, dst_factor: %s }})",
			variant,
			color_blend_factor_type_debug_names[blend.src_factor],
			color_blend_factor_type_debug_names[blend.dst_factor],
		)
	}
	switch blend in state.blend {
	case Blend_Function_Replace:
		strings.write_string(b, "Replace")
	case Blend_Function_Add:
		write_linear_blend(b, "Add", Linear_Blend(blend))
	case Blend_Function_Subtract:
		write_linear_blend(b, "Subtract", Linear_Blend(blend))
	case Blend_Function_Reverse_Subtract:
		write_linear_blend(b, "ReverseSubtract", Linear_Blend(blend))
	case Blend_Function_Max:
		strings.write_string(b, "Max")
	}
	fmt.sbprintf(
		b,
		", color_mask: Mask {{ r: %t, g: %t, b: %t, a: %t }}, depth: DepthState {{ compare: %s, write: %t }}",
		state.color_mask.r,
		state.color_mask.g,
		state.color_mask.b,
		state.color_mask.a,
		compare_function_debug_names[state.depth.compare],
		state.depth.write,
	)
	strings.write_string(b, ", stencil: StencilState { test: ")
	stencil := state.stencil
	mask: u32
	switch test in stencil.test {
	case Test_Never, Test_Always:
	case Test_Less:
		mask = test.mask
	case Test_Equal:
		mask = test.mask
	case Test_Less_Equal:
		mask = test.mask
	case Test_Greater:
		mask = test.mask
	case Test_Not_Equal:
		mask = test.mask
	case Test_Greater_Equal:
		mask = test.mask
	}
	// A `Test`'s variants are named as the function they compare with.
	func := test_func(stencil.test)
	strings.write_string(b, compare_function_debug_names[func])
	if func != .Never && func != .Always {
		fmt.sbprintf(b, " {{ mask: %d }}", mask)
	}
	fmt.sbprintf(
		b,
		", write_mask: %d, fail: %s, depth_fail: %s, pass: %s }} }}",
		stencil.write_mask,
		stencil_op_type_debug_names[stencil.fail],
		stencil_op_type_debug_names[stencil.depth_fail],
		stencil_op_type_debug_names[stencil.pass],
	)
}

// Hashes every field, and of a union which member it holds, then that
// member's fields.
@(private = "file")
fixed_state_hash :: proc(state: Fixed_State, h: ^support.Hasher) {
	support.hasher_write_u8(h, u8(state.primitive))
	support.hasher_write_u8(h, u8(state.cull.enabled))
	support.hasher_write_u8(h, u8(state.cull.side))
	support.hasher_write_u8(h, u8(state.cull.winding))
	linear_blend_hash :: proc(blend: Linear_Blend, h: ^support.Hasher) {
		support.hasher_write_u8(h, u8(blend.src_factor))
		support.hasher_write_u8(h, u8(blend.dst_factor))
	}
	support.hasher_write_u64(h, u64(blend_function_which(state.blend)))
	switch blend in state.blend {
	case Blend_Function_Replace, Blend_Function_Max:
	case Blend_Function_Add:
		linear_blend_hash(Linear_Blend(blend), h)
	case Blend_Function_Subtract:
		linear_blend_hash(Linear_Blend(blend), h)
	case Blend_Function_Reverse_Subtract:
		linear_blend_hash(Linear_Blend(blend), h)
	}
	support.hasher_write_u8(h, u8(state.color_mask.r))
	support.hasher_write_u8(h, u8(state.color_mask.g))
	support.hasher_write_u8(h, u8(state.color_mask.b))
	support.hasher_write_u8(h, u8(state.color_mask.a))
	support.hasher_write_u8(h, u8(state.depth.compare))
	support.hasher_write_u8(h, u8(state.depth.write))
	stencil := state.stencil
	switch test in stencil.test {
	case Test_Never:
		support.hasher_write_u64(h, 0)
	case Test_Less:
		support.hasher_write_u64(h, 1)
		support.hasher_write_u32(h, test.mask)
	case Test_Equal:
		support.hasher_write_u64(h, 2)
		support.hasher_write_u32(h, test.mask)
	case Test_Less_Equal:
		support.hasher_write_u64(h, 3)
		support.hasher_write_u32(h, test.mask)
	case Test_Greater:
		support.hasher_write_u64(h, 4)
		support.hasher_write_u32(h, test.mask)
	case Test_Not_Equal:
		support.hasher_write_u64(h, 5)
		support.hasher_write_u32(h, test.mask)
	case Test_Greater_Equal:
		support.hasher_write_u64(h, 6)
		support.hasher_write_u32(h, test.mask)
	case Test_Always:
		support.hasher_write_u64(h, 7)
	}
	support.hasher_write_u32(h, stencil.write_mask)
	support.hasher_write_u8(h, u8(stencil.fail))
	support.hasher_write_u8(h, u8(stencil.depth_fail))
	support.hasher_write_u8(h, u8(stencil.pass))
}

@(private = "file")
texture_format_option_hash :: proc(format: Maybe(Texture_Format), h: ^support.Hasher) {
	if f, ok := format.?; ok {
		support.hasher_write_u64(h, 1)
		support.hasher_write_u64(h, u64(f))
	} else {
		support.hasher_write_u64(h, 0)
	}
}

package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"

import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

// The texture that a video source's frames go into, which raster layers
// sample as they sample an image source's image.
//
// A frame in RGBA memory is written to the texture as it is. A planar YUV
// frame is drawn into it by the video frame program, which samples the
// frame's planes and turns YUV into RGB.

// The ids of the buffers and the slots of the planes that the conversion
// binds.
//
// They restate `programs_video_frame`, and
// `port__source__video_texture__const_asserts` looks them up there.
@(private = "file")
PROPS_ID :: mln_gfx.FIRST_UNIFORM_ID
@(private)
PLANE_SLOTS :: [3]mln_gfx.Texture_Slot{0, 1, 2}

// The program's location of the vertices' attribute `pos`, restated as
// `PROPS_ID` is.
@(private = "file")
POS_LOCATION :: u32(0)

when ODIN_TEST {
	// The file's constants that share their names with other files', for the
	// test that looks them up again.
	@(private)
	VIDEO_TEXTURE_PROPS_ID :: PROPS_ID
	@(private)
	VIDEO_TEXTURE_POS_LOCATION :: POS_LOCATION
}

// A rejection belongs to this renderer and frame. Another device or the
// next frame may succeed. Free it with `upload_destroy`.
@(private = "file")
Upload :: union #no_nil {
	Upload_Empty,
	// Drawn: the generation of the frame.
	u64,
	Upload_Rejected,
}

@(private = "file")
Upload_Empty :: struct {}

@(private = "file")
Upload_Rejected :: struct {
	generation: u64, // The generation of the frame.
	reason:     string, // Owned. Why.
}

// A rejection's text came from `allocator`.
@(private = "file")
upload_destroy :: proc(self: ^Upload, allocator: runtime.Allocator) {
	switch upload in self {
	case Upload_Empty, u64:
	case Upload_Rejected:
		delete(upload.reason, allocator)
	}
	self^ = Upload_Empty{}
}

// Uploads a video source's frames into the shared standalone texture owned by
// an `Image_Tile`. Free it with `video_texture_destroy`.
@(private)
Video_Texture :: struct {
	frames:    ^Frame_Slot, // Strong.
	last:      Upload, // Owned.
	converter: ^Video_Converter, // Owned; nil for none.
	// That of `last`'s text and `converter`.
	allocator: runtime.Allocator,
}

// Takes ownership of `frames`, a strong reference. Returns memory from
// `allocator`; free it with `video_texture_destroy`.
@(private, require_results)
video_texture_make :: proc(frames: ^Frame_Slot, allocator := context.allocator) -> Video_Texture {
	return {frames = frames, allocator = allocator}
}

@(private)
video_texture_destroy :: proc(self: ^Video_Texture) {
	support.arc_release(self.frames)
	video_texture_reset(self)
	self^ = {}
}

// Whether this uploader tracks the exact same `Frame_Slot`.
@(private)
video_texture_is_same_stream :: proc(self: ^Video_Texture, frames: ^Frame_Slot) -> bool {
	return self.frames == frames
}

// Resets GPU state on context loss so the next frame re-uploads cleanly.
@(private)
video_texture_reset :: proc(self: ^Video_Texture) {
	upload_destroy(&self.last, self.allocator)
	converter := self.converter
	self.converter = nil
	if converter != nil {
		video_converter_destroy(converter)
		free(converter, self.allocator)
	}
}

// Writes the slot's newest frame into `target` through `gpu`, if `target`
// doesn't hold it yet. A new texture replaces the one that `target` owns. A
// failure's text is memory from `allocator`; free the status with
// `upload_status_destroy`.
@(private)
video_texture_upload :: proc(
	self: ^Video_Texture,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	target: ^Maybe(Texture),
	allocator := context.allocator,
) -> Upload_Status {
	newest, ok, failure := frame_slot_current(self.frames)
	if reason, failed := failure.?; failed {
		return strings.clone(reason, allocator)
	}
	if !ok {
		return Upload_Status_Pending{}
	}
	defer newest_destroy(&newest)
	generation := newest.generation
	switch last in self.last {
	case Upload_Empty:
	case u64:
		if last == generation {
			return Upload_Status_Unchanged{}
		}
	case Upload_Rejected:
		if last.generation == generation {
			return strings.clone(last.reason, allocator)
		}
	}
	size := newest.frame.size
	// Publish a replacement texture only once it holds a drawable frame.
	texture: Texture
	rebound := true
	if existing, has_existing := &target.?; has_existing {
		if held := draw_context_texture(context_, existing); held != nil && held.size == size {
			texture = store_shared_clone(existing)
			rebound = false
		}
	}
	if rebound {
		frame := TEXTURE2_D_DEFAULT
		frame.render_target = true
		texture = draw_context_add_texture(context_, frame)
	}
	on_gpu := video_pixels_on_gpu(&newest.frame.pixels)
	error := video_texture_write(self, gpu, context_, &texture, newest.frame)
	// Release the decoder lease before asking for a CPU replacement.
	newest_destroy(&newest)
	if error == nil {
		upload_destroy(&self.last, self.allocator)
		self.last = generation
		replaced := target^
		target^ = texture
		if old, had := &replaced.?; had {
			store_shared_destroy(old)
		}
		return Upload_Status_Updated{rebound = rebound}
	}
	defer store_shared_destroy(&texture)
	if what, unsupported := error.(mln_gfx.Gpu_Error_Unsupported); unsupported && on_gpu {
		if first, has_fallback := frame_slot_try_refuse_gpu_frames(self.frames); has_fallback {
			if first {
				support.log_event(
					.Info,
					LOG_TARGET_RENDER,
					"Video frames go through memory",
					{"unsupported", string(what)},
				)
			}
			return Upload_Status_Pending{}
		}
	}
	reason := draw_error_message("Drawing a video frame failed", error)
	if _, out_of_memory := error.(mln_gfx.Gpu_Error_Out_Of_Memory); !out_of_memory {
		upload_destroy(&self.last, self.allocator)
		self.last = Upload_Rejected{generation, strings.clone(reason, self.allocator)}
	}
	draw_context_fail(context_, reason)
	return Upload_Status_Unchanged{}
}

@(private = "file")
video_texture_write :: proc(
	self: ^Video_Texture,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	texture: ^Texture,
	frame: ^Video_Frame,
) -> mln_gfx.Gpu_Error {
	size := frame.size
	if mln_gfx.size_is_empty(size) || max(size.width, size.height) > context_.caps.max_texture_size {
		return mln_gfx.Gpu_Error_Invalid("invalid video frame dimensions")
	}
	if frame_image, ok := &frame.pixels.(Video_Pixels_Image); ok {
		image := &frame_image.frame
		invalid := texture_size(image_frame_size(image)) != size
		if pixels, in_memory := &image.(mln_style.Premultiplied_Image); in_memory {
			invalid ||= !mln_style.bitmap_image_valid(pixels)
		}
		if invalid {
			return mln_gfx.Gpu_Error_Invalid("invalid video image")
		}
		return draw_context_upload_image_frame(context_, gpu, texture, image)
	}
	if self.converter == nil {
		self.converter = new_clone(video_converter_make(self.allocator), self.allocator)
	}
	return video_converter_convert(self.converter, gpu, context_, size, &frame.pixels, texture)
}

// The rows of `plane` with no padding between them, `row_bytes` each: a slice
// of `plane` where it has none, else a copy in temp memory.
@(private, require_results)
tight_rows :: proc(plane: ^mln_gfx.Cpu_Plane, row_bytes: int, rows: int) -> (data: []u8, err: mln_gfx.Gpu_Error) {
	short :: proc(plane: ^mln_gfx.Cpu_Plane, row_bytes: int, rows: int) -> mln_gfx.Gpu_Error {
		return mln_gfx.Gpu_Error_Invalid(
			fmt.tprintf("a video plane of %d bytes for %d rows of %d", len(plane.data), rows, row_bytes),
		)
	}
	if plane.stride < row_bytes {
		return nil, short(plane, row_bytes, rows)
	}
	before_last, too_many := intrinsics.overflow_mul(plane.stride, max(rows - 1, 0))
	needed, too_long := intrinsics.overflow_add(before_last, row_bytes)
	if too_many || too_long {
		return nil, short(plane, row_bytes, rows)
	}
	if rows == 0 || len(plane.data) < needed {
		return nil, short(plane, row_bytes, rows)
	}
	if plane.stride == row_bytes {
		return plane.data[:row_bytes * rows], nil
	}
	tight := make([dynamic]u8, 0, row_bytes * rows, context.temp_allocator)
	for row in 0 ..< rows {
		append(&tight, ..plane.data[row * plane.stride:][:row_bytes])
	}
	return tight[:], nil
}

// The size of a 4:2:0 frame's chroma planes: half the frame's, rounded up.
@(private, require_results)
chroma_size :: proc(size: mln_gfx.Size) -> mln_gfx.Size {
	return {support.div_ceil(size.width, 2), support.div_ceil(size.height, 2)}
}

// The textures a frame's planes are in for its draw. Free it with
// `planes_destroy`.
@(private = "file")
Planes :: union #no_nil {
	// Written from memory to the converter's textures.
	[dynamic]Texture, // Owned.
	// What the backend imported of a GPU frame, which goes after the draw.
	[dynamic]Owned(mln_gfx.Texture_Id), // Owned.
}

@(private = "file")
planes_destroy :: proc(self: ^Planes) {
	switch &planes in self {
	case [dynamic]Texture:
		for &texture in planes {
			store_shared_destroy(&texture)
		}
		delete(planes)
	case [dynamic]Owned(mln_gfx.Texture_Id):
		for &texture in planes {
			owned_destroy(&texture)
		}
		delete(planes)
	}
	self^ = {}
}

// The variant, pipeline and geometry of the draws of one layout, of GL ES
// external textures or not. Free it with `program_destroy`.
@(private = "file")
Program :: struct {
	layout:   mln_gfx.Plane_Layout,
	external: bool,
	shader:   mln_gfx.Shader_Id,
	geometry: Owned(mln_gfx.Geometry_Id), // Owned.
}

@(private = "file")
program_destroy :: proc(self: ^Program) {
	owned_destroy(&self.geometry)
	self^ = {}
}

// Key identifying a cached bind group for uploaded CPU plane textures.
@(private = "file")
Bindings_Key :: struct {
	shader:  mln_gfx.Shader_Id,
	props:   mln_gfx.Buffer_Id,
	sampler: mln_gfx.Sampler_Id,
	planes:  [3]Maybe(mln_gfx.Texture_Id),
}

// Free it with `cached_bindings_destroy`.
@(private = "file")
Cached_Bindings :: struct {
	key:      Bindings_Key,
	bindings: Owned(mln_gfx.Bindings_Id), // Owned.
}

@(private = "file")
cached_bindings_destroy :: proc(self: ^Cached_Bindings) {
	owned_destroy(&self.bindings)
	self^ = {}
}

// What draws a video source's frames that aren't RGBA in memory: the
// textures its frames in memory are written to, and the draw that turns
// their planes into the source's texture. Free it with
// `video_converter_destroy`.
@(private = "file")
Video_Converter :: struct {
	// Cached bindings for `planes` across frames with identical handles.
	// `video_converter_destroy` destroys it before `planes` and `props`, which
	// it was made of.
	bindings: Maybe(Cached_Bindings), // Owned.
	// The planes of frames in memory, made with the first such frame.
	planes:   [3]Maybe(Video_Converter_Plane), // Owned.
	programs: [dynamic]Program, // Owned.
	// The unit square the draws cover, and its indices.
	quad:     Maybe(Video_Converter_Quad), // Owned.
	props:    Maybe(Buffer), // Owned.
}

// The texture of a plane of frames in memory, and what it was last written as.
@(private = "file")
Video_Converter_Plane :: struct {
	texture: Texture, // Owned.
	format:  mln_gfx.Texture_Format,
	size:    mln_gfx.Size,
}

// The buffers of the unit square.
@(private = "file")
Video_Converter_Quad :: struct {
	vertices: Buffer, // Owned.
	indices:  Buffer, // Owned.
}

// The vertex layout of the square: a corner of the unit square in two
// shorts. Returns memory from `allocator`; free it with
// `mln_gfx.vertex_buffer_layout_destroy`.
@(private = "file", require_results)
layout :: proc(allocator := context.allocator) -> mln_gfx.Vertex_Buffer_Layout {
	attributes := []mln_gfx.Vertex_Attribute{{location = POS_LOCATION, format = .Short2, offset = 0}}
	return {stride = 4, step = .Vertex, attributes = slice.clone_to_dynamic(attributes, allocator)}
}

// How the conversion samples the planes: linearly, which the chroma
// planes of half the frame's size need, and clamped at the edges.
@(private = "file")
PLANE_SAMPLER :: mln_gfx.Sampler_State {
	filter         = .Linear,
	wrap_u         = .Clamp,
	wrap_v         = .Clamp,
	max_anisotropy = 1,
}

// Returns memory from `allocator`; free it with `video_converter_destroy`.
@(private = "file", require_results)
video_converter_make :: proc(allocator := context.allocator) -> Video_Converter {
	return {programs = make([dynamic]Program, allocator)}
}

// Destroys the bindings before the textures and buffers they were made of.
@(private = "file")
video_converter_destroy :: proc(self: ^Video_Converter) {
	if cached, ok := &self.bindings.?; ok {
		cached_bindings_destroy(cached)
	}
	for &entry in self.planes {
		if plane, ok := &entry.?; ok {
			store_shared_destroy(&plane.texture)
		}
	}
	support.destroy_list(&self.programs, program_destroy)
	if quad, ok := &self.quad.?; ok {
		buffer_destroy(&quad.vertices)
		buffer_destroy(&quad.indices)
	}
	if props, ok := &self.props.?; ok {
		buffer_destroy(props)
	}
	self^ = {}
}

// Draws the frame of `size` with `pixels` into `target`, an RGBA
// texture of the context's store, at the frame's size. The backend
// holds a decoder frame until the GPU finishes reading it. Fails with
// `mln_gfx.Gpu_Error_Unsupported` for a GPU frame the backend doesn't import.
@(private = "file")
video_converter_convert :: proc(
	self: ^Video_Converter,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	size: mln_gfx.Size,
	pixels: ^Video_Pixels,
	target: ^Texture,
) -> mln_gfx.Gpu_Error {
	chroma := chroma_size(size)
	layout_: mln_gfx.Plane_Layout
	color: mln_gfx.Yuv_Color
	external: bool
	planes: Planes
	defer planes_destroy(&planes)
	switch &source in pixels {
	case Video_Pixels_Nv12:
		luma := tight_rows(&source.y, int(size.width), int(size.height)) or_return
		interleaved := tight_rows(&source.uv, int(chroma.width) * 2, int(chroma.height)) or_return
		planes = make([dynamic]Texture, 0, 2, context.temp_allocator)
		uploaded, _ := &planes.([dynamic]Texture)
		append(uploaded, video_converter_upload(self, gpu, context_, 0, .R8_Unorm, size, luma) or_return)
		append(uploaded, video_converter_upload(self, gpu, context_, 1, .Rg8_Unorm, chroma, interleaved) or_return)
		layout_, color, external = .Nv12, source.color, false
	case Video_Pixels_I420:
		width, height := int(chroma.width), int(chroma.height)
		luma := tight_rows(&source.y, int(size.width), int(size.height)) or_return
		planes = make([dynamic]Texture, 0, 3, context.temp_allocator)
		uploaded, _ := &planes.([dynamic]Texture)
		append(uploaded, video_converter_upload(self, gpu, context_, 0, .R8_Unorm, size, luma) or_return)
		cb := tight_rows(&source.u, width, height) or_return
		append(uploaded, video_converter_upload(self, gpu, context_, 1, .R8_Unorm, chroma, cb) or_return)
		cr := tight_rows(&source.v, width, height) or_return
		append(uploaded, video_converter_upload(self, gpu, context_, 2, .R8_Unorm, chroma, cr) or_return)
		layout_, color, external = .I420, source.color, false
	case ^mln_gfx.Gpu_Image:
		imported := mln_gfx.gpu_import_sampled_planes(gpu, source, context.temp_allocator) or_return
		owned := make([dynamic]Owned(mln_gfx.Texture_Id), 0, len(imported.planes), context.temp_allocator)
		for id in imported.planes {
			append(&owned, draw_context_own(context_, id, nil))
		}
		planes = owned
		layout_, color, external = imported.layout, imported.color, imported.external
	case Video_Pixels_Image:
		return mln_gfx.Gpu_Error_Unsupported("this kind of video frame")
	}
	cache_bindings: bool
	plane_ids := make([dynamic]mln_gfx.Texture_Id, context.temp_allocator)
	switch &held in planes {
	case [dynamic]Texture:
		cache_bindings = true
		for &texture in held {
			id, _ := draw_context_texture_binding(context_, gpu, &texture, PLANE_SAMPLER) or_return
			append(&plane_ids, id)
		}
	case [dynamic]Owned(mln_gfx.Texture_Id):
		cache_bindings = false
		for &texture in held {
			append(&plane_ids, texture.id)
		}
	}
	if texture := draw_context_texture(context_, target); texture != nil {
		texture2_d_set_size(texture, size)
	}
	target_id := draw_context_create_texture(context_, gpu, target) or_return
	return video_converter_draw(
		self,
		gpu,
		context_,
		size,
		layout_,
		external,
		color,
		plane_ids[:],
		cache_bindings,
		target_id,
	)
}

// Plane `index`'s texture of `format` and `size`, holding `data`: a new handle,
// which the caller destroys.
@(private = "file", require_results)
video_converter_upload :: proc(
	self: ^Video_Converter,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	index: int,
	format: mln_gfx.Texture_Format,
	size: mln_gfx.Size,
	data: []u8,
) -> (
	plane: Texture,
	err: mln_gfx.Gpu_Error,
) {
	if self.planes[index] == nil {
		texture := TEXTURE2_D_DEFAULT
		texture.format = format
		self.planes[index] = Video_Converter_Plane{draw_context_add_texture(context_, texture), format, size}
	}
	entry, _ := &self.planes[index].?
	if entry.format != format || entry.size != size {
		if cached, ok := &self.bindings.?; ok {
			cached_bindings_destroy(cached)
		}
		self.bindings = nil
		entry.format = format
		entry.size = size
	}
	if texture := draw_context_texture(context_, &entry.texture); texture != nil {
		texture2_d_set_format(texture, format)
	}
	draw_context_upload_texture_data(context_, gpu, &entry.texture, data, size) or_return
	return store_shared_clone(&entry.texture), nil
}

// Draws `planes`, of `layout_` in `color` (as GL ES external textures if
// `external`), into `target`, of `size`.
@(private = "file")
video_converter_draw :: proc(
	self: ^Video_Converter,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	size: mln_gfx.Size,
	layout_: mln_gfx.Plane_Layout,
	external: bool,
	color: mln_gfx.Yuv_Color,
	planes: []mln_gfx.Texture_Id,
	cache_bindings: bool,
	target: mln_gfx.Texture_Id,
) -> mln_gfx.Gpu_Error {
	expected_planes := mln_gfx.plane_layout_plane_count(layout_)
	if len(planes) != expected_planes {
		return mln_gfx.Gpu_Error_Invalid(
			fmt.tprintf(
				"expected %d video planes for %s, got %d",
				expected_planes,
				mln_gfx.plane_layout_debug_names[layout_],
				len(planes),
			),
		)
	}
	props_block := Video_Frame_Props_UBO {
		to_rgb = mln_gfx.yuv_color_to_rgb_rows(color),
		size   = {f32(size.width), f32(size.height)},
	}
	data := mem.ptr_to_bytes(&props_block)
	if buffer, made := &self.props.?; made {
		resources_device_write(&context_.device, gpu, buffer, data) or_return
	} else {
		self.props = resources_device_buffer(&context_.device, gpu, .Uniform, data) or_return
	}
	if self.quad == nil {
		vertices := [4][2]i16{{0, 0}, {1, 0}, {0, 1}, {1, 1}}
		indices := render_static_data_quad_triangle_indices(context.temp_allocator)
		device := &context_.device
		corners := resources_device_buffer(device, gpu, .Vertex, slice.reinterpret([]u8, vertices[:])) or_return
		triangles, err := resources_device_buffer(device, gpu, .Index, slice.reinterpret([]u8, indices[:]))
		if err != nil {
			buffer_destroy(&corners)
			return err
		}
		self.quad = Video_Converter_Quad{corners, triangles}
	}
	props, has_props := &self.props.?
	quad, has_quad := &self.quad.?
	if !has_props || !has_quad {
		return mln_gfx.Gpu_Error_Invalid("the video frame program's buffers weren't made")
	}
	index := len(self.programs)
	for &program, i in self.programs {
		if program.layout == layout_ && program.external == external {
			index = i
			break
		}
	}
	if index == len(self.programs) {
		made := video_converter_program(gpu, context_, layout_, external, &quad.vertices, &quad.indices) or_return
		append(&self.programs, made)
	}
	program := &self.programs[index]

	sampler := draw_context_sampler(context_, gpu, PLANE_SAMPLER) or_return
	make_bindings :: proc(
		gpu: ^mln_gfx.Gpu,
		context_: ^Draw_Context,
		shader: mln_gfx.Shader_Id,
		props: ^Buffer,
		planes: []mln_gfx.Texture_Id,
		sampler: mln_gfx.Sampler_Id,
	) -> (
		bindings: Owned(mln_gfx.Bindings_Id),
		err: mln_gfx.Gpu_Error,
	) {
		entries := entries_make()
		entries_push(
			&entries,
			mln_gfx.Bind_Group_Entry_Buffer{id = PROPS_ID, buffer = props.id, offset = 0, size = u64(props.size)},
		)
		for slot, i in PLANE_SLOTS {
			if i == len(planes) {
				break
			}
			entries_push(
				&entries,
				mln_gfx.Bind_Group_Entry_Texture{slot = slot, texture = planes[i], sampler = sampler},
			)
		}
		id := mln_gfx.gpu_create_bindings(
			gpu,
			&{label = "video frame", shader = shader, entries = entries_as_slice(&entries)},
		) or_return
		return draw_context_own(context_, id, nil), nil
	}
	ephemeral_bindings: Owned(mln_gfx.Bindings_Id)
	defer owned_destroy(&ephemeral_bindings)
	bindings_id: mln_gfx.Bindings_Id
	if cache_bindings {
		key := Bindings_Key {
			shader  = program.shader,
			props   = props.id,
			sampler = sampler,
		}
		for id, i in planes {
			key.planes[i] = id
		}
		if cached, ok := &self.bindings.?; ok && cached.key == key {
			bindings_id = cached.bindings.id
		} else {
			owned := make_bindings(gpu, context_, program.shader, props, planes, sampler) or_return
			bindings_id = owned.id
			if ok {
				cached_bindings_destroy(cached)
			}
			self.bindings = Cached_Bindings {
				key      = key,
				bindings = owned,
			}
		}
	} else {
		ephemeral_bindings = make_bindings(gpu, context_, program.shader, props, planes, sampler) or_return
		bindings_id = ephemeral_bindings.id
	}
	unblended := mln_gfx.COLOR_MODE_UNBLENDED
	depth, stencil := mln_gfx.DEPTH_MODE_DISABLED, mln_gfx.STENCIL_MODE_DISABLED
	key := mln_gfx.Pipeline_Key {
		shader = program.shader,
		vertex_buffers = make([dynamic]mln_gfx.Vertex_Buffer_Layout, context.temp_allocator),
		state = {
			primitive = .Triangles,
			cull = mln_gfx.CULL_FACE_MODE_DISABLED,
			blend = unblended.blend_function,
			color_mask = unblended.mask,
			depth = mln_gfx.depth_state_from_depth_mode(&depth),
			stencil = mln_gfx.stencil_state_from_stencil_mode(&stencil),
		},
		targets = {color = .Rgba8_Unorm, sample_count = 1},
	}
	append(&key.vertex_buffers, layout(context.temp_allocator))
	pipeline := draw_context_pipeline(context_, gpu, &key) or_return
	mln_gfx.gpu_begin_pass(
		gpu,
		&{
			label = "video frame",
			color = mln_gfx.Color_Attachment{texture = target, load = mln_gfx.Rgba{0.0, 0.0, 0.0, 1.0}},
		},
	) or_return
	drawn := mln_gfx.gpu_draw(
		gpu,
		&{
			pipeline = pipeline,
			bindings = bindings_id,
			geometry = program.geometry.id,
			index_count = 6,
			instance_count = 1,
			global_index = 0,
			dynamic_ = {
				depth_range = {0.0, 1.0},
				scissor = {x = 0, y = 0, width = size.width, height = size.height},
				stencil_reference = 0,
				blend_constant = {},
				line_width = 1.0,
			},
		},
	)
	ended := mln_gfx.gpu_end_pass(gpu)
	if drawn != nil {
		return drawn
	}
	if ended != nil {
		return ended
	}
	stats := &context_.device.stats
	stats.num_draw_calls += 1
	stats.total_draw_calls += 1
	return nil
}

// The variant of the program that reads `layout_`'s planes, as GL ES
// external textures if `external`, and its geometry over `vertices`
// and `indices`. An external texture is one plane, which its sampler
// reads as RGB. Free the result with `program_destroy`.
@(private = "file", require_results)
video_converter_program :: proc(
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	layout_: mln_gfx.Plane_Layout,
	external: bool,
	vertices: ^Buffer,
	indices: ^Buffer,
) -> (
	program: Program,
	err: mln_gfx.Gpu_Error,
) {
	// `key` with a define that the program declares.
	with_define :: proc(key: mln_gfx.Shader_Key, name: string) -> mln_gfx.Shader_Key {
		define, declared := mln_gfx.program_define(&programs_video_frame, name)
		assert(declared)
		return mln_gfx.shader_key_with_define(key, define)
	}
	key := draw_context_shader_key(context_, &programs_video_frame, {}, .Mercator)
	defer mln_gfx.shader_key_destroy(&key)
	switch layout_ {
	case .Rgba:
	case .Nv12:
		key = with_define(key, "VIDEO_CHROMA")
	case .I420:
		key = with_define(key, "VIDEO_CHROMA")
		key = with_define(key, "VIDEO_CR")
	}
	if external {
		key = with_define(key, "EXTERNAL_u_plane0")
	}
	shader := draw_context_shader(context_, gpu, &key) or_return
	vertex_layout := layout(context.temp_allocator)
	vertex_buffers := [1]mln_gfx.Vertex_Buffer_Binding {
		{layout = &vertex_layout, slice = {buffer = vertices.id, offset = 0}},
	}
	geometry := mln_gfx.gpu_create_geometry(
		gpu,
		&{shader = shader, vertex_buffers = vertex_buffers[:], index_buffer = indices.id},
	) or_return
	program = {
		layout   = layout_,
		external = external,
		shader   = shader,
		geometry = draw_context_own(context_, geometry, nil),
	}
	return program, nil
}

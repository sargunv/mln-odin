package mln_backends_webgpu

// What webgpu.js gives the module. A WebGPU object is an `Object`, the zero one
// for an absent attachment or layout, and what makes one hands it over: free it
// with `web.object_destroy`, or with `destroy_all` where the browser's memory
// goes with it. An array is a pointer and a count.

import mln_gfx "mln:gfx"
import web "mln:sys/web"

@(private)
LOG_TARGET_RENDER :: "mln_webgpu::render"

// A page's JavaScript value by its number, borrowed for each call.
@(private)
Object :: web.Object

// `GPUBufferUsage`.
@(private)
Buffer_Usages :: bit_set[Buffer_Usage_Flag;u32]
@(private)
Buffer_Usage_Flag :: enum {
	Map_Read,
	Map_Write,
	Copy_Src,
	Copy_Dst,
	Index,
	Vertex,
	Uniform,
	Storage,
}

// `GPUTextureUsage`.
@(private)
Texture_Usages :: bit_set[Texture_Usage_Flag;u32]
@(private)
Texture_Usage_Flag :: enum {
	Copy_Src,
	Copy_Dst,
	Texture_Binding,
	Storage_Binding,
	Render_Attachment,
	Transient_Attachment,
}

// `GPUShaderStage`.
@(private)
Shader_Stages :: bit_set[Shader_Stage;u32]
@(private)
Shader_Stage :: enum {
	Vertex,
	Fragment,
}

// The first word of a command for `pass_run` and `bundle_record`, before its
// operands.
@(private)
Command :: enum u32 {
	Set_Pipeline, // pipeline
	Set_Bind_Group, // group, bind group
	Set_Bind_Group_Dynamic, // group, bind group, offset
	Set_Vertex_Buffer, // slot, buffer, offset, size
	Set_Index_Buffer, // buffer
	Draw_Indexed, // indices, instances, first index, base vertex, first instance
	Set_Viewport, // width, height, and the depths as floats
	Set_Scissor, // x, y, width, height
	Set_Stencil_Reference, // reference
	Set_Blend_Constant, // four floats
	Execute_Bundle, // bundle
	Set_Draw_Index, // index
}

// What a pass does with its depth and stencil, for `pass_begin`.
@(private)
Depth_Ops :: bit_set[Depth_Op;u32]
@(private)
Depth_Op :: enum {
	Clear_Depth,
	Store_Depth,
	Has_Stencil,
	Clear_Stencil,
	Store_Stencil,
}

// What `readback_status` says of a mapping.
@(private)
Mapping_Status :: enum i32 {
	Pending,
	Mapped,
	Failed,
}

// WebGPU's alignment of a copy of bytes between buffers, and of a write.
@(private)
COPY_BUFFER_ALIGNMENT :: 4
// WebGPU's alignment of a row of texels in a buffer.
@(private)
COPY_BYTES_PER_ROW_ALIGNMENT :: 256

// The format of an attachment that a pass or pipeline doesn't have.
@(private)
NO_FORMAT :: max(u8)

// The number of `format` for webgpu.js.
@(private)
format_code :: proc(format: Maybe(mln_gfx.Texture_Format)) -> i32 {
	known, ok := format.?
	return i32(known) if ok else i32(NO_FORMAT)
}

foreign import mln_webgpu "mln_webgpu"

// What returns an error's size gives 0 on success, and otherwise leaves the text
// for `text_take`.
@(private, default_calling_convention = "contextless")
foreign mln_webgpu {
	text_take :: proc(output: [^]u8) ---

	// Calls the exports `mln_js_webgpu_request_info` and
	// `mln_js_webgpu_requested` with `request` once the browser answers.
	device_start_request :: proc(preference: i32, request: ^Device_Request) ---
	// Whether `device` is a `GPUDevice`, of which `info` then tells.
	device_wrap :: proc(device: Object, info: ^Device_Info) -> b32 ---
	// Frees `device` and `state`, the first and third objects of its `Device_Info`,
	// and no longer listens for the device's errors.
	device_release :: proc(device, state: Object) ---
	// The size of the reason why the device was lost, 0 while it isn't.
	device_lost_reason :: proc(state: Object) -> i32 ---
	// The size of the first error since the last call, 0 for none.
	device_error_take :: proc(state: Object) -> i32 ---

	// The number of a `mln_gfx.Texture_Format`.
	canvas_format_preferred :: proc() -> i32 ---
	// Whether `value` is an `OffscreenCanvas` or an `HTMLCanvasElement`.
	canvas_is :: proc(value: Object) -> b32 ---
	// Makes the canvas's WebGPU context, the zero one where it has none. Returns
	// an error's size.
	canvas_context :: proc(canvas: Object, made: ^Object) -> i32 ---
	// Returns an error's size.
	canvas_configure :: proc(canvas_context, device: Object, format: i32, usage: Texture_Usages, width, height: u32) -> i32 ---
	// Frees `canvas_context`.
	canvas_unconfigure :: proc(canvas_context: Object) ---
	// The canvas's texture for the frame, and its size; the zero object for none.
	canvas_texture :: proc(canvas_context: Object, size: ^[2]u32) -> Object ---

	// Whether `texture` is a `GPUTexture` that a pass can draw into, of one
	// sample, layer and level: its width, height, format (a
	// `mln_gfx.Texture_Format`, or -1) and usage.
	texture_info :: proc(texture: Object, info: ^[4]u32) -> b32 ---
	// Whether `texture` is an RGBA8 `GPUTexture` to copy from, and its size.
	image_info :: proc(texture: Object, size: ^[2]u32) -> b32 ---
	texture_create :: proc(device: Object, width, height, levels, samples: u32, format: i32, usage: Texture_Usages) -> Object ---
	// A view of `levels` mips from `base_level`, or of all for 0.
	texture_view_create :: proc(texture: Object, base_level, levels: u32) -> Object ---
	texture_write :: proc(queue, texture: Object, x, y, width, height, bytes_per_row: u32, data: [^]u8, size: i32) ---
	// Copies each region of six words: from x and y, to x and y, width, height.
	texture_copy :: proc(encoder, source, target: Object, regions: [^]u32, count: i32) ---
	bitmap_size :: proc(bitmap: Object, size: ^[2]u32) ---
	// Returns an error's size.
	bitmap_copy :: proc(queue, texture: Object, x, y, width, height: u32, bitmap: Object) -> i32 ---

	buffer_create :: proc(device: Object, size: f64, usage: Buffer_Usages) -> Object ---
	buffer_write :: proc(queue, buffer: Object, offset: f64, data: [^]u8, size: i32) ---
	// Writes the first `size` bytes of `array`, a `Uint8Array`. Returns an error's size.
	host_bytes_write :: proc(queue, buffer: Object, offset: f64, array: Object, size: i32) -> i32 ---
	// Makes each write of four words: from an offset in `data`, to a buffer at an
	// offset, and the size.
	buffers_write :: proc(queue: Object, data: [^]u8, size: i32, writes: [^]u32, count: i32) ---
	// Destroys the buffers and textures, and frees their numbers.
	destroy_all :: proc(objects: [^]Object, count: i32) ---

	readback_copy :: proc(encoder, texture: Object, x, y, width, height: u32, buffer: Object, bytes_per_row: u32) ---
	// Starts mapping `buffer`.
	readback_start :: proc(buffer: Object) -> Object ---
	readback_status :: proc(mapping: Object) -> Mapping_Status ---
	// Copies the mapped rows without their padding, and unmaps the buffer.
	// Returns an error's size.
	readback_finish :: proc(buffer: Object, stride, row_size, rows: u32, output: [^]u8) -> i32 ---

	// `flags`: 1 for linear filtering, 2 and 4 to repeat along u and v, 8 to
	// blend mips. `comparison` is a `mln_gfx.Compare_Function`, or -1.
	sampler_create :: proc(device: Object, flags: u32, max_anisotropy: u32, comparison: i32) -> Object ---
	shader_module_create :: proc(device: Object, code: [^]u8, size: i32) -> Object ---
	// Three words for each entry: binding, `Shader_Stages` and kind.
	bind_group_layout_create :: proc(device: Object, entries: [^]u32, count: i32) -> Object ---
	pipeline_layout_create :: proc(device: Object, layouts: [^]Object, count: i32, immediate_size: u32) -> Object ---
	// `BIND_GROUP_WORDS` for each entry: binding, 0 for a buffer or 1 for another
	// resource, the object, and a buffer's offset and size.
	bind_group_create :: proc(device, layout: Object, entries: [^]u32, count: i32) -> Object ---
	render_pipeline_create :: proc(device, layout, vertex, fragment: Object, words: [^]u32, count: i32) -> Object ---

	mip_pipeline_create :: proc(device: Object, code: [^]u8, size: i32, format: i32, compute: b32) -> Object ---
	mip_chain_create :: proc(device, pipeline, texture: Object, levels: u32, compute: b32) -> Object ---
	mip_chain_run :: proc(encoder, chain: Object, width, height: u32, compute: b32) ---

	encoder_create :: proc(device: Object) -> Object ---
	// Begins a pass on the views `color` and `depth`, either of which may be the
	// zero one, which resolves `color` into the view `resolve` unless that is the zero
	// one. `clears` has the color, the depth and the stencil.
	pass_begin :: proc(encoder, color: Object, clear_color, store_color: b32, resolve, depth: Object, ops: Depth_Ops, clears: ^[6]f32) -> Object ---
	pass_run :: proc(pass: Object, commands: [^]u32, count: i32) ---
	// Frees `pass`.
	pass_end :: proc(pass: Object) ---
	bundle_record :: proc(device: Object, color, depth: i32, samples: u32, commands: [^]u32, count: i32) -> Object ---
	// Submits `encoder`, and frees it.
	submit :: proc(queue, encoder: Object) ---
}

// The text of `size` bytes that the last call left, in temp memory.
@(private, require_results)
take_text :: proc(size: i32) -> string {
	text := make([]u8, int(size), context.temp_allocator)
	text_take(raw_data(text))
	return string(text)
}

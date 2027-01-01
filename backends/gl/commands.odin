package mln_backends_gl

// WebGL2's calls that draw and set state, queued as words for webgl2.js to run together, as
// a call from the module into JavaScript costs more than most of what it asks for.
//
// The procedures here have the signatures of `Gl_Functions`, and a browser's `Gl` has them
// (functions_js.odin). A call that returns a value, makes or deletes an object or reads the
// module's memory isn't queued: webgl2.js runs what is queued before each of those, so all
// of them happen in the order of the calls.

// The first word of a queued call. Its arguments follow, each a word: a signed integer and
// a float as their bits, and an object and a location by their numbers. webgl2.js has the
// same numbers.
@(private)
Command :: enum u32 {
	Use_Program,
	Bind_Vertex_Array,
	Bind_Buffer,
	Bind_Buffer_Range,
	Uniform_1i,
	Active_Texture,
	Bind_Texture,
	// `Active_Texture` and then `Bind_Texture` of a `GL_TEXTURE_2D`: the unit and the texture.
	Bind_Texture_2d,
	Bind_Sampler,
	Draw_Elements,
	Draw_Elements_Instanced,
	Enable,
	Disable,
	Depth_Func,
	Depth_Mask,
	Depth_Range,
	Stencil_Func,
	Stencil_Op,
	Stencil_Mask,
	Blend_Color,
	Blend_Equation,
	Blend_Func,
	// The channels as bits, red the lowest.
	Color_Mask,
	Cull_Face,
	Front_Face,
	Line_Width,
	Viewport,
	Scissor,
	Bind_Framebuffer,
	Clear_Color,
	Clear_Depth,
	Clear_Stencil,
	Clear,
	// `glBufferData` without data.
	Buffer_Data_Size,
	// The target, the offset in the buffer, and the data's offset and size in
	// `Commands.bytes`.
	Buffer_Sub_Data,
	// The target, the count of the attachments and then those.
	Invalidate_Framebuffer,
	Blit_Framebuffer,
	Enable_Vertex_Attrib_Array,
	Vertex_Attrib_Pointer,
	Vertex_Attrib_Divisor,
	Uniform_1ui,
	Uniform_1f,
	Uniform_2f,
	Uniform_3f,
	// The location, the count of the numbers and then those.
	Uniform_4fv,
	Uniform_4ui,
	// The location and 16 numbers.
	Uniform_Matrix_4fv,
	// The target, the usage, and the data's offset and size in `Commands.bytes`.
	Buffer_Data,
	Uniform_4f,
}

@(private)
COMMAND_WORDS :: 8192
@(private)
COMMAND_BYTES :: 512 * 1024
// The most bytes of one `glBufferData` or `glBufferSubData` that are copied into the queue.
@(private)
MAX_QUEUED_WRITE :: 64 * 1024
// A draw with this many words queued has them run, so that the GPU starts on a pass while
// the rest of it is encoded.
@(private = "file")
RUN_AT_WORDS :: 4096

// The calls queued.
@(private)
Commands :: struct {
	// Runs what is queued, and empties the queue: sets the three numbers that follow to 0.
	run:            proc "c" (),
	// Where an `Active_Texture` that is the last call starts in `words`, plus 1, or 0.
	active_texture: u32,
	word_count:     u32,
	byte_count:     u32,
	words:          [COMMAND_WORDS]u32,
	bytes:          [COMMAND_BYTES]u8,
}

// The queue of the thread's current context, for as long as one is current.
@(private, thread_local)
commands: ^Commands

// Runs what is queued, if anything is.
@(private)
run_commands :: proc "contextless" () {
	if commands != nil && commands.word_count != 0 {
		commands.run()
	}
}

@(private = "file")
queue_command :: proc "contextless" (command: Command, arguments: ..u32) {
	_ = queue_values(command, arguments, nil)
}

// Queues a call whose arguments are `arguments` and then `values`. False for more than the
// queue has room for.
@(private = "file")
queue_values :: proc "contextless" (command: Command, arguments, values: []u32) -> bool {
	size := 1 + len(arguments) + len(values)
	if size > COMMAND_WORDS {
		return false
	}
	if int(commands.word_count) + size > COMMAND_WORDS {
		run_commands()
	}
	words := commands.words[commands.word_count:][:size]
	words[0] = u32(command)
	copy(words[1:], arguments)
	copy(words[1 + len(arguments):], values)
	commands.word_count += u32(size)
	commands.active_texture = 0
	return true
}

@(private)
queue_active_texture :: proc "c" (unit: u32) {
	queue_command(.Active_Texture, unit)
	commands.active_texture = commands.word_count - 1
}

@(private)
queue_bind_buffer :: proc "c" (target, buffer: u32) {
	queue_command(.Bind_Buffer, target, buffer)
}

@(private)
queue_bind_buffer_range :: proc "c" (target, index, buffer: u32, offset, size: int) {
	queue_command(.Bind_Buffer_Range, target, index, buffer, u32(offset), u32(size))
}

@(private)
queue_bind_framebuffer :: proc "c" (target, framebuffer: u32) {
	queue_command(.Bind_Framebuffer, target, framebuffer)
}

@(private)
queue_bind_sampler :: proc "c" (unit, sampler: u32) {
	queue_command(.Bind_Sampler, unit, sampler)
}

@(private)
queue_bind_texture :: proc "c" (target, texture: u32) {
	if target != GL_TEXTURE_2D || commands.active_texture == 0 || commands.word_count == COMMAND_WORDS {
		queue_command(.Bind_Texture, target, texture)
		return
	}
	commands.words[commands.active_texture - 1] = u32(Command.Bind_Texture_2d)
	commands.words[commands.word_count] = texture
	commands.word_count += 1
	commands.active_texture = 0
}

@(private)
queue_bind_vertex_array :: proc "c" (vertex_array: u32) {
	queue_command(.Bind_Vertex_Array, vertex_array)
}

@(private)
queue_blit_framebuffer :: proc "c" (
	from_x0, from_y0, from_x1, from_y1, to_x0, to_y0, to_x1, to_y1: i32,
	mask, filter: u32,
) {
	queue_command(
		.Blit_Framebuffer,
		u32(from_x0),
		u32(from_y0),
		u32(from_x1),
		u32(from_y1),
		u32(to_x0),
		u32(to_y0),
		u32(to_x1),
		u32(to_y1),
		mask,
		filter,
	)
}

@(private)
queue_blend_color :: proc "c" (r, g, b, a: f32) {
	queue_command(.Blend_Color, transmute(u32)r, transmute(u32)g, transmute(u32)b, transmute(u32)a)
}

@(private)
queue_blend_equation :: proc "c" (mode: u32) {
	queue_command(.Blend_Equation, mode)
}

@(private)
queue_blend_func :: proc "c" (source, destination: u32) {
	queue_command(.Blend_Func, source, destination)
}

// `glBufferData` without data.
@(private)
queue_buffer_data_size :: proc "contextless" (target: u32, size: int, usage: u32) {
	queue_command(.Buffer_Data_Size, target, u32(size), usage)
}

// `glBufferData` of a copy of `data`. False for more than is worth a copy.
@(private)
queue_buffer_data :: proc "contextless" (target: u32, data: []u8, usage: u32) -> bool {
	if len(data) == 0 {
		// WebGL2 takes a size of 0 for the rest of the bytes.
		queue_buffer_data_size(target, 0, usage)
		return true
	}
	at := queue_bytes(data) or_return
	queue_command(.Buffer_Data, target, usage, at, u32(len(data)))
	return true
}

// `glBufferSubData` of a copy of `data`. False for more than is worth a copy.
@(private)
queue_buffer_sub_data :: proc "contextless" (target: u32, offset: int, data: []u8) -> bool {
	if len(data) == 0 {
		return true
	}
	at := queue_bytes(data) or_return
	queue_command(.Buffer_Sub_Data, target, u32(offset), at, u32(len(data)))
	return true
}

// Copies the data of a call of 4 arguments, to be queued next, to `at` in `Commands.bytes`.
// Not ok for more than is worth a copy.
@(private = "file")
queue_bytes :: proc "contextless" (data: []u8) -> (at: u32, ok: bool) {
	if len(data) > MAX_QUEUED_WRITE {
		return 0, false
	}
	// Running the queue empties the bytes too, so it makes room for the call as well.
	if int(commands.byte_count) + len(data) > COMMAND_BYTES || commands.word_count + 5 > COMMAND_WORDS {
		run_commands()
	}
	at = commands.byte_count
	copy(commands.bytes[at:], data)
	commands.byte_count += u32(len(data))
	return at, true
}

@(private)
queue_clear :: proc "c" (mask: u32) {
	queue_command(.Clear, mask)
}

@(private)
queue_clear_color :: proc "c" (r, g, b, a: f32) {
	queue_command(.Clear_Color, transmute(u32)r, transmute(u32)g, transmute(u32)b, transmute(u32)a)
}

@(private)
queue_clear_depth :: proc "c" (depth: f32) {
	queue_command(.Clear_Depth, transmute(u32)depth)
}

@(private)
queue_clear_stencil :: proc "c" (value: i32) {
	queue_command(.Clear_Stencil, u32(value))
}

@(private)
queue_color_mask :: proc "c" (r, g, b, a: bool) {
	queue_command(.Color_Mask, u32(r) | u32(g) << 1 | u32(b) << 2 | u32(a) << 3)
}

@(private)
queue_cull_face :: proc "c" (side: u32) {
	queue_command(.Cull_Face, side)
}

@(private)
queue_depth_func :: proc "c" (function: u32) {
	queue_command(.Depth_Func, function)
}

@(private)
queue_depth_mask :: proc "c" (write: bool) {
	queue_command(.Depth_Mask, u32(write))
}

@(private)
queue_depth_range :: proc "c" (near, far: f32) {
	queue_command(.Depth_Range, transmute(u32)near, transmute(u32)far)
}

@(private)
queue_disable :: proc "c" (capability: u32) {
	queue_command(.Disable, capability)
}

@(private)
queue_draw_elements :: proc "c" (mode: u32, count: i32, type: u32, offset: rawptr) {
	queue_command(.Draw_Elements, mode, u32(count), type, u32(uintptr(offset)))
	if commands.word_count >= RUN_AT_WORDS {
		run_commands()
	}
}

@(private)
queue_draw_elements_instanced :: proc "c" (mode: u32, count: i32, type: u32, offset: rawptr, instances: i32) {
	queue_command(.Draw_Elements_Instanced, mode, u32(count), type, u32(uintptr(offset)), u32(instances))
	if commands.word_count >= RUN_AT_WORDS {
		run_commands()
	}
}

@(private)
queue_enable :: proc "c" (capability: u32) {
	queue_command(.Enable, capability)
}

@(private)
queue_enable_vertex_attrib_array :: proc "c" (location: u32) {
	queue_command(.Enable_Vertex_Attrib_Array, location)
}

@(private)
queue_front_face :: proc "c" (winding: u32) {
	queue_command(.Front_Face, winding)
}

@(private)
queue_invalidate_framebuffer :: proc "c" (target: u32, count: i32, attachments: [^]u32) {
	_ = queue_values(.Invalidate_Framebuffer, {target, u32(count)}, attachments[:count])
}

@(private)
queue_line_width :: proc "c" (width: f32) {
	queue_command(.Line_Width, transmute(u32)width)
}

@(private)
queue_scissor :: proc "c" (x, y, width, height: i32) {
	queue_command(.Scissor, u32(x), u32(y), u32(width), u32(height))
}

@(private)
queue_stencil_func :: proc "c" (function: u32, reference: i32, mask: u32) {
	queue_command(.Stencil_Func, function, u32(reference), mask)
}

@(private)
queue_stencil_mask :: proc "c" (mask: u32) {
	queue_command(.Stencil_Mask, mask)
}

@(private)
queue_stencil_op :: proc "c" (fail, depth_fail, pass: u32) {
	queue_command(.Stencil_Op, fail, depth_fail, pass)
}

@(private)
queue_uniform_1f :: proc "c" (location: i32, value: f32) {
	queue_command(.Uniform_1f, u32(location), transmute(u32)value)
}

@(private)
queue_uniform_1i :: proc "c" (location, value: i32) {
	queue_command(.Uniform_1i, u32(location), u32(value))
}

@(private)
queue_uniform_1ui :: proc "c" (location: i32, value: u32) {
	queue_command(.Uniform_1ui, u32(location), value)
}

@(private)
queue_uniform_2f :: proc "c" (location: i32, x, y: f32) {
	queue_command(.Uniform_2f, u32(location), transmute(u32)x, transmute(u32)y)
}

@(private)
queue_uniform_3f :: proc "c" (location: i32, x, y, z: f32) {
	queue_command(.Uniform_3f, u32(location), transmute(u32)x, transmute(u32)y, transmute(u32)z)
}

@(private)
queue_uniform_4f :: proc "c" (location: i32, x, y, z, w: f32) {
	queue_command(.Uniform_4f, u32(location), transmute(u32)x, transmute(u32)y, transmute(u32)z, transmute(u32)w)
}

// `glUniform4fv` of `count` vectors at `values`. False for more than the queue has room for.
@(private)
queue_uniform_4fv :: proc "contextless" (location, count: i32, values: [^]f32) -> bool {
	if count <= 0 {
		return true
	}
	return queue_values(.Uniform_4fv, {u32(location), u32(count) * 4}, (cast([^]u32)values)[:count * 4])
}

@(private)
queue_uniform_4ui :: proc "c" (location: i32, x, y, z, w: u32) {
	queue_command(.Uniform_4ui, u32(location), x, y, z, w)
}

// `glUniformMatrix4fv` of one matrix, by columns.
@(private)
queue_uniform_matrix :: proc "contextless" (location: i32, values: [^]f32) {
	_ = queue_values(.Uniform_Matrix_4fv, {u32(location)}, (cast([^]u32)values)[:16])
}

@(private)
queue_use_program :: proc "c" (program: u32) {
	queue_command(.Use_Program, program)
}

@(private)
queue_vertex_attrib_divisor :: proc "c" (location, divisor: u32) {
	queue_command(.Vertex_Attrib_Divisor, location, divisor)
}

@(private)
queue_vertex_attrib_pointer :: proc "c" (
	location: u32,
	components: i32,
	type: u32,
	normalized: bool,
	stride: i32,
	offset: uintptr,
) {
	queue_command(.Vertex_Attrib_Pointer, location, u32(components), type, u32(normalized), u32(stride), u32(offset))
}

@(private)
queue_viewport :: proc "c" (x, y, width, height: i32) {
	queue_command(.Viewport, u32(x), u32(y), u32(width), u32(height))
}

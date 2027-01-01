package mln_backends_gl// lint: os-token (WebGL2 is a browser's)

// The GL functions of a browser: webgl2.js's, which call the WebGL2 context that
// `web_context_make_current` last named.
//
// WebGL names an object by a JavaScript value, so webgl2.js gives each one a number, as
// OpenGL ES has them, and the `Gl` of a browser has its functions with the arguments that
// they have elsewhere. The backend is the same for both. Those that a frame calls most are
// queued (commands.odin), and webgl2.js runs them before any other function here.

// An address or a size in a buffer goes over as an `i32`, as JavaScript would get an `int` as
// a `BigInt`. A `GLsync` is a number too.

foreign import mln_webgl2 "mln_webgl2"

@(private = "file", default_calling_convention = "c")
foreign mln_webgl2 {
	// Where `Commands` has its numbers, its words and its bytes.
	commands_of :: proc(counts, words: [^]u32, bytes: [^]u8) ---
	// Runs the calls queued there, and sets the numbers to 0.
	commands_run :: proc() ---

	glAttachShader :: proc(program, shader: u32) ---
	glBindRenderbuffer :: proc(target, renderbuffer: u32) ---
	glBeginQuery :: proc(target, query: u32) ---
	glBufferData :: proc(target: u32, size: i32, data: rawptr, usage: u32) ---
	glBufferSubData :: proc(target: u32, offset, size: i32, data: rawptr) ---
	glCheckFramebufferStatus :: proc(target: u32) -> u32 ---
	glClientWaitSync :: proc(sync_: Gl_Sync, flags: u32, nanoseconds: f64) -> u32 ---
	glCompileShader :: proc(shader: u32) ---
	glCopyTexSubImage2D :: proc(target: u32, level, to_x, to_y, x, y, width, height: i32) ---
	glCreateProgram :: proc() -> u32 ---
	glCreateShader :: proc(stage: u32) -> u32 ---
	glDeleteBuffers :: proc(count: i32, buffers: [^]u32) ---
	glDeleteFramebuffers :: proc(count: i32, framebuffers: [^]u32) ---
	glDeleteProgram :: proc(program: u32) ---
	glDeleteQueries :: proc(count: i32, queries: [^]u32) ---
	glDeleteRenderbuffers :: proc(count: i32, renderbuffers: [^]u32) ---
	glDeleteSamplers :: proc(count: i32, samplers: [^]u32) ---
	glDeleteShader :: proc(shader: u32) ---
	glDeleteSync :: proc(sync_: Gl_Sync) ---
	glDeleteTextures :: proc(count: i32, textures: [^]u32) ---
	glDeleteVertexArrays :: proc(count: i32, vertex_arrays: [^]u32) ---
	glDrawBuffers :: proc(count: i32, buffers: [^]u32) ---
	glEndQuery :: proc(target: u32) ---
	glFenceSync :: proc(condition, flags: u32) -> Gl_Sync ---
	glFinish :: proc() ---
	glFlush :: proc() ---
	glFramebufferRenderbuffer :: proc(target, attachment, renderbuffer_target, renderbuffer: u32) ---
	glFramebufferTexture2D :: proc(target, attachment, texture_target, texture: u32, level: i32) ---
	glGenBuffers :: proc(count: i32, buffers: [^]u32) ---
	glGenFramebuffers :: proc(count: i32, framebuffers: [^]u32) ---
	glGenQueries :: proc(count: i32, queries: [^]u32) ---
	glGenRenderbuffers :: proc(count: i32, renderbuffers: [^]u32) ---
	glGenSamplers :: proc(count: i32, samplers: [^]u32) ---
	glGenTextures :: proc(count: i32, textures: [^]u32) ---
	glGenVertexArrays :: proc(count: i32, vertex_arrays: [^]u32) ---
	glGenerateMipmap :: proc(target: u32) ---
	glGetActiveUniformBlockName :: proc(program, index: u32, size: i32, length: ^i32, name: [^]u8) ---
	glGetActiveUniformBlockiv :: proc(program, index, parameter: u32, value: [^]i32) ---
	glGetAttribLocation :: proc(program: u32, name: cstring) -> i32 ---
	glGetError :: proc() -> u32 ---
	glGetFloatv :: proc(parameter: u32, value: [^]f32) ---
	glGetIntegerv :: proc(parameter: u32, value: [^]i32) ---
	glGetProgramInfoLog :: proc(program: u32, size: i32, length: ^i32, text: [^]u8) ---
	glGetProgramiv :: proc(program, parameter: u32, value: [^]i32) ---
	glGetQueryObjectuiv :: proc(query, parameter: u32, value: [^]u32) ---
	glGetShaderInfoLog :: proc(shader: u32, size: i32, length: ^i32, text: [^]u8) ---
	glGetShaderiv :: proc(shader, parameter: u32, value: [^]i32) ---
	glGetString :: proc(name: u32) -> cstring ---
	glGetStringi :: proc(name, index: u32) -> cstring ---
	glGetUniformLocation :: proc(program: u32, name: cstring) -> i32 ---
	glIsFramebuffer :: proc(framebuffer: u32) -> bool ---
	glIsTexture :: proc(texture: u32) -> bool ---
	glLinkProgram :: proc(program: u32) ---
	glPixelStorei :: proc(parameter: u32, value: i32) ---
	glReadBuffer :: proc(source: u32) ---
	glReadPixels :: proc(x, y, width, height: i32, format, type: u32, pixels: rawptr) ---
	glRenderbufferStorage :: proc(target, format: u32, width, height: i32) ---
	glRenderbufferStorageMultisample :: proc(target: u32, samples: i32, format: u32, width, height: i32) ---
	glSamplerParameterf :: proc(sampler, parameter: u32, value: f32) ---
	glSamplerParameteri :: proc(sampler, parameter: u32, value: i32) ---
	glShaderSource :: proc(shader: u32, count: i32, texts: [^]cstring, lengths: [^]i32) ---
	glTexImage2D :: proc(target: u32, level, internal_format, width, height, border: i32, format, type: u32, pixels: rawptr) ---
	glTexParameteri :: proc(target, parameter: u32, value: i32) ---
	glTexSubImage2D :: proc(target: u32, level, x, y, width, height: i32, format, type: u32, pixels: rawptr) ---
	glUniform4fv :: proc(location, count: i32, values: [^]f32) ---
	glUniform4uiv :: proc(location, count: i32, values: [^]u32) ---
	glUniformBlockBinding :: proc(program, index, binding: u32) ---
	glUniformMatrix4fv :: proc(location, count: i32, transpose: bool, values: [^]f32) ---
	glWaitSync :: proc(sync_: Gl_Sync, flags: u32, nanoseconds: f64) ---
	glGetInternalformativ :: proc(target, format, parameter: u32, size: i32, values: [^]i32) ---
}

@(private = "file")
buffer_data :: proc "c" (target: u32, size: int, data: rawptr, usage: u32) {
	if data == nil || size == 0 {
		queue_buffer_data_size(target, size, usage)
	} else if !queue_buffer_data(target, (cast([^]u8)data)[:size], usage) {
		glBufferData(target, i32(size), data, usage)
	}
}

@(private = "file")
buffer_sub_data :: proc "c" (target: u32, offset, size: int, data: rawptr) {
	if !queue_buffer_sub_data(target, offset, (cast([^]u8)data)[:size]) {
		glBufferSubData(target, i32(offset), i32(size), data)
	}
}

@(private = "file")
uniform_4fv :: proc "c" (location, count: i32, values: [^]f32) {
	if !queue_uniform_vectors(.Uniform_4fv, location, count, cast([^]u32)values) {
		glUniform4fv(location, count, values)
	}
}

@(private = "file")
uniform_4uiv :: proc "c" (location, count: i32, values: [^]u32) {
	if !queue_uniform_vectors(.Uniform_4uiv, location, count, values) {
		glUniform4uiv(location, count, values)
	}
}

@(private = "file")
uniform_matrix_4fv :: proc "c" (location, count: i32, transpose: bool, values: [^]f32) {
	if count == 1 && !transpose {
		queue_uniform_matrix(location, values)
	} else {
		glUniformMatrix4fv(location, count, transpose, values)
	}
}

@(private = "file")
client_wait_sync :: proc "c" (sync_: Gl_Sync, flags: u32, nanoseconds: u64) -> u32 {
	return glClientWaitSync(sync_, flags, f64(nanoseconds))
}

// WebGL waits for as long as it takes, and takes no other time.
@(private = "file")
wait_sync :: proc "c" (sync_: Gl_Sync, flags: u32, nanoseconds: u64) {
	glWaitSync(sync_, flags, -1)
}

// What webgl2.js runs.
@(private = "file")
queued: Commands

// Has webgl2.js run the calls that the `Gl` of a browser queues.
@(private)
commands_open :: proc "contextless" () {
	if commands == nil {
		queued.run = commands_run
		commands = &queued
		commands_of(&queued.active_texture, raw_data(queued.words[:]), raw_data(queued.bytes[:]))
	}
}

// WebGL2's functions, those of OpenGL ES 3.0. The other optional ones are nil.
@(private, rodata)
webgl2_functions := Gl {
	functions = {
		ActiveTexture = queue_active_texture,
		AttachShader = glAttachShader,
		BindBuffer = queue_bind_buffer,
		BindBufferRange = queue_bind_buffer_range,
		BindFramebuffer = queue_bind_framebuffer,
		BindRenderbuffer = glBindRenderbuffer,
		BindSampler = queue_bind_sampler,
		BindTexture = queue_bind_texture,
		BindVertexArray = queue_bind_vertex_array,
		BeginQuery = glBeginQuery,
		BlitFramebuffer = queue_blit_framebuffer,
		BlendColor = queue_blend_color,
		BlendEquation = queue_blend_equation,
		BlendFunc = queue_blend_func,
		BufferData = buffer_data,
		BufferSubData = buffer_sub_data,
		CheckFramebufferStatus = glCheckFramebufferStatus,
		Clear = queue_clear,
		ClearColor = queue_clear_color,
		ClearStencil = queue_clear_stencil,
		ClientWaitSync = client_wait_sync,
		ColorMask = queue_color_mask,
		CompileShader = glCompileShader,
		CopyTexSubImage2D = glCopyTexSubImage2D,
		CreateProgram = glCreateProgram,
		CreateShader = glCreateShader,
		CullFace = queue_cull_face,
		DeleteBuffers = glDeleteBuffers,
		DeleteFramebuffers = glDeleteFramebuffers,
		DeleteProgram = glDeleteProgram,
		DeleteQueries = glDeleteQueries,
		DeleteRenderbuffers = glDeleteRenderbuffers,
		DeleteSamplers = glDeleteSamplers,
		DeleteShader = glDeleteShader,
		DeleteSync = glDeleteSync,
		DeleteTextures = glDeleteTextures,
		DeleteVertexArrays = glDeleteVertexArrays,
		DepthFunc = queue_depth_func,
		DepthMask = queue_depth_mask,
		Disable = queue_disable,
		DrawBuffers = glDrawBuffers,
		DrawElements = queue_draw_elements,
		DrawElementsInstanced = queue_draw_elements_instanced,
		Enable = queue_enable,
		EnableVertexAttribArray = queue_enable_vertex_attrib_array,
		EndQuery = glEndQuery,
		FenceSync = glFenceSync,
		Finish = glFinish,
		Flush = glFlush,
		FramebufferRenderbuffer = glFramebufferRenderbuffer,
		FramebufferTexture2D = glFramebufferTexture2D,
		FrontFace = queue_front_face,
		GenBuffers = glGenBuffers,
		GenFramebuffers = glGenFramebuffers,
		GenQueries = glGenQueries,
		GenRenderbuffers = glGenRenderbuffers,
		GenSamplers = glGenSamplers,
		GenTextures = glGenTextures,
		GenVertexArrays = glGenVertexArrays,
		GenerateMipmap = glGenerateMipmap,
		GetActiveUniformBlockName = glGetActiveUniformBlockName,
		GetActiveUniformBlockiv = glGetActiveUniformBlockiv,
		GetAttribLocation = glGetAttribLocation,
		GetError = glGetError,
		GetFloatv = glGetFloatv,
		GetIntegerv = glGetIntegerv,
		GetProgramInfoLog = glGetProgramInfoLog,
		GetProgramiv = glGetProgramiv,
		GetQueryObjectuiv = glGetQueryObjectuiv,
		GetShaderInfoLog = glGetShaderInfoLog,
		GetShaderiv = glGetShaderiv,
		GetString = glGetString,
		GetStringi = glGetStringi,
		GetUniformLocation = glGetUniformLocation,
		IsFramebuffer = glIsFramebuffer,
		IsTexture = glIsTexture,
		LineWidth = queue_line_width,
		LinkProgram = glLinkProgram,
		PixelStorei = glPixelStorei,
		ReadBuffer = glReadBuffer,
		ReadPixels = glReadPixels,
		RenderbufferStorage = glRenderbufferStorage,
		RenderbufferStorageMultisample = glRenderbufferStorageMultisample,
		SamplerParameterf = glSamplerParameterf,
		SamplerParameteri = glSamplerParameteri,
		Scissor = queue_scissor,
		ShaderSource = glShaderSource,
		StencilFunc = queue_stencil_func,
		StencilMask = queue_stencil_mask,
		StencilOp = queue_stencil_op,
		TexImage2D = glTexImage2D,
		TexParameteri = glTexParameteri,
		TexSubImage2D = glTexSubImage2D,
		Uniform1f = queue_uniform_1f,
		Uniform1i = queue_uniform_1i,
		Uniform1ui = queue_uniform_1ui,
		Uniform2f = queue_uniform_2f,
		Uniform3f = queue_uniform_3f,
		Uniform4fv = uniform_4fv,
		Uniform4uiv = uniform_4uiv,
		UniformBlockBinding = glUniformBlockBinding,
		UniformMatrix4fv = uniform_matrix_4fv,
		UseProgram = queue_use_program,
		VertexAttribDivisor = queue_vertex_attrib_divisor,
		VertexAttribPointer = queue_vertex_attrib_pointer,
		Viewport = queue_viewport,
		WaitSync = wait_sync,
	},
	optional = {
		ClearDepthf = queue_clear_depth,
		DepthRangef = queue_depth_range,
		InvalidateFramebuffer = queue_invalidate_framebuffer,
		GetInternalformativ = glGetInternalformativ,
	},
	version = {major = 3, embedded = true},
}

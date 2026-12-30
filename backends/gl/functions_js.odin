package mln_backends_gl// lint: os-token (WebGL2 is a browser's)

// The GL functions of a browser: webgl2.js's, which call the WebGL2 context that
// `web_context_make_current` last named.
//
// WebGL names an object by a JavaScript value, so webgl2.js gives each one a number, as
// OpenGL ES has them, and the `Gl` of a browser has its functions with the arguments that
// they have elsewhere. The backend is the same for both.

// An address or a size in a buffer goes over as an `i32`, as JavaScript would get an `int` as
// a `BigInt`. A `GLsync` is a number too.

foreign import mln_webgl2 "mln_webgl2"

@(private = "file", default_calling_convention = "c")
foreign mln_webgl2 {
	glActiveTexture :: proc(unit: u32) ---
	glAttachShader :: proc(program, shader: u32) ---
	glBindBuffer :: proc(target, buffer: u32) ---
	glBindBufferRange :: proc(target, index, buffer: u32, offset, size: i32) ---
	glBindFramebuffer :: proc(target, framebuffer: u32) ---
	glBindRenderbuffer :: proc(target, renderbuffer: u32) ---
	glBindSampler :: proc(unit, sampler: u32) ---
	glBindTexture :: proc(target, texture: u32) ---
	glBindVertexArray :: proc(vertex_array: u32) ---
	glBeginQuery :: proc(target, query: u32) ---
	glBlitFramebuffer :: proc(from_x0, from_y0, from_x1, from_y1, to_x0, to_y0, to_x1, to_y1: i32, mask, filter: u32) ---
	glBlendColor :: proc(r, g, b, a: f32) ---
	glBlendEquation :: proc(mode: u32) ---
	glBlendFunc :: proc(source, destination: u32) ---
	glBufferData :: proc(target: u32, size: i32, data: rawptr, usage: u32) ---
	glBufferSubData :: proc(target: u32, offset, size: i32, data: rawptr) ---
	glCheckFramebufferStatus :: proc(target: u32) -> u32 ---
	glClear :: proc(mask: u32) ---
	glClearColor :: proc(r, g, b, a: f32) ---
	glClearStencil :: proc(value: i32) ---
	glClientWaitSync :: proc(sync_: Gl_Sync, flags: u32, nanoseconds: f64) -> u32 ---
	glColorMask :: proc(r, g, b, a: bool) ---
	glCompileShader :: proc(shader: u32) ---
	glCopyTexSubImage2D :: proc(target: u32, level, to_x, to_y, x, y, width, height: i32) ---
	glCreateProgram :: proc() -> u32 ---
	glCreateShader :: proc(stage: u32) -> u32 ---
	glCullFace :: proc(side: u32) ---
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
	glDepthFunc :: proc(function: u32) ---
	glDepthMask :: proc(write: bool) ---
	glDisable :: proc(capability: u32) ---
	glDrawBuffers :: proc(count: i32, buffers: [^]u32) ---
	glDrawElements :: proc(mode: u32, count: i32, type: u32, offset: rawptr) ---
	glDrawElementsInstanced :: proc(mode: u32, count: i32, type: u32, offset: rawptr, instances: i32) ---
	glEnable :: proc(capability: u32) ---
	glEnableVertexAttribArray :: proc(location: u32) ---
	glEndQuery :: proc(target: u32) ---
	glFenceSync :: proc(condition, flags: u32) -> Gl_Sync ---
	glFinish :: proc() ---
	glFlush :: proc() ---
	glFramebufferRenderbuffer :: proc(target, attachment, renderbuffer_target, renderbuffer: u32) ---
	glFramebufferTexture2D :: proc(target, attachment, texture_target, texture: u32, level: i32) ---
	glFrontFace :: proc(winding: u32) ---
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
	glLineWidth :: proc(width: f32) ---
	glLinkProgram :: proc(program: u32) ---
	glPixelStorei :: proc(parameter: u32, value: i32) ---
	glReadBuffer :: proc(source: u32) ---
	glReadPixels :: proc(x, y, width, height: i32, format, type: u32, pixels: rawptr) ---
	glRenderbufferStorage :: proc(target, format: u32, width, height: i32) ---
	glRenderbufferStorageMultisample :: proc(target: u32, samples: i32, format: u32, width, height: i32) ---
	glSamplerParameterf :: proc(sampler, parameter: u32, value: f32) ---
	glSamplerParameteri :: proc(sampler, parameter: u32, value: i32) ---
	glScissor :: proc(x, y, width, height: i32) ---
	glShaderSource :: proc(shader: u32, count: i32, texts: [^]cstring, lengths: [^]i32) ---
	glStencilFunc :: proc(function: u32, reference: i32, mask: u32) ---
	glStencilMask :: proc(mask: u32) ---
	glStencilOp :: proc(fail, depth_fail, pass: u32) ---
	glTexImage2D :: proc(target: u32, level, internal_format, width, height, border: i32, format, type: u32, pixels: rawptr) ---
	glTexParameteri :: proc(target, parameter: u32, value: i32) ---
	glTexSubImage2D :: proc(target: u32, level, x, y, width, height: i32, format, type: u32, pixels: rawptr) ---
	glUniform1f :: proc(location: i32, value: f32) ---
	glUniform1i :: proc(location, value: i32) ---
	glUniform1ui :: proc(location: i32, value: u32) ---
	glUniform2f :: proc(location: i32, x, y: f32) ---
	glUniform3f :: proc(location: i32, x, y, z: f32) ---
	glUniform4fv :: proc(location, count: i32, values: [^]f32) ---
	glUniform4uiv :: proc(location, count: i32, values: [^]u32) ---
	glUniformBlockBinding :: proc(program, index, binding: u32) ---
	glUniformMatrix4fv :: proc(location, count: i32, transpose: bool, values: [^]f32) ---
	glUseProgram :: proc(program: u32) ---
	glVertexAttribDivisor :: proc(location, divisor: u32) ---
	glVertexAttribPointer :: proc(location: u32, components: i32, type: u32, normalized: bool, stride: i32, offset: uintptr) ---
	glViewport :: proc(x, y, width, height: i32) ---
	glWaitSync :: proc(sync_: Gl_Sync, flags: u32, nanoseconds: f64) ---
	glClearDepthf :: proc(depth: f32) ---
	glDepthRangef :: proc(near, far: f32) ---
	glInvalidateFramebuffer :: proc(target: u32, count: i32, attachments: [^]u32) ---
	glGetInternalformativ :: proc(target, format, parameter: u32, size: i32, values: [^]i32) ---
}

@(private = "file")
bind_buffer_range :: proc "c" (target, index, buffer: u32, offset, size: int) {
	glBindBufferRange(target, index, buffer, i32(offset), i32(size))
}

@(private = "file")
buffer_data :: proc "c" (target: u32, size: int, data: rawptr, usage: u32) {
	glBufferData(target, i32(size), data, usage)
}

@(private = "file")
buffer_sub_data :: proc "c" (target: u32, offset, size: int, data: rawptr) {
	glBufferSubData(target, i32(offset), i32(size), data)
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

// WebGL2's functions, those of OpenGL ES 3.0. The other optional ones are nil.
@(private, rodata)
webgl2_functions := Gl {
	functions = {
		ActiveTexture = glActiveTexture,
		AttachShader = glAttachShader,
		BindBuffer = glBindBuffer,
		BindBufferRange = bind_buffer_range,
		BindFramebuffer = glBindFramebuffer,
		BindRenderbuffer = glBindRenderbuffer,
		BindSampler = glBindSampler,
		BindTexture = glBindTexture,
		BindVertexArray = glBindVertexArray,
		BeginQuery = glBeginQuery,
		BlitFramebuffer = glBlitFramebuffer,
		BlendColor = glBlendColor,
		BlendEquation = glBlendEquation,
		BlendFunc = glBlendFunc,
		BufferData = buffer_data,
		BufferSubData = buffer_sub_data,
		CheckFramebufferStatus = glCheckFramebufferStatus,
		Clear = glClear,
		ClearColor = glClearColor,
		ClearStencil = glClearStencil,
		ClientWaitSync = client_wait_sync,
		ColorMask = glColorMask,
		CompileShader = glCompileShader,
		CopyTexSubImage2D = glCopyTexSubImage2D,
		CreateProgram = glCreateProgram,
		CreateShader = glCreateShader,
		CullFace = glCullFace,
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
		DepthFunc = glDepthFunc,
		DepthMask = glDepthMask,
		Disable = glDisable,
		DrawBuffers = glDrawBuffers,
		DrawElements = glDrawElements,
		DrawElementsInstanced = glDrawElementsInstanced,
		Enable = glEnable,
		EnableVertexAttribArray = glEnableVertexAttribArray,
		EndQuery = glEndQuery,
		FenceSync = glFenceSync,
		Finish = glFinish,
		Flush = glFlush,
		FramebufferRenderbuffer = glFramebufferRenderbuffer,
		FramebufferTexture2D = glFramebufferTexture2D,
		FrontFace = glFrontFace,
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
		LineWidth = glLineWidth,
		LinkProgram = glLinkProgram,
		PixelStorei = glPixelStorei,
		ReadBuffer = glReadBuffer,
		ReadPixels = glReadPixels,
		RenderbufferStorage = glRenderbufferStorage,
		RenderbufferStorageMultisample = glRenderbufferStorageMultisample,
		SamplerParameterf = glSamplerParameterf,
		SamplerParameteri = glSamplerParameteri,
		Scissor = glScissor,
		ShaderSource = glShaderSource,
		StencilFunc = glStencilFunc,
		StencilMask = glStencilMask,
		StencilOp = glStencilOp,
		TexImage2D = glTexImage2D,
		TexParameteri = glTexParameteri,
		TexSubImage2D = glTexSubImage2D,
		Uniform1f = glUniform1f,
		Uniform1i = glUniform1i,
		Uniform1ui = glUniform1ui,
		Uniform2f = glUniform2f,
		Uniform3f = glUniform3f,
		Uniform4fv = glUniform4fv,
		Uniform4uiv = glUniform4uiv,
		UniformBlockBinding = glUniformBlockBinding,
		UniformMatrix4fv = glUniformMatrix4fv,
		UseProgram = glUseProgram,
		VertexAttribDivisor = glVertexAttribDivisor,
		VertexAttribPointer = glVertexAttribPointer,
		Viewport = glViewport,
		WaitSync = wait_sync,
	},
	optional = {
		ClearDepthf = glClearDepthf,
		DepthRangef = glDepthRangef,
		InvalidateFramebuffer = glInvalidateFramebuffer,
		GetInternalformativ = glGetInternalformativ,
	},
	version = {major = 3, embedded = true},
}

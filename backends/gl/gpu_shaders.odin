package mln_backends_gl

// The programs of a `Gl_Gpu`: how GL builds them, and what they read.

import "base:runtime"
import "core:fmt"
import "core:strings"

import mln_gfx "mln:gfx"

// An `int` uniform of a program, with the value the program has for it.
@(private)
Int_Uniform :: struct {
	// -1 where the program doesn't read it.
	location: i32,
	known:    bool,
	value:    i64,
}

// Sets the uniform, of the program in use, to `value`, unless the program doesn't read it or
// it is `value` already.
@(private)
int_uniform_set :: proc(self: ^Int_Uniform, gl: ^Gl, value: i64) {
	if self.location < 0 || self.known && self.value == value {
		return
	}
	self.known, self.value = true, value
	gl.Uniform1i(self.location, i32(value) if value == i64(i32(value)) else max(i32))
}

// A uniform block of a program.
@(private)
Block :: struct {
	// The uniform or storage buffer id it reads, which is its binding point.
	id:           mln_gfx.Block_Binding,
	// `GL_UNIFORM_BLOCK_DATA_SIZE`.
	size:         int,
	// Where the block holds a window of a storage buffer's elements, the size of an element;
	// 0 where it reads a uniform buffer.
	element_size: int,
	windows:      Element_Array,
	// The uniform of the element of the window at global index 0.
	offset:       Int_Uniform,
}

// The GL location of the attribute at a program's `location`.
@(private)
Attribute_Location :: struct {
	location:    u32,
	gl_location: u32,
}

// A linked program and where it reads what the bindings and vertex buffers give it.
@(private)
Program :: struct {
	name:         string, // Borrowed: static.
	object:       u32, // Owned, deleted with `delete_program`.
	blocks:       [dynamic]Block, // Owned.
	// The uniform of the draw's global index, by which the program reads elements of storage
	// buffers.
	global_index: Int_Uniform,
	// The slots of the textures it samples. A texture's sampler reads the texture unit of its
	// slot.
	textures:     [dynamic]mln_gfx.Texture_Slot, // Owned.
	// What bindings have to give it.
	reads:        [dynamic]mln_gfx.Shader_Binding, // Owned.
	// Where it reads the attributes of each step.
	locations:    [mln_gfx.Vertex_Step][dynamic]Attribute_Location, // Owned.
}

// Frees what it lists, not the GL program.
@(private)
program_destroy :: proc(self: ^Program) {
	delete(self.blocks)
	delete(self.textures)
	delete(self.reads)
	for locations in self.locations {
		delete(locations)
	}
	self^ = {}
}

// The GL location of the attribute at the program's `location`, which steps by `step`; false
// where it reads no such attribute, or optimized it out.
@(private)
@(require_results)
program_attribute_location :: proc(
	self: ^Program,
	step: mln_gfx.Vertex_Step,
	location: u32,
) -> (
	gl_location: u32,
	ok: bool,
) {
	for attribute in self.locations[step] {
		if attribute.location == location {
			return attribute.gl_location, true
		}
	}
	return 0, false
}

// A program whose stages GL compiles and links, which nothing asked the outcome of yet, and
// its shaders, which hold a failed compile's log.
@(private)
Build :: struct {
	object: u32, // Owned.
	stages: [mln_gfx.Stage]u32, // Owned.
}

@(private = "file", rodata)
stage_kinds := [mln_gfx.Stage]u32 {
	.Vertex   = GL_VERTEX_SHADER,
	.Fragment = GL_FRAGMENT_SHADER,
}

// Whether fragment shaders default to highp floats on OpenGL ES: Mesa's CPU rasterizers lower
// mediump to half floats, which cost them more instructions than highp.
@(private = "file")
gl_gpu_highp_fragment :: proc(self: ^Gl_Gpu) -> bool {
	return self.caps.cpu_rasterizer
}

// Builds the program of `key` at once. On OpenGL ES, its fragment shader defaults to highp
// floats if `highp_fragment`, and to mediump otherwise. The caller frees the program with
// `program_destroy` and its GL object with `delete_program`.
@(private)
gl_gpu_compile :: proc(
	self: ^Gl_Gpu,
	key: ^mln_gfx.Shader_Key,
	highp_fragment: bool,
) -> (
	program: Program,
	err: mln_gfx.Gpu_Error,
) {
	gl := &self.gl_context.gl
	when !ODIN_DISABLE_ASSERT {
		// Errors recorded before the build belong to other calls: they're logged, so that a
		// failed build's (`build_error`) are its own. Asking for them waits for GL to run every
		// call so far, so an optimized build doesn't.
		log_gl_errors(gl, "OpenGL error before a shader build")
	}
	build := gl_gpu_start_build(self, key, highp_fragment) or_return
	object, failure := gl_gpu_linked(self, key, build)
	if message, failed := failure.?; failed {
		return {}, build_error(gl, message)
	}
	return gl_gpu_describe(self, key, object)
}

// Starts the build of the program of `key`, whose fragment shader defaults to highp as
// `gl_gpu_compile`'s does: compiles its stages and links them, without asking GL how either
// went, which would wait for it. A driver that builds on threads of its own builds on after
// the calls return, the stages at once.
@(private = "file")
gl_gpu_start_build :: proc(
	self: ^Gl_Gpu,
	key: ^mln_gfx.Shader_Key,
	highp_fragment: bool,
) -> (
	build: Build,
	err: mln_gfx.Gpu_Error,
) {
	program := key.program
	source := program.sources.glsl_es
	if source == nil {
		return {}, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("%s has no GLSL ES", program.name))
	}
	// Desktop OpenGL compiles GLSL ES 3.00 only with `GL_ARB_ES3_compatibility`, and every
	// 3.3 context the GLSL 3.30 that the shaders are as well: what they use of GLSL ES is in
	// it, and it ignores their precision qualifiers.
	header := strings.builder_make(context.temp_allocator)
	strings.write_string(&header, "#version 330 core\n" if self.desktop else "#version 300 es\n")
	for define in mln_gfx.shader_key_define_values(key, context.temp_allocator) {
		fmt.sbprintf(&header, "#define %s %s\n", define.name, define.value)
	}
	gl := &self.gl_context.gl
	defer if err != nil {
		for stage in build.stages {
			if stage != 0 {
				gl.DeleteShader(stage)
			}
		}
		build = {}
	}
	for &shader, stage in build.stages {
		if stage == .Fragment && highp_fragment {
			strings.write_string(&header, "#define HIGHP_FRAGMENT\n")
		}
		text, failure := compose(
			source,
			key,
			stage,
			strings.to_string(header),
			int(self.caps.buffer_offset_alignment),
			self.packed_storage_windows,
			context.temp_allocator,
		)
		if message, failed := failure.?; failed {
			return build, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s: %s", program.name, message))
		}
		// GL makes no shader or program object only when it runs out of memory or loses its
		// context, which a later build may not.
		shader = gl.CreateShader(stage_kinds[stage])
		if shader == 0 {
			return build, mln_gfx.Gpu_Error_Out_Of_Memory("OpenGL made no shader")
		}
		data, length := cstring(raw_data(text)), i32(len(text))
		gl.ShaderSource(shader, 1, &data, &length)
		gl.CompileShader(shader)
	}
	build.object = gl.CreateProgram()
	if build.object == 0 {
		return build, mln_gfx.Gpu_Error_Out_Of_Memory("OpenGL made no program")
	}
	for stage in build.stages {
		gl.AttachShader(build.object, stage)
	}
	gl.LinkProgram(build.object)
	return build, nil
}

// GL's log of `object`, a program's or a shader's as the two procedures say, in temp memory.
@(private = "file")
info_log :: proc(
	object: u32,
	parameter: proc "c" (object, parameter: u32, value: [^]i32),
	read: proc "c" (object: u32, size: i32, length: ^i32, text: [^]u8),
) -> string {
	size, length: i32
	parameter(object, GL_INFO_LOG_LENGTH, &size)
	if size <= 0 {
		return ""
	}
	text := make([]u8, int(size), context.temp_allocator)
	read(object, size, &length, raw_data(text))
	return string(text[:clamp(int(length), 0, len(text))])
}

// The program of `build`, the build of `key`, once it links, which this waits for, or why it
// doesn't, in temp memory: the log of a stage that doesn't compile, or else the link's. GL
// links no program of a stage that doesn't compile, so the link's outcome is the only one a
// build that works is asked for. Takes ownership of `build`.
@(private = "file")
gl_gpu_linked :: proc(self: ^Gl_Gpu, key: ^mln_gfx.Shader_Key, build: Build) -> (object: u32, failure: Maybe(string)) {
	name := key.program.name
	gl := &self.gl_context.gl
	linked: i32
	gl.GetProgramiv(build.object, GL_LINK_STATUS, &linked)
	if linked == 0 {
		for stage in build.stages {
			compiled: i32
			gl.GetShaderiv(stage, GL_COMPILE_STATUS, &compiled)
			if compiled == 0 {
				log := info_log(stage, gl.GetShaderiv, gl.GetShaderInfoLog)
				failure = fmt.tprintf("%s doesn't compile: %s", name, log)
				break
			}
		}
		if failure == nil {
			log := info_log(build.object, gl.GetProgramiv, gl.GetProgramInfoLog)
			failure = fmt.tprintf("%s doesn't link: %s", name, log)
		}
	}
	for stage in build.stages {
		gl.DeleteShader(stage)
	}
	if failure != nil {
		delete_program(gl, &self.gl_context.state, build.object)
		return 0, failure
	}
	if .Flushes_After_Link in self.quirks {
		gl.Flush()
	}
	return build.object, nil
}

// What the linked program `object` of `key` reads. Takes ownership of `object`, which is
// deleted where it reads what the backend can't give it.
@(private = "file")
gl_gpu_describe :: proc(
	self: ^Gl_Gpu,
	key: ^mln_gfx.Shader_Key,
	object: u32,
) -> (
	program: Program,
	err: mln_gfx.Gpu_Error,
) {
	declared := key.program
	name := declared.name
	gl, state := &self.gl_context.gl, &self.gl_context.state
	program = program_make(name, object, self.allocator)
	defer if err != nil {
		delete_program(gl, state, object)
		program_destroy(&program)
	}
	block_count, longest: i32
	gl.GetProgramiv(object, GL_ACTIVE_UNIFORM_BLOCKS, &block_count)
	gl.GetProgramiv(object, GL_ACTIVE_UNIFORM_BLOCK_MAX_NAME_LENGTH, &longest)
	block_name := make([]u8, max(int(longest), 1), context.temp_allocator)
	for index in 0 ..< u32(max(block_count, 0)) {
		length, size: i32
		gl.GetActiveUniformBlockName(object, index, i32(len(block_name)), &length, raw_data(block_name))
		found := string(block_name[:clamp(int(length), 0, len(block_name))])
		info, has_buffer := uniform_block(
			declared,
			found,
			int(self.caps.buffer_offset_alignment),
			self.packed_storage_windows,
		)
		if !has_buffer {
			return program, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s's uniform block %s has no buffer", name, found))
		}
		gl.GetActiveUniformBlockiv(object, index, GL_UNIFORM_BLOCK_DATA_SIZE, &size)
		gl.UniformBlockBinding(object, index, u32(info.id))
		block := Block {
			id = info.id,
			size = int(max(size, 0)),
			element_size = info.element_size,
			windows = info.elements,
			offset = {location = -1},
		}
		if element_array_is_window(info.elements) {
			block.offset.location = uniform_location(gl, object, element_offset(info.buffer, context.temp_allocator))
		}
		min_size := block.element_size if block.element_size > 0 else block.size
		append(&program.reads, mln_gfx.Shader_Binding_Buffer{info.id, u64(min_size)})
		append(&program.blocks, block)
	}
	if self.packed_storage_windows {
		program.global_index.location = uniform_location(gl, object, GLOBAL_INDEX)
	}

	state_use_program(state, gl, object)
	for &texture, index in declared.textures {
		if mln_gfx.program_texture_is_unused(&texture) {
			continue
		}
		location := uniform_location(gl, object, fmt.tprintf("u_%s", texture.name))
		if location < 0 {
			continue
		}
		slot := mln_gfx.Texture_Slot(index)
		if index >= int(mln_gfx.MAX_ACTIVE_TEXTURE_UNITS) {
			return program, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("%s samples texture slot %d", name, index))
		}
		gl.Uniform1i(location, i32(index))
		append(&program.textures, slot)
		append(
			&program.reads,
			mln_gfx.Shader_Binding_Texture{slot, mln_gfx.program_texture_is_depth_compare(&texture)},
		)
	}
	for attributes := mln_gfx.program_locations(declared); true; {
		location, step, attribute := mln_gfx.program_locations_next(&attributes) or_break
		gl_location := gl.GetAttribLocation(object, fmt.ctprintf("a_%s", attribute.name))
		if gl_location >= 0 {
			append(&program.locations[step], Attribute_Location{u32(location), u32(gl_location)})
		}
	}
	return program, nil
}

@(private = "file")
@(require_results)
program_make :: proc(name: string, object: u32, allocator: runtime.Allocator) -> Program {
	program := Program {
		name = name,
		object = object,
		blocks = make([dynamic]Block, allocator),
		global_index = {location = -1},
		textures = make([dynamic]mln_gfx.Texture_Slot, allocator),
		reads = make([dynamic]mln_gfx.Shader_Binding, allocator),
	}
	for &locations in program.locations {
		locations = make([dynamic]Attribute_Location, allocator)
	}
	return program
}

// The location of the uniform `name` of `program`, -1 where it reads none.
@(private = "file")
uniform_location :: proc(gl: ^Gl, program: u32, name: string) -> i32 {
	return gl.GetUniformLocation(program, strings.clone_to_cstring(name, context.temp_allocator))
}

// The index in `prepared` of the build of `key`, or -1.
@(private = "file")
gl_gpu_prepared_index :: proc(self: ^Gl_Gpu, key: ^mln_gfx.Shader_Key) -> int {
	for &prepared, index in self.prepared {
		if mln_gfx.shader_key_equal(&prepared.key, key) {
			return index
		}
	}
	return -1
}

@(private)
gl_gpu_create_shader :: proc(
	gpu: ^mln_gfx.Gpu,
	key: ^mln_gfx.Shader_Key,
) -> (
	id: mln_gfx.Shader_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Gl_Gpu, "gpu")
	gl_gpu_current(self)
	program: Program
	object: u32
	if index := gl_gpu_prepared_index(self, key); index >= 0 {
		prepared := self.prepared[index]
		unordered_remove(&self.prepared, index)
		mln_gfx.shader_key_destroy(&prepared.key)
		// A build started ahead that fails is built again, so that the errors GL recorded for
		// the failure are its own.
		object, _ = gl_gpu_linked(self, key, prepared.build)
	}
	if object != 0 {
		program = gl_gpu_describe(self, key, object) or_return
	} else {
		program = gl_gpu_compile(self, key, gl_gpu_highp_fragment(self)) or_return
	}
	return mln_gfx.slot_map_insert(&self.shaders, program), nil
}

@(private)
gl_gpu_prepares_shaders :: proc(gpu: ^mln_gfx.Gpu) -> bool {
	return container_of(gpu, Gl_Gpu, "gpu").builds_ahead
}

// Starts the build in GL, which has no job for another thread: a context is one thread's. The
// build of a key that was prepared before and not taken stands.
@(private)
gl_gpu_prepare_shader :: proc(gpu: ^mln_gfx.Gpu, key: ^mln_gfx.Shader_Key) -> mln_gfx.Compile_Job {
	self := container_of(gpu, Gl_Gpu, "gpu")
	if !self.builds_ahead || gl_gpu_prepared_index(self, key) >= 0 {
		return {}
	}
	gl_gpu_enter(self)
	// A build that doesn't start is `gl_gpu_create_shader`'s to report.
	build, err := gl_gpu_start_build(self, key, gl_gpu_highp_fragment(self))
	if err == nil {
		append(&self.prepared, Prepared_Shader{mln_gfx.shader_key_clone(key), build})
	}
	return {}
}

package mln_backends_gl

// The `mln_gfx.Gpu` of OpenGL: what it holds, its submissions and its readbacks. Its
// resources are in gpu_resources.odin, its shaders in gpu_shaders.odin, its passes in
// gpu_pass.odin.

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:sync"

import mln_gfx "mln:gfx"
import "mln:support"

// Driver-specific workarounds, from the driver's `GL_RENDERER` and `GL_VERSION`.
@(private)
Gl_Quirks :: bit_set[Gl_Quirk]

@(private)
Gl_Quirk :: enum {
	// Before Mesa 25.1, `llvmpipe` picks too coarse a mip when it samples anisotropically,
	// which blurs even a texture drawn at its own size, so its samplers take no anisotropy.
	Coarse_Anisotropy,
	// Each program link is flushed before the program draws.
	//
	// Adreno 3xx drivers (seen on an Adreno 308, Android 11) can draw a program's instances
	// wrong for the rest of the context's life when the program links and draws instanced
	// in the same submission. On some launches but not others, most of the fill-extrusion
	// walls go missing. Neither GL errors nor the readable state show it, and any flush or
	// finish in between prevents it. See
	// <https://github.com/maplibre/mln-rs/issues/1754>.
	Flushes_After_Link,
	// A pass invalidates only the depth or stencil that it clears, and keeps what it loads
	// even where it doesn't store it.
	//
	// Adreno drivers (seen on an Adreno 619, Android 15) can let a pass's invalidation of a
	// whole depth-stencil texture reach the passes before it in the same flush: a pass that
	// loads the texture, between one that clears and stores it and one that loads it and
	// discards it, tests against depth that isn't the clear's. A layer composite that draws
	// with the frame's depth then draws nothing. A flush between the passes prevents it, as
	// does keeping either the depth or the stencil.
	Keeps_Loaded_Depth_Stencil,
	// The driver builds a program inside the calls that start its build, though it has
	// `KHR_parallel_shader_compile`.
	//
	// Mesa (seen on iris, Mesa 26.0) compiles and links inside `glCompileShader` and
	// `glLinkProgram`, and gives only what its drivers compile after them to other threads.
	Builds_Inside_Calls,
}

@(private = "file")
gl_quirks_of :: proc(renderer, version: string) -> (quirks: Gl_Quirks) {
	mesa, is_mesa := mesa_version(version)
	if is_mesa {
		quirks += {.Builds_Inside_Calls}
		if strings.contains(renderer, "llvmpipe") && (mesa[0] < 25 || mesa[0] == 25 && mesa[1] < 1) {
			quirks += {.Coarse_Anisotropy}
		}
	}
	if strings.has_prefix(renderer, "Adreno") {
		quirks += {.Keeps_Loaded_Depth_Stencil}
	}
	if is_adreno_3xx(renderer) {
		quirks += {.Flushes_After_Link}
	}
	return quirks
}

// Whether `renderer` names an Adreno 3xx GPU, as its own driver does ("Adreno (TM) 308") or
// as ANGLE does ("ANGLE (Qualcomm, Adreno (TM) 308, OpenGL ES 3.0 ...)").
@(private)
@(require_results)
is_adreno_3xx :: proc(renderer: string) -> bool {
	rest := renderer
	for {
		at := strings.index(rest, "Adreno")
		if at < 0 {
			return false
		}
		rest = rest[at + len("Adreno"):]
		model := strings.trim_left_space(strings.trim_prefix(strings.trim_left_space(rest), "(TM)"))
		digits := 0
		for digits < len(model) && '0' <= model[digits] && model[digits] <= '9' {
			digits += 1
		}
		if digits == 3 && model[0] == '3' {
			return true
		}
	}
}

// The images that a submission copied or sampled from, and the fence that signals once
// the GPU is done with them.
@(private)
Image_Batch :: struct {
	fence:  Gl_Sync, // Owned.
	images: [dynamic]^mln_gfx.Gpu_Image, // Owned; each Strong.
}

@(private)
image_release :: proc(image: ^^mln_gfx.Gpu_Image) {
	support.arc_release(image^)
}

// The program that `gl_gpu_prepare_shader` started to build for a key.
@(private)
Prepared_Shader :: struct {
	key:   mln_gfx.Shader_Key, // Owned.
	build: Build, // Owned.
}

// The framebuffer of a pair of attachments that a pass has drawn into, or a readback has
// read; a zero id for an attachment that isn't there.
@(private)
Framebuffer :: struct {
	color:         mln_gfx.Texture_Id,
	depth_stencil: mln_gfx.Texture_Id,
	object:        u32, // Owned.
}

// A `mln_gfx.Gpu` on an OpenGL ES 3.0 or desktop OpenGL 3.3 context, which it makes current
// inside each call. A `Renderer_Backend` holds it: it must not move while its `gpu` is in
// use. Make one with `gl_gpu_make`; free it with `gl_gpu_destroy`.
//
// GL keeps a deleted object until the commands so far are done with it, so destroying a
// resource deletes its GL objects at once, with the context current.
//
// What a pass draws is stored bottom row first, as GL stores it, so its scissors, and
// readbacks, which count rows from the top, are flipped. A texture's written rows read back
// in the other order.
//
// A storage buffer is a uniform buffer of its elements, of the size the shader's block
// reads, so bindings bind one from a whole number of elements.
//
// A readback reads the texels at once, since GL runs the commands before it first: a
// texture of 8-bit red or RGBA texels, which GL reads as RGBA.
Gl_Gpu :: struct {
	gpu:              mln_gfx.Gpu,
	// The share group, whose retired textures the backend deletes; the zero value for a
	// window's context, which shares with none.
	device:           Device, // Owned.
	gl_context:       Gl_Context, // Owned.
	// `GL_RENDERER`: the name of the GL implementation.
	renderer:         string, // Owned.
	desktop:          bool,
	// Whether the context has `glInvalidateFramebuffer`, which passes discard their depth
	// and stencil with.
	invalidates:      bool,
	caps:             mln_gfx.Caps,
	// The most anisotropy that samplers filter with: 1 without
	// `EXT_texture_filter_anisotropic`, or where it blurs.
	max_anisotropy:   f32,
	// The least and most width that lines may be drawn at.
	line_widths:      [2]f32,
	// The vertex array bound outside draws, which takes the index buffers that writes bind,
	// made by the first call that makes the context current; 0 before.
	vertex_array:     u32, // Owned.
	buffers:          mln_gfx.Slot_Map(mln_gfx.Buffer_Id, Buffer), // Owned.
	// The storage buffers' elements.
	elements:         mln_gfx.Slot_Map(Elements_Id, Elements), // Owned.
	// Scratch for the storage buffers' elements spaced out for an upload, where GL binds none
	// of them as close as they are.
	spaced:           [dynamic]u8, // Owned.
	textures:         mln_gfx.Slot_Map(mln_gfx.Texture_Id, Texture), // Owned.
	samplers:         mln_gfx.Slot_Map(mln_gfx.Sampler_Id, Sampler), // Owned.
	shaders:          mln_gfx.Slot_Map(mln_gfx.Shader_Id, Program), // Owned.
	// The builds that `gl_gpu_prepare_shader` started, until the `gl_gpu_create_shader` of
	// their key takes them.
	prepared:         [dynamic]Prepared_Shader, // Owned.
	// Whether GL builds programs off the renderer's thread, after the calls that start a build
	// return: a browser, whose GPU process does so even without
	// `KHR_parallel_shader_compile`, or a context with that extension, unless its driver
	// builds inside the calls all the same (`Gl_Quirk.Builds_Inside_Calls`). Any other
	// context builds them one after another, inside those calls or before it answers the
	// first question about any of them, so builds started ahead of their draws would only
	// move the wait, and add to it the builds of the programs that no draw comes to use.
	builds_ahead:     bool,
	layout_tags:      mln_gfx.Layout_Tags, // Owned.
	pipelines:        mln_gfx.Slot_Map(mln_gfx.Pipeline_Id, Pipeline), // Owned.
	bindings:         mln_gfx.Slot_Map(mln_gfx.Bindings_Id, Bindings), // Owned.
	geometries:       mln_gfx.Slot_Map(mln_gfx.Geometry_Id, Geometry), // Owned.
	// What the live pipelines, bindings and geometry were made of.
	dependents:       mln_gfx.Dependents, // Owned.
	framebuffers:     [dynamic]Framebuffer, // Owned.
	// The framebuffer that copies from images read through, kept so that a copy makes none
	// and waits for no check of one; 0 before the first.
	copy_framebuffer: u32, // Owned.
	resolve_scratch:  Resolve_Scratch, // Owned.
	// Whether the default framebuffer has alpha: a canvas's says so, and a native window can
	// supply an RGB one though the backend describes its color as RGBA, whose alpha always
	// reads as one.
	default_alpha:    bool,
	pass:             Maybe(Open_Pass), // Owned.
	// The texels each readback read.
	readbacks:        mln_gfx.Slot_Map(mln_gfx.Readback_Id, [dynamic]u8), // Owned.
	// Whether programs read uniform and storage buffers from plain uniforms, rather than from
	// uniform blocks, and uniform buffers are none of GL's (shaders_shader_source.odin).
	plain_uniforms:   bool,
	quirks:           Gl_Quirks,
	// The images that the work since the last flush reads, which one fence for all of them
	// guards.
	pending_images:   [dynamic]^mln_gfx.Gpu_Image, // Owned; each Strong.
	// The images of the flushes that the GPU may not be done with.
	in_flight_images: [dynamic]Image_Batch, // Owned.
	// The time queries of each pass, where the context has them.
	timer:            Pass_Timer, // Owned.
	// The display's imports of dmabufs, loaded by the first video frame in one.
	dma_buf_images:   Dma_Buf_Imports,
	allocator:        runtime.Allocator,
}

when FEATURE_BENCH {
	@(private)
	Pass_Timer :: Maybe(Timer)
} else {
	@(private)
	Pass_Timer :: struct {}
}

@(private = "file")
gpu_logged: bool // atomic

// Logs the GPU that `self` renders on, once per process: at its first pass or flush, the
// first time it draws or waits on the GPU.
@(private)
gl_gpu_log_renderer :: proc(self: ^Gl_Gpu) {
	if !sync.atomic_exchange_explicit(&gpu_logged, true, .Relaxed) {
		support.log_event(.Info, LOG_TARGET_GENERAL, "GPU identified", {"renderer", self.renderer})
	}
}

// A `Gpu` on a context of its own in `device`'s share group, or on turns in the device's one
// context. It clones `device`. Fails as `device_create_context` does. Returns memory from
// `allocator`; free it with `gl_gpu_destroy`.
@(require_results)
gl_gpu_make :: proc(device: ^Device, allocator := context.allocator) -> (self: Gl_Gpu, err: mln_gfx.Error) {
	functions, platform := device_create_context(device, allocator) or_return
	return gl_gpu_on(device, functions, platform, allocator), nil
}

// A `Gpu` on `platform_`'s context, which `functions` call: a context of the share group of
// `device`, which it clones, or of none where that is nil. Takes ownership of `platform_`.
// Returns memory from `allocator`; free it with `gl_gpu_destroy`.
@(private)
@(require_results)
gl_gpu_on :: proc(
	device: ^Device,
	functions: Gl,
	platform_: ^Platform_Context,
	allocator := context.allocator,
) -> (
	self: Gl_Gpu,
) {
	self.gl_context = {
		gl       = functions,
		platform = platform_,
	}
	gl_context_make_current(&self.gl_context)
	gl := &self.gl_context.gl
	self.desktop = !gl.version.embedded
	if self.desktop {
		// OpenGL ES encodes what it writes to an sRGB framebuffer as sRGB; desktop OpenGL
		// only with this.
		gl.Enable(GL_FRAMEBUFFER_SRGB)
	}
	renderer := gl_string(gl, GL_RENDERER)
	self.renderer = strings.clone(renderer, allocator)
	self.quirks = gl_quirks_of(renderer, gl_string(gl, GL_VERSION))
	self.invalidates =
		!self.desktop || gl_version_at_least(gl.version, 4, 3) || gl_has_extension(gl, "ARB_invalidate_subdata")
	self.invalidates &&= gl.InvalidateFramebuffer != nil
	self.max_anisotropy = 1
	if .Coarse_Anisotropy not_in self.quirks && gl_has_extension(gl, "EXT_texture_filter_anisotropic") {
		most: f32
		gl.GetFloatv(GL_MAX_TEXTURE_MAX_ANISOTROPY, &most)
		self.max_anisotropy = max(most, 1)
	}
	widths := [2]f32{1, 1}
	gl.GetFloatv(GL_ALIASED_LINE_WIDTH_RANGE, raw_data(widths[:]))
	// A forward-compatible desktop context draws no wide lines.
	forward_compatible :=
		self.desktop && u32(gl_integer(gl, GL_CONTEXT_FLAGS)) & GL_CONTEXT_FLAG_FORWARD_COMPATIBLE_BIT != 0
	self.line_widths = {min(widths[0], 1), 1 if forward_compatible else max(widths[1], 1)}
	self.caps = {
		buffer_offset_alignment   = u32(max(gl_integer(gl, GL_UNIFORM_BUFFER_OFFSET_ALIGNMENT), 1)),
		max_texture_size          = u32(max(gl_integer(gl, GL_MAX_TEXTURE_SIZE), 0)),
		// Desktop OpenGL draws into half floats without an extension.
		half_float_render_targets = self.desktop || gl_has_extension(gl, "EXT_color_buffer_half_float") || gl_has_extension(gl, "EXT_color_buffer_float"),
		clip_depth                = .Negative_One_To_One,
		framebuffer_origin        = .Bottom_Left,
		stencil_clear             = .Draw,
		// Mesa's software rasterizers, also under zink, whose renderer names the Vulkan
		// device it runs on.
		cpu_rasterizer            = strings.contains(renderer, "llvmpipe") || strings.contains(renderer, "softpipe"),
		max_line_width            = self.line_widths[1],
		shader_tile_clip          = ODIN_OS == .JS,
		sample_counts             = supported_sample_counts(gl),
	}
	when ODIN_OS == .JS {
		self.default_alpha = bool(context_has_alpha())
	}
	khr := gl_has_extension(gl, "KHR_parallel_shader_compile")
	arb := !khr && gl_has_extension(gl, "ARB_parallel_shader_compile")
	self.builds_ahead = (ODIN_OS == .JS || khr || arb) && .Builds_Inside_Calls not_in self.quirks
	if self.builds_ahead {
		// As many threads as the driver has for it: some start with none.
		set_threads := gl.MaxShaderCompilerThreadsKHR if khr else gl.MaxShaderCompilerThreadsARB
		if set_threads != nil {
			set_threads(max(u32))
		}
	}
	when FEATURE_BENCH {
		self.timer = timer_make(gl, self.caps.cpu_rasterizer, allocator)
	}
	gl_context_done_current(&self.gl_context)
	self.gpu = {
		vtable = &gl_gpu_vtable,
	}
	if device != nil {
		self.device = device_clone(device)
	}
	self.buffers = mln_gfx.slot_map_make(mln_gfx.Buffer_Id, Buffer, buffer_destroy, allocator)
	self.elements = mln_gfx.slot_map_make(Elements_Id, Elements, elements_destroy, allocator)
	self.spaced = make([dynamic]u8, allocator)
	self.textures = mln_gfx.slot_map_make(mln_gfx.Texture_Id, Texture, nil, allocator)
	self.samplers = mln_gfx.slot_map_make(mln_gfx.Sampler_Id, Sampler, nil, allocator)
	self.shaders = mln_gfx.slot_map_make(mln_gfx.Shader_Id, Program, program_destroy, allocator)
	self.prepared = make([dynamic]Prepared_Shader, allocator)
	self.layout_tags = mln_gfx.layout_tags_make(allocator)
	self.pipelines = mln_gfx.slot_map_make(mln_gfx.Pipeline_Id, Pipeline, nil, allocator)
	self.bindings = mln_gfx.slot_map_make(mln_gfx.Bindings_Id, Bindings, bindings_destroy, allocator)
	self.geometries = mln_gfx.slot_map_make(mln_gfx.Geometry_Id, Geometry, geometry_destroy, allocator)
	self.dependents = mln_gfx.dependents_make(allocator)
	self.framebuffers = make([dynamic]Framebuffer, allocator)
	self.readbacks = mln_gfx.slot_map_make(mln_gfx.Readback_Id, [dynamic]u8, readback_destroy, allocator)
	self.pending_images = make([dynamic]^mln_gfx.Gpu_Image, allocator)
	self.in_flight_images = make([dynamic]Image_Batch, allocator)
	self.plain_uniforms = ODIN_OS == .JS
	self.allocator = allocator
	return self
}

// The sample counts that color and depth-stencil renderbuffers of the current context have.
//
// It asks for each format's, as a context without one of them, such as one with 4 alone,
// gives a renderbuffer the next one up.
@(private = "file")
supported_sample_counts :: proc(gl: ^Gl) -> mln_gfx.Sample_Counts {
	most := gl_integer(gl, GL_MAX_SAMPLES)
	count_of :: proc(samples, most: i32) -> mln_gfx.Sample_Counts {
		switch samples if samples <= most else 0 {
		case 2:
			return {.Two}
		case 4:
			return {.Four}
		case 8:
			return {.Eight}
		}
		return {}
	}
	asks :=
		gl.version.embedded ||
		gl_version_at_least(gl.version, 4, 2) ||
		gl_has_extension(gl, "ARB_internalformat_query")
	if !asks || gl.GetInternalformativ == nil {
		return {.One} + count_of(2, most) + count_of(4, most) + count_of(8, most)
	}
	supported := mln_gfx.Sample_Counts{.One, .Two, .Four, .Eight}
	for format in ([2]u32{GL_RGBA8, GL_DEPTH24_STENCIL8}) {
		count: i32
		gl.GetInternalformativ(GL_RENDERBUFFER, format, GL_NUM_SAMPLE_COUNTS, 1, &count)
		of_format := mln_gfx.Sample_Counts{.One}
		if count > 0 {
			samples := make([]i32, int(count), context.temp_allocator)
			gl.GetInternalformativ(GL_RENDERBUFFER, format, GL_SAMPLES, count, raw_data(samples))
			for value in samples {
				of_format += count_of(value, most)
			}
		}
		supported &= of_format
	}
	take_errors(gl)
	return supported
}

@(private = "file")
readback_destroy :: proc(texels: ^[dynamic]u8) {
	delete(texels^)
	texels^ = nil
}

// Deletes the backend's GL objects, then the context.
gl_gpu_destroy :: proc(self: ^Gl_Gpu) {
	if self.gpu.vtable == nil {
		return
	}
	gl, state := &self.gl_context.gl, &self.gl_context.state
	// An open pass has the context current already.
	if pass, is_open := &self.pass.?; is_open {
		for destroyed in pass.destroyed {
			delete_owned_object(gl, state, destroyed.owned)
		}
		open_pass_destroy(pass)
		self.pass = nil
	} else {
		gl_context_make_current(&self.gl_context)
	}
	for textures := mln_gfx.slot_map_drain(&self.textures); true; {
		_, texture := mln_gfx.slot_map_drain_next(&textures) or_break
		delete_owned_object(gl, state, texture_object_owned(texture.object))
		if video, is_video := texture.object.(Object_Video); is_video {
			append(&self.pending_images, video.lease)
		}
	}
	for buffers := mln_gfx.slot_map_drain(&self.buffers); true; {
		_, buffer := mln_gfx.slot_map_drain_next(&buffers) or_break
		if object, is_buffer := buffer.object.(u32); is_buffer {
			delete_buffer(gl, state, object)
		}
		buffer_destroy(&buffer)
	}
	for all := mln_gfx.slot_map_drain(&self.elements); true; {
		_, elements := mln_gfx.slot_map_drain_next(&all) or_break
		if elements.object != 0 {
			delete_buffer(gl, state, elements.object)
		}
		elements_destroy(&elements)
	}
	for shaders := mln_gfx.slot_map_drain(&self.shaders); true; {
		_, program := mln_gfx.slot_map_drain_next(&shaders) or_break
		delete_program(gl, state, program.object)
		program_destroy(&program)
	}
	for &prepared in self.prepared {
		for stage in prepared.build.stages {
			gl.DeleteShader(stage)
		}
		delete_program(gl, state, prepared.build.object)
		mln_gfx.shader_key_destroy(&prepared.key)
	}
	for geometries := mln_gfx.slot_map_drain(&self.geometries); true; {
		_, geometry := mln_gfx.slot_map_drain_next(&geometries) or_break
		delete_vertex_arrays(gl, state, &geometry)
		geometry_destroy(&geometry)
	}
	when FEATURE_BENCH {
		if timer, times := &self.timer.?; times {
			timer_destroy(timer, gl)
		}
	}
	for samplers := mln_gfx.slot_map_drain(&self.samplers); true; {
		_, sampler := mln_gfx.slot_map_drain_next(&samplers) or_break
		delete_sampler(gl, state, sampler)
	}
	for framebuffer in self.framebuffers {
		state_forget_framebuffer(state, framebuffer.object)
		gl_delete(gl.DeleteFramebuffers, framebuffer.object)
	}
	if self.copy_framebuffer != 0 {
		state_forget_framebuffer(state, self.copy_framebuffer)
		gl_delete(gl.DeleteFramebuffers, self.copy_framebuffer)
	}
	resolve_scratch_destroy(&self.resolve_scratch, gl, state)
	if self.vertex_array != 0 {
		state_forget_vertex_array(state, self.vertex_array)
		gl_delete(gl.DeleteVertexArrays, self.vertex_array)
	}
	// The images are released once the GL textures over them are deleted and the GPU has
	// read them.
	if len(self.pending_images) > 0 {
		gl.Finish()
	}
	support.destroy_list(&self.pending_images, image_release)
	drain_in_flight_images(gl, &self.in_flight_images, true)
	device_drain_retired_textures(&self.device, gl)
	gl_context_done_current(&self.gl_context)

	delete(self.in_flight_images)
	mln_gfx.slot_map_destroy(&self.textures)
	mln_gfx.slot_map_destroy(&self.buffers)
	mln_gfx.slot_map_destroy(&self.elements)
	mln_gfx.slot_map_destroy(&self.shaders)
	mln_gfx.slot_map_destroy(&self.samplers)
	mln_gfx.slot_map_destroy(&self.geometries)
	mln_gfx.slot_map_destroy(&self.pipelines)
	mln_gfx.slot_map_destroy(&self.bindings)
	mln_gfx.slot_map_destroy(&self.readbacks)
	mln_gfx.layout_tags_destroy(&self.layout_tags)
	mln_gfx.dependents_destroy(&self.dependents)
	delete(self.framebuffers)
	delete(self.prepared)
	delete(self.spaced)
	delete(self.renderer, self.allocator)
	gl_context_destroy(&self.gl_context)
	device_destroy(&self.device)
	self^ = {}
}

// Has the context current until the end of the caller's scope.
@(private)
@(deferred_in = gl_gpu_leave)
gl_gpu_enter :: proc(self: ^Gl_Gpu) {
	gl_context_make_current(&self.gl_context)
}

// `gl_gpu_enter`, with the vertex array of calls outside draws bound. What the caller
// binds, the open pass's next draw binds again.
@(private)
@(deferred_in = gl_gpu_leave)
gl_gpu_current :: proc(self: ^Gl_Gpu) {
	gl_context_make_current(&self.gl_context)
	if pass, is_open := &self.pass.?; is_open {
		mln_gfx.pass_state_forget(&pass.state)
	}
	gl := &self.gl_context.gl
	if self.vertex_array == 0 {
		// A failure leaves no vertex array bound, which GL reports at the draws.
		self.vertex_array = gl_generate(gl.GenVertexArrays)
	}
	state_bind_vertex_array(&self.gl_context.state, gl, self.vertex_array)
}

@(private = "file")
gl_gpu_leave :: proc(self: ^Gl_Gpu) {
	gl_context_done_current(&self.gl_context)
}

// Has the commands that follow wait, on the GPU, for `fence`, a `GLsync` in the context's share
// group such as a host's, which it then deletes.
@(private)
gl_gpu_wait_sync :: proc(self: ^Gl_Gpu, fence: Gl_Sync) {
	gl_gpu_current(self)
	gl := &self.gl_context.gl
	gl.WaitSync(fence, 0, GL_TIMEOUT_IGNORED)
	gl.DeleteSync(fence)
}

// A `GLsync` that signals once the commands so far finish, flushed so that a wait for it in
// another context of the share group ends. The caller deletes it with `gl_gpu_delete_sync`.
@(private)
gl_gpu_fence_sync :: proc(self: ^Gl_Gpu) -> (fence: Gl_Sync, err: mln_gfx.Gpu_Error) {
	gl_gpu_current(self)
	gl := &self.gl_context.gl
	fence = gl.FenceSync(GL_SYNC_GPU_COMMANDS_COMPLETE, 0)
	if fence == nil {
		return nil, mln_gfx.Gpu_Error_Invalid("OpenGL made no fence")
	}
	gl.Flush()
	return fence, nil
}

// Deletes `fence`, which `gl_gpu_fence_sync` made.
@(private)
gl_gpu_delete_sync :: proc(self: ^Gl_Gpu, fence: Gl_Sync) {
	gl_gpu_current(self)
	self.gl_context.gl.DeleteSync(fence)
}

// Ends a lend of the `Gl_Gpu` (`renderer_backend_vtable`): on a context that a host draws on
// too, what the host draws samples with its textures' own parameters. Elsewhere the
// samplers stay bound for the next frame, and code that the backend lends the context to
// unbinds them first (`lend_begin`). In debug builds, it logs an error GL recorded, which
// waits for GL to run every call so far.
@(private)
gl_gpu_end_frame :: proc(self: ^Gl_Gpu) {
	gl_gpu_current(self)
	gl := &self.gl_context.gl
	device_drain_retired_textures(&self.device, gl)
	if self.gl_context.platform.vtable.shared_with_host {
		state_unbind_samplers(&self.gl_context.state, gl)
	}
	when !ODIN_DISABLE_ASSERT {
		if error := gl.GetError(); error != GL_NO_ERROR {
			log_gl_error("OpenGL error in this frame", error)
		}
	}
}

@(private = "file")
gl_gpu_caps :: proc(gpu: ^mln_gfx.Gpu) -> ^mln_gfx.Caps {
	return &container_of(gpu, Gl_Gpu, "gpu").caps
}

@(private)
gl_gpu_preserves_alpha :: proc(gpu: ^mln_gfx.Gpu, color: mln_gfx.Texture_Id) -> bool {
	self := container_of(gpu, Gl_Gpu, "gpu")
	texture := mln_gfx.slot_map_get(&self.textures, color)
	if texture == nil {
		return true
	}
	framebuffer, is_framebuffer := texture.object.(Object_Framebuffer)
	return !is_framebuffer || framebuffer != 0 || self.default_alpha
}

// Has GL run the commands so far, which with `Wait.Until_Done` blocks until it has.
@(private = "file")
gl_gpu_flush :: proc(gpu: ^mln_gfx.Gpu, wait: mln_gfx.Wait) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Gl_Gpu, "gpu")
	gl_gpu_log_renderer(self)
	if self.pass != nil {
		return mln_gfx.open_pass("a flush")
	}
	blocking := wait == .Until_Done
	times := false
	when FEATURE_BENCH {
		times = self.timer != nil
	}
	if !blocking && !times && len(self.pending_images) == 0 && len(self.in_flight_images) == 0 {
		return nil
	}
	gl_gpu_current(self)
	gl := &self.gl_context.gl
	if blocking {
		gl.Finish()
	}
	if len(self.pending_images) > 0 {
		batch := Image_Batch {
			images = self.pending_images,
		}
		self.pending_images = make([dynamic]^mln_gfx.Gpu_Image, self.allocator)
		if !blocking {
			batch.fence = gl.FenceSync(GL_SYNC_GPU_COMMANDS_COMPLETE, 0)
			if batch.fence != nil {
				// So that the fence is submitted.
				gl.Flush()
			} else {
				// The GPU may still read the images.
				gl.Finish()
			}
		}
		if batch.fence != nil {
			append(&self.in_flight_images, batch)
		} else {
			support.destroy_list(&batch.images, image_release)
		}
	}
	drain_in_flight_images(gl, &self.in_flight_images, blocking)
	when FEATURE_BENCH {
		if timer, has_timer := &self.timer.?; has_timer {
			timer_collect(timer, gl)
		}
	}
	return nil
}

// Releases the images of the batches whose fence has signaled, or with `wait` waits for
// every fence and releases them all.
@(private = "file")
drain_in_flight_images :: proc(gl: ^Gl, in_flight: ^[dynamic]Image_Batch, wait: bool) {
	kept := 0
	for &batch in in_flight {
		status := gl.ClientWaitSync(batch.fence, 0, 0)
		for wait && status == GL_TIMEOUT_EXPIRED {
			status = gl.ClientWaitSync(batch.fence, GL_SYNC_FLUSH_COMMANDS_BIT, u64(max(i32)))
		}
		if wait || status == GL_ALREADY_SIGNALED || status == GL_CONDITION_SATISFIED {
			gl.DeleteSync(batch.fence)
			support.destroy_list(&batch.images, image_release)
		} else {
			in_flight[kept] = batch
			kept += 1
		}
	}
	resize(in_flight, kept)
}

@(private = "file")
gl_gpu_read_texture :: proc(
	gpu: ^mln_gfx.Gpu,
	texture: mln_gfx.Texture_Id,
	region: mln_gfx.Texture_Region,
) -> (
	id: mln_gfx.Readback_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Gl_Gpu, "gpu")
	if self.pass != nil {
		return {}, mln_gfx.open_pass("a readback")
	}
	entry := mln_gfx.slot_map_require(&self.textures, texture) or_return
	readback := mln_gfx.check_readback(texture_info(entry), region) or_return
	red := false
	#partial switch readback.format {
	case .Rgba8_Unorm, .Rgba8_Unorm_Srgb:
	case .R8_Unorm:
		red = true
	case:
		return {}, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("reading %s texels back", mln_gfx.texture_format_debug_names[readback.format]))
	}
	gl_gpu_current(self)
	framebuffer := gl_gpu_framebuffer_of(self, texture, {}, "readback") or_return
	gl, state := &self.gl_context.gl, &self.gl_context.state
	state_bind_framebuffer(state, gl, framebuffer)
	// GL records an error instead of failing a call, and a failed read leaves the zeros that
	// `read_pixels` starts with, which look like a blank frame. Errors recorded before the
	// read belong to other calls: they're logged, so that what follows is the read's.
	log_gl_errors(gl, "OpenGL error before a readback")
	texels := read_pixels(gl, state, entry.size.height, region, self.allocator)
	if errors := take_errors(gl); len(errors) > 0 {
		delete(texels)
		return {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("reading the texture back failed (GL error %#x)", errors[0]))
	}
	// Reading the pixels waited for the passes before it.
	when FEATURE_BENCH {
		if timer, times := &self.timer.?; times {
			timer_collect(timer, gl)
		}
	}
	if red {
		count := len(texels) / 4
		for i in 0 ..< count {
			texels[i] = texels[i * 4]
		}
		resize(&texels, count)
	}
	return mln_gfx.slot_map_insert(&self.readbacks, texels), nil
}

@(private = "file")
gl_gpu_take_readback :: proc(
	gpu: ^mln_gfx.Gpu,
	readback: mln_gfx.Readback_Id,
	wait: mln_gfx.Wait,
	allocator: runtime.Allocator,
) -> (
	texels: Maybe([dynamic]u8),
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Gl_Gpu, "gpu")
	taken := mln_gfx.slot_map_take(&self.readbacks, readback) or_return
	if allocator == self.allocator {
		return taken, nil
	}
	copied := make([dynamic]u8, 0, len(taken), allocator)
	append(&copied, ..taken[:])
	delete(taken)
	return copied, nil
}

// Optional slots it leaves out: the pipelines' compiles ahead of time, which OpenGL doesn't
// have, `clear_stencil`, those that only a browser calls elsewhere, and the video frames'
// planes in one. Not written after start.
@(private = "file")
gl_gpu_vtable := mln_gfx.Gpu_VTable {
	caps                      = gl_gpu_caps,
	preserves_alpha           = gl_gpu_preserves_alpha,
	create_buffer             = gl_gpu_create_buffer,
	write_buffer              = gl_gpu_write_buffer,
	write_buffer_from_host    = gl_gpu_write_buffer_from_host when ODIN_OS == .JS else nil,
	create_texture            = gl_gpu_create_texture,
	write_texture             = gl_gpu_write_texture,
	copy_texture              = gl_gpu_copy_texture,
	write_texture_from_bitmap = gl_gpu_write_texture_from_bitmap when ODIN_OS == .JS else nil,
	generate_mipmaps          = gl_gpu_generate_mipmaps,
	create_sampler            = gl_gpu_create_sampler,
	create_shader             = gl_gpu_create_shader,
	prepare_shader            = gl_gpu_prepare_shader,
	prepares_shaders          = gl_gpu_prepares_shaders,
	create_pipeline           = gl_gpu_create_pipeline,
	create_bindings           = gl_gpu_create_bindings,
	create_geometry           = gl_gpu_create_geometry,
	import_sampled_planes     = gl_gpu_import_sampled_planes when ODIN_OS != .JS else nil,
	destroy                   = gl_gpu_destroy_resource,
	begin_pass                = gl_gpu_begin_pass,
	draw                      = gl_gpu_draw,
	lend                      = gl_gpu_lend,
	end_pass                  = gl_gpu_end_pass,
	flush                     = gl_gpu_flush,
	read_texture              = gl_gpu_read_texture,
	take_readback             = gl_gpu_take_readback,
}

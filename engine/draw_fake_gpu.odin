package mln_engine

// feature: testing
@(require) import "base:runtime"
// feature: testing
@(require) import "core:fmt"
// feature: testing
@(require) import "core:strings"
// feature: testing
@(require) import "core:sync"

// feature: testing
@(require) import mln_gfx "mln:gfx"
// feature: testing
@(require) import "mln:support"
// feature: testing
@(require) import "mln:sys/platform"
// feature: testing
@(require) import web "mln:sys/web"

// A `Gpu` that draws nothing: it keeps what it makes and checks each call
// as a backend does, so that the engine's tests see the lifecycle of what
// the engine makes, without a device.
//
// A call that names a resource it doesn't have fails with
// `Gpu_Error_Unknown_Id`, destroying a resource that live pipelines,
// bindings or geometry were made of fails with `Gpu_Error_In_Use` (in
// debug builds, as every backend's), and a pass, a draw or a flush out of
// order fails with `Gpu_Error_Invalid`, as does a draw of a pipeline made for
// attachments of other formats than its pass's, a pass that loads a depth
// or stencil that the last pass into its texture discarded, whose draws
// would test undefined values, or that draws into a depth and stencil
// paired with another color (`fake_gpu_pair_attachments`). A readback
// reads zeros. Buffers keep what
// is written to them, for the tests to read (`fake_gpu_buffer_bytes`),
// and it records each draw's scissor (`Fake_Gpu.scissors`).
// It records the shaders it prepares and makes (`Fake_Gpu.shader_calls`),
// and hands out a compile job for each it prepares, which reports where it
// ran, where a test asks for them (`fake_gpu_send_jobs_to`), and a job
// for each pipeline it prepares, which counts the jobs that ran by each
// pass's beginning. A test can make every shader or pipeline fail to build
// with an error (`fake_gpu_fail_builds`).

when FEATURE_TESTING {
	// The fake's capabilities: a WebGPU device's, which clears the stencil by
	// drawing.
	@(private = "file", rodata)
	fake_gpu_default_caps := mln_gfx.Caps {
		buffer_offset_alignment   = 256,
		max_texture_size          = 8192,
		half_float_render_targets = true,
		clip_depth                = .Zero_To_One,
		framebuffer_origin        = .Top_Left,
		stencil_clear             = .Draw,
		max_line_width            = 1.0,
		sample_counts             = {.One, .Two, .Four},
	}

	// What a `Fake_Gpu` can fail to build.
	@(private)
	Build :: enum {
		Shaders,
		Pipelines,
	}

	// A shader call of a `Fake_Gpu`, with the key it named. It owns the key:
	// copy it with `shader_call_clone`, free it with `shader_call_destroy`,
	// and compare it with `shader_call_equal`.
	@(private)
	Shader_Call :: union #no_nil {
		Shader_Call_Prepare,
		Shader_Call_Create,
		Shader_Call_Prepare_Pipeline,
		Shader_Call_Create_Pipeline,
		// A pass began, once this many of the prepared pipelines' jobs ran.
		int,
	}
	@(private)
	Shader_Call_Prepare :: distinct mln_gfx.Shader_Key
	@(private)
	Shader_Call_Create :: distinct mln_gfx.Shader_Key
	@(private)
	Shader_Call_Prepare_Pipeline :: distinct mln_gfx.Pipeline_Key
	@(private)
	Shader_Call_Create_Pipeline :: distinct mln_gfx.Pipeline_Key

	// Returns memory from `allocator`; free with `shader_call_destroy`.
	@(private)
	shader_call_clone :: proc(self: ^Shader_Call, allocator := context.allocator) -> Shader_Call {
		switch &call in self {
		case Shader_Call_Prepare:
			return Shader_Call_Prepare(mln_gfx.shader_key_clone((^mln_gfx.Shader_Key)(&call)))
		case Shader_Call_Create:
			return Shader_Call_Create(mln_gfx.shader_key_clone((^mln_gfx.Shader_Key)(&call)))
		case Shader_Call_Prepare_Pipeline:
			return Shader_Call_Prepare_Pipeline(mln_gfx.pipeline_key_clone((^mln_gfx.Pipeline_Key)(&call), allocator))
		case Shader_Call_Create_Pipeline:
			return Shader_Call_Create_Pipeline(mln_gfx.pipeline_key_clone((^mln_gfx.Pipeline_Key)(&call), allocator))
		case int:
			return call
		}
		return {}
	}

	@(private)
	shader_call_destroy :: proc(self: ^Shader_Call) {
		switch &call in self {
		case Shader_Call_Prepare:
			mln_gfx.shader_key_destroy((^mln_gfx.Shader_Key)(&call))
		case Shader_Call_Create:
			mln_gfx.shader_key_destroy((^mln_gfx.Shader_Key)(&call))
		case Shader_Call_Prepare_Pipeline:
			mln_gfx.pipeline_key_destroy((^mln_gfx.Pipeline_Key)(&call))
		case Shader_Call_Create_Pipeline:
			mln_gfx.pipeline_key_destroy((^mln_gfx.Pipeline_Key)(&call))
		case int:
		}
		self^ = {}
	}

	// Whether both are the same call, of equal keys.
	@(private)
	shader_call_equal :: proc(a, b: ^Shader_Call) -> bool {
		switch &x in a {
		case Shader_Call_Prepare:
			y := (&b.(Shader_Call_Prepare)) or_return
			return mln_gfx.shader_key_equal((^mln_gfx.Shader_Key)(&x), (^mln_gfx.Shader_Key)(y))
		case Shader_Call_Create:
			y := (&b.(Shader_Call_Create)) or_return
			return mln_gfx.shader_key_equal((^mln_gfx.Shader_Key)(&x), (^mln_gfx.Shader_Key)(y))
		case Shader_Call_Prepare_Pipeline:
			y := (&b.(Shader_Call_Prepare_Pipeline)) or_return
			return mln_gfx.pipeline_key_equal((^mln_gfx.Pipeline_Key)(&x), (^mln_gfx.Pipeline_Key)(y))
		case Shader_Call_Create_Pipeline:
			y := (&b.(Shader_Call_Create_Pipeline)) or_return
			return mln_gfx.pipeline_key_equal((^mln_gfx.Pipeline_Key)(&x), (^mln_gfx.Pipeline_Key)(y))
		case int:
			return x == (b.(int) or_return)
		}
		return false
	}

	// Writes the call and its key, as the tests sort calls by and print them:
	// equal calls write the same text.
	@(private)
	shader_call_debug_format :: proc(b: ^strings.Builder, self: ^Shader_Call) {
		switch &call in self {
		case Shader_Call_Prepare:
			strings.write_string(b, "Prepare(")
			mln_gfx.shader_key_debug_format(b, (^mln_gfx.Shader_Key)(&call))
		case Shader_Call_Create:
			strings.write_string(b, "Create(")
			mln_gfx.shader_key_debug_format(b, (^mln_gfx.Shader_Key)(&call))
		case Shader_Call_Prepare_Pipeline:
			strings.write_string(b, "PreparePipeline(")
			mln_gfx.pipeline_key_debug_format(b, (^mln_gfx.Pipeline_Key)(&call))
		case Shader_Call_Create_Pipeline:
			strings.write_string(b, "CreatePipeline(")
			mln_gfx.pipeline_key_debug_format(b, (^mln_gfx.Pipeline_Key)(&call))
		case int:
			strings.write_string(b, "BeginPass(")
			strings.write_int(b, call)
		}
		strings.write_byte(b, ')')
	}

	// A pass's label and its depth and stencil attachment.
	@(private)
	Fake_Gpu_Pass :: struct {
		label:         string, // Owned.
		depth_stencil: Maybe(mln_gfx.Depth_Stencil_Attachment),
	}

	// The index in `passes` of a draw's pass, and the draw's scissor.
	@(private)
	Fake_Gpu_Scissor :: struct {
		pass_index: int,
		scissor:    mln_gfx.Scissor,
	}

	// The key of the shader a job prepared, and the thread it ran on
	// (`platform.thread_current_id`). Free it with `fake_gpu_job_destroy`.
	@(private)
	Fake_Gpu_Job :: struct {
		key:       mln_gfx.Shader_Key, // Owned.
		thread_id: int,
	}

	// Frees the key: the `destroy_item` of the channel whose sender
	// `fake_gpu_send_jobs_to` takes.
	@(private)
	fake_gpu_job_destroy :: proc(self: ^Fake_Gpu_Job) {
		mln_gfx.shader_key_destroy(&self.key)
		self^ = {}
	}

	// What fails to build, and with what error.
	@(private)
	Fake_Gpu_Failing :: struct {
		build: Build,
		error: mln_gfx.Gpu_Error, // Owned.
	}

	// The label of bindings, and whether a pipeline of their shader was made
	// before them.
	@(private)
	Fake_Gpu_Bound :: struct {
		label:         string, // Owned.
		pipeline_made: bool,
	}

	// The counter of `Fake_Gpu.pipeline_jobs_ran`. Crosses threads.
	@(private)
	Shared_Atomic_Usize :: struct {
		using arc:    support.Arc,
		atomic_usize: int, // atomic
	}

	// See the head of this file. Make it with `fake_gpu_default`; free it with
	// `fake_gpu_destroy`. Pass `&fake.gpu` where a `Gpu` is taken.
	@(private)
	Fake_Gpu :: struct {
		gpu:                         mln_gfx.Gpu,
		// Custom capabilities, if overridden from `fake_gpu_default_caps`.
		caps_override:               Maybe(mln_gfx.Caps),
		// The shader calls, in order.
		shader_calls:                [dynamic]Shader_Call, // Owned.
		// Each pass begun, with its label and depth/stencil attachment.
		passes:                      [dynamic]Fake_Gpu_Pass, // Owned.
		// The scissor of each draw, with the index in `passes` of its pass.
		scissors:                    [dynamic]Fake_Gpu_Scissor, // Owned.
		// Where each prepared shader's job reports the thread it ran on.
		jobs:                        Maybe(support.Sender(Fake_Gpu_Job)), // Owned.
		// Whether it prepares no shaders, as a backend that compiles them only
		// as they're made.
		prepares_no_shaders:         bool,
		// Whether it prepares no pipelines, as a backend that compiles them only
		// as they're made.
		prepares_no_pipelines:       bool,
		// How many of the prepared pipelines' jobs ran.
		pipeline_jobs_ran:           ^Shared_Atomic_Usize, // Strong.
		// What fails to build from now on, and with what error.
		failing:                     Maybe(Fake_Gpu_Failing), // Owned.
		buffers:                     mln_gfx.Slot_Map(mln_gfx.Buffer_Id, mln_gfx.Buffer_Info), // Owned.
		// The bytes written to each buffer, zeros where nothing was.
		buffer_bytes:                map[mln_gfx.Buffer_Id][dynamic]u8, // Owned.
		// The error that the next `gpu_create_texture` fails with; nil for
		// none. Borrowed: valid until that call takes it.
		next_texture_creation_error: mln_gfx.Gpu_Error,
		// The error that the next write to a texture fails with; nil for none.
		// Borrowed: valid until that call takes it.
		next_texture_write_error:    mln_gfx.Gpu_Error,
		textures:                    mln_gfx.Slot_Map(mln_gfx.Texture_Id, mln_gfx.Texture_Info), // Owned.
		// How many times the mips of each texture with mips were generated.
		mip_generations:             map[mln_gfx.Texture_Id]int, // Owned.
		samplers:                    mln_gfx.Slot_Map(mln_gfx.Sampler_Id, struct {}), // Owned.
		shaders:                     mln_gfx.Slot_Map(mln_gfx.Shader_Id, struct {}), // Owned.
		// How many shaders were made, destroyed ones too.
		shaders_made:                int,
		// The attachments' formats that each pipeline was made for.
		pipelines:                   mln_gfx.Slot_Map(mln_gfx.Pipeline_Id, mln_gfx.Target_Formats), // Owned.
		// The shaders that a pipeline was made of.
		piped_shaders:               map[mln_gfx.Shader_Id]struct{}, // Owned.
		bindings:                    mln_gfx.Slot_Map(mln_gfx.Bindings_Id, struct {}), // Owned.
		// The label of each bindings made, and whether a pipeline of its shader
		// was made before it.
		bound:                       [dynamic]Fake_Gpu_Bound, // Owned.
		geometry:                    mln_gfx.Slot_Map(mln_gfx.Geometry_Id, struct {}), // Owned.
		readbacks:                   mln_gfx.Slot_Map(mln_gfx.Readback_Id, int), // Owned.
		dependents:                  mln_gfx.Dependents, // Owned.
		in_pass:                     bool,
		// The formats of the open pass's attachments.
		open_targets:                Maybe(mln_gfx.Target_Formats),
		// The depth and stencil attachment of the open pass.
		open_depth_stencil:          Maybe(mln_gfx.Depth_Stencil_Attachment),
		// Whether the last pass into each depth texture discarded its depth,
		// and its stencil.
		discarded:                   map[mln_gfx.Texture_Id][2]bool, // Owned.
		// The depth and stencil textures that passes draw into only with one
		// color texture, by that color.
		paired:                      map[mln_gfx.Texture_Id]mln_gfx.Texture_Id, // Owned.
		// How many times `gpu_flush` succeeded.
		flushes:                     int,
		allocator:                   runtime.Allocator,
	}

	// A fake without resources. Returns memory from `allocator`; free with
	// `fake_gpu_destroy`.
	@(private)
	fake_gpu_default :: proc(allocator := context.allocator) -> Fake_Gpu {
		return {
			gpu = {vtable = &fake_gpu_vtable},
			shader_calls = make([dynamic]Shader_Call, allocator),
			passes = make([dynamic]Fake_Gpu_Pass, allocator),
			scissors = make([dynamic]Fake_Gpu_Scissor, allocator),
			pipeline_jobs_ran = support.arc_create(Shared_Atomic_Usize{}, allocator),
			buffers = mln_gfx.slot_map_make(mln_gfx.Buffer_Id, mln_gfx.Buffer_Info, nil, allocator),
			buffer_bytes = make(map[mln_gfx.Buffer_Id][dynamic]u8, allocator),
			textures = mln_gfx.slot_map_make(mln_gfx.Texture_Id, mln_gfx.Texture_Info, nil, allocator),
			mip_generations = make(map[mln_gfx.Texture_Id]int, allocator),
			samplers = mln_gfx.slot_map_make(mln_gfx.Sampler_Id, struct {}, nil, allocator),
			shaders = mln_gfx.slot_map_make(mln_gfx.Shader_Id, struct {}, nil, allocator),
			pipelines = mln_gfx.slot_map_make(mln_gfx.Pipeline_Id, mln_gfx.Target_Formats, nil, allocator),
			piped_shaders = make(map[mln_gfx.Shader_Id]struct{}, allocator),
			bindings = mln_gfx.slot_map_make(mln_gfx.Bindings_Id, struct {}, nil, allocator),
			bound = make([dynamic]Fake_Gpu_Bound, allocator),
			geometry = mln_gfx.slot_map_make(mln_gfx.Geometry_Id, struct {}, nil, allocator),
			readbacks = mln_gfx.slot_map_make(mln_gfx.Readback_Id, int, nil, allocator),
			dependents = mln_gfx.dependents_make(allocator),
			discarded = make(map[mln_gfx.Texture_Id][2]bool, allocator),
			paired = make(map[mln_gfx.Texture_Id]mln_gfx.Texture_Id, allocator),
			allocator = allocator,
		}
	}

	@(private)
	fake_gpu_destroy :: proc(self: ^Fake_Gpu) {
		support.destroy_list(&self.shader_calls, shader_call_destroy)
		for pass in self.passes {
			delete(pass.label, self.allocator)
		}
		delete(self.passes)
		delete(self.scissors)
		if jobs, ok := &self.jobs.?; ok {
			support.sender_destroy(jobs)
		}
		support.arc_release(self.pipeline_jobs_ran)
		if failing, ok := &self.failing.?; ok {
			mln_gfx.gpu_error_destroy(&failing.error, self.allocator)
		}
		mln_gfx.slot_map_destroy(&self.buffers)
		for _, bytes_ in self.buffer_bytes {
			delete(bytes_)
		}
		delete(self.buffer_bytes)
		mln_gfx.slot_map_destroy(&self.textures)
		delete(self.mip_generations)
		mln_gfx.slot_map_destroy(&self.samplers)
		mln_gfx.slot_map_destroy(&self.shaders)
		mln_gfx.slot_map_destroy(&self.pipelines)
		delete(self.piped_shaders)
		mln_gfx.slot_map_destroy(&self.bindings)
		for bound in self.bound {
			delete(bound.label, self.allocator)
		}
		delete(self.bound)
		mln_gfx.slot_map_destroy(&self.geometry)
		mln_gfx.slot_map_destroy(&self.readbacks)
		mln_gfx.dependents_destroy(&self.dependents)
		delete(self.discarded)
		delete(self.paired)
		self^ = {}
	}

	// Sets the capabilities reported by `gpu_caps`.
	@(private)
	fake_gpu_set_caps :: proc(self: ^Fake_Gpu, caps: mln_gfx.Caps) {
		self.caps_override = caps
	}

	// How many resources are live: made and not destroyed, readbacks
	// included.
	@(private)
	fake_gpu_live :: proc(self: ^Fake_Gpu) -> int {
		return(
			mln_gfx.slot_map_len(&self.buffers) +
			mln_gfx.slot_map_len(&self.textures) +
			mln_gfx.slot_map_len(&self.samplers) +
			mln_gfx.slot_map_len(&self.shaders) +
			mln_gfx.slot_map_len(&self.pipelines) +
			mln_gfx.slot_map_len(&self.bindings) +
			mln_gfx.slot_map_len(&self.geometry) +
			mln_gfx.slot_map_len(&self.readbacks) \
		)
	}

	// Makes it prepare no shaders from now on (`gpu_prepares_shaders`).
	@(private)
	fake_gpu_prepare_no_shaders :: proc(self: ^Fake_Gpu) {
		self.prepares_no_shaders = true
	}

	// Makes every build of `what` fail with `error`, of which it keeps a clone,
	// from now on.
	@(private)
	fake_gpu_fail_builds :: proc(self: ^Fake_Gpu, what: Build, error: mln_gfx.Gpu_Error) {
		previous := self.failing
		self.failing = Fake_Gpu_Failing{what, mln_gfx.gpu_error_clone(error, self.allocator)}
		if failing, ok := &previous.?; ok {
			mln_gfx.gpu_error_destroy(&failing.error, self.allocator)
		}
	}

	// Makes it prepare no pipelines from now on (`gpu_prepares_pipelines`).
	@(private)
	fake_gpu_prepare_no_pipelines :: proc(self: ^Fake_Gpu) {
		self.prepares_no_pipelines = true
	}

	// Hands out a job for each shader prepared from now on, which sends
	// its key and the thread it runs on to `jobs`. Takes ownership of `jobs`,
	// whose channel drops its items with `fake_gpu_job_destroy`.
	@(private)
	fake_gpu_send_jobs_to :: proc(self: ^Fake_Gpu, jobs: support.Sender(Fake_Gpu_Job)) {
		previous := self.jobs
		self.jobs = jobs
		if sender, ok := &previous.?; ok {
			support.sender_destroy(sender)
		}
	}

	// The bytes of `buffer`, as its writes left them; nil for a buffer it
	// doesn't have. Borrowed: valid until the buffer is written or destroyed.
	@(private)
	fake_gpu_buffer_bytes :: proc(self: ^Fake_Gpu, buffer: mln_gfx.Buffer_Id) -> []u8 {
		bytes_, found := self.buffer_bytes[buffer]
		if !found {
			return nil
		}
		if len(bytes_) == 0 {
			// Nil says that there is no such buffer.
			@(static) empty_storage: [1]u8
			return empty_storage[:0]
		}
		return bytes_[:]
	}

	// Makes passes draw into `depth_stencil` only with `color`, as into
	// the attachments of a framebuffer made elsewhere, such as a window's.
	@(private)
	fake_gpu_pair_attachments :: proc(self: ^Fake_Gpu, color: mln_gfx.Texture_Id, depth_stencil: mln_gfx.Texture_Id) {
		self.paired[depth_stencil] = color
	}

	// How many times the mips of `texture` were generated, false for a
	// texture without mips.
	@(private)
	fake_gpu_mip_generations :: proc(self: ^Fake_Gpu, texture: mln_gfx.Texture_Id) -> (generations: int, ok: bool) {
		return self.mip_generations[texture]
	}

	// The error of a build of `what`, if it fails. Its text lives in temp
	// memory.
	@(private = "file")
	fake_gpu_build_failure :: proc(self: ^Fake_Gpu, what: Build) -> mln_gfx.Gpu_Error {
		if failing, ok := self.failing.?; ok && failing.build == what {
			return mln_gfx.gpu_error_clone(failing.error, context.temp_allocator)
		}
		return nil
	}

	@(private = "file")
	fake_gpu_buffer :: proc(
		self: ^Fake_Gpu,
		buffer: mln_gfx.Buffer_Id,
	) -> (
		info: mln_gfx.Buffer_Info,
		err: mln_gfx.Gpu_Error,
	) {
		found := mln_gfx.slot_map_require(&self.buffers, buffer) or_return
		return found^, nil
	}

	@(private = "file")
	fake_gpu_texture :: proc(
		self: ^Fake_Gpu,
		texture: mln_gfx.Texture_Id,
	) -> (
		info: mln_gfx.Texture_Info,
		err: mln_gfx.Gpu_Error,
	) {
		found := mln_gfx.slot_map_require(&self.textures, texture) or_return
		return found^, nil
	}

	@(private = "file")
	fake_gpu_shader :: proc(self: ^Fake_Gpu, shader: mln_gfx.Shader_Id) -> mln_gfx.Gpu_Error {
		return mln_gfx.slot_map_check(&self.shaders, shader)
	}

	@(private = "file")
	fake_gpu_outside_pass :: proc(self: ^Fake_Gpu, call: string) -> mln_gfx.Gpu_Error {
		if self.in_pass {
			return mln_gfx.open_pass(call)
		}
		return nil
	}

	@(private = "file", rodata)
	fake_gpu_vtable := mln_gfx.Gpu_VTable {
		caps                      = fake_gpu_caps,
		create_buffer             = fake_gpu_create_buffer,
		write_buffer              = fake_gpu_write_buffer,
		create_texture            = fake_gpu_create_texture,
		write_texture             = fake_gpu_write_texture,
		write_texture_from_gpu    = fake_gpu_write_texture_from_gpu,
		write_texture_from_bitmap = fake_gpu_write_texture_from_bitmap,
		generate_mipmaps          = fake_gpu_generate_mipmaps,
		create_sampler            = fake_gpu_create_sampler,
		create_shader             = fake_gpu_create_shader,
		prepares_shaders          = fake_gpu_prepares_shaders,
		prepares_pipelines        = fake_gpu_prepares_pipelines,
		prepare_pipeline          = fake_gpu_prepare_pipeline,
		prepare_shader            = fake_gpu_prepare_shader,
		create_pipeline           = fake_gpu_create_pipeline,
		create_bindings           = fake_gpu_create_bindings,
		create_geometry           = fake_gpu_create_geometry,
		destroy                   = fake_gpu_destroy_resource,
		begin_pass                = fake_gpu_begin_pass,
		draw                      = fake_gpu_draw,
		lend                      = fake_gpu_lend,
		end_pass                  = fake_gpu_end_pass,
		flush                     = fake_gpu_flush,
		read_texture              = fake_gpu_read_texture,
		take_readback             = fake_gpu_take_readback,
	}

	@(private = "file")
	fake_gpu_caps :: proc(gpu: ^mln_gfx.Gpu) -> ^mln_gfx.Caps {
		self := container_of(gpu, Fake_Gpu, "gpu")
		if caps, overridden := &self.caps_override.?; overridden {
			return caps
		}
		return &fake_gpu_default_caps
	}

	@(private = "file")
	fake_gpu_create_buffer :: proc(
		gpu: ^mln_gfx.Gpu,
		desc: ^mln_gfx.Buffer_Desc,
	) -> (
		id: mln_gfx.Buffer_Id,
		err: mln_gfx.Gpu_Error,
	) {
		self := container_of(gpu, Fake_Gpu, "gpu")
		size := support.next_multiple_of(desc.size, 4)
		buffer := mln_gfx.slot_map_insert(&self.buffers, mln_gfx.Buffer_Info{usage = desc.usage, size = size})
		self.buffer_bytes[buffer] = make([dynamic]u8, int(size), self.allocator)
		return buffer, nil
	}

	@(private = "file")
	fake_gpu_write_buffer :: proc(
		gpu: ^mln_gfx.Gpu,
		buffer: mln_gfx.Buffer_Id,
		offset: u64,
		data: []u8,
	) -> mln_gfx.Gpu_Error {
		self := container_of(gpu, Fake_Gpu, "gpu")
		info := fake_gpu_buffer(self, buffer) or_return
		mln_gfx.check_write(offset, len(data), info.size) or_return
		if bytes_, found := &self.buffer_bytes[buffer]; found {
			copy(bytes_[int(offset):][:len(data)], data)
		}
		return nil
	}

	@(private = "file")
	fake_gpu_create_texture :: proc(
		gpu: ^mln_gfx.Gpu,
		desc: ^mln_gfx.Texture_Desc,
	) -> (
		id: mln_gfx.Texture_Id,
		err: mln_gfx.Gpu_Error,
	) {
		self := container_of(gpu, Fake_Gpu, "gpu")
		if error := self.next_texture_creation_error; error != nil {
			self.next_texture_creation_error = nil
			return {}, error
		}
		_ = mln_gfx.check_mips(desc) or_return
		sample_count := mln_gfx.check_samples(desc, mln_gfx.gpu_caps(gpu).sample_counts) or_return
		texture := mln_gfx.slot_map_insert(
			&self.textures,
			mln_gfx.Texture_Info {
				format = desc.format,
				size = desc.size,
				usage = desc.usage,
				sample_count = sample_count,
			},
		)
		if desc.mipmapped {
			self.mip_generations[texture] = 0
		}
		return texture, nil
	}

	@(private = "file")
	fake_gpu_write_texture :: proc(
		gpu: ^mln_gfx.Gpu,
		texture: mln_gfx.Texture_Id,
		region: mln_gfx.Texture_Region,
		data: []u8,
	) -> mln_gfx.Gpu_Error {
		self := container_of(gpu, Fake_Gpu, "gpu")
		if error := self.next_texture_write_error; error != nil {
			self.next_texture_write_error = nil
			return error
		}
		info := fake_gpu_texture(self, texture) or_return
		format, ok := info.format.?
		if !ok {
			return mln_gfx.Gpu_Error_Invalid("a texture without a format")
		}
		region := region
		bytes_per_row := mln_gfx.texture_region_bytes_per_row(&region, info.size, format) or_return
		expected := bytes_per_row * int(region.size.height)
		if len(data) != expected {
			return mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%d bytes for a region of %d", len(data), expected))
		}
		return nil
	}

	@(private = "file")
	fake_gpu_write_texture_from_gpu :: proc(
		gpu: ^mln_gfx.Gpu,
		texture: mln_gfx.Texture_Id,
		source: ^mln_gfx.Gpu_Image,
		regions: []mln_gfx.Texture_Copy,
	) -> mln_gfx.Gpu_Error {
		self := container_of(gpu, Fake_Gpu, "gpu")
		fake_gpu_outside_pass(self, "write_texture_from_gpu") or_return
		_ = fake_gpu_texture(self, texture) or_return
		if error := self.next_texture_write_error; error != nil {
			self.next_texture_write_error = nil
			return error
		}
		return nil
	}

	@(private = "file")
	fake_gpu_write_texture_from_bitmap :: proc(
		gpu: ^mln_gfx.Gpu,
		texture: mln_gfx.Texture_Id,
		x, y: u32,
		bitmap: web.Object,
	) -> mln_gfx.Gpu_Error {
		info := fake_gpu_texture(container_of(gpu, Fake_Gpu, "gpu"), texture) or_return
		size := web.bitmap_size(bitmap)
		if size.x == 0 || size.y == 0 || x + size.x > info.size.width || y + size.y > info.size.height {
			return mln_gfx.Gpu_Error_Invalid("bitmap is closed or outside the texture")
		}
		return nil
	}

	@(private = "file")
	fake_gpu_generate_mipmaps :: proc(gpu: ^mln_gfx.Gpu, texture: mln_gfx.Texture_Id) -> mln_gfx.Gpu_Error {
		self := container_of(gpu, Fake_Gpu, "gpu")
		fake_gpu_outside_pass(self, "generate_mipmaps") or_return
		_ = fake_gpu_texture(self, texture) or_return
		generations, ok := &self.mip_generations[texture]
		if !ok {
			return mln_gfx.Gpu_Error_Invalid("generating the mips of a texture without them")
		}
		generations^ += 1
		return nil
	}

	@(private = "file")
	fake_gpu_create_sampler :: proc(
		gpu: ^mln_gfx.Gpu,
		state: mln_gfx.Sampler_State,
	) -> (
		id: mln_gfx.Sampler_Id,
		err: mln_gfx.Gpu_Error,
	) {
		self := container_of(gpu, Fake_Gpu, "gpu")
		return mln_gfx.slot_map_insert(&self.samplers, {}), nil
	}

	@(private = "file")
	fake_gpu_create_shader :: proc(
		gpu: ^mln_gfx.Gpu,
		key: ^mln_gfx.Shader_Key,
	) -> (
		id: mln_gfx.Shader_Id,
		err: mln_gfx.Gpu_Error,
	) {
		self := container_of(gpu, Fake_Gpu, "gpu")
		append(&self.shader_calls, Shader_Call_Create(mln_gfx.shader_key_clone(key)))
		fake_gpu_build_failure(self, .Shaders) or_return
		self.shaders_made += 1
		return mln_gfx.slot_map_insert(&self.shaders, {}), nil
	}

	@(private = "file")
	fake_gpu_prepares_shaders :: proc(gpu: ^mln_gfx.Gpu) -> bool {
		self := container_of(gpu, Fake_Gpu, "gpu")
		return !self.prepares_no_shaders
	}

	@(private = "file")
	fake_gpu_prepares_pipelines :: proc(gpu: ^mln_gfx.Gpu) -> bool {
		self := container_of(gpu, Fake_Gpu, "gpu")
		return !self.prepares_no_pipelines
	}

	@(private = "file")
	fake_gpu_prepare_pipeline :: proc(gpu: ^mln_gfx.Gpu, desc: ^mln_gfx.Pipeline_Desc) -> mln_gfx.Compile_Job {
		self := container_of(gpu, Fake_Gpu, "gpu")
		append(&self.shader_calls, Shader_Call_Prepare_Pipeline(mln_gfx.pipeline_desc_to_key(desc^, self.allocator)))
		return support.job_make(support.arc_clone(self.pipeline_jobs_ran), proc(ran: ^^Shared_Atomic_Usize) {
				_ = sync.atomic_add_explicit(&ran^.atomic_usize, 1, .Relaxed)
			}, proc(ran: ^^Shared_Atomic_Usize) {support.arc_release(ran^)}, self.allocator)
	}

	@(private = "file")
	fake_gpu_prepare_shader :: proc(gpu: ^mln_gfx.Gpu, key: ^mln_gfx.Shader_Key) -> mln_gfx.Compile_Job {
		self := container_of(gpu, Fake_Gpu, "gpu")
		append(&self.shader_calls, Shader_Call_Prepare(mln_gfx.shader_key_clone(key)))
		jobs, ok := self.jobs.?
		if !ok {
			return {}
		}
		// The job's captures.
		Compile_Work :: struct {
			jobs: support.Sender(Fake_Gpu_Job), // Owned.
			key:  mln_gfx.Shader_Key, // Owned.
		}
		return support.job_make(
			Compile_Work{support.sender_clone(jobs), mln_gfx.shader_key_clone(key)},
			proc(work: ^Compile_Work) {
				key := work.key
				work.key = {}
				_ = support.sender_send(work.jobs, Fake_Gpu_Job{key, platform.thread_current_id()})
			},
			proc(work: ^Compile_Work) {
				support.sender_destroy(&work.jobs)
				mln_gfx.shader_key_destroy(&work.key)
			},
			self.allocator,
		)
	}

	@(private = "file")
	fake_gpu_create_pipeline :: proc(
		gpu: ^mln_gfx.Gpu,
		desc: ^mln_gfx.Pipeline_Desc,
	) -> (
		id: mln_gfx.Pipeline_Id,
		err: mln_gfx.Gpu_Error,
	) {
		self := container_of(gpu, Fake_Gpu, "gpu")
		fake_gpu_shader(self, desc.shader) or_return
		append(&self.shader_calls, Shader_Call_Create_Pipeline(mln_gfx.pipeline_desc_to_key(desc^, self.allocator)))
		fake_gpu_build_failure(self, .Pipelines) or_return
		self.piped_shaders[desc.shader] = {}
		return mln_gfx.dependents_insert_pipeline(&self.dependents, &self.pipelines, desc.shader, desc.targets), nil
	}

	@(private = "file")
	fake_gpu_create_bindings :: proc(
		gpu: ^mln_gfx.Gpu,
		desc: ^mln_gfx.Bindings_Desc,
	) -> (
		id: mln_gfx.Bindings_Id,
		err: mln_gfx.Gpu_Error,
	) {
		self := container_of(gpu, Fake_Gpu, "gpu")
		fake_gpu_shader(self, desc.shader) or_return
		for entry in desc.entries {
			switch e in entry {
			case mln_gfx.Bind_Group_Entry_Buffer:
				_ = fake_gpu_buffer(self, e.buffer) or_return
			case mln_gfx.Bind_Group_Entry_Texture:
				_ = fake_gpu_texture(self, e.texture) or_return
				mln_gfx.slot_map_check(&self.samplers, e.sampler) or_return
			}
		}
		append(
			&self.bound,
			Fake_Gpu_Bound{strings.clone(desc.label, self.allocator), desc.shader in self.piped_shaders},
		)
		return mln_gfx.dependents_insert_bindings(&self.dependents, &self.bindings, desc, {}), nil
	}

	@(private = "file")
	fake_gpu_create_geometry :: proc(
		gpu: ^mln_gfx.Gpu,
		desc: ^mln_gfx.Geometry_Desc,
	) -> (
		id: mln_gfx.Geometry_Id,
		err: mln_gfx.Gpu_Error,
	) {
		self := container_of(gpu, Fake_Gpu, "gpu")
		fake_gpu_shader(self, desc.shader) or_return
		for binding in desc.vertex_buffers {
			_ = fake_gpu_buffer(self, binding.slice.buffer) or_return
		}
		_ = fake_gpu_buffer(self, desc.index_buffer) or_return
		return mln_gfx.dependents_insert_geometry(&self.dependents, &self.geometry, desc, {}), nil
	}

	// Destroys a resource; `fake_gpu_destroy` frees the fake itself.
	@(private = "file")
	fake_gpu_destroy_resource :: proc(gpu: ^mln_gfx.Gpu, resource: mln_gfx.Resource_Id) -> mln_gfx.Gpu_Error {
		self := container_of(gpu, Fake_Gpu, "gpu")
		mln_gfx.dependents_remove(&self.dependents, resource) or_return
		switch id in resource {
		case mln_gfx.Buffer_Id:
			_, _ = mln_gfx.slot_map_remove(&self.buffers, id)
			_, bytes_ := delete_key(&self.buffer_bytes, id)
			delete(bytes_)
		case mln_gfx.Texture_Id:
			_, _ = mln_gfx.slot_map_remove(&self.textures, id)
			delete_key(&self.mip_generations, id)
			delete_key(&self.discarded, id)
		case mln_gfx.Sampler_Id:
			_, _ = mln_gfx.slot_map_remove(&self.samplers, id)
		case mln_gfx.Shader_Id:
			_, _ = mln_gfx.slot_map_remove(&self.shaders, id)
		case mln_gfx.Pipeline_Id:
			_, _ = mln_gfx.slot_map_remove(&self.pipelines, id)
		case mln_gfx.Bindings_Id:
			_, _ = mln_gfx.slot_map_remove(&self.bindings, id)
		case mln_gfx.Geometry_Id:
			_, _ = mln_gfx.slot_map_remove(&self.geometry, id)
		case mln_gfx.Readback_Id:
			_, _ = mln_gfx.slot_map_remove(&self.readbacks, id)
		}
		return nil
	}

	@(private = "file")
	fake_gpu_texture_info :: proc(id: mln_gfx.Texture_Id, self: ^Fake_Gpu) -> (info: mln_gfx.Texture_Info, ok: bool) {
		found := mln_gfx.slot_map_get(&self.textures, id)
		if found == nil {
			return {}, false
		}
		return found^, true
	}

	@(private = "file")
	fake_gpu_begin_pass :: proc(gpu: ^mln_gfx.Gpu, desc: ^mln_gfx.Pass_Desc) -> mln_gfx.Gpu_Error {
		self := container_of(gpu, Fake_Gpu, "gpu")
		fake_gpu_outside_pass(self, "begin_pass") or_return
		append(&self.shader_calls, sync.atomic_load_explicit(&self.pipeline_jobs_ran.atomic_usize, .Relaxed))
		color, has_color := desc.color.?
		if has_color {
			_ = fake_gpu_texture(self, color.texture) or_return
		}
		attachment, has_depth := desc.depth_stencil.?
		info: mln_gfx.Texture_Info
		if has_depth {
			info = fake_gpu_texture(self, attachment.texture) or_return
		}
		if !has_color && !has_depth {
			return mln_gfx.Gpu_Error_Invalid("a pass without attachments")
		}
		target := mln_gfx.check_pass(desc, fake_gpu_texture_info, self) or_return
		if has_depth {
			if paired, ok := self.paired[attachment.texture]; ok && (!has_color || color.texture != paired) {
				return mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s: a depth and stencil with another color", desc.label))
			}
			// Whether the last pass discarded the depth, and the stencil.
			discarded := self.discarded[attachment.texture]
			format, has_format := info.format.?
			has_stencil := has_format && mln_gfx.texture_format_has_stencil(format)
			_, loads_depth := attachment.depth.(mln_gfx.Load_Op_Load)
			_, loads_stencil := attachment.stencil.(mln_gfx.Load_Op_Load)
			if discarded[0] && loads_depth || has_stencil && discarded[1] && loads_stencil {
				return mln_gfx.Gpu_Error_Invalid(
					fmt.tprintf("%s: loads a depth or stencil that the last pass discarded", desc.label),
				)
			}
		}
		self.in_pass = true
		self.open_targets = target.targets
		self.open_depth_stencil = desc.depth_stencil
		append(&self.passes, Fake_Gpu_Pass{strings.clone(desc.label, self.allocator), desc.depth_stencil})
		return nil
	}

	@(private = "file")
	fake_gpu_draw :: proc(gpu: ^mln_gfx.Gpu, draw: ^mln_gfx.Draw) -> mln_gfx.Gpu_Error {
		self := container_of(gpu, Fake_Gpu, "gpu")
		if !self.in_pass {
			return mln_gfx.no_pass("a draw")
		}
		made_for := mln_gfx.slot_map_require(&self.pipelines, draw.pipeline) or_return
		if self.open_targets != made_for^ {
			return mln_gfx.Gpu_Error_Invalid(
				fmt.tprintf("a pipeline for %v in a pass over %v", made_for^, self.open_targets),
			)
		}
		mln_gfx.slot_map_check(&self.bindings, draw.bindings) or_return
		mln_gfx.slot_map_check(&self.geometry, draw.geometry) or_return
		append(&self.scissors, Fake_Gpu_Scissor{max(len(self.passes) - 1, 0), draw.dynamic_.scissor})
		return nil
	}

	@(private = "file")
	fake_gpu_lend :: proc(gpu: ^mln_gfx.Gpu, f: support.Closure(proc(env: rawptr, value: any))) -> mln_gfx.Gpu_Error {
		unit: struct{}
		f.call(f.env, unit)
		return nil
	}

	@(private = "file")
	fake_gpu_end_pass :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		self := container_of(gpu, Fake_Gpu, "gpu")
		if !self.in_pass {
			return mln_gfx.no_pass("end_pass")
		}
		self.in_pass = false
		if attachment, ok := self.open_depth_stencil.?; ok {
			self.open_depth_stencil = nil
			self.discarded[attachment.texture] = {
				attachment.depth_store == .Discard,
				attachment.stencil_store == .Discard,
			}
		}
		return nil
	}

	@(private = "file")
	fake_gpu_flush :: proc(gpu: ^mln_gfx.Gpu, wait: mln_gfx.Wait) -> mln_gfx.Gpu_Error {
		self := container_of(gpu, Fake_Gpu, "gpu")
		fake_gpu_outside_pass(self, "flush") or_return
		self.flushes += 1
		return nil
	}

	@(private = "file")
	fake_gpu_read_texture :: proc(
		gpu: ^mln_gfx.Gpu,
		texture: mln_gfx.Texture_Id,
		region: mln_gfx.Texture_Region,
	) -> (
		readback: mln_gfx.Readback_Id,
		err: mln_gfx.Gpu_Error,
	) {
		self := container_of(gpu, Fake_Gpu, "gpu")
		fake_gpu_outside_pass(self, "read_texture") or_return
		info: Maybe(mln_gfx.Texture_Info)
		if found := mln_gfx.slot_map_get(&self.textures, texture); found != nil {
			info = found^
		}
		checked := mln_gfx.check_readback(info, region) or_return
		return mln_gfx.slot_map_insert(&self.readbacks, mln_gfx.readback_len(&checked)), nil
	}

	@(private = "file")
	fake_gpu_take_readback :: proc(
		gpu: ^mln_gfx.Gpu,
		readback: mln_gfx.Readback_Id,
		wait: mln_gfx.Wait,
		allocator: runtime.Allocator,
	) -> (
		texels: Maybe([dynamic]u8),
		err: mln_gfx.Gpu_Error,
	) {
		self := container_of(gpu, Fake_Gpu, "gpu")
		len_ := mln_gfx.slot_map_take(&self.readbacks, readback) or_return
		return make([dynamic]u8, len_, allocator), nil
	}
}

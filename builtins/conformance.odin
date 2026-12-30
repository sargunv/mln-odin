package mln_builtins

// Frames that every `mln_gfx.Gpu` draws alike, for each backend's tests.
//
// `clip_mask_and_background` draws a clipping mask into the stencil buffer as
// an ordinary draw, then the background shader tested against it. The mask
// covers the left half, so the background colors only that half;
// `prepared_shaders` draws it with shaders compiled ahead. `stored_stencil`
// draws the mask in one pass and the background in the next, and
// `stencil_cleared_in_pass` clears the stencil inside a pass, on a backend
// that clears it there. `invalid_calls` checks the calls that every backend
// rejects, and `foreign_ids` that a backend takes no other backend's ids,
// `readbacks` what a readback copies, `custom_layers` what a custom layer is
// lent, `imported_textures` textures made elsewhere, and `resources_in_use`
// what destroying a resource that pipelines, bindings or geometry were made of
// does. `cases_instanced_walls` draws fill extrusion walls over the left half,
// and `wall_quads` draws them again from quads of their own, as `pulled_walls`
// does from a vertex buffer it reads by vertex index. `written_vertex_texels`
// and `drawn_vertex_texels` draw each quarter of the target in the color of a
// texel that the vertex stage reads, of a texture written or drawn into just
// before. `mipmapped_targets` samples the mips of a texture drawn into,
// minified, and `mipmapped_writes` those of a texture written. The other cases
// draw one color over the whole target, as `transparent_replace` does to check
// that `Replace` doesn't blend, and `max_blend` twice, to check that `Max`
// keeps the greater. `terrain_heights` reads back the heights that the
// terrain's height rule reads on the GPU, against the CPU's, and
// `depth_compare` verifies hardware comparison sampling of a `Depth16_Unorm`
// depth map.
//
// `checks` lists the checks that take a backend alone, and
// `assert_checks_pass` runs them with a backend's own. `capture`
// (conformance_logs.odin) catches what a backend logs.
//
// A check that doesn't hold returns its message as a `Gpu_Error_Invalid`.

@(require) import "core:fmt" // feature: gpu-conformance
@(require) import "core:mem" // feature: gpu-conformance
@(require) import "core:slice" // feature: gpu-conformance
@(require) import "core:strings" // feature: gpu-conformance

@(require) import mln_engine "mln:engine" // feature: gpu-conformance
@(require) import mln_gfx "mln:gfx" // feature: gpu-conformance
@(require) import "mln:support" // feature: gpu-conformance
@(require) import "mln:sys/platform" // feature: gpu-conformance

when FEATURE_GPU_CONFORMANCE {
	// A conformance check of a backend alone, by name.
	Checks_Result :: struct {
		name:  string, // Borrowed: static.
		check: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error,
	}

	// The checks that take a backend alone and that every backend passes, by
	// name. `wall_quads` is not one: its program draws the walls of devices
	// that rasterize on the CPU (`mln_gfx.Caps.cpu_rasterizer`), which Metal
	// never does, so it has no MSL; each other backend runs it as its own.
	@(rodata)
	checks := [?]Checks_Result {
		{"clip_mask_and_background", clip_mask_and_background},
		{"prepared_shaders", prepared_shaders},
		{"stored_stencil", stored_stencil},
		{"stencil_cleared_in_pass", stencil_cleared_in_pass},
		{"invalid_calls", invalid_calls},
		{"transparent_replace", transparent_replace},
		{"max_blend", max_blend},
		{"topologies", topologies},
		{"depth_only", depth_only},
		{"depth_compare", depth_compare},
		{"written_vertex_texels", written_vertex_texels},
		{"drawn_vertex_texels", drawn_vertex_texels},
		{"terrain_heights", terrain_heights},
		{"mipmapped_targets", mipmapped_targets},
		{"mipmapped_writes", mipmapped_writes},
		{"vertex_layouts", vertex_layouts},
		{"readbacks", readbacks},
		{"resources_in_use", resources_in_use},
		{"instanced_walls", cases_instanced_walls},
		{"pulled_walls", pulled_walls},
		{"msaa_resolve", msaa_resolve},
	}

	// Runs `checks` and then `own`, each on a backend that `new_` makes for it,
	// and returns a line for every check that returned an error: the caller
	// expects none. nil for the first check skips them all, where the machine
	// has no device; nil for a later one, a device that the first check had and
	// that went, ends the list with a line that says so.
	//
	// `new_`, which gets `data`, returns a backend that this owns:
	// `destroy_gpu` frees each one after its check. It gets what `new_`
	// returned, never nil.
	//
	// Returns memory from `allocator`, the lines too; a test passes
	// `context.temp_allocator` and frees nothing.
	assert_checks_pass :: proc(
		own: []Checks_Result,
		new_: proc(data: $D) -> ^mln_gfx.Gpu,
		data: D,
		destroy_gpu: proc(gpu: ^mln_gfx.Gpu),
		allocator := context.allocator,
	) -> (
		failures: [dynamic]string,
	) {
		failures = make([dynamic]string, allocator)
		for index in 0 ..< len(checks) + len(own) {
			check := checks[index] if index < len(checks) else own[index - len(checks)]
			gpu := new_(data)
			if gpu == nil {
				if index != 0 {
					append(
						&failures,
						fmt.aprintf(
							"no device for %s after earlier checks had one",
							check.name,
							allocator = allocator,
						),
					)
				}
				return failures
			}
			if error := check.check(gpu); error != nil {
				b := strings.builder_make(allocator)
				strings.write_string(&b, check.name)
				strings.write_string(&b, ": ")
				mln_gfx.gpu_error_format(&b, error)
				append(&failures, strings.to_string(b))
			}
			destroy_gpu(gpu)
		}
		return failures
	}

	// The size of the frame's color texture.
	SIZE :: mln_gfx.Size {
		width  = 64,
		height = 32,
	}
	@(private)
	EXTENT :: f32(8192.0)

	// A column-major matrix that maps tile x `0..EXTENT` to clip x `-1..x_max`
	// and tile y `0..EXTENT` to clip y `-1..1`.
	@(private)
	tile_matrix :: proc(x_max: f32) -> [16]f32 {
		sx := (x_max + 1.0) / EXTENT
		sy := 2.0 / EXTENT
		return {sx, 0.0, 0.0, 0.0, 0.0, sy, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, -1.0, -1.0, 0.0, 1.0}
	}

	@(private)
	buffer :: proc(
		gpu: ^mln_gfx.Gpu,
		usage: mln_gfx.Buffer_Usage,
		data: []u8,
	) -> (
		id: mln_gfx.Buffer_Id,
		err: mln_gfx.Gpu_Error,
	) {
		buffer := mln_gfx.gpu_create_buffer(gpu, &{label = "test", usage = usage, size = u64(len(data))}) or_return
		mln_gfx.gpu_write_buffer(gpu, buffer, 0, data) or_return
		return buffer, nil
	}

	@(private)
	paint_params :: proc(gpu: ^mln_gfx.Gpu) -> (entry: mln_gfx.Bind_Group_Entry, err: mln_gfx.Gpu_Error) {
		params: mln_gfx.Global_Paint_Params_UBO
		bytes_ := mem.ptr_to_bytes(&params)
		return whole(mln_gfx.PAINT_PARAMS_ID, buffer(gpu, .Uniform, bytes_) or_return, bytes_), nil
	}

	// The entry of the whole of `buffer`, which holds `data`, at `id`.
	@(private)
	whole :: proc(id: mln_gfx.Buffer_Binding, buffer: mln_gfx.Buffer_Id, data: []u8) -> mln_gfx.Bind_Group_Entry {
		return mln_gfx.Bind_Group_Entry_Buffer{id = id, buffer = buffer, size = u64(len(data))}
	}

	// The location of `program`'s attribute `name`, which it has.
	@(private)
	location :: proc(program: ^mln_gfx.Program, name: string) -> u32 {
		index, found := mln_gfx.program_location(program, name)
		assert(found, "the program has no attribute of the name")
		return u32(index)
	}

	// A vertex buffer slot of geometry, reading `buffer` from `offset` with
	// `layout`, which it borrows.
	@(private)
	vertex_buffer :: proc(
		layout: ^mln_gfx.Vertex_Buffer_Layout,
		buffer: mln_gfx.Buffer_Id,
		offset: u64,
	) -> mln_gfx.Vertex_Buffer_Binding {
		return {layout = layout, slice = {buffer = buffer, offset = offset}}
	}

	// The layout of a buffer of `program`'s attribute `pos`, alone. Returns
	// memory from `allocator`; free with `mln_gfx.vertex_buffer_layout_destroy`.
	@(private)
	position_layout :: proc(
		program: ^mln_gfx.Program,
		allocator := context.allocator,
	) -> mln_gfx.Vertex_Buffer_Layout {
		location := location(program, "pos")
		return {
			stride = 4,
			step = .Vertex,
			attributes = slice.clone_to_dynamic(
				[]mln_gfx.Vertex_Attribute{{location = location, format = .Short2}},
				allocator,
			),
		}
	}

	// The dynamic state of a draw over the whole of a target of `SIZE`.
	@(private)
	DYNAMIC_STATE :: mln_gfx.Dynamic_State {
		depth_range = {0.0, 1.0},
		scissor = {x = 0, y = 0, width = SIZE.width, height = SIZE.height},
		stencil_reference = 0,
		blend_constant = {0.0, 0.0, 0.0, 0.0},
		line_width = 1.0,
	}

	// A draw of `index_count` indices, the first instance and global index 0.
	@(private)
	draw :: proc(
		pipeline: mln_gfx.Pipeline_Id,
		bindings: mln_gfx.Bindings_Id,
		geometry: mln_gfx.Geometry_Id,
		index_count: u32,
	) -> mln_gfx.Draw {
		return {
			pipeline = pipeline,
			bindings = bindings,
			geometry = geometry,
			index_count = index_count,
			instance_count = 1,
			global_index = 0,
			dynamic_ = DYNAMIC_STATE,
		}
	}

	// The quad over the tile, as two triangles.
	@(private)
	quad :: proc(
		gpu: ^mln_gfx.Gpu,
	) -> (
		vertices: mln_gfx.Buffer_Id,
		indices: mln_gfx.Buffer_Id,
		err: mln_gfx.Gpu_Error,
	) {
		return quad_with_extent(gpu, support.saturating_cast(i16, EXTENT))
	}

	// The quad from the origin to `e` in x and y, as two triangles.
	@(private)
	quad_with_extent :: proc(
		gpu: ^mln_gfx.Gpu,
		e: i16,
	) -> (
		vertices: mln_gfx.Buffer_Id,
		indices: mln_gfx.Buffer_Id,
		err: mln_gfx.Gpu_Error,
	) {
		corners := [4][2]i16{{0, 0}, {e, 0}, {0, e}, {e, e}}
		vertices = buffer(gpu, .Vertex, slice.reinterpret([]u8, corners[:])) or_return
		triangles := [6]u16{0, 1, 2, 1, 2, 3}
		indices = buffer(gpu, .Index, slice.reinterpret([]u8, triangles[:])) or_return
		return vertices, indices, nil
	}

	// The state of a pipeline that draws triangles with `color`, the depth test
	// off and `stencil`.
	@(private)
	fixed :: proc(color: mln_gfx.Color_Mode, stencil: mln_gfx.Stencil_State) -> mln_gfx.Fixed_State {
		depth := mln_gfx.DEPTH_MODE_DISABLED
		return {
			primitive = .Triangles,
			cull = mln_gfx.CULL_FACE_MODE_DISABLED,
			blend = color.blend_function,
			color_mask = color.mask,
			depth = mln_gfx.depth_state_from_depth_mode(&depth),
			stencil = stencil,
		}
	}

	// Nil if `ok`, else the error of a check that doesn't hold.
	@(private = "file")
	check :: proc(ok: bool, message: string) -> mln_gfx.Gpu_Error {
		if ok {
			return nil
		}
		return mln_gfx.Gpu_Error_Invalid(message)
	}

	// Checks that the texel at `x`, `y` of `pixels` is `expected`.
	@(private = "file")
	check_texel :: proc(pixels: []u8, x: u32, y: u32, expected: [4]u8, message: string) -> mln_gfx.Gpu_Error {
		color := texel(pixels, x, y)
		if color == expected {
			return nil
		}
		return mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s at (%d, %d): %v, not %v", message, x, y, color, expected))
	}

	// `check_clipped` of the texels of `color`.
	@(private = "file")
	check_clipped_target :: proc(gpu: ^mln_gfx.Gpu, color: mln_gfx.Texture_Id) -> mln_gfx.Gpu_Error {
		pixels := read(gpu, color) or_return
		defer delete(pixels)
		return check_clipped(pixels[:])
	}

	// Runs `job`, of which it takes ownership, on another thread and waits for
	// it.
	@(private = "file")
	run_on_thread :: proc(job: mln_gfx.Compile_Job) -> mln_gfx.Gpu_Error {
		thread, err := mln_engine.builder_spawn(
			mln_engine.builder(""),
			support.job_make(
				job,
				proc(job: ^mln_gfx.Compile_Job) {support.job_run(job)},
				proc(job: ^mln_gfx.Compile_Job) {support.job_discard(job)},
			),
		)
		check(err == platform.NO_ERROR, "failed to spawn thread") or_return
		_ = mln_engine.join_handle_join(thread)
		return nil
	}

	// Draws the frame through `gpu` into an `Rgba8_Unorm` texture of `SIZE`,
	// and checks the texels it reads back. Then checks that bindings missing
	// what their shader reads fail. Returns the error of a call that should
	// succeed, or of a check that doesn't hold.
	clip_mask_and_background :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		frame := draw_clipped(gpu) or_return
		defer clipped_frame_destroy(&frame)
		_, unbound := mln_gfx.gpu_create_bindings(
			gpu,
			&{label = "mask's", shader = frame.background_shader, entries = frame.mask_entries[:]},
		)
		_, invalid := unbound.(mln_gfx.Gpu_Error_Invalid)
		return check(invalid, "bindings without the shader's buffers")
	}

	// Draws `clip_mask_and_background`'s frame with shaders and pipelines
	// prepared ahead (`mln_gfx.gpu_prepare_shader`,
	// `mln_gfx.gpu_prepare_pipeline`): the mask's, whose jobs ran on another
	// thread, and the background's, whose jobs were dropped unrun. Each draws
	// as one compiled at once. Returns the error of a call that should succeed,
	// or of a check that doesn't hold.
	prepared_shaders :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		mask := mln_gfx.Shader_Key {
			program = &mln_engine.programs_clipping_mask,
		}
		if job := mln_gfx.gpu_prepare_shader(gpu, &mask); job.run != nil {
			if !mln_gfx.gpu_prepares_shaders(gpu) {
				support.job_discard(&job)
				return check(false, "prepare_shader returned a job while prepares_shaders is false")
			}
			run_on_thread(job) or_return
		}
		background := mln_gfx.Shader_Key {
			program = &programs_background,
		}
		dropped := mln_gfx.gpu_prepare_shader(gpu, &background)
		support.job_discard(&dropped)
		frame := draw_clipped(gpu, .Pipelines) or_return
		clipped_frame_destroy(&frame)
		return nil
	}

	// Whether `clipped_frame` prepares its pipelines before it makes them: the
	// mask's, whose job runs on another thread, and the background's, whose job
	// it drops.
	@(private = "file")
	Prepare :: enum {
		Nothing,
		Pipelines,
	}

	// Prepares the pipeline of `desc` as `prepare` says, running its job on
	// another thread if `run`, and makes it.
	@(private = "file")
	pipeline :: proc(
		gpu: ^mln_gfx.Gpu,
		desc: ^mln_gfx.Pipeline_Desc,
		prepare: Prepare,
		run: bool,
	) -> (
		id: mln_gfx.Pipeline_Id,
		err: mln_gfx.Gpu_Error,
	) {
		if prepare == .Pipelines {
			if job := mln_gfx.gpu_prepare_pipeline(gpu, desc); job.run != nil {
				if !mln_gfx.gpu_prepares_pipelines(gpu) {
					support.job_discard(&job)
					return {}, check(false, "prepare_pipeline returned a job while prepares_pipelines is false")
				}
				if run {
					run_on_thread(job) or_return
				} else {
					support.job_discard(&job)
				}
			}
		}
		return mln_gfx.gpu_create_pipeline(gpu, desc)
	}

	// Draws `clip_mask_and_background`'s frame into textures of its own, its
	// pipelines prepared as `prepare` says, and checks it, and returns it.
	// Returns memory from `allocator`; free with `clipped_frame_destroy`.
	@(private = "file")
	draw_clipped :: proc(
		gpu: ^mln_gfx.Gpu,
		prepare := Prepare.Nothing,
		allocator := context.allocator,
	) -> (
		frame: Clipped_Frame,
		err: mln_gfx.Gpu_Error,
	) {
		color := mln_gfx.gpu_create_texture(
			gpu,
			&{
				label = "color",
				size = SIZE,
				format = .Rgba8_Unorm,
				usage = {render_target = true, copy_src = true},
				sample_count = 1,
			},
		) or_return
		depth_stencil := mln_gfx.gpu_create_texture(
			gpu,
			&{
				label = "depth-stencil",
				size = SIZE,
				format = .Depth24_Plus_Stencil8,
				usage = {render_target = true},
				sample_count = 1,
			},
		) or_return
		drawn := clipped_frame(gpu, prepare, allocator) or_return
		defer if err != nil {
			clipped_frame_destroy(&drawn)
		}
		clipped_frame_draw(&drawn, gpu, frame_pass(color, depth_stencil), true) or_return
		check_clipped_target(gpu, color) or_return
		return drawn, nil
	}

	// Checks what a pass does with its depth and stencil as it ends: one that
	// stores the mask's stencil leaves it for a pass that loads it, whose
	// background draws over the left half alone. One that discards it draws and
	// stores its color as one that stores it, and a pass that clears the
	// stencil after it tests the clear, where the background draws nowhere.
	// Returns the error of a call that should succeed, or of a check that
	// doesn't hold.
	stored_stencil :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		frame, color, depth_stencil := draw_stored_stencil(gpu) or_return
		defer clipped_frame_destroy(&frame)
		check_clipped_target(gpu, color) or_return

		discard := frame_pass(color, depth_stencil)
		discard.depth_stencil = mln_gfx.depth_stencil_attachment_cleared(depth_stencil, .Discard)
		clipped_frame_draw(&frame, gpu, discard, true) or_return
		check_clipped_target(gpu, color) or_return
		clipped_frame_draw(&frame, gpu, frame_pass(color, depth_stencil), false) or_return
		pixels := read(gpu, color) or_return
		defer delete(pixels)
		for y in ([2]u32{0, SIZE.height - 1}) {
			for x in ([2]u32{0, SIZE.width - 1}) {
				check_texel(pixels[:], x, y, {0, 0, 0, 255}, "the cleared stencil hides the background") or_return
			}
		}
		return nil
	}

	// The frame of `stored_stencil`, and the textures that it drew into.
	// Returns memory from `allocator`; free `frame` with
	// `clipped_frame_destroy`.
	@(private = "file")
	draw_stored_stencil :: proc(
		gpu: ^mln_gfx.Gpu,
		allocator := context.allocator,
	) -> (
		frame: Clipped_Frame,
		color: mln_gfx.Texture_Id,
		depth_stencil: mln_gfx.Texture_Id,
		err: mln_gfx.Gpu_Error,
	) {
		color = mln_gfx.gpu_create_texture(
			gpu,
			&{
				label = "color",
				size = SIZE,
				format = .Rgba8_Unorm,
				usage = {render_target = true, copy_src = true},
				sample_count = 1,
			},
		) or_return
		depth_stencil = mln_gfx.gpu_create_texture(
			gpu,
			&{
				label = "depth-stencil",
				size = SIZE,
				format = .Depth24_Plus_Stencil8,
				usage = {render_target = true},
				sample_count = 1,
			},
		) or_return
		drawn := clipped_frame(gpu, allocator = allocator) or_return
		defer if err != nil {
			clipped_frame_destroy(&drawn)
		}
		with :: proc(color: mln_gfx.Texture_Id, depth_stencil: mln_gfx.Depth_Stencil_Attachment) -> mln_gfx.Pass_Desc {
			pass := frame_pass(color, depth_stencil.texture)
			pass.depth_stencil = depth_stencil
			return pass
		}

		// Independent aspect store ops: discard depth while storing stencil, then
		// clear depth and load the stored stencil in the next pass.
		store_stencil_only := mln_gfx.Depth_Stencil_Attachment {
			texture       = depth_stencil,
			depth         = f32(1.0),
			depth_store   = .Discard,
			stencil       = u32(0),
			stencil_store = .Store,
		}
		load_stencil_clear_depth := mln_gfx.Depth_Stencil_Attachment {
			texture       = depth_stencil,
			depth         = f32(1.0),
			depth_store   = .Discard,
			stencil       = mln_gfx.Load_Op_Load{},
			stencil_store = .Discard,
		}
		// A texture that discarded both aspects may need ordinary backing when a
		// later pass stores even one of them.
		discarded := mln_gfx.depth_stencil_attachment_cleared(depth_stencil, .Discard)
		clipped_frame_draw(&drawn, gpu, with(color, discarded), true) or_return
		clipped_frame_draw(&drawn, gpu, with(color, store_stencil_only), true) or_return
		clipped_frame_draw(&drawn, gpu, with(color, load_stencil_clear_depth), false) or_return
		return drawn, color, depth_stencil, nil
	}

	// The pass of `clip_mask_and_background`'s frame over `color` and
	// `depth_stencil`, which it clears, and stores.
	@(private = "file")
	frame_pass :: proc(color: mln_gfx.Texture_Id, depth_stencil: mln_gfx.Texture_Id) -> mln_gfx.Pass_Desc {
		return {
			label = "frame",
			color = mln_gfx.Color_Attachment{texture = color, load = mln_gfx.Rgba{0.0, 0.0, 0.0, 1.0}},
			depth_stencil = mln_gfx.depth_stencil_attachment_cleared(depth_stencil, .Store),
		}
	}

	// What the mask or the background of a `Clipped_Frame` draws with.
	@(private = "file")
	Clipped_Frame_Mask :: struct {
		pipeline: mln_gfx.Pipeline_Id,
		bindings: mln_gfx.Bindings_Id,
		geometry: mln_gfx.Geometry_Id,
	}

	// What `clip_mask_and_background`'s frame draws with: a mask, stencil 1 over
	// the left half and no color, and the background, where the stencil is 1.
	// Free it with `clipped_frame_destroy`; its resources stay the `Gpu`'s.
	@(private = "file")
	Clipped_Frame :: struct {
		mask:              Clipped_Frame_Mask,
		background:        Clipped_Frame_Mask,
		background_shader: mln_gfx.Shader_Id,
		// The entries of the mask's bindings.
		mask_entries:      [dynamic]mln_gfx.Bind_Group_Entry, // Owned.
	}

	@(private = "file")
	clipped_frame_destroy :: proc(self: ^Clipped_Frame) {
		delete(self.mask_entries)
		self^ = {}
	}

	// Draws `pass`: the mask if `mask`, then the background, whose layer's
	// entries are at global index 1.
	@(private = "file")
	clipped_frame_draw :: proc(
		self: ^Clipped_Frame,
		gpu: ^mln_gfx.Gpu,
		pass: mln_gfx.Pass_Desc,
		mask: bool,
	) -> mln_gfx.Gpu_Error {
		desc := pass
		mln_gfx.gpu_begin_pass(gpu, &desc) or_return
		with_reference :: proc(part: Clipped_Frame_Mask, global_index: u32) -> mln_gfx.Draw {
			draw := draw(part.pipeline, part.bindings, part.geometry, 6)
			draw.global_index = global_index
			draw.dynamic_.stencil_reference = 1
			return draw
		}
		if mask {
			mask_draw := with_reference(self.mask, 0)
			mln_gfx.gpu_draw(gpu, &mask_draw) or_return
		}
		background_draw := with_reference(self.background, 1)
		mln_gfx.gpu_draw(gpu, &background_draw) or_return
		return mln_gfx.gpu_end_pass(gpu)
	}

	// The resources of `clip_mask_and_background`'s frame, which draws into an
	// `Rgba8_Unorm` color texture and a `Depth24_Plus_Stencil8` one, of `SIZE`,
	// its pipelines prepared as `prepare` says. Returns memory from `allocator`;
	// free with `clipped_frame_destroy`.
	@(private = "file")
	clipped_frame :: proc(
		gpu: ^mln_gfx.Gpu,
		prepare := Prepare.Nothing,
		allocator := context.allocator,
	) -> (
		frame: Clipped_Frame,
		err: mln_gfx.Gpu_Error,
	) {
		targets := mln_gfx.Target_Formats {
			color         = .Rgba8_Unorm,
			depth_stencil = .Depth24_Plus_Stencil8,
			sample_count  = 1,
		}
		quad, indices := quad(gpu) or_return

		mask_key := mln_gfx.Shader_Key {
			program = &mln_engine.programs_clipping_mask,
		}
		mask_shader := mln_gfx.gpu_create_shader(gpu, &mask_key) or_return
		mask_layouts := [1]mln_gfx.Vertex_Buffer_Layout {
			position_layout(&mln_engine.programs_clipping_mask, context.temp_allocator),
		}
		mask_pipeline := pipeline(
			gpu,
			&{
				shader = mask_shader,
				vertex_buffers = mask_layouts[:],
				state = fixed(
					{},
					{
						test = mln_gfx.Test_Always{},
						write_mask = 0xFF,
						fail = .Keep,
						depth_fail = .Keep,
						pass = .Replace,
					},
				),
				targets = targets,
			},
			prepare,
			true,
		) or_return
		clip := mln_gfx.Projection_UBO {
			matrix_ = tile_matrix(0.0),
		}
		clip_buffer := buffer(gpu, .Storage, mem.ptr_to_bytes(&clip)) or_return
		mask_entries := make([dynamic]mln_gfx.Bind_Group_Entry, 0, 1, allocator)
		defer if err != nil {
			delete(mask_entries)
		}
		append(&mask_entries, whole(mln_gfx.PROJECTION_ID, clip_buffer, mem.ptr_to_bytes(&clip)))
		mask_bindings := mln_gfx.gpu_create_bindings(
			gpu,
			&{label = "clip", shader = mask_shader, entries = mask_entries[:]},
		) or_return
		mask_geometry := mln_gfx.gpu_create_geometry(
			gpu,
			&{
				shader = mask_shader,
				vertex_buffers = {vertex_buffer(&mask_layouts[0], quad, 0)},
				index_buffer = indices,
			},
		) or_return

		background_key := mln_gfx.Shader_Key {
			program = &programs_background,
		}
		background_shader := mln_gfx.gpu_create_shader(gpu, &background_key) or_return
		background_layouts := [1]mln_gfx.Vertex_Buffer_Layout {
			position_layout(&programs_background, context.temp_allocator),
		}
		masked := mln_gfx.Stencil_Mode {
			test = mln_gfx.Test_Equal{mask = 0xFF},
			fail = .Keep,
			depth_fail = .Keep,
			pass = .Keep,
		}
		background_pipeline := pipeline(
			gpu,
			&{
				shader = background_shader,
				vertex_buffers = background_layouts[:],
				state = fixed(mln_gfx.COLOR_MODE_UNBLENDED, mln_gfx.stencil_state_from_stencil_mode(&masked)),
				targets = targets,
			},
			prepare,
			false,
		) or_return
		projection_ubos := [2]mln_gfx.Projection_UBO{{}, {matrix_ = tile_matrix(1.0)}}
		props_ubo := Background_Props_UBO {
			color   = {1.0, 0.0, 0.0, 1.0},
			opacity = 1.0,
		}
		projections := slice.reinterpret([]u8, projection_ubos[:])
		props := mem.ptr_to_bytes(&props_ubo)
		paint := paint_params(gpu) or_return
		projection_buffer := buffer(gpu, .Storage, projections) or_return
		props_buffer := buffer(gpu, .Uniform, props) or_return
		props_id, found := mln_gfx.program_buffer_id(&programs_background, "props")
		check(found, "BackgroundShader has no buffer props") or_return
		background_bindings := mln_gfx.gpu_create_bindings(
			gpu,
			&{
				label = "background layer",
				shader = background_shader,
				entries = {
					paint,
					whole(mln_gfx.PROJECTION_ID, projection_buffer, projections),
					whole(props_id, props_buffer, props),
				},
			},
		) or_return
		background_geometry := mln_gfx.gpu_create_geometry(
			gpu,
			&{
				shader = background_shader,
				vertex_buffers = {vertex_buffer(&background_layouts[0], quad, 0)},
				index_buffer = indices,
			},
		) or_return
		frame = {
			mask              = {mask_pipeline, mask_bindings, mask_geometry},
			background        = {background_pipeline, background_bindings, background_geometry},
			background_shader = background_shader,
			mask_entries      = mask_entries,
		}
		return frame, nil
	}

	// Checks the texels of `clip_mask_and_background`'s frame: the background
	// over the left half, which the mask covers, and the clear color over the
	// right. Returns the error of a check that doesn't hold: the frame does not
	// have the expected mask.
	check_clipped :: proc(pixels: []u8) -> mln_gfx.Gpu_Error {
		red, black := [4]u8{255, 0, 0, 255}, [4]u8{0, 0, 0, 255}
		for y in ([3]u32{0, SIZE.height / 2, SIZE.height - 1}) {
			check_texel(pixels, 0, y, red, "the mask's half has the background") or_return
			check_texel(pixels, SIZE.width / 2 - 1, y, red, "up to the middle") or_return
			check_texel(pixels, SIZE.width / 2, y, black, "the other half keeps the clear color") or_return
			check_texel(pixels, SIZE.width - 1, y, black, "up to the right edge") or_return
		}
		return nil
	}

	// Checks textures that `gpu` imports, as a backend takes a surface's or a
	// host's: `import_` makes a texture of
	// `gpu` of the native texture of a texture that `gpu` made, and its format,
	// size and usage. The frame of `clip_mask_and_background` draws into an
	// imported color texture and depth-stencil texture alike. Destroying an
	// imported texture leaves its native texture, whose color an import of it
	// again reads back, and whose stencil a pass that loads it tests against.
	// Returns the error of a call that should succeed, or of a check that
	// doesn't hold.
	imported_textures :: proc(
		gpu: ^mln_gfx.Gpu,
		import_: proc(
			gpu: ^mln_gfx.Gpu,
			texture: mln_gfx.Texture_Id,
		) -> (
			id: mln_gfx.Texture_Id,
			err: mln_gfx.Gpu_Error,
		),
	) -> mln_gfx.Gpu_Error {
		native_color := mln_gfx.gpu_create_texture(
			gpu,
			&{
				label = "native color",
				size = SIZE,
				format = .Rgba8_Unorm,
				usage = {render_target = true, copy_src = true},
				sample_count = 1,
			},
		) or_return
		native_depth_stencil := mln_gfx.gpu_create_texture(
			gpu,
			&{
				label = "native depth-stencil",
				size = SIZE,
				format = .Depth24_Plus_Stencil8,
				usage = {render_target = true},
				sample_count = 1,
			},
		) or_return
		imported_color := import_(gpu, native_color) or_return
		imported_depth_stencil := import_(gpu, native_depth_stencil) or_return
		frame := clipped_frame(gpu) or_return
		defer clipped_frame_destroy(&frame)
		clipped_frame_draw(&frame, gpu, frame_pass(imported_color, imported_depth_stencil), true) or_return
		check_clipped_target(gpu, imported_color) or_return
		mln_gfx.gpu_destroy(gpu, imported_color) or_return
		mln_gfx.gpu_destroy(gpu, imported_depth_stencil) or_return
		mln_gfx.gpu_flush(gpu, .Until_Done) or_return
		destroyed := frame_pass(imported_color, imported_depth_stencil)
		gone, unknown := mln_gfx.gpu_begin_pass(gpu, &destroyed).(mln_gfx.Gpu_Error_Unknown_Id)
		check(unknown && gone == "texture", "a pass into destroyed imports") or_return

		color := import_(gpu, native_color) or_return
		depth_stencil := import_(gpu, native_depth_stencil) or_return
		check_clipped_target(gpu, color) or_return
		// The background over a cleared color, where the loaded stencil is 1.
		reloaded := frame_pass(color, depth_stencil)
		reloaded.depth_stencil = mln_gfx.depth_stencil_attachment_loaded(depth_stencil)
		clipped_frame_draw(&frame, gpu, reloaded, false) or_return
		return check_clipped_target(gpu, color)
	}
}

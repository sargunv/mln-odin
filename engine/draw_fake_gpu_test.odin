#+test
#+private file
package mln_engine

import "core:slice"
import "core:strings"
import "core:testing"

import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"
import "mln:sys/platform"

SIZE :: mln_gfx.Size{4, 2}

FIXED_STATE :: mln_gfx.Fixed_State {
	primitive = .Triangles,
	blend     = mln_gfx.Blend_Function_Replace{},
}

// The text of `err`, in temp memory: "" for none.
error_text :: proc(err: mln_gfx.Gpu_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	mln_gfx.gpu_error_format(&b, err)
	return strings.to_string(b)
}

texture_of :: proc(
	t: ^testing.T,
	gpu: ^mln_gfx.Gpu,
	format: mln_gfx.Texture_Format,
	mipmapped := false,
) -> mln_gfx.Texture_Id {
	texture, err := mln_gfx.gpu_create_texture(
		gpu,
		&{
			label = "texture",
			size = SIZE,
			format = format,
			usage = {sampled = true, render_target = true, copy_src = true},
			mipmapped = mipmapped,
			sample_count = 1,
		},
	)
	testing.expect_value(t, error_text(err), "")
	return texture
}

pass_over :: proc(
	gpu: ^mln_gfx.Gpu,
	color: Maybe(mln_gfx.Texture_Id),
	depth_stencil: Maybe(mln_gfx.Depth_Stencil_Attachment),
) -> mln_gfx.Gpu_Error {
	desc := mln_gfx.Pass_Desc {
		label         = "pass",
		depth_stencil = depth_stencil,
	}
	if texture, ok := color.?; ok {
		desc.color = mln_gfx.Color_Attachment {
			texture = texture,
			load    = mln_gfx.Load_Op_Load{},
		}
	}
	return mln_gfx.gpu_begin_pass(gpu, &desc)
}

// What it makes is live until destroyed, in the order a `Gpu` asks: a resource
// that others were made of can't go first.
@(test)
port__draw__fake_gpu__resources_live_until_destroyed_after_what_was_made_of_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	fake := fake_gpu_default()
	defer fake_gpu_destroy(&fake)
	gpu := &fake.gpu
	program := mln_gfx.Program {
		name = "TestProgram",
	}
	key := mln_gfx.Shader_Key {
		program = &program,
	}
	defer mln_gfx.shader_key_destroy(&key)
	shader, shader_err := mln_gfx.gpu_create_shader(gpu, &key)
	testing.expect_value(t, error_text(shader_err), "")
	buffer, buffer_err := mln_gfx.gpu_create_buffer(gpu, &{label = "buffer", usage = .Uniform, size = 5})
	testing.expect_value(t, error_text(buffer_err), "")
	texture := texture_of(t, gpu, .Rgba8_Unorm)
	sampler, sampler_err := mln_gfx.gpu_create_sampler(gpu, {})
	testing.expect_value(t, error_text(sampler_err), "")

	bindings_desc := mln_gfx.Bindings_Desc {
		label   = "bindings",
		shader  = shader,
		entries = {
			mln_gfx.Bind_Group_Entry_Buffer{buffer = buffer, size = 8},
			mln_gfx.Bind_Group_Entry_Texture{texture = texture, sampler = sampler},
		},
	}
	unpiped, unpiped_err := mln_gfx.gpu_create_bindings(gpu, &bindings_desc)
	testing.expect_value(t, error_text(unpiped_err), "")
	targets := mln_gfx.Target_Formats {
		color        = .Rgba8_Unorm,
		sample_count = 1,
	}
	pipeline, pipeline_err := mln_gfx.gpu_create_pipeline(
		gpu,
		&{shader = shader, state = FIXED_STATE, targets = targets},
	)
	testing.expect_value(t, error_text(pipeline_err), "")
	bindings, bindings_err := mln_gfx.gpu_create_bindings(gpu, &bindings_desc)
	testing.expect_value(t, error_text(bindings_err), "")
	geometry, geometry_err := mln_gfx.gpu_create_geometry(gpu, &{shader = shader, index_buffer = buffer})
	testing.expect_value(t, error_text(geometry_err), "")
	bound := fake.bound[:]
	testing.expect_value(t, len(bound), 2)
	testing.expect(t, slice.equal(bound, []Fake_Gpu_Bound{{"bindings", false}, {"bindings", true}}))
	testing.expect_value(t, fake_gpu_live(&fake), 8)

	testing.expect_value(t, error_text(pass_over(gpu, texture, nil)), "")
	draw_ := mln_gfx.Draw {
		pipeline = pipeline,
		bindings = bindings,
		geometry = geometry,
	}
	draw_.dynamic_.scissor = {1, 2, 3, 4}
	testing.expect_value(t, error_text(mln_gfx.gpu_draw(gpu, &draw_)), "")
	testing.expect_value(t, error_text(mln_gfx.gpu_end_pass(gpu)), "")
	testing.expect(t, slice.equal(fake.scissors[:], []Fake_Gpu_Scissor{{0, {1, 2, 3, 4}}}))
	testing.expect_value(t, fake.passes[0].label, "pass")

	when !ODIN_DISABLE_ASSERT {
		in_use := error_text(mln_gfx.gpu_destroy(gpu, texture))
		testing.expect_value(t, in_use, "the texture is in use by pipelines, bindings or geometry")
	}
	made := [?]mln_gfx.Resource_Id{geometry, bindings, unpiped, pipeline, sampler, texture, buffer, shader}
	for resource, i in made {
		testing.expect_value(t, error_text(mln_gfx.gpu_destroy(gpu, resource)), "")
		testing.expect_value(t, fake_gpu_live(&fake), len(made) - 1 - i)
		// Destroying it again does nothing.
		testing.expect_value(t, error_text(mln_gfx.gpu_destroy(gpu, resource)), "")
	}
	testing.expect_value(t, fake.shaders_made, 1)
	testing.expect_value(t, error_text(mln_gfx.gpu_write_buffer(gpu, buffer, 0, {})), "no such buffer")
	_, gone := mln_gfx.gpu_create_pipeline(gpu, &{shader = shader, state = FIXED_STATE})
	testing.expect_value(t, error_text(gone), "no such shader")
	testing.expect(t, fake_gpu_buffer_bytes(&fake, buffer) == nil)
}

// A buffer keeps its writes over zeros, a readback reads zeros, and the
// errors set for the next call fail that call alone.
@(test)
port__draw__fake_gpu__writes_and_readbacks_are_checked :: proc(t: ^testing.T) {
	testkit.begin(t)
	fake := fake_gpu_default()
	defer fake_gpu_destroy(&fake)
	gpu := &fake.gpu
	buffer, _ := mln_gfx.gpu_create_buffer(gpu, &{usage = .Vertex, size = 5})
	testing.expect_value(t, error_text(mln_gfx.gpu_write_buffer(gpu, buffer, 4, {1, 2, 3, 4})), "")
	testing.expect(t, slice.equal(fake_gpu_buffer_bytes(&fake, buffer), []u8{0, 0, 0, 0, 1, 2, 3, 4}))
	testing.expect_value(
		t,
		error_text(mln_gfx.gpu_write_buffer(gpu, buffer, 8, {1, 2, 3, 4})),
		"a write of 4 bytes at 8 to a buffer of 8",
	)
	empty, _ := mln_gfx.gpu_create_buffer(gpu, &{usage = .Vertex, size = 0})
	bytes_ := fake_gpu_buffer_bytes(&fake, empty)
	testing.expect(t, bytes_ != nil && len(bytes_) == 0)

	fake.next_texture_creation_error = mln_gfx.Gpu_Error_Out_Of_Memory("a texture")
	_, creation := mln_gfx.gpu_create_texture(gpu, &{size = SIZE, format = .Rgba8_Unorm})
	testing.expect_value(t, error_text(creation), "out of memory: a texture")
	plain := texture_of(t, gpu, .Rgba8_Unorm)
	mipped := texture_of(t, gpu, .Rgba8_Unorm, true)
	whole := mln_gfx.texture_region_whole(SIZE)
	texels: [32]u8
	fake.next_texture_write_error = mln_gfx.Gpu_Error_Invalid("a write")
	testing.expect_value(t, error_text(mln_gfx.gpu_write_texture(gpu, plain, whole, texels[:])), "a write")
	testing.expect_value(t, error_text(mln_gfx.gpu_write_texture(gpu, plain, whole, texels[:])), "")
	testing.expect_value(
		t,
		error_text(mln_gfx.gpu_write_texture(gpu, plain, whole, texels[:7])),
		"7 bytes for a region of 32",
	)
	testing.expect_value(
		t,
		error_text(mln_gfx.gpu_generate_mipmaps(gpu, plain)),
		"generating the mips of a texture without them",
	)
	_, has_mips := fake_gpu_mip_generations(&fake, plain)
	testing.expect(t, !has_mips)
	testing.expect_value(t, error_text(mln_gfx.gpu_generate_mipmaps(gpu, mipped)), "")
	generations, _ := fake_gpu_mip_generations(&fake, mipped)
	testing.expect_value(t, generations, 1)

	texels_read, read := mln_gfx.read_texels(gpu, plain, whole)
	defer delete(texels_read)
	testing.expect_value(t, error_text(read), "")
	testing.expect(t, slice.equal(texels_read[:], texels[:]))
	testing.expect_value(t, error_text(mln_gfx.gpu_flush(gpu, .No)), "")
	testing.expect_value(t, fake.flushes, 1)

	testing.expect_value(t, mln_gfx.gpu_caps(gpu).max_texture_size, 8192)
	caps := mln_gfx.gpu_caps(gpu)^
	caps.max_texture_size = 16
	fake_gpu_set_caps(&fake, caps)
	testing.expect_value(t, mln_gfx.gpu_caps(gpu).max_texture_size, 16)
	lent := false
	lend_err := mln_gfx.gpu_lend(gpu, {
		call = proc(env: rawptr, value: any) {
			(^bool)(env)^ = value.id == struct {}
		},
		env = &lent,
	})
	testing.expect(t, lend_err == nil && lent)
}

// Calls out of order fail, as do a pass that loads what the last one
// discarded and one that pairs a depth and stencil with another color.
@(test)
port__draw__fake_gpu__passes_are_checked :: proc(t: ^testing.T) {
	testkit.begin(t)
	fake := fake_gpu_default()
	defer fake_gpu_destroy(&fake)
	gpu := &fake.gpu
	color := texture_of(t, gpu, .Rgba8_Unorm)
	other := texture_of(t, gpu, .Rgba8_Unorm)
	depth := texture_of(t, gpu, .Depth32_Float_Stencil8)
	only_depth := texture_of(t, gpu, .Depth32_Float)
	cleared := mln_gfx.depth_stencil_attachment_cleared(depth, .Discard)
	loaded := mln_gfx.depth_stencil_attachment_loaded(depth)
	LOADS :: "pass: loads a depth or stencil that the last pass discarded"
	ANOTHER :: "pass: a depth and stencil with another color"

	testing.expect_value(t, error_text(mln_gfx.gpu_end_pass(gpu)), "end_pass outside a pass")
	testing.expect_value(t, error_text(mln_gfx.gpu_draw(gpu, &{})), "a draw outside a pass")
	testing.expect_value(t, error_text(pass_over(gpu, nil, nil)), "a pass without attachments")
	testing.expect_value(t, error_text(pass_over(gpu, mln_gfx.Texture_Id{}, nil)), "no such texture")

	testing.expect_value(t, error_text(pass_over(gpu, color, cleared)), "")
	testing.expect_value(t, error_text(pass_over(gpu, color, cleared)), "begin_pass while a pass is open")
	testing.expect_value(t, error_text(mln_gfx.gpu_flush(gpu, .No)), "flush while a pass is open")
	testing.expect_value(t, error_text(mln_gfx.gpu_end_pass(gpu)), "")
	testing.expect_value(t, error_text(pass_over(gpu, color, loaded)), LOADS)
	// Loading only the stencil that was discarded.
	stencil := cleared
	stencil.stencil = mln_gfx.Load_Op_Load{}
	testing.expect_value(t, error_text(pass_over(gpu, nil, stencil)), LOADS)
	// A format without stencil ignores the stencil's load.
	stencil.texture = only_depth
	for _ in 0 ..< 2 {
		testing.expect_value(t, error_text(pass_over(gpu, nil, stencil)), "")
		testing.expect_value(t, error_text(mln_gfx.gpu_end_pass(gpu)), "")
	}
	stored := mln_gfx.depth_stencil_attachment_cleared(depth, .Store)
	testing.expect_value(t, error_text(pass_over(gpu, color, stored)), "")
	testing.expect_value(t, error_text(mln_gfx.gpu_end_pass(gpu)), "")

	fake_gpu_pair_attachments(&fake, color, depth)
	testing.expect_value(t, error_text(pass_over(gpu, other, loaded)), ANOTHER)
	testing.expect_value(t, error_text(pass_over(gpu, nil, loaded)), ANOTHER)
	testing.expect_value(t, error_text(pass_over(gpu, color, loaded)), "")
	testing.expect_value(t, error_text(mln_gfx.gpu_end_pass(gpu)), "")
	testing.expect_value(t, len(fake.passes), 5)
}

// A compile job reports or counts where it runs, and gives back what it
// captured where it is dropped, after the fake that made it too.
@(test)
port__draw__fake_gpu__compile_jobs_run_or_drop_after_the_fake :: proc(t: ^testing.T) {
	testkit.begin(t)
	program := mln_gfx.Program {
		name = "TestProgram",
	}
	key, define_err := mln_gfx.shader_key_with_named_define(mln_gfx.Shader_Key{program = &program}, "NAMED", "1")
	testing.expect(t, define_err == nil)
	defer mln_gfx.shader_key_destroy(&key)
	jobs, ran := support.channel_make(Fake_Gpu_Job, fake_gpu_job_destroy)
	defer support.receiver_destroy(&ran)
	fake := fake_gpu_default()
	defer fake_gpu_destroy(&fake)
	gpu := &fake.gpu
	testing.expect(t, mln_gfx.gpu_prepares_shaders(gpu) && mln_gfx.gpu_prepares_pipelines(gpu))
	testing.expect(t, mln_gfx.gpu_prepare_shader(gpu, &key).run == nil)
	fake_gpu_send_jobs_to(&fake, jobs)
	run := mln_gfx.gpu_prepare_shader(gpu, &key)
	dropped := mln_gfx.gpu_prepare_shader(gpu, &key)
	late := mln_gfx.gpu_prepare_shader(gpu, &key)
	support.job_run(&run)
	support.job_discard(&dropped)
	job, received, _ := support.receiver_try_recv(ran)
	defer fake_gpu_job_destroy(&job)
	testing.expect(t, received && mln_gfx.shader_key_equal(&job.key, &key))
	testing.expect_value(t, job.thread_id, platform.thread_current_id())
	_, again, disconnected := support.receiver_try_recv(ran)
	testing.expect(t, !again && !disconnected)

	layouts := [?]mln_gfx.Vertex_Buffer_Layout{{stride = 4}}
	pipeline := mln_gfx.Pipeline_Desc {
		vertex_buffers = layouts[:],
		state          = FIXED_STATE,
	}
	counted := mln_gfx.gpu_prepare_pipeline(gpu, &pipeline)
	uncounted := mln_gfx.gpu_prepare_pipeline(gpu, &pipeline)
	late_pipeline := mln_gfx.gpu_prepare_pipeline(gpu, &pipeline)
	support.job_run(&counted)
	support.job_discard(&uncounted)
	testing.expect(t, pass_over(gpu, nil, nil) != nil)
	calls := fake.shader_calls[:]
	testing.expect_value(t, len(calls), 8)
	begun, is_begin := calls[7].(int)
	testing.expect(t, is_begin && begun == 1)

	fake_gpu_prepare_no_shaders(&fake)
	fake_gpu_prepare_no_pipelines(&fake)
	testing.expect(t, !mln_gfx.gpu_prepares_shaders(gpu) && !mln_gfx.gpu_prepares_pipelines(gpu))
	fake_gpu_destroy(&fake)
	support.job_discard(&late)
	support.job_run(&late_pipeline)
	_, _, all_gone := support.receiver_try_recv(ran)
	testing.expect(t, all_gone)
}

// Every build of what fails gives a copy of the error, and is recorded.
@(test)
port__draw__fake_gpu__failing_builds_are_recorded :: proc(t: ^testing.T) {
	testkit.begin(t)
	program := mln_gfx.Program {
		name = "TestProgram",
	}
	key := mln_gfx.Shader_Key {
		program = &program,
	}
	defer mln_gfx.shader_key_destroy(&key)
	fake := fake_gpu_default()
	defer fake_gpu_destroy(&fake)
	gpu := &fake.gpu
	shader, _ := mln_gfx.gpu_create_shader(gpu, &key)
	fake_gpu_fail_builds(&fake, .Shaders, mln_gfx.Gpu_Error_Invalid("refused"))
	for _ in 0 ..< 2 {
		_, err := mln_gfx.gpu_create_shader(gpu, &key)
		testing.expect_value(t, error_text(err), "refused")
	}
	fake_gpu_fail_builds(&fake, .Pipelines, mln_gfx.Gpu_Error_Out_Of_Memory("memory"))
	_, pipeline_err := mln_gfx.gpu_create_pipeline(gpu, &{shader = shader, state = FIXED_STATE})
	testing.expect_value(t, error_text(pipeline_err), "out of memory: memory")
	testing.expect_value(t, fake.shaders_made, 1)
	testing.expect_value(t, len(fake.shader_calls), 4)
}

// Clones equal their originals and no other call, and each call prints its
// kind.
@(test)
port__draw__fake_gpu__shader_calls_clone_compare_and_print :: proc(t: ^testing.T) {
	testkit.begin(t)
	program := mln_gfx.Program {
		name = "TestProgram",
	}
	pipeline_key :: proc() -> mln_gfx.Pipeline_Key {
		layouts := [?]mln_gfx.Vertex_Buffer_Layout{{stride = 4}}
		return mln_gfx.pipeline_desc_to_key({vertex_buffers = layouts[:], state = FIXED_STATE})
	}
	calls := [?]Shader_Call {
		Shader_Call_Prepare(mln_gfx.Shader_Key{program = &program}),
		Shader_Call_Create(mln_gfx.Shader_Key{program = &program}),
		Shader_Call_Prepare_Pipeline(pipeline_key()),
		Shader_Call_Create_Pipeline(pipeline_key()),
		3,
		4,
	}
	defer for &call in calls {
		shader_call_destroy(&call)
	}
	SHADER_KEY :: "ShaderKey { program: TestProgram, projection: Mercator, uniforms: PropertySet(0), defines: 0, named: None })"
	texts := [?]string {
		"Prepare(" + SHADER_KEY,
		"Create(" + SHADER_KEY,
		"PreparePipeline(PipelineKey { shader: ",
		"CreatePipeline(PipelineKey { shader: ",
		"BeginPass(3)",
		"BeginPass(4)",
	}
	for &call, i in calls {
		clone := shader_call_clone(&call)
		defer shader_call_destroy(&clone)
		for &other, j in calls {
			testing.expectf(t, shader_call_equal(&clone, &other) == (i == j), "%d and %d", i, j)
		}
		b := strings.builder_make(context.temp_allocator)
		shader_call_debug_format(&b, &clone)
		text := strings.to_string(b)
		testing.expect(t, strings.has_prefix(text, texts[i]) && strings.has_suffix(text, ")"), text)
	}
}

// Each call names only resources the fake has, and those that it refuses in a
// pass fail in one.
@(test)
port__draw__fake_gpu__unknown_resources_and_open_passes_fail_each_call :: proc(t: ^testing.T) {
	testkit.begin(t)
	fake := fake_gpu_default()
	defer fake_gpu_destroy(&fake)
	gpu := &fake.gpu
	program := mln_gfx.Program {
		name = "TestProgram",
	}
	key := mln_gfx.Shader_Key {
		program = &program,
	}
	defer mln_gfx.shader_key_destroy(&key)
	shader, _ := mln_gfx.gpu_create_shader(gpu, &key)
	buffer, _ := mln_gfx.gpu_create_buffer(gpu, &{label = "buffer", usage = .Uniform, size = 8})
	sampler, _ := mln_gfx.gpu_create_sampler(gpu, {})
	texture := texture_of(t, gpu, .Rgba8_Unorm, true)
	bindings_error :: proc(
		gpu: ^mln_gfx.Gpu,
		shader: mln_gfx.Shader_Id,
		entry: mln_gfx.Bind_Group_Entry,
	) -> (
		mln_gfx.Bindings_Id,
		string,
	) {
		bindings, err := mln_gfx.gpu_create_bindings(gpu, &{shader = shader, entries = {entry}})
		return bindings, error_text(err)
	}
	in_buffer := mln_gfx.Bind_Group_Entry_Buffer {
		buffer = buffer,
		size   = 8,
	}
	in_texture := mln_gfx.Bind_Group_Entry_Texture {
		texture = texture,
		sampler = sampler,
	}
	_, text := bindings_error(gpu, {}, in_buffer)
	testing.expect_value(t, text, "no such shader")
	_, text = bindings_error(gpu, shader, mln_gfx.Bind_Group_Entry_Buffer{size = 8})
	testing.expect_value(t, text, "no such buffer")
	_, text = bindings_error(gpu, shader, mln_gfx.Bind_Group_Entry_Texture{sampler = sampler})
	testing.expect_value(t, text, "no such texture")
	_, text = bindings_error(gpu, shader, mln_gfx.Bind_Group_Entry_Texture{texture = texture})
	testing.expect_value(t, text, "no such sampler")
	bindings: mln_gfx.Bindings_Id
	bindings, text = bindings_error(gpu, shader, in_texture)
	testing.expect_value(t, text, "")

	layout := mln_gfx.Vertex_Buffer_Layout {
		stride = 4,
	}
	binding := mln_gfx.Vertex_Buffer_Binding {
		layout = &layout,
	}
	_, unshaded := mln_gfx.gpu_create_geometry(gpu, &{index_buffer = buffer})
	testing.expect_value(t, error_text(unshaded), "no such shader")
	_, unbound := mln_gfx.gpu_create_geometry(
		gpu,
		&{shader = shader, vertex_buffers = {binding}, index_buffer = buffer},
	)
	testing.expect_value(t, error_text(unbound), "no such buffer")
	_, unindexed := mln_gfx.gpu_create_geometry(gpu, &{shader = shader})
	testing.expect_value(t, error_text(unindexed), "no such buffer")
	geometry, geometry_err := mln_gfx.gpu_create_geometry(gpu, &{shader = shader, index_buffer = buffer})
	testing.expect_value(t, error_text(geometry_err), "")
	targets := mln_gfx.Target_Formats {
		color        = .Rgba8_Unorm,
		sample_count = 1,
	}
	pipeline, _ := mln_gfx.gpu_create_pipeline(gpu, &{shader = shader, state = FIXED_STATE, targets = targets})
	// For a pass over a depth too.
	targets.depth_stencil = .Depth24_Plus_Stencil8
	other, _ := mln_gfx.gpu_create_pipeline(gpu, &{shader = shader, state = FIXED_STATE, targets = targets})

	testing.expect_value(t, error_text(mln_gfx.gpu_generate_mipmaps(gpu, {})), "no such texture")
	testing.expect_value(t, error_text(mln_gfx.gpu_write_texture_from_gpu(gpu, {}, nil, nil)), "no such texture")
	fake.next_texture_write_error = mln_gfx.Gpu_Error_Invalid("a copy")
	testing.expect_value(t, error_text(mln_gfx.gpu_write_texture_from_gpu(gpu, texture, nil, nil)), "a copy")
	testing.expect_value(t, error_text(mln_gfx.gpu_write_texture_from_gpu(gpu, texture, nil, nil)), "")
	unsampled := mln_gfx.Texture_Desc {
		label     = "unsampled",
		size      = SIZE,
		format    = .Rgba8_Unorm,
		mipmapped = true,
	}
	_, mips := mln_gfx.gpu_create_texture(gpu, &unsampled)
	testing.expect_value(t, error_text(mips), "unsampled: mips of a texture that isn't sampled")

	testing.expect_value(t, error_text(pass_over(gpu, texture, nil)), "")
	Drawn :: struct {
		draw: mln_gfx.Draw,
		text: string,
	}
	draws := [?]Drawn {
		{{pipeline = pipeline, bindings = bindings, geometry = geometry}, ""},
		{{bindings = bindings, geometry = geometry}, "no such pipeline"},
		{{pipeline = pipeline, geometry = geometry}, "no such bindings"},
		{{pipeline = pipeline, bindings = bindings}, "no such geometry"},
	}
	for &drawn in draws {
		testing.expect_value(t, error_text(mln_gfx.gpu_draw(gpu, &drawn.draw)), drawn.text)
	}
	mismatched := error_text(mln_gfx.gpu_draw(gpu, &{pipeline = other, bindings = bindings, geometry = geometry}))
	testing.expectf(t, strings.has_prefix(mismatched, "a pipeline for "), "another pass's formats: %q", mismatched)
	testing.expect_value(t, len(fake.scissors), 1)
	testing.expect_value(
		t,
		error_text(mln_gfx.gpu_write_texture_from_gpu(gpu, texture, nil, nil)),
		"write_texture_from_gpu while a pass is open",
	)
	testing.expect_value(
		t,
		error_text(mln_gfx.gpu_generate_mipmaps(gpu, texture)),
		"generate_mipmaps while a pass is open",
	)
	_, read := mln_gfx.gpu_read_texture(gpu, texture, mln_gfx.texture_region_whole(SIZE))
	testing.expect_value(t, error_text(read), "read_texture while a pass is open")
	testing.expect_value(t, error_text(mln_gfx.gpu_end_pass(gpu)), "")
}

// What a pass did with its depth and stencil stays with their texture alone:
// each apart, until the texture is destroyed.
@(test)
port__draw__fake_gpu__what_a_pass_discards_is_its_textures :: proc(t: ^testing.T) {
	testkit.begin(t)
	fake := fake_gpu_default()
	defer fake_gpu_destroy(&fake)
	gpu := &fake.gpu
	color := texture_of(t, gpu, .Rgba8_Unorm)
	depth := texture_of(t, gpu, .Depth32_Float_Stencil8)
	LOADS :: "pass: loads a depth or stencil that the last pass discarded"
	for keeps_depth in ([]bool{false, true}) {
		first := mln_gfx.depth_stencil_attachment_cleared(depth, .Discard)
		if keeps_depth {
			first.depth_store = .Store
		} else {
			first.stencil_store = .Store
		}
		testing.expect_value(t, error_text(pass_over(gpu, color, first)), "")
		testing.expect_value(t, error_text(mln_gfx.gpu_end_pass(gpu)), "")
		loads_depth := mln_gfx.depth_stencil_attachment_cleared(depth, .Store)
		loads_depth.depth = mln_gfx.Load_Op_Load{}
		loads_stencil := mln_gfx.depth_stencil_attachment_cleared(depth, .Store)
		loads_stencil.stencil = mln_gfx.Load_Op_Load{}
		kept, discarded := loads_stencil, loads_depth
		if keeps_depth {
			kept, discarded = loads_depth, loads_stencil
		}
		testing.expect_value(t, error_text(pass_over(gpu, color, discarded)), LOADS)
		testing.expect_value(t, error_text(pass_over(gpu, color, kept)), "")
		testing.expect_value(t, error_text(mln_gfx.gpu_end_pass(gpu)), "")
	}
	testing.expect_value(
		t,
		error_text(pass_over(gpu, color, mln_gfx.depth_stencil_attachment_cleared(depth, .Discard))),
		"",
	)
	testing.expect_value(t, error_text(mln_gfx.gpu_end_pass(gpu)), "")
	// A pass without the attachment changes nothing about it.
	stored := mln_gfx.depth_stencil_attachment_cleared(depth, .Store)
	testing.expect_value(t, error_text(pass_over(gpu, color, nil)), "")
	testing.expect_value(t, error_text(mln_gfx.gpu_end_pass(gpu)), "")
	stored.depth = mln_gfx.Load_Op_Load{}
	testing.expect_value(t, error_text(pass_over(gpu, color, stored)), LOADS)
	testing.expect_value(t, len(fake.discarded), 1)
	mipped := texture_of(t, gpu, .Rgba8_Unorm, true)
	testing.expect_value(t, len(fake.mip_generations), 1)
	testing.expect_value(t, error_text(mln_gfx.gpu_destroy(gpu, depth)), "")
	testing.expect_value(t, error_text(mln_gfx.gpu_destroy(gpu, mipped)), "")
	testing.expect_value(t, len(fake.discarded), 0)
	testing.expect_value(t, len(fake.mip_generations), 0)
}

// The recorded calls name what was asked, in order, a pass's beginning
// included when the pass fails.
@(test)
port__draw__fake_gpu__shader_calls_name_what_was_asked :: proc(t: ^testing.T) {
	testkit.begin(t)
	fake := fake_gpu_default()
	defer fake_gpu_destroy(&fake)
	gpu := &fake.gpu
	program := mln_gfx.Program {
		name = "TestProgram",
	}
	key := mln_gfx.Shader_Key {
		program = &program,
	}
	defer mln_gfx.shader_key_destroy(&key)
	testing.expect(t, mln_gfx.gpu_prepare_shader(gpu, &key).run == nil)
	shader, _ := mln_gfx.gpu_create_shader(gpu, &key)
	desc := mln_gfx.Pipeline_Desc {
		shader = shader,
		state  = FIXED_STATE,
	}
	job := mln_gfx.gpu_prepare_pipeline(gpu, &desc)
	support.job_discard(&job)
	_, _ = mln_gfx.gpu_create_pipeline(gpu, &desc)
	_, unknown := mln_gfx.gpu_create_pipeline(gpu, &{state = FIXED_STATE})
	testing.expect_value(t, error_text(unknown), "no such shader")
	testing.expect(t, pass_over(gpu, nil, nil) != nil)
	expected := [?]Shader_Call {
		Shader_Call_Prepare(mln_gfx.shader_key_clone(&key)),
		Shader_Call_Create(mln_gfx.shader_key_clone(&key)),
		Shader_Call_Prepare_Pipeline(mln_gfx.pipeline_desc_to_key(desc)),
		Shader_Call_Create_Pipeline(mln_gfx.pipeline_desc_to_key(desc)),
		0,
	}
	calls := fake.shader_calls[:]
	testing.expect_value(t, len(calls), len(expected))
	for &call, i in expected {
		testing.expectf(t, i < len(calls) && shader_call_equal(&calls[i], &call), "call %d", i)
		shader_call_destroy(&call)
	}
}

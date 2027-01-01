#+test
#+private file
// The backend's `Gl_Gpu`: the conformance checks, foreign ids, draws, imports, fences, images
// and the builds that fail, on a device of `render_api`.
package mln_backends_gl_tests_unit

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"

import mln_gl "mln:backends/gl"
import mln_builtins "mln:builtins"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"
import gl "vendor:OpenGL"

// A backend and the device of its own that it is on.
Test_Gpu :: struct {
	using gl_gpu: mln_gl.Gl_Gpu, // Owned.
	own_device:   mln_gl.Device, // Owned.
}

// A backend on a device of its own, or not `ok` where a test ends early, as `gl_device` says.
// Free it with `test_gpu_destroy`.
test_gpu :: proc(t: ^testing.T, loc := #caller_location) -> (gpu: ^Test_Gpu, ok: bool) {
	device := gl_device(t, loc = loc) or_return
	made, err := mln_gl.gl_gpu_make(&device)
	if err != nil {
		mln_gl.device_destroy(&device)
		return nil, testing.expect(t, false, err.message, loc = loc)
	}
	return new_clone(Test_Gpu{gl_gpu = made, own_device = device}), true
}

test_gpu_destroy :: proc(gpu: ^Test_Gpu) {
	mln_gl.gl_gpu_destroy(&gpu.gl_gpu)
	mln_gl.device_destroy(&gpu.own_device)
	free(gpu)
}

// Fails the test, saying `what`, when `err` isn't nil.
expect_ok :: proc(t: ^testing.T, err: mln_gfx.Gpu_Error, what: string, loc := #caller_location) -> bool {
	if err == nil do return true
	b := strings.builder_make(context.temp_allocator)
	mln_gfx.gpu_error_debug_format(&b, err)
	return testing.expectf(t, false, "%s: %s", what, strings.to_string(b), loc = loc)
}

expect_invalid :: proc(t: ^testing.T, err: mln_gfx.Gpu_Error, loc := #caller_location) {
	_, invalid := err.(mln_gfx.Gpu_Error_Invalid)
	testing.expectf(t, invalid, "%v", err, loc = loc)
}

when mln_builtins.FEATURE_GPU_CONFORMANCE {
	// Each check passes on a backend of its own: a fresh device each, so that losing one
	// partway fails with the failures already recorded.
	@(test)
	tests__gpu_test__the_backend_passes_the_conformance_checks :: proc(t: ^testing.T) {
		testkit.begin(t)
		device, ok := gl_device(t)
		if !ok do return
		mln_gl.device_destroy(&device)
		own := [?]mln_builtins.Checks_Result {
			{"wall_quads", mln_builtins.wall_quads},
			{"copied_targets", mln_builtins.copied_targets},
		}
		failures := mln_builtins.assert_checks_pass(own[:], proc(t: ^testing.T) -> ^mln_gfx.Gpu {
				gpu, made := test_gpu(t)
				return &gpu.gpu if made else nil
			}, t, proc(gpu: ^mln_gfx.Gpu) {
				test_gpu_destroy(container_of(container_of(gpu, mln_gl.Gl_Gpu, "gpu"), Test_Gpu, "gl_gpu"))
			}, context.temp_allocator)
		testing.expectf(t, len(failures) == 0, "%s", strings.join(failures[:], "\n", context.temp_allocator))
	}

	@(test)
	tests__gpu_test__a_backend_rejects_another_backends_ids :: proc(t: ^testing.T) {
		testkit.begin(t)
		first, first_ok := test_gpu(t)
		if !first_ok do return
		defer test_gpu_destroy(first)
		second, second_ok := test_gpu(t)
		if !second_ok do return
		defer test_gpu_destroy(second)
		expect_ok(t, mln_builtins.foreign_ids(&first.gpu, &second.gpu), "the valid calls")
	}

	@(test)
	tests__gpu_test__custom_layers_get_the_backends_encoder_and_pass :: proc(t: ^testing.T) {
		testkit.begin(t)
		gpu, ok := test_gpu(t)
		if !ok do return
		defer test_gpu_destroy(gpu)
		err := mln_builtins.custom_layers(&gpu.gpu, {
			call = proc(env: rawptr, lent: any) {
				_, encoder := lent.(mln_gl.Custom_Layer_Encoder)
				testing.expect((^testing.T)(env), encoder)
			},
			env = t,
		}, {
			call = proc(env: rawptr, lent: any) {
				t := (^testing.T)(env)
				pass, is_pass := &lent.(mln_gl.Custom_Layer_Pass)
				if !testing.expect(t, is_pass, "a GL pass") do return
				testing.expect(t, pass.framebuffer != 0)
				vertex_array := i32(-1)
				pass.gl.GetIntegerv(gl.VERTEX_ARRAY_BINDING, &vertex_array)
				testing.expect_value(t, vertex_array, 0)
			},
			env = t,
		})
		expect_ok(t, err, "the frames")
	}

	@(test)
	tests__gpu_test__imported_textures_draw_like_the_backends_own :: proc(t: ^testing.T) {
		testkit.begin(t)
		gpu, ok := test_gpu(t)
		if !ok do return
		defer test_gpu_destroy(gpu)
		err := mln_builtins.imported_textures(&gpu.gpu, proc(gpu: ^mln_gfx.Gpu, texture: mln_gfx.Texture_Id) -> (id: mln_gfx.Texture_Id, err: mln_gfx.Gpu_Error) {
			self := container_of(gpu, mln_gl.Gl_Gpu, "gpu")
			imported, found := mln_gl.testing_gl_gpu_import_again(self, texture)
			if !found do return {}, mln_gfx.Gpu_Error_Unknown_Id("texture")
			return imported, nil
		})
		expect_ok(t, err, "the frames")
	}
}

// A buffer of `data`.
buffer :: proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, usage: mln_gfx.Buffer_Usage, data: []u8) -> mln_gfx.Buffer_Id {
	desc := mln_gfx.Buffer_Desc{"test", usage, u64(len(data))}
	buffer, err := mln_gfx.gpu_create_buffer(gpu, &desc)
	expect_ok(t, err, "a buffer")
	expect_ok(t, mln_gfx.gpu_write_buffer(gpu, buffer, 0, data), "a write")
	return buffer
}

whole :: proc(id: mln_gfx.Buffer_Binding, buffer: mln_gfx.Buffer_Id, size: int) -> mln_gfx.Bind_Group_Entry {
	return mln_gfx.Bind_Group_Entry_Buffer{id, buffer, 0, u64(size)}
}

SIZE :: mln_gfx.Size{4, 4}

// A 4 by 4 pixel render target, whose texels are read back.
color_target :: proc(t: ^testing.T, gpu: ^mln_gfx.Gpu) -> mln_gfx.Texture_Id {
	desc := mln_gfx.Texture_Desc {
		label = "color",
		size = SIZE,
		format = .Rgba8_Unorm,
		usage = {render_target = true, copy_src = true},
		sample_count = 1,
	}
	texture, err := mln_gfx.gpu_create_texture(gpu, &desc)
	expect_ok(t, err, "the color")
	return texture
}

// The background shader's vertex buffer layout, in temp memory.
layouts :: proc() -> []mln_gfx.Vertex_Buffer_Layout {
	location, _ := mln_gfx.program_location(&mln_builtins.programs_background, "pos")
	return layouts_of(u32(location))
}

// The layout of a buffer of the attribute at `location` alone, two `i16`s, in temp memory.
layouts_of :: proc(location: u32) -> []mln_gfx.Vertex_Buffer_Layout {
	made := make([]mln_gfx.Vertex_Buffer_Layout, 1, context.temp_allocator)
	made[0] = {
		stride     = 4,
		step       = .Vertex,
		attributes = make([dynamic]mln_gfx.Vertex_Attribute, context.temp_allocator),
	}
	append(&made[0].attributes, mln_gfx.Vertex_Attribute{location = location, format = .Short2})
	return made
}

// The state of the background shader, unblended, drawing triangles.
background_state :: proc() -> mln_gfx.Fixed_State {
	depth, stencil := mln_gfx.DEPTH_MODE_DISABLED, mln_gfx.STENCIL_MODE_DISABLED
	return {
		primitive = .Triangles,
		blend = mln_gfx.COLOR_MODE_UNBLENDED.blend_function,
		color_mask = mln_gfx.COLOR_MODE_UNBLENDED.mask,
		depth = mln_gfx.depth_state_from_depth_mode(&depth),
		stencil = mln_gfx.stencil_state_from_stencil_mode(&stencil),
	}
}

// A quad over the whole target, and what the background shader reads to draw it in a color,
// through the projection at each global index.
Background :: struct {
	shader:            mln_gfx.Shader_Id,
	props_buffer:      mln_gfx.Buffer_Id,
	projection_buffer: mln_gfx.Buffer_Id,
	bindings:          mln_gfx.Bindings_Id,
	geometry:          mln_gfx.Geometry_Id,
}

// The projection that draws the quad over the whole target.
SHOWN :: mln_gfx.Projection_UBO {
	matrix_ = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1},
}

// A draw of the quad with `pipeline`.
background_draw :: proc(self: ^Background, pipeline: mln_gfx.Pipeline_Id) -> mln_gfx.Draw {
	return {
		pipeline = pipeline,
		bindings = self.bindings,
		geometry = self.geometry,
		index_count = 6,
		instance_count = 1,
		dynamic_ = {
			depth_range = {0, 1},
			scissor = mln_gfx.scissor_whole(SIZE),
			blend_constant = {0, 0, 0, 1},
			line_width = 1,
		},
	}
}

// The background, in `color`, whose draw at each index projects the quad with the projection
// there of `projections`.
background_make :: proc(
	t: ^testing.T,
	gpu: ^mln_gfx.Gpu,
	color: [4]f32,
	projections: []mln_gfx.Projection_UBO,
) -> (
	made: Background,
) {
	program := &mln_builtins.programs_background
	err: mln_gfx.Gpu_Error
	key := mln_gfx.Shader_Key {
		program = program,
	}
	made.shader, err = mln_gfx.gpu_create_shader(gpu, &key)
	expect_ok(t, err, "the shader")
	corners := [?][2]i16{{-1, -1}, {1, -1}, {-1, 1}, {1, 1}}
	quad := buffer(t, gpu, .Vertex, slice.to_bytes(corners[:]))
	triangles := [?]u16{0, 1, 2, 1, 2, 3}
	indices := buffer(t, gpu, .Index, slice.to_bytes(triangles[:]))
	made.projection_buffer = buffer(t, gpu, .Storage, slice.to_bytes(projections))
	paint: mln_gfx.Global_Paint_Params_UBO
	paint_buffer := buffer(t, gpu, .Uniform, mem.ptr_to_bytes(&paint))
	props := background_props(color)
	made.props_buffer = buffer(t, gpu, .Uniform, mem.ptr_to_bytes(&props))
	props_id, _ := mln_gfx.program_buffer_id(program, "props")
	entries := [?]mln_gfx.Bind_Group_Entry {
		whole(mln_gfx.PAINT_PARAMS_ID, paint_buffer, size_of(paint)),
		whole(mln_gfx.PROJECTION_ID, made.projection_buffer, len(slice.to_bytes(projections))),
		whole(props_id, made.props_buffer, size_of(props)),
	}
	bindings_desc := mln_gfx.Bindings_Desc{"background layer", made.shader, entries[:]}
	made.bindings, err = mln_gfx.gpu_create_bindings(gpu, &bindings_desc)
	expect_ok(t, err, "the bindings")
	layouts := layouts()
	vertex_buffers := [?]mln_gfx.Vertex_Buffer_Binding{{&layouts[0], {buffer = quad}}}
	geometry_desc := mln_gfx.Geometry_Desc{made.shader, vertex_buffers[:], indices}
	made.geometry, err = mln_gfx.gpu_create_geometry(gpu, &geometry_desc)
	expect_ok(t, err, "the geometry")
	return made
}

background_props :: proc(color: [4]f32) -> mln_builtins.Background_Props_UBO {
	return {color = color, opacity = 1}
}

background_pipeline :: proc(
	t: ^testing.T,
	gpu: ^mln_gfx.Gpu,
	shader: mln_gfx.Shader_Id,
	state: mln_gfx.Fixed_State,
	targets: mln_gfx.Target_Formats,
) -> mln_gfx.Pipeline_Id {
	desc := mln_gfx.Pipeline_Desc{shader, layouts(), state, targets}
	pipeline, err := mln_gfx.gpu_create_pipeline(gpu, &desc)
	expect_ok(t, err, "the pipeline")
	return pipeline
}

RED :: [4]u8{255, 0, 0, 255}
GREEN :: [4]u8{0, 255, 0, 255}
BLUE :: [4]u8{0, 0, 255, 255}
BLACK :: [4]u8{0, 0, 0, 255}

// The texels of `texture`, of `size`, in temp memory.
texels_of :: proc(
	t: ^testing.T,
	gpu: ^mln_gfx.Gpu,
	texture: mln_gfx.Texture_Id,
	size := SIZE,
	loc := #caller_location,
) -> []u8 {
	texels, err := mln_gfx.read_texels(gpu, texture, mln_gfx.texture_region_whole(size), context.temp_allocator)
	expect_ok(t, err, "the readback", loc)
	return texels[:]
}

expect_first_texel :: proc(
	t: ^testing.T,
	gpu: ^mln_gfx.Gpu,
	texture: mln_gfx.Texture_Id,
	expected: [4]u8,
	what := "",
	loc := #caller_location,
) {
	expected := expected
	texels := texels_of(t, gpu, texture, loc = loc)
	testing.expectf(t, slice.equal(texels[:4], expected[:]), "%s: %v, not %v", what, texels[:4], expected, loc = loc)
}

// A pass over `color` that clears it to black, and draws `draws`.
frame :: proc(gpu: ^mln_gfx.Gpu, color: mln_gfx.Texture_Id, draws: []mln_gfx.Draw) -> mln_gfx.Gpu_Error {
	pass := mln_gfx.Pass_Desc {
		label = "frame",
		color = mln_gfx.Color_Attachment{texture = color, load = mln_gfx.Rgba{0, 0, 0, 1}},
	}
	mln_gfx.gpu_begin_pass(gpu, &pass) or_return
	drawn: mln_gfx.Gpu_Error
	for &draw in draws {
		drawn = mln_gfx.gpu_draw(gpu, &draw)
		if drawn != nil do break
	}
	mln_gfx.gpu_end_pass(gpu) or_return
	return drawn
}

COLOR_ONLY :: mln_gfx.Target_Formats {
	color        = .Rgba8_Unorm,
	sample_count = 1,
}

// A draw reads its elements of the storage buffers it binds, and a draw's base vertex moves
// its attribute pointers, so a draw at a global index past the bound elements, or from a vertex
// before the buffer, fails. A write after a flush reaches the next draws.
@(test)
tests__gpu_test__draws_read_only_what_is_bound :: proc(t: ^testing.T) {
	testkit.begin(t)
	test, ok := test_gpu(t)
	if !ok do return
	defer test_gpu_destroy(test)
	gpu := &test.gpu
	color := color_target(t, gpu)
	background := background_make(t, gpu, {1, 0, 0, 1}, {SHOWN})
	pipeline := background_pipeline(t, gpu, background.shader, background_state(), COLOR_ONLY)
	// A pipeline without its shader's attributes isn't made.
	desc := mln_gfx.Pipeline_Desc{background.shader, nil, background_state(), COLOR_ONLY}
	_, err := mln_gfx.gpu_create_pipeline(gpu, &desc)
	expect_invalid(t, err)

	// Clamped to the widths the context draws, which a triangle ignores.
	draw := background_draw(&background, pipeline)
	draw.dynamic_.line_width = 1000
	expect_ok(t, frame(gpu, color, {draw}), "the red frame")
	expect_first_texel(t, gpu, color, RED)

	green := background_props({0, 1, 0, 1})
	expect_ok(t, mln_gfx.gpu_write_buffer(gpu, background.props_buffer, 0, mem.ptr_to_bytes(&green)), "a write")
	expect_ok(t, frame(gpu, color, {draw}), "the green frame")
	expect_first_texel(t, gpu, color, GREEN)

	draw.global_index = 1
	expect_invalid(t, frame(gpu, color, {draw}))
}

// A buffer's storage comes with its first write, of some of its bytes or of all, or with
// the first draw that binds it, whose bytes are then any.
@(test)
tests__gpu_test__buffers_draw_after_partial_writes_and_before_any_write :: proc(t: ^testing.T) {
	testkit.begin(t)
	test, ok := test_gpu(t)
	if !ok do return
	defer test_gpu_destroy(test)
	gpu := &test.gpu
	// A buffer that nothing writes yet, and one that two writes fill.
	unwritten :: proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, usage: mln_gfx.Buffer_Usage, size: int) -> mln_gfx.Buffer_Id {
		made, err := mln_gfx.gpu_create_buffer(gpu, &{"unwritten", usage, u64(size)})
		expect_ok(t, err, "a buffer")
		return made
	}
	in_parts :: proc(
		t: ^testing.T,
		gpu: ^mln_gfx.Gpu,
		usage: mln_gfx.Buffer_Usage,
		data: []u8,
		first: int,
	) -> mln_gfx.Buffer_Id {
		made := unwritten(t, gpu, usage, len(data))
		expect_ok(t, mln_gfx.gpu_write_buffer(gpu, made, 0, data[:first]), "the first write")
		expect_ok(t, mln_gfx.gpu_write_buffer(gpu, made, u64(first), data[first:]), "the second write")
		return made
	}

	program := &mln_builtins.programs_background
	key := mln_gfx.Shader_Key {
		program = program,
	}
	shader, err := mln_gfx.gpu_create_shader(gpu, &key)
	expect_ok(t, err, "the shader")
	corners := [?][2]i16{{-1, -1}, {1, -1}, {-1, 1}, {1, 1}}
	quad := in_parts(t, gpu, .Vertex, slice.to_bytes(corners[:]), 8)
	triangles := [?]u16{0, 1, 2, 1, 2, 3}
	indices := buffer(t, gpu, .Index, slice.to_bytes(triangles[:]))
	projection, props := SHOWN, background_props({0, 1, 0, 1})
	props_id, _ := mln_gfx.program_buffer_id(program, "props")
	paint_size := size_of(mln_gfx.Global_Paint_Params_UBO)
	entries := [?]mln_gfx.Bind_Group_Entry {
		whole(mln_gfx.PAINT_PARAMS_ID, unwritten(t, gpu, .Uniform, paint_size), paint_size),
		whole(mln_gfx.PROJECTION_ID, buffer(t, gpu, .Storage, mem.ptr_to_bytes(&projection)), size_of(projection)),
		whole(props_id, in_parts(t, gpu, .Uniform, mem.ptr_to_bytes(&props), 16), size_of(props)),
	}
	bindings_desc := mln_gfx.Bindings_Desc{"partial", shader, entries[:]}
	background := Background {
		shader = shader,
	}
	background.bindings, err = mln_gfx.gpu_create_bindings(gpu, &bindings_desc)
	expect_ok(t, err, "the bindings")
	layouts := layouts()
	geometry_of :: proc(
		t: ^testing.T,
		gpu: ^mln_gfx.Gpu,
		shader: mln_gfx.Shader_Id,
		layout: ^mln_gfx.Vertex_Buffer_Layout,
		vertices, indices: mln_gfx.Buffer_Id,
	) -> mln_gfx.Geometry_Id {
		vertex_buffers := [?]mln_gfx.Vertex_Buffer_Binding{{layout, {buffer = vertices}}}
		made, err := mln_gfx.gpu_create_geometry(gpu, &{shader, vertex_buffers[:], indices})
		expect_ok(t, err, "a geometry")
		return made
	}
	background.geometry = geometry_of(t, gpu, shader, &layouts[0], quad, indices)
	pipeline := background_pipeline(t, gpu, shader, background_state(), COLOR_ONLY)
	draw := background_draw(&background, pipeline)
	empty := draw
	empty.geometry = geometry_of(
		t,
		gpu,
		shader,
		&layouts[0],
		unwritten(t, gpu, .Vertex, size_of(corners)),
		unwritten(t, gpu, .Index, size_of(triangles)),
	)
	empty.instance_count = 0
	color := color_target(t, gpu)
	expect_ok(t, frame(gpu, color, {empty, draw}), "the frame")
	expect_first_texel(t, gpu, color, GREEN)
	{
		f := mln_gl.testing_gl_gpu_gl(&test.gl_gpu)
		testing.expect_value(t, f.GetError(), gl.NO_ERROR)
	}
}

// A draw at each global index reads the element there of a storage buffer, and a write of an element reaches the next draw that reads it.
@(test)
tests__gpu_test__draws_read_the_element_at_their_global_index :: proc(t: ^testing.T) {
	testkit.begin(t)
	for plain_uniforms in ([2]bool{false, true}) {
		test, ok := test_gpu(t)
		if !ok do return
		defer test_gpu_destroy(test)
		mln_gl.testing_gl_gpu_set_plain_uniforms(&test.gl_gpu, plain_uniforms)
		gpu := &test.gpu
		color := color_target(t, gpu)
		// A projection of zeros draws nothing.
		COUNT :: 300
		projections := make([]mln_gfx.Projection_UBO, COUNT, context.temp_allocator)
		background := background_make(t, gpu, {1, 0, 0, 1}, projections)
		pipeline := background_pipeline(t, gpu, background.shader, background_state(), COLOR_ONLY)
		for shown in ([?]int{0, 1, 63, 64, 65, 150, COUNT - 1}) {
			at := u64(shown * size_of(mln_gfx.Projection_UBO))
			projection := SHOWN
			expect_ok(
				t,
				mln_gfx.gpu_write_buffer(gpu, background.projection_buffer, at, mem.ptr_to_bytes(&projection)),
				"a write",
			)
			others := make([dynamic]mln_gfx.Draw, context.temp_allocator)
			draw := background_draw(&background, pipeline)
			for index in 0 ..< COUNT {
				if index != shown {
					draw.global_index = u32(index)
					append(&others, draw)
				}
			}
			expect_ok(t, frame(gpu, color, others[:]), "the other draws")
			ways := "with plain uniforms" if plain_uniforms else "with uniform blocks"
			expect_first_texel(t, gpu, color, BLACK, fmt.tprintf("the draws but at %d, %s", shown, ways))
			draw.global_index = u32(shown)
			expect_ok(t, frame(gpu, color, {draw}), "the draw")
			expect_first_texel(t, gpu, color, RED, fmt.tprintf("the draw at %d, %s", shown, ways))
			projection = {}
			expect_ok(
				t,
				mln_gfx.gpu_write_buffer(gpu, background.projection_buffer, at, mem.ptr_to_bytes(&projection)),
				"a write",
			)
		}
	}
}

// Draws red through the projection that its draw binds.
own_projection_source := mln_gfx.Glsl_Es_Source {
	vertex       = `
void main() { gl_Position = MLN_PROJECTION_matrix * vec4(a_pos, 0.0, 1.0); }
`,
	fragment     = `
void main() { fragColor = vec4(1.0, 0.0, 0.0, 1.0); }
`,
	declarations = &mln_gfx.glsl_es_declarations_default,
}
own_projection := mln_gfx.Program {
	name = "OwnProjectionShader",
	projection = .Own,
	attributes = {{name = "pos", format = .Short2}},
	sources = {glsl_es = &own_projection_source},
}

// A program with a projection of its own, as a plugin's can have, draws through the one that
// its draw binds, and a write of it reaches the next draw.
@(test)
tests__gpu_test__draws_read_their_own_projection :: proc(t: ^testing.T) {
	testkit.begin(t)
	for plain_uniforms in ([2]bool{false, true}) {
		test, ok := test_gpu(t)
		if !ok do return
		defer test_gpu_destroy(test)
		mln_gl.testing_gl_gpu_set_plain_uniforms(&test.gl_gpu, plain_uniforms)
		gpu := &test.gpu
		color := color_target(t, gpu)
		key := mln_gfx.Shader_Key {
			program = &own_projection,
		}
		made: Background
		err: mln_gfx.Gpu_Error
		made.shader, err = mln_gfx.gpu_create_shader(gpu, &key)
		if !expect_ok(t, err, "the shader") do return
		corners := [?][2]i16{{-1, -1}, {1, -1}, {-1, 1}, {1, 1}}
		quad := buffer(t, gpu, .Vertex, slice.to_bytes(corners[:]))
		triangles := [?]u16{0, 1, 2, 1, 2, 3}
		indices := buffer(t, gpu, .Index, slice.to_bytes(triangles[:]))
		shown := SHOWN
		projection := buffer(t, gpu, .Uniform, mem.ptr_to_bytes(&shown))
		entries := [?]mln_gfx.Bind_Group_Entry{whole(mln_gfx.PROJECTION_ID, projection, size_of(shown))}
		bindings_desc := mln_gfx.Bindings_Desc{"own projection", made.shader, entries[:]}
		made.bindings, err = mln_gfx.gpu_create_bindings(gpu, &bindings_desc)
		expect_ok(t, err, "the bindings")
		location, _ := mln_gfx.program_location(&own_projection, "pos")
		layouts := layouts_of(u32(location))
		vertex_buffers := [?]mln_gfx.Vertex_Buffer_Binding{{&layouts[0], {buffer = quad}}}
		geometry_desc := mln_gfx.Geometry_Desc{made.shader, vertex_buffers[:], indices}
		made.geometry, err = mln_gfx.gpu_create_geometry(gpu, &geometry_desc)
		expect_ok(t, err, "the geometry")
		pipeline_desc := mln_gfx.Pipeline_Desc{made.shader, layouts, background_state(), COLOR_ONLY}
		pipeline: mln_gfx.Pipeline_Id
		pipeline, err = mln_gfx.gpu_create_pipeline(gpu, &pipeline_desc)
		expect_ok(t, err, "the pipeline")
		// A projection of zeros draws nothing.
		for projects in ([2]bool{true, false}) {
			written := SHOWN if projects else mln_gfx.Projection_UBO{}
			expect_ok(t, mln_gfx.gpu_write_buffer(gpu, projection, 0, mem.ptr_to_bytes(&written)), "a write")
			expect_ok(t, frame(gpu, color, {background_draw(&made, pipeline)}), "the frame")
			what := fmt.tprintf("projects %v, plain_uniforms %v", projects, plain_uniforms)
			expect_first_texel(t, gpu, color, RED if projects else BLACK, what)
		}
	}
}

// An element of integers and floats of every kind of member, with a pad.
// derive(UniformBlock)
@(private = "package")
Mixed_Storage_UBO :: struct #align (16) {
	matrix_:      [16]f32 `debug:"matrix"`,
	color:        [3]f32,
	signed_val:   i32,
	pair_lo:      [2]f32,
	pair_hi:      [2]f32,
	unsigned_val: u32,
	scalar:       f32,
	pad1:         [2]f32,
	frames:       [2][4]f32,
	bits:         [4]u32,
}

// Draws green and blue for the two elements that `mixed_element` makes, and red for any other.
mixed_storage_source := mln_gfx.Glsl_Es_Source {
	vertex       = `
void main() {
    gl_Position = MLN_mixed_matrix * vec4(a_pos, 0.0, 1.0);
}
`,
	fragment     = `
void main() {
    bool floats_ok =
        abs(MLN_mixed_matrix[2][2] - 0.5) < 0.001
        && all(lessThan(abs(MLN_mixed_color - vec3(0.2, 0.4, 0.6)), vec3(0.001)))
        && all(lessThan(abs(MLN_mixed_pair_lo - vec2(0.25, 0.5)), vec2(0.001)))
        && all(lessThan(abs(MLN_mixed_pair_hi - vec2(0.125, 0.875)), vec2(0.001)))
        && abs(MLN_mixed_scalar - 0.75) < 0.001
        && all(lessThan(abs(MLN_mixed_frames(0) - vec4(1.0, 2.0, 3.0, 4.0)), vec4(0.001)))
        && all(lessThan(abs(MLN_mixed_frames(1) - vec4(5.0, 6.0, 7.0, 8.0)), vec4(0.001)))
        && MLN_mixed_bits == uvec4(0x12345678u, 0x9abcdef0u, 0x00000001u, 0xffffffffu);
    highp uint expected_large = 67890u;
    if (floats_ok && MLN_mixed_signed_val == -7 && MLN_mixed_unsigned_val == 7u) {
        fragColor = vec4(0.0, 1.0, 0.0, 1.0);
    } else if (floats_ok && MLN_mixed_signed_val == -12345 && MLN_mixed_unsigned_val == expected_large) {
        fragColor = vec4(0.0, 0.0, 1.0, 1.0);
    } else {
        fragColor = vec4(1.0, 0.0, 0.0, 1.0);
    }
}
`,
	declarations = &mln_gfx.glsl_es_declarations_default,
}
mixed_storage := mln_gfx.Program {
	name = "MixedStorageShader",
	buffers = {mln_gfx.program_buffer_storage(&mixed_storage_ubo_block, "mixed", .Both)},
	attributes = {{name = "pos", format = .Short2}},
	sources = {glsl_es = &mixed_storage_source},
}

// The element that draws green, or blue if `large`, over the corners from 0 to 2.
mixed_element :: proc(large: bool) -> Mixed_Storage_UBO {
	return {
		// Half in the third column, so that every column tells.
		matrix_      = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0.5, 0, -1, -1, 0, 1},
		color        = {0.2, 0.4, 0.6},
		signed_val   = -12345 if large else -7,
		pair_lo      = {0.25, 0.5},
		pair_hi      = {0.125, 0.875},
		unsigned_val = 67890 if large else 7,
		scalar       = 0.75,
		pad1         = {99, -99},
		frames       = {{1, 2, 3, 4}, {5, 6, 7, 8}},
		bits         = {0x1234_5678, 0x9abc_def0, 0x0000_0001, 0xffff_ffff},
	}
}

// Each member of an element reads as it was written, an integer too, at any global index.
@(test)
tests__gpu_test__storage_blocks_upload_integers_and_floats_accurately :: proc(t: ^testing.T) {
	testkit.begin(t)
	COUNT :: 160
	drawn := [?]int{0, 1, 13, 14, 15, 112, 113, 114, COUNT - 1}
	elements := make([]Mixed_Storage_UBO, COUNT, context.temp_allocator)
	for index, i in drawn {
		elements[index] = mixed_element(i % 2 == 1)
	}
	for plain_uniforms in ([2]bool{false, true}) {
		test, ok := test_gpu(t)
		if !ok do return
		defer test_gpu_destroy(test)
		mln_gl.testing_gl_gpu_set_plain_uniforms(&test.gl_gpu, plain_uniforms)
		gpu := &test.gpu
		color := color_target(t, gpu)
		key := mln_gfx.Shader_Key {
			program = &mixed_storage,
		}
		shader, err := mln_gfx.gpu_create_shader(gpu, &key)
		if !expect_ok(t, err, "the shader") do return
		corners := [?][2]i16{{0, 0}, {2, 0}, {0, 2}, {2, 2}}
		quad := buffer(t, gpu, .Vertex, slice.to_bytes(corners[:]))
		triangles := [?]u16{0, 1, 2, 1, 2, 3}
		indices := buffer(t, gpu, .Index, slice.to_bytes(triangles[:]))
		bytes := slice.to_bytes(elements)
		id, _ := mln_gfx.program_buffer_id(&mixed_storage, "mixed")
		entries := [?]mln_gfx.Bind_Group_Entry{whole(id, buffer(t, gpu, .Storage, bytes), len(bytes))}
		bindings_desc := mln_gfx.Bindings_Desc{"mixed storage", shader, entries[:]}
		draw := mln_gfx.Draw {
			index_count = 6,
			instance_count = 1,
			dynamic_ = {
				depth_range = {0, 1},
				scissor = mln_gfx.scissor_whole(SIZE),
				blend_constant = {0, 0, 0, 1},
				line_width = 1,
			},
		}
		draw.bindings, err = mln_gfx.gpu_create_bindings(gpu, &bindings_desc)
		expect_ok(t, err, "the bindings")
		location, _ := mln_gfx.program_location(&mixed_storage, "pos")
		layouts := layouts_of(u32(location))
		vertex_buffers := [?]mln_gfx.Vertex_Buffer_Binding{{&layouts[0], {buffer = quad}}}
		geometry_desc := mln_gfx.Geometry_Desc{shader, vertex_buffers[:], indices}
		draw.geometry, err = mln_gfx.gpu_create_geometry(gpu, &geometry_desc)
		expect_ok(t, err, "the geometry")
		pipeline_desc := mln_gfx.Pipeline_Desc{shader, layouts, background_state(), COLOR_ONLY}
		draw.pipeline, err = mln_gfx.gpu_create_pipeline(gpu, &pipeline_desc)
		expect_ok(t, err, "the pipeline")
		for index, i in drawn {
			draw.global_index = u32(index)
			expect_ok(t, frame(gpu, color, {draw}), "the draw")
			what := fmt.tprintf("the draw at %d, plain_uniforms %v", index, plain_uniforms)
			expect_first_texel(t, gpu, color, BLUE if i % 2 == 1 else GREEN, what)
		}
	}
}

// A framebuffer made elsewhere is drawn into as it is, or one attachment of it alone, which
// leaves the other alone, read back, and left alive when its textures go; its color with another
// framebuffer's depth makes no framebuffer.
@(test)
tests__gpu_test__imported_framebuffers_draw_as_they_are :: proc(t: ^testing.T) {
	testkit.begin(t)
	test, ok := test_gpu(t)
	if !ok do return
	defer test_gpu_destroy(test)
	gpu := &test.gpu
	framebuffer, color, depth_stencil: u32
	{
		f := mln_gl.testing_gl_gpu_gl(&test.gl_gpu)
		color = mln_gl.testing_generate(f.GenTextures)
		f.BindTexture(gl.TEXTURE_2D, color)
		f.TexImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, 4, 4, 0, gl.RGBA, gl.UNSIGNED_BYTE, nil)
		f.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAX_LEVEL, 0)
		depth_stencil = mln_gl.testing_generate(f.GenRenderbuffers)
		f.BindRenderbuffer(gl.RENDERBUFFER, depth_stencil)
		f.RenderbufferStorage(gl.RENDERBUFFER, gl.DEPTH24_STENCIL8, 4, 4)
		framebuffer = mln_gl.testing_generate(f.GenFramebuffers)
		f.BindFramebuffer(gl.FRAMEBUFFER, framebuffer)
		f.FramebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, color, 0)
		f.FramebufferRenderbuffer(gl.FRAMEBUFFER, gl.DEPTH_STENCIL_ATTACHMENT, gl.RENDERBUFFER, depth_stencil)
		testing.expect_value(t, f.CheckFramebufferStatus(gl.FRAMEBUFFER), gl.FRAMEBUFFER_COMPLETE)
	}
	imported := mln_gl.testing_gl_gpu_import_framebuffer(
		&test.gl_gpu,
		framebuffer,
		SIZE,
		.Rgba8_Unorm,
		.Depth24_Plus_Stencil8,
	)
	cleared :: proc(texture: mln_gfx.Texture_Id) -> mln_gfx.Color_Attachment {
		return {texture = texture, load = mln_gfx.Rgba{1, 0, 0, 1}}
	}
	// A green quad into the depth alone, with a pipeline that would write color: the
	// framebuffer's color keeps the clear.
	background := background_make(t, gpu, {0, 1, 0, 1}, {SHOWN})
	state := background_state()
	state.depth = {
		compare = .Always,
		write   = true,
	}
	depth_only := background_pipeline(
		t,
		gpu,
		background.shader,
		state,
		{depth_stencil = .Depth24_Plus_Stencil8, sample_count = 1},
	)
	depth := mln_gfx.depth_stencil_attachment_cleared(imported.depth_stencil, .Discard)
	both := mln_gfx.Pass_Desc{"imported", cleared(imported.color), depth}
	expect_ok(t, mln_gfx.gpu_begin_pass(gpu, &both), "the pass over both")
	expect_ok(t, mln_gfx.gpu_end_pass(gpu), "its end")
	alone := mln_gfx.Pass_Desc{"imported", nil, depth}
	expect_ok(t, mln_gfx.gpu_begin_pass(gpu, &alone), "the pass over the depth")
	draw := background_draw(&background, depth_only)
	expect_ok(t, mln_gfx.gpu_draw(gpu, &draw), "the draw")
	expect_ok(t, mln_gfx.gpu_end_pass(gpu), "its end")
	{
		// The passes discard the framebuffer's depth and stencil without an error.
		f := mln_gl.testing_gl_gpu_gl(&test.gl_gpu)
		testing.expect_value(t, f.GetError(), gl.NO_ERROR)
	}
	texels := texels_of(t, gpu, imported.color)
	for texel in slice.reinterpret([][4]u8, texels) {
		testing.expect_value(t, texel, RED)
	}
	desc := mln_gfx.Texture_Desc {
		label = "depth",
		size = SIZE,
		format = .Depth24_Plus_Stencil8,
		usage = {render_target = true},
		sample_count = 1,
	}
	own_depth, err := mln_gfx.gpu_create_texture(gpu, &desc)
	expect_ok(t, err, "a depth")
	mixed := mln_gfx.Pass_Desc {
		"imported",
		cleared(imported.color),
		mln_gfx.depth_stencil_attachment_cleared(own_depth, .Discard),
	}
	expect_invalid(t, mln_gfx.gpu_begin_pass(gpu, &mixed))
	expect_ok(t, mln_gfx.gpu_destroy(gpu, imported.color), "the destroy")
	expect_ok(t, mln_gfx.gpu_destroy(gpu, imported.depth_stencil), "the destroy")
	f := mln_gl.testing_gl_gpu_gl(&test.gl_gpu)
	testing.expect(t, f.IsFramebuffer(framebuffer), "the framebuffer stays")
	mln_gl.testing_delete(f.DeleteFramebuffers, framebuffer)
	mln_gl.testing_delete(f.DeleteRenderbuffers, depth_stencil)
	mln_gl.testing_delete(f.DeleteTextures, color)
}

// A fence that the backend makes signals once the commands before it are done, and a wait for one
// is the GPU's.
@(test)
tests__gpu_test__fences_order_the_share_groups_commands :: proc(t: ^testing.T) {
	testkit.begin(t)
	test, ok := test_gpu(t)
	if !ok do return
	defer test_gpu_destroy(test)
	fence, err := mln_gl.testing_gl_gpu_fence_sync(&test.gl_gpu)
	expect_ok(t, err, "a fence")
	{
		f := mln_gl.testing_gl_gpu_gl(&test.gl_gpu)
		status := f.ClientWaitSync(fence, gl.SYNC_FLUSH_COMMANDS_BIT, max(u64))
		testing.expect(t, status == gl.ALREADY_SIGNALED || status == gl.CONDITION_SATISFIED)
	}
	mln_gl.testing_gl_gpu_delete_sync(&test.gl_gpu, fence)
	host, host_err := mln_gl.testing_gl_gpu_fence_sync(&test.gl_gpu)
	expect_ok(t, host_err, "a fence")
	mln_gl.testing_gl_gpu_wait_sync(&test.gl_gpu, host)
	expect_ok(t, mln_gfx.gpu_flush(&test.gpu, .Until_Done), "the flush")
}

@(test)
tests__gpu_test__reads_mesa_versions_from_gl_version_strings :: proc(t: ^testing.T) {
	testkit.begin(t)
	version, ok := mln_gl.testing_mesa_version("Mesa 22.2.5")
	testing.expect(t, ok && version == {22, 2})
	version, ok = mln_gl.testing_mesa_version("(Core Profile) Mesa 26.1.0-devel (git-1234abcd)")
	testing.expect(t, ok && version == {26, 1})
	_, ok = mln_gl.testing_mesa_version("NVIDIA 580.65.06")
	testing.expect(t, !ok)
}

declarations: mln_gfx.Glsl_Es_Declarations

// A program whose fragment shader reads a name that nothing declares.
uncompiled_source := mln_gfx.Glsl_Es_Source {
	vertex       = "\nvoid main() {\n    gl_Position = vec4(0.0);\n}\n",
	fragment     = "\nvoid main() {\n    fragColor = undeclared;\n}\n",
	declarations = &declarations,
}
uncompiled := mln_gfx.Program {
	name = "UncompiledShader",
	sources = {glsl_es = &uncompiled_source},
}

// A program whose stages compile, and whose fragment shader reads as a `vec3` what its vertex
// shader writes as a `vec2`.
unlinked_source := mln_gfx.Glsl_Es_Source {
	vertex       = "\nout vec2 v_mismatched;\n\nvoid main() {\n    v_mismatched = vec2(0.0);\n    gl_Position = vec4(0.0);\n}\n",
	fragment     = "\nin vec3 v_mismatched;\n\nvoid main() {\n    fragColor = vec4(v_mismatched, 1.0);\n}\n",
	declarations = &declarations,
}
unlinked := mln_gfx.Program {
	name = "UnlinkedShader",
	sources = {glsl_es = &unlinked_source},
}

@(test)
tests__gpu_test__a_program_that_does_not_build_is_refused_with_the_log_of_the_step_that_failed :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		program: ^mln_gfx.Program,
		start:   string,
	}
	for c in ([?]Case{{&uncompiled, "UncompiledShader doesn't compile: "}, {&unlinked, "UnlinkedShader doesn't link: "}}) {
		// It builds at once, or, ahead, starts to build ahead where the context builds ahead.
		for ahead in ([2]bool{false, true}) {
			test, ok := test_gpu(t)
			if !ok do return
			defer test_gpu_destroy(test)
			key := mln_gfx.Shader_Key {
				program = c.program,
			}
			if ahead {
				job := mln_gfx.gpu_prepare_shader(&test.gpu, &key)
				support.job_discard(&job)
			}
			_, err := mln_gfx.gpu_create_shader(&test.gpu, &key)
			message, invalid := err.(mln_gfx.Gpu_Error_Invalid)
			testing.expectf(t, invalid && strings.has_prefix(string(message), c.start), "%v", err)
		}
	}
}

// The descriptor of an RGBA8 texture of `size` that images are copied to and read back from.
sampled_desc :: proc(size: mln_gfx.Size) -> mln_gfx.Texture_Desc {
	return {
		label = "image",
		size = size,
		format = .Rgba8_Unorm,
		usage = {sampled = true, copy_src = true},
		sample_count = 1,
	}
}

// The texels of a texture that takes `pixels`, of 2 by 2 pixels, as a static image does. In temp
// memory.
static_upload :: proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, pixels: []u8) -> []u8 {
	desc := sampled_desc({2, 2})
	reference, err := mln_gfx.gpu_create_texture(gpu, &desc)
	expect_ok(t, err, "the reference")
	expect_ok(t, mln_gfx.gpu_write_texture(gpu, reference, mln_gfx.texture_region_whole({2, 2}), pixels), "its write")
	return texels_of(t, gpu, reference, {2, 2})
}

@(test)
tests__gpu_test__dynamic_images_match_the_row_order_of_static_uploads :: proc(t: ^testing.T) {
	testkit.begin(t)
	test, ok := test_gpu(t)
	if !ok do return
	defer test_gpu_destroy(test)
	gpu := &test.gpu
	size := mln_gfx.Size{2, 2}
	bytes := [16]u8{1, 2, 3, 4, 11, 22, 33, 44, 55, 66, 77, 88, 91, 92, 93, 255}
	texture: u32
	{
		f := mln_gl.testing_gl_gpu_gl(&test.gl_gpu)
		texture = mln_gl.testing_generate(f.GenTextures)
		f.BindTexture(gl.TEXTURE_2D, texture)
		f.TexImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, 2, 2, 0, gl.RGBA, gl.UNSIGNED_BYTE, raw_data(bytes[:]))
		f.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAX_LEVEL, 0)
	}
	source := mln_gfx.gpu_image_create(mln_gl.Gl_Image{texture = texture, size = size}, mln_gl.gl_image_destroy)
	desc := sampled_desc(size)
	destination, err := mln_gfx.gpu_create_texture(gpu, &desc)
	expect_ok(t, err, "the destination")
	regions := [?]mln_gfx.Texture_Copy{{source = mln_gfx.texture_region_whole(size)}}
	expect_ok(t, mln_gfx.gpu_write_texture_from_gpu(gpu, destination, source, regions[:]), "the copy")
	support.arc_release(source)
	// GL readback flips framebuffer rows. Compare in that coordinate system with the ordinary
	// top-down style image upload.
	expected := static_upload(t, gpu, bytes[:])
	flipped := slice.concatenate([][]u8{bytes[8:], bytes[:8]}, context.temp_allocator)
	testing.expect(t, slice.equal(expected, flipped))
	testing.expect(t, slice.equal(texels_of(t, gpu, destination, size), expected))
	f := mln_gl.testing_gl_gpu_gl(&test.gl_gpu)
	mln_gl.testing_delete(f.DeleteTextures, texture)
}

@(test)
tests__gpu_test__allocated_gl_texture_with_ready_fence_and_owner_release :: proc(t: ^testing.T) {
	testkit.begin(t)
	test, ok := test_gpu(t)
	if !ok do return
	defer test_gpu_destroy(test)
	gpu := &test.gpu
	size := mln_gfx.Size{2, 2}
	bytes := [16]u8{10, 20, 30, 255, 40, 50, 60, 255, 70, 80, 90, 255, 100, 110, 120, 255}
	allocated, err := mln_gl.device_allocate_texture(&test.own_device, size)
	if !expect_made(t, err) do return
	defer mln_gl.allocated_texture_destroy(&allocated)
	fence: mln_gl.Gl_Sync
	{
		f := mln_gl.testing_gl_gpu_gl(&test.gl_gpu)
		f.BindTexture(gl.TEXTURE_2D, allocated.texture)
		f.TexSubImage2D(gl.TEXTURE_2D, 0, 0, 0, 2, 2, gl.RGBA, gl.UNSIGNED_BYTE, raw_data(bytes[:]))
		fence = f.FenceSync(gl.SYNC_GPU_COMMANDS_COMPLETE, 0)
	}
	released: bool // atomic
	Flag :: struct {
		released: ^bool,
	}
	owner := support.arc_erased_create(support.erased_make(Flag{&released}, proc(flag: ^Flag) {
			sync.atomic_store_explicit(flag.released, true, .Release)
		}))
	source := mln_gfx.gpu_image_with_owner(mln_gl.allocated_texture_as_frame(&allocated, fence), owner)

	desc := sampled_desc(size)
	destination, texture_err := mln_gfx.gpu_create_texture(gpu, &desc)
	expect_ok(t, texture_err, "the destination")
	regions := [?]mln_gfx.Texture_Copy{{source = mln_gfx.texture_region_whole(size)}}
	expect_ok(t, mln_gfx.gpu_write_texture_from_gpu(gpu, destination, source, regions[:]), "the copy")
	support.arc_release(source)
	expect_ok(t, mln_gfx.gpu_flush(gpu, .Until_Done), "the flush")
	testing.expect(
		t,
		sync.atomic_load_explicit(&released, .Acquire),
		"the owner is released once the GPU's copy is done",
	)
	{
		// The host has the fence still, and deletes it after the release.
		f := mln_gl.testing_gl_gpu_gl(&test.gl_gpu)
		f.DeleteSync(fence)
	}
	expected := static_upload(t, gpu, bytes[:])
	testing.expect(t, slice.equal(texels_of(t, gpu, destination, size), expected))
}

@(test)
tests__gpu_test__owned_gl_image_deletes_its_texture_after_its_final_reference_drops :: proc(t: ^testing.T) {
	testkit.begin(t)
	test, ok := test_gpu(t)
	if !ok do return
	defer test_gpu_destroy(test)
	texture: u32
	{
		f := mln_gl.testing_gl_gpu_gl(&test.gl_gpu)
		texture = mln_gl.testing_generate(f.GenTextures)
		f.BindTexture(gl.TEXTURE_2D, texture)
		f.TexImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, 2, 2, 0, gl.RGBA, gl.UNSIGNED_BYTE, nil)
		f.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAX_LEVEL, 0)
	}
	image := mln_gl.gl_image_owned(&test.own_device, texture, {2, 2})
	source := mln_gfx.gpu_image_create(image, mln_gl.gl_image_destroy)
	is_texture :: proc(test: ^Test_Gpu, texture: u32) -> bool {
		return mln_gl.testing_gl_gpu_gl(&test.gl_gpu).IsTexture(texture)
	}
	mln_gl.testing_gl_gpu_end_frame(&test.gl_gpu)
	testing.expect(t, is_texture(test, texture))
	support.arc_release(source)
	mln_gl.testing_gl_gpu_end_frame(&test.gl_gpu)
	testing.expect(t, !is_texture(test, texture))
}

// The host's share group, given as a library device's handles: a renderer in it samples the
// textures of the group, and the host keeps its context.
@(test)
port__gpu_test__a_host_group_shares_its_textures_with_its_renderers :: proc(t: ^testing.T) {
	testkit.begin(t)
	host, ok := gl_device(t)
	if !ok do return
	defer mln_gl.device_destroy(&host)
	testing.expect(t, !mln_gl.device_is_host(&host))
	allocated, allocate_err := mln_gl.device_allocate_texture(&host, {2, 2})
	if !expect_made(t, allocate_err) do return
	defer mln_gl.allocated_texture_destroy(&allocated)
	bytes := [16]u8{10, 20, 30, 255, 40, 50, 60, 255, 70, 80, 90, 255, 100, 110, 120, 255}
	{
		shared, err := mln_gl.shared_context_make(&host)
		if !expect_made(t, err) do return
		defer mln_gl.shared_context_destroy(&shared)
		f := mln_gl.shared_context_gl(&shared)
		f.BindTexture(gl.TEXTURE_2D, allocated.texture)
		f.TexSubImage2D(gl.TEXTURE_2D, 0, 0, 0, 2, 2, gl.RGBA, gl.UNSIGNED_BYTE, raw_data(bytes[:]))
		f.Finish()
	}
	device, err := mln_gl.device_from_raw(mln_gl.testing_device_raw(&host))
	if !expect_made(t, err) do return
	defer mln_gl.device_destroy(&device)
	testing.expect(t, mln_gl.device_is_host(&device))
	gpu, gpu_err := mln_gl.gl_gpu_make(&device)
	if !expect_made(t, gpu_err) do return
	defer mln_gl.gl_gpu_destroy(&gpu)
	source := mln_gl.allocated_texture_as_frame(&allocated, nil)
	defer support.arc_release(source)
	desc := sampled_desc({2, 2})
	destination, texture_err := mln_gfx.gpu_create_texture(&gpu.gpu, &desc)
	expect_ok(t, texture_err, "the destination")
	regions := [?]mln_gfx.Texture_Copy{{source = mln_gfx.texture_region_whole({2, 2})}}
	expect_ok(t, mln_gfx.gpu_write_texture_from_gpu(&gpu.gpu, destination, source, regions[:]), "the copy")
	expected := static_upload(t, &gpu.gpu, bytes[:])
	testing.expect(t, slice.equal(texels_of(t, &gpu.gpu, destination, {2, 2}), expected))
}

// The depth and stencil of the default framebuffer that a pass with `depth_stencil` discards,
// keeping what it loads where `keeps_loaded`.
@(test)
gpu__helpers__tests__a_pass_that_keeps_what_it_loads_discards_only_what_it_clears :: proc(t: ^testing.T) {
	testkit.begin(t)
	discarded :: proc(depth_stencil: mln_gfx.Depth_Stencil_Attachment, keeps_loaded: bool) -> mln_gl.TESTING_Discards {
		return mln_gl.testing_discarded_attachments(0, depth_stencil, true, keeps_loaded)
	}
	cleared := mln_gfx.depth_stencil_attachment_cleared({}, .Discard)
	loaded := cleared
	loaded.depth, loaded.stencil = mln_gfx.Load_Op_Load{}, mln_gfx.Load_Op_Load{}
	loads_depth := loaded
	loads_depth.stencil = u32(0)
	testing.expect_value(t, discarded(cleared, true), mln_gl.TESTING_Discards{{gl.DEPTH, gl.STENCIL}, 2})
	testing.expect_value(t, discarded(loaded, true), mln_gl.TESTING_Discards{})
	testing.expect_value(t, discarded(loads_depth, true), mln_gl.TESTING_Discards{{gl.STENCIL, 0}, 1})
	testing.expect_value(t, discarded(loaded, false), mln_gl.TESTING_Discards{{gl.DEPTH, gl.STENCIL}, 2})
}

@(test)
gpu__video_tests__allocation_failure_does_not_rule_out_future_imports :: proc(t: ^testing.T) {
	testkit.begin(t)
	err := mln_gl.testing_texture_error({gl.INVALID_OPERATION, gl.OUT_OF_MEMORY, gl.INVALID_VALUE})
	_, exhausted := err.(mln_gfx.Gpu_Error_Out_Of_Memory)
	testing.expect(t, exhausted)
	err = mln_gl.testing_texture_error({gl.INVALID_OPERATION})
	_, unsupported := err.(mln_gfx.Gpu_Error_Unsupported)
	testing.expect(t, unsupported)
}

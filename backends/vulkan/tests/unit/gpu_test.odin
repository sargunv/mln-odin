#+test
#+private file
// The conformance checks, foreign ids, every program, custom layers and imported
// textures: the Vulkan backend's tests that name `mln_builtins`, whose own tests depend
// on this backend. The others are beside the backend.
package mln_backends_vulkan_tests_unit

@(require) import "core:mem" // feature: gpu-conformance
@(require) import "core:slice" // feature: gpu-conformance
import "core:strings"
@(require) import "core:sync"
import "core:testing"

import mln_vulkan "mln:backends/vulkan"
import mln_builtins "mln:builtins"
@(require) import mln_engine "mln:engine" // feature: gpu-conformance
import mln_gfx "mln:gfx"
import "mln:support/testkit"
@(require) import vk "vendor:vulkan" // feature: gpu-conformance

set_up: sync.Once

// The machine's first Vulkan device, watched by the validation layer where it is
// installed. False ends the test, which passes only where there is no Vulkan. Free the
// device with `finish_device`.
@(private = "package", require_results)
vulkan_device :: proc(t: ^testing.T, loc := #caller_location) -> (device: mln_vulkan.Device, ok: bool) {
	sync.once_do(&set_up, proc() {
		mln_gfx.set_directory(nil)
		mln_vulkan.testing_collect_validation_messages()
		testkit.vulkan_environment(mln_vulkan.testing_make_instance)
	})
	err: mln_gfx.Error
	device, err = mln_vulkan.device_make(nil)
	if err != nil {
		return {}, testkit.require_vulkan(t, err.kind == .Unsupported, err.message, loc)
	}
	return device, true
}

// Destroys `device` and fails the test when the validation layer has said anything since
// the process started.
@(private = "package")
finish_device :: proc(t: ^testing.T, device: ^mln_vulkan.Device, loc := #caller_location) {
	testing.expect_value(t, mln_vulkan.device_lost(device), nil, loc)
	mln_vulkan.device_destroy(device)
	for message in mln_vulkan.testing_validation_messages() {
		testing.expect(t, false, message, loc = loc)
	}
}

// Fails the test, saying `what`, when `err` isn't nil.
@(private = "package")
expect_ok :: proc(t: ^testing.T, err: mln_gfx.Gpu_Error, what: string, loc := #caller_location) -> bool {
	if err == nil do return true
	b := strings.builder_make(context.temp_allocator)
	mln_gfx.gpu_error_debug_format(&b, err)
	return testing.expectf(t, false, "%s: %s", what, strings.to_string(b), loc = loc)
}

// Every program compiles for the `Gpu`, which maps each binding to an id, with every
// property per vertex and every property as a uniform, in both projections.
@(test)
tests__gpu_test__every_program_compiles_for_gpu :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, ok := vulkan_device(t)
	if !ok do return
	defer finish_device(t, &device)
	gpu, err := mln_vulkan.vulkan_gpu_make(&device)
	if !expect_ok(t, err, "the Gpu") do return
	defer mln_vulkan.vulkan_gpu_destroy(&gpu)
	compiled := 0
	programs := mln_builtins.every_program()
	for program in mln_builtins.every_program_next(&programs) {
		if len(program.sources.spirv) == 0 {
			continue
		}
		for variant in mln_builtins.projection_variants(program) {
			for uniforms in ([2][]mln_gfx.Property{{}, program.properties}) {
				key := mln_gfx.program_variant_key(program, uniforms, variant)
				_, shader_err := mln_gfx.gpu_create_shader(&gpu.gpu, &key)
				expect_ok(t, shader_err, program.name)
				compiled += 1
			}
		}
	}
	testing.expect(t, compiled > 0)
}

when mln_builtins.FEATURE_GPU_CONFORMANCE {
	// The failures of the checks on backends of `device`, each on one of its own. In
	// temp memory.
	conformance_failures :: proc(device: ^mln_vulkan.Device) -> []string {
		own := [?]mln_builtins.Checks_Result {
			{"wall_quads", mln_builtins.wall_quads},
			{"copied_targets", mln_builtins.copied_targets},
		}
		failures := mln_builtins.assert_checks_pass(own[:], proc(device: ^mln_vulkan.Device) -> ^mln_gfx.Gpu {
				made, err := mln_vulkan.vulkan_gpu_make(device)
				if err != nil do return nil
				gpu := new_clone(made)
				return &gpu.gpu
			}, device, proc(gpu: ^mln_gfx.Gpu) {
				self := container_of(gpu, mln_vulkan.Vulkan_Gpu, "gpu")
				allocator := self.allocator
				mln_vulkan.vulkan_gpu_destroy(self)
				free(self, allocator)
			}, context.temp_allocator)
		return failures[:]
	}

	// Each check passes on a backend of its own.
	@(test)
	tests__gpu_test__the_backend_passes_the_conformance_checks :: proc(t: ^testing.T) {
		testkit.begin(t)
		device, ok := vulkan_device(t)
		if !ok do return
		defer finish_device(t, &device)
		failures := conformance_failures(&device)
		testing.expectf(t, len(failures) == 0, "%s", strings.join(failures, "\n", context.temp_allocator))
	}

	// The pipelines that a device's backends made are in the disk cache once the device
	// is destroyed, for the next process on the GPU to start from, unless the driver
	// keeps caches per device (MoltenVK).
	@(test)
	tests__gpu_test__a_dropped_device_leaves_its_pipelines_in_the_disk_cache :: proc(t: ^testing.T) {
		testkit.begin(t)
		// The process has one directory of the disk cache.
		if !testkit.in_child_run() {
			run, started := testkit.child_run(t, {#procedure})
			testing.expectf(t, !started || run.exited && run.exit_code == 0, "%s", run.output)
			return
		}
		device, ok := vulkan_device(t)
		if !ok do return
		mln_gfx.set_directory(testkit.temp_dir(t))
		failures := conformance_failures(&device)
		testing.expectf(t, len(failures) == 0, "%s", strings.join(failures, "\n", context.temp_allocator))
		properties, driver := mln_vulkan.testing_device_driver(&device)
		finish_device(t, &device)
		data, stored := mln_vulkan.testing_stored_pipelines(&properties)
		if driver == .MOLTENVK {
			testing.expect(t, !stored)
			return
		}
		if !testing.expect(t, stored && len(data) >= 16, "the pipeline cache's entry") do return
		// `VkPipelineCacheHeaderVersionOne`: its length, its version, the vendor ID and
		// the device ID.
		words := slice.reinterpret([]u32le, transmute([]u8)data[:16])
		testing.expect_value(t, u32(words[1]), u32(vk.PipelineCacheHeaderVersion.ONE))
		testing.expect_value(t, u32(words[2]), properties.vendorID)
		testing.expect_value(t, u32(words[3]), properties.deviceID)
	}

	@(test)
	tests__gpu_test__a_backend_rejects_another_backends_ids :: proc(t: ^testing.T) {
		testkit.begin(t)
		device, ok := vulkan_device(t)
		if !ok do return
		defer finish_device(t, &device)
		first, first_err := mln_vulkan.vulkan_gpu_make(&device)
		if !expect_ok(t, first_err, "the first Gpu") do return
		defer mln_vulkan.vulkan_gpu_destroy(&first)
		second, second_err := mln_vulkan.vulkan_gpu_make(&device)
		if !expect_ok(t, second_err, "the second Gpu") do return
		defer mln_vulkan.vulkan_gpu_destroy(&second)
		expect_ok(t, mln_builtins.foreign_ids(&first.gpu, &second.gpu), "the valid calls")
	}

	@(test)
	tests__gpu_test__custom_layers_get_the_backends_encoder_and_pass :: proc(t: ^testing.T) {
		testkit.begin(t)
		device, ok := vulkan_device(t)
		if !ok do return
		defer finish_device(t, &device)
		gpu, err := mln_vulkan.vulkan_gpu_make(&device)
		if !expect_ok(t, err, "the Gpu") do return
		defer mln_vulkan.vulkan_gpu_destroy(&gpu)
		err = mln_builtins.custom_layers(&gpu.gpu, {
			call = proc(env: rawptr, lent: any) {
				t := (^testing.T)(env)
				_, encoder := lent.(mln_vulkan.Custom_Layer_Encoder)
				testing.expect(t, encoder)
			},
			env = t,
		}, {
			call = proc(env: rawptr, lent: any) {
				t := (^testing.T)(env)
				pass, is_pass := &lent.(mln_vulkan.Custom_Layer_Pass)
				if !testing.expect(t, is_pass, "a Vulkan pass") do return
				testing.expect_value(t, pass.color_format, vk.Format.R8G8B8A8_UNORM)
				testing.expect_value(t, pass.depth_stencil_format, vk.Format.UNDEFINED)
			},
			env = t,
		})
		expect_ok(t, err, "the frames")
	}

	@(test)
	tests__gpu_test__imported_textures_draw_like_the_backends_own :: proc(t: ^testing.T) {
		testkit.begin(t)
		device, ok := vulkan_device(t)
		if !ok do return
		defer finish_device(t, &device)
		gpu, err := mln_vulkan.vulkan_gpu_make(&device)
		if !expect_ok(t, err, "the Gpu") do return
		defer mln_vulkan.vulkan_gpu_destroy(&gpu)
		err = mln_builtins.imported_textures(&gpu.gpu, proc(gpu: ^mln_gfx.Gpu, texture: mln_gfx.Texture_Id) -> (id: mln_gfx.Texture_Id, err: mln_gfx.Gpu_Error) {
			self := container_of(gpu, mln_vulkan.Vulkan_Gpu, "gpu")
			imported, found := mln_vulkan.testing_vulkan_gpu_as_imported(self, texture)
			if !found do return {}, mln_gfx.Gpu_Error_Invalid("no texture of the backend's")
			return mln_vulkan.vulkan_gpu_import_image(self, imported)
		})
		expect_ok(t, err, "the frames")
	}

	// What draws a quad over a target of `TEXEL_SIZE`, whose vertex stage reads the
	// color from the first texel of a texture. Its resources are the `Gpu`'s.
	Vertex_Texel :: struct {
		shader:            mln_gfx.Shader_Id,
		sampler:           mln_gfx.Sampler_Id,
		projection_buffer: mln_gfx.Buffer_Id,
		geometry:          mln_gfx.Geometry_Id,
		pipeline:          mln_gfx.Pipeline_Id,
	}

	TEXEL_SIZE :: mln_gfx.Size{2, 2}

	// A buffer of `usage` that holds `bytes_`.
	buffer_of :: proc(
		gpu: ^mln_gfx.Gpu,
		label: string,
		usage: mln_gfx.Buffer_Usage,
		bytes_: []u8,
	) -> (
		id: mln_gfx.Buffer_Id,
		err: mln_gfx.Gpu_Error,
	) {
		id = mln_gfx.gpu_create_buffer(gpu, &{label = label, size = u64(len(bytes_)), usage = usage}) or_return
		mln_gfx.gpu_write_buffer(gpu, id, 0, bytes_) or_return
		return id, nil
	}

	// A color target of `TEXEL_SIZE` with `usage`.
	texel_target :: proc(
		gpu: ^mln_gfx.Gpu,
		label: string,
		usage: mln_gfx.Texture_Usage,
	) -> (
		id: mln_gfx.Texture_Id,
		err: mln_gfx.Gpu_Error,
	) {
		return mln_gfx.gpu_create_texture(
			gpu,
			&{label = label, size = TEXEL_SIZE, format = .Rgba8_Unorm, usage = usage, sample_count = 1},
		)
	}

	vertex_texel_make :: proc(gpu: ^mln_gfx.Gpu) -> (made: Vertex_Texel, err: mln_gfx.Gpu_Error) {
		program := &mln_builtins.programs_vertex_texel
		made.shader = mln_gfx.gpu_create_shader(gpu, &{program = program}) or_return
		made.sampler = mln_gfx.gpu_create_sampler(gpu, mln_gfx.SAMPLER_STATE_DEFAULT) or_return
		projection: mln_gfx.Projection_UBO
		made.projection_buffer = buffer_of(gpu, "projection", .Storage, mem.ptr_to_bytes(&projection)) or_return
		vertices := [4][4]i16{{-1, -1, 0, 0}, {1, -1, 0, 0}, {-1, 1, 0, 0}, {1, 1, 0, 0}}
		indices := [6]u16{0, 1, 2, 1, 2, 3}
		vertex_buffer := buffer_of(gpu, "vertices", .Vertex, slice.to_bytes(vertices[:])) or_return
		index_buffer := buffer_of(gpu, "indices", .Index, slice.to_bytes(indices[:])) or_return
		attributes := make([dynamic]mln_gfx.Vertex_Attribute, context.temp_allocator)
		append(&attributes, mln_gfx.Vertex_Attribute{location = 0, format = .Short4, offset = 0})
		layouts := [1]mln_gfx.Vertex_Buffer_Layout{{stride = 8, step = .Vertex, attributes = attributes}}
		made.geometry = mln_gfx.gpu_create_geometry(
			gpu,
			&{
				shader = made.shader,
				vertex_buffers = {{layout = &layouts[0], slice = {buffer = vertex_buffer}}},
				index_buffer = index_buffer,
			},
		) or_return
		disabled := mln_gfx.STENCIL_MODE_DISABLED
		made.pipeline = mln_gfx.gpu_create_pipeline(
			gpu,
			&{
				shader = made.shader,
				vertex_buffers = layouts[:],
				targets = {color = .Rgba8_Unorm, sample_count = 1},
				state = {
					primitive = .Triangles,
					cull = mln_gfx.CULL_FACE_MODE_DISABLED,
					blend = mln_gfx.COLOR_MODE_UNBLENDED.blend_function,
					color_mask = mln_gfx.COLOR_MODE_UNBLENDED.mask,
					depth = {compare = .Always},
					stencil = mln_gfx.stencil_state_from_stencil_mode(&disabled),
				},
			},
		) or_return
		return made, nil
	}

	// Bindings that have the vertex stage read `source`.
	vertex_texel_bind :: proc(
		self: ^Vertex_Texel,
		gpu: ^mln_gfx.Gpu,
		source: mln_gfx.Texture_Id,
	) -> (
		id: mln_gfx.Bindings_Id,
		err: mln_gfx.Gpu_Error,
	) {
		slot, _ := mln_gfx.program_texture_slot(&mln_builtins.programs_vertex_texel, "image")
		return mln_gfx.gpu_create_bindings(
			gpu,
			&{
				label = "vertex texel",
				shader = self.shader,
				entries = {
					mln_gfx.Bind_Group_Entry_Texture{slot = slot, texture = source, sampler = self.sampler},
					mln_gfx.Bind_Group_Entry_Buffer {
						id = mln_gfx.PROJECTION_ID,
						buffer = self.projection_buffer,
						size = size_of(mln_gfx.Projection_UBO),
					},
				},
			},
		)
	}

	vertex_texel_draw :: proc(
		self: ^Vertex_Texel,
		gpu: ^mln_gfx.Gpu,
		bindings: mln_gfx.Bindings_Id,
	) -> mln_gfx.Gpu_Error {
		return mln_gfx.gpu_draw(
			gpu,
			&{
				pipeline = self.pipeline,
				bindings = bindings,
				geometry = self.geometry,
				index_count = 6,
				instance_count = 1,
				dynamic_ = {
					depth_range = {0, 1},
					scissor = {width = TEXEL_SIZE.width, height = TEXEL_SIZE.height},
					line_width = 1,
				},
			},
		)
	}

	// Begins a pass that clears `target` to `color`.
	begin_clear :: proc(
		gpu: ^mln_gfx.Gpu,
		label: string,
		target: mln_gfx.Texture_Id,
		color: mln_gfx.Rgba,
	) -> mln_gfx.Gpu_Error {
		return mln_gfx.gpu_begin_pass(
			gpu,
			&{label = label, color = mln_gfx.Color_Attachment{texture = target, load = color}},
		)
	}

	expect_first_texel :: proc(
		t: ^testing.T,
		gpu: ^mln_gfx.Gpu,
		target: mln_gfx.Texture_Id,
		expected: [4]u8,
		loc := #caller_location,
	) {
		region := mln_gfx.texture_region_whole(TEXEL_SIZE)
		texels, err := mln_gfx.read_texels(gpu, target, region, context.temp_allocator)
		if !expect_ok(t, err, "the readback", loc) do return
		testing.expect_value(t, [4]u8{texels[0], texels[1], texels[2], texels[3]}, expected, loc)
	}

	// A vertex stage sees what a pass of the same submission drew into the render target
	// that it reads, and a later pass that draws over the target waits for that read.
	@(test)
	tests__gpu_test__vertex_sampled_render_target_synchronizes_raw_and_war_across_passes :: proc(t: ^testing.T) {
		testkit.begin(t)
		device, ok := vulkan_device(t)
		if !ok do return
		defer finish_device(t, &device)
		backend, made_err := mln_vulkan.vulkan_gpu_make(&device)
		if !expect_ok(t, made_err, "the Gpu") do return
		defer mln_vulkan.vulkan_gpu_destroy(&backend)
		gpu := &backend.gpu
		targets: [2]mln_gfx.Texture_Id
		frames :: proc(gpu: ^mln_gfx.Gpu, targets: ^[2]mln_gfx.Texture_Id) -> mln_gfx.Gpu_Error {
			source := texel_target(gpu, "source", {sampled = true, render_target = true}) or_return
			for &target in targets {
				target = texel_target(gpu, "out", {render_target = true, copy_src = true}) or_return
			}
			reader := vertex_texel_make(gpu) or_return
			bindings := vertex_texel_bind(&reader, gpu, source) or_return
			for color, i in ([2]mln_gfx.Rgba{{1, 0, 0, 1}, {0, 1, 0, 1}}) {
				begin_clear(gpu, "write source", source, color) or_return
				mln_gfx.gpu_end_pass(gpu) or_return
				begin_clear(gpu, "read source in vertex", targets[i], {0, 0, 0, 1}) or_return
				vertex_texel_draw(&reader, gpu, bindings) or_return
				mln_gfx.gpu_end_pass(gpu) or_return
			}
			return nil
		}
		if !expect_ok(t, frames(gpu, &targets), "the passes") do return
		expect_first_texel(t, gpu, targets[0], {255, 0, 0, 255})
		expect_first_texel(t, gpu, targets[1], {0, 255, 0, 255})
	}

	// Bindings of a render target to a program whose fragment stage alone reads it don't
	// stand in for those that its vertex stage reads, which may be made once the pass
	// that draws with them is open.
	@(test)
	tests__gpu_test__vertex_bindings_created_during_pass_after_fragment_bind_synchronize_raw :: proc(t: ^testing.T) {
		testkit.begin(t)
		device, ok := vulkan_device(t)
		if !ok do return
		defer finish_device(t, &device)
		backend, made_err := mln_vulkan.vulkan_gpu_make(&device)
		if !expect_ok(t, made_err, "the Gpu") do return
		defer mln_vulkan.vulkan_gpu_destroy(&backend)
		gpu := &backend.gpu
		target: mln_gfx.Texture_Id
		frames :: proc(gpu: ^mln_gfx.Gpu, target: ^mln_gfx.Texture_Id) -> mln_gfx.Gpu_Error {
			source := texel_target(gpu, "source", {sampled = true, render_target = true}) or_return
			target^ = texel_target(gpu, "out", {render_target = true, copy_src = true}) or_return
			reader := vertex_texel_make(gpu) or_return

			program := &mln_engine.programs_video_frame
			props := mln_engine.Video_Frame_Props_UBO {
				size = {2, 2},
			}
			slot, _ := mln_gfx.program_texture_slot(program, "plane0")
			_ = mln_gfx.gpu_create_bindings(
				gpu,
				&{
					label = "fragment-only bind",
					shader = mln_gfx.gpu_create_shader(gpu, &{program = program}) or_return,
					entries = {
						mln_gfx.Bind_Group_Entry_Texture{slot = slot, texture = source, sampler = reader.sampler},
						mln_gfx.Bind_Group_Entry_Buffer {
							id = program.buffers[0].id,
							buffer = buffer_of(gpu, "video props", .Uniform, mem.ptr_to_bytes(&props)) or_return,
							size = size_of(props),
						},
						mln_gfx.Bind_Group_Entry_Buffer {
							id = mln_gfx.PROJECTION_ID,
							buffer = reader.projection_buffer,
							size = size_of(mln_gfx.Projection_UBO),
						},
					},
				},
			) or_return

			begin_clear(gpu, "write source", source, {1, 0, 0, 1}) or_return
			mln_gfx.gpu_end_pass(gpu) or_return
			begin_clear(gpu, "read source in vertex after a lazy bind", target^, {0, 0, 0, 1}) or_return
			bindings := vertex_texel_bind(&reader, gpu, source) or_return
			vertex_texel_draw(&reader, gpu, bindings) or_return
			return mln_gfx.gpu_end_pass(gpu)
		}
		if !expect_ok(t, frames(gpu, &target), "the passes") do return
		expect_first_texel(t, gpu, target, {255, 0, 0, 255})
	}
}

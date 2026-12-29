#+test
#+private file
// The conformance checks, foreign ids, every program, custom layers and imported
// textures: the Vulkan backend's tests that name `mln_builtins`, whose own tests depend
// on this backend. The others are beside the backend.
package mln_backends_vulkan_tests_unit

@(require) import "core:slice" // feature: gpu-conformance
import "core:strings"
@(require) import "core:sync"
import "core:testing"

import mln_vulkan "mln:backends/vulkan"
import mln_builtins "mln:builtins"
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
		own := [?]mln_builtins.Checks_Result{{"wall_quads", mln_builtins.wall_quads}}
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
}

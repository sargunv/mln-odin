#+build windows
#+test
#+private file
// The conformance checks, foreign ids, every program, custom layers and imported
// textures: the D3D12 backend's tests that name `mln_builtins`, whose own tests depend on
// this backend. The others are beside the backend.
package mln_backends_d3d12_tests_unit

import "core:strings"
import "core:testing"
@(require) import "vendor:directx/dxgi" // feature: gpu-conformance

import mln_d3d12 "mln:backends/d3d12"
import mln_builtins "mln:builtins"
import mln_gfx "mln:gfx"
import "mln:support/testkit"

// The machine's first D3D12 device. Free it with `mln_d3d12.device_destroy`.
test_device :: proc(t: ^testing.T, loc := #caller_location) -> (device: mln_d3d12.Device, ok: bool) {
	err: mln_gfx.Error
	device, err = mln_d3d12.device_make(nil)
	return device, testing.expectf(t, err == nil, "a D3D12 device: %s", err.message, loc = loc)
}

// Fails the test, saying `what`, when `err` isn't nil.
expect_ok :: proc(t: ^testing.T, err: mln_gfx.Gpu_Error, what: string, loc := #caller_location) -> bool {
	if err == nil do return true
	b := strings.builder_make(context.temp_allocator)
	mln_gfx.gpu_error_debug_format(&b, err)
	return testing.expectf(t, false, "%s: %s", what, strings.to_string(b), loc = loc)
}

// Every program compiles for the `Gpu`, which maps each binding to a root parameter, with
// every property per vertex and every property as a uniform, in both projections.
@(test)
tests__gpu_test__every_program_compiles_for_gpu :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, ok := test_device(t)
	if !ok do return
	defer mln_d3d12.device_destroy(&device)
	gpu, err := mln_d3d12.d3d12_gpu_make(&device)
	if !expect_ok(t, err, "the Gpu") do return
	defer mln_d3d12.d3d12_gpu_destroy(&gpu)
	compiled := 0
	programs := mln_builtins.every_program()
	for program in mln_builtins.every_program_next(&programs) {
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
	// Each check passes on a backend of its own.
	@(test)
	tests__gpu_test__the_backend_passes_the_conformance_checks :: proc(t: ^testing.T) {
		testkit.begin(t)
		device, ok := test_device(t)
		if !ok do return
		defer mln_d3d12.device_destroy(&device)
		own := [?]mln_builtins.Checks_Result {
			{"wall_quads", mln_builtins.wall_quads},
			{"copied_targets", mln_builtins.copied_targets},
		}
		failures := mln_builtins.assert_checks_pass(own[:], proc(device: ^mln_d3d12.Device) -> ^mln_gfx.Gpu {
				made, err := mln_d3d12.d3d12_gpu_make(device)
				if err != nil do return nil
				gpu := new_clone(made)
				return &gpu.gpu
			}, &device, proc(gpu: ^mln_gfx.Gpu) {
				self := container_of(gpu, mln_d3d12.D3d12_Gpu, "gpu")
				allocator := self.allocator
				mln_d3d12.d3d12_gpu_destroy(self)
				free(self, allocator)
			}, context.temp_allocator)
		testing.expectf(t, len(failures) == 0, "%s", strings.join(failures[:], "\n", context.temp_allocator))
	}

	@(test)
	tests__gpu_test__a_backend_rejects_another_backends_ids :: proc(t: ^testing.T) {
		testkit.begin(t)
		device, ok := test_device(t)
		if !ok do return
		defer mln_d3d12.device_destroy(&device)
		first, first_err := mln_d3d12.d3d12_gpu_make(&device)
		if !expect_ok(t, first_err, "the first Gpu") do return
		defer mln_d3d12.d3d12_gpu_destroy(&first)
		second, second_err := mln_d3d12.d3d12_gpu_make(&device)
		if !expect_ok(t, second_err, "the second Gpu") do return
		defer mln_d3d12.d3d12_gpu_destroy(&second)
		expect_ok(t, mln_builtins.foreign_ids(&first.gpu, &second.gpu), "the valid calls")
	}

	@(test)
	tests__gpu_test__custom_layers_get_the_backends_encoder_and_pass :: proc(t: ^testing.T) {
		testkit.begin(t)
		device, ok := test_device(t)
		if !ok do return
		defer mln_d3d12.device_destroy(&device)
		gpu, err := mln_d3d12.d3d12_gpu_make(&device)
		if !expect_ok(t, err, "the Gpu") do return
		defer mln_d3d12.d3d12_gpu_destroy(&gpu)
		err = mln_builtins.custom_layers(&gpu.gpu, {
			call = proc(env: rawptr, lent: any) {
				t := (^testing.T)(env)
				_, encoder := lent.(mln_d3d12.Custom_Layer_Encoder)
				testing.expect(t, encoder)
			},
			env = t,
		}, {
			call = proc(env: rawptr, lent: any) {
				t := (^testing.T)(env)
				pass, is_pass := &lent.(mln_d3d12.Custom_Layer_Pass)
				if !testing.expect(t, is_pass, "a D3D12 pass") do return
				testing.expect_value(t, pass.color_format, dxgi.FORMAT.R8G8B8A8_UNORM)
				testing.expect_value(t, pass.depth_stencil_format, dxgi.FORMAT.UNKNOWN)
			},
			env = t,
		})
		expect_ok(t, err, "the frames")
	}

	@(test)
	tests__gpu_test__imported_textures_draw_like_the_backends_own :: proc(t: ^testing.T) {
		testkit.begin(t)
		device, ok := test_device(t)
		if !ok do return
		defer mln_d3d12.device_destroy(&device)
		gpu, err := mln_d3d12.d3d12_gpu_make(&device)
		if !expect_ok(t, err, "the Gpu") do return
		defer mln_d3d12.d3d12_gpu_destroy(&gpu)
		err = mln_builtins.imported_textures(&gpu.gpu, proc(gpu: ^mln_gfx.Gpu, texture: mln_gfx.Texture_Id) -> (id: mln_gfx.Texture_Id, err: mln_gfx.Gpu_Error) {
			self := container_of(gpu, mln_d3d12.D3d12_Gpu, "gpu")
			resource, state, found := mln_d3d12.d3d12_gpu_native_texture(self, texture)
			if !found do return {}, mln_gfx.Gpu_Error_Unknown_Id("texture")
			return mln_d3d12.d3d12_gpu_import_texture(self, resource, state)
		})
		expect_ok(t, err, "the frames")
	}
}

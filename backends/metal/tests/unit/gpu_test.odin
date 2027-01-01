#+build darwin
#+test
#+private file
// Package mln_backends_metal_tests_unit has the Metal backend's tests that name
// `mln_builtins`, whose own tests depend on this backend: the conformance
// checks, the shader tables, declarations and compiled MSL of every program,
// foreign ids, custom layers and imported textures. The others are beside the
// backend.
package mln_backends_metal_tests_unit

import "core:fmt"
import "core:strings"
import "core:testing"

import mln_mtl "mln:backends/metal"
import mln_builtins "mln:builtins"
import mln_gfx "mln:gfx"
@(require) import "mln:support" // feature: gpu-conformance
import "mln:support/testkit"

// The system's Metal device. False ends the test, which passes only where the
// machine has none. Free the device with `mln_mtl.device_destroy`.
@(require_results)
metal_device :: proc(t: ^testing.T, loc := #caller_location) -> (device: mln_mtl.Device, ok: bool) {
	err: mln_gfx.Error
	device, err = mln_mtl.device_make(nil)
	if !testkit.require_metal(t, err == nil || err.message != "No Metal device", loc = loc) do return {}, false
	if err != nil {
		testing.expectf(t, false, "Metal device: %s", err.message, loc = loc)
		return {}, false
	}
	return device, true
}

// Fails the test, saying `what`, when `err` isn't nil.
expect_ok :: proc(t: ^testing.T, err: mln_gfx.Gpu_Error, what: string, loc := #caller_location) {
	if err == nil do return
	b := strings.builder_make(context.temp_allocator)
	mln_gfx.gpu_error_debug_format(&b, err)
	testing.expectf(t, false, "%s: %s", what, strings.to_string(b), loc = loc)
}

// What a failure prints of a key without named defines, which no key here has.
// In temp memory.
shader_key_text :: proc(key: ^mln_gfx.Shader_Key) -> string {
	return fmt.tprintf(
		"ShaderKey {{ program: %s, projection: %s, uniforms: PropertySet(%d), defines: %d, named: None }}",
		key.program.name,
		mln_gfx.projection_variant_debug_names[key.projection],
		u16(key.uniforms),
		key.defines,
	)
}

// Compares by field, as `==` of two structs may compare their padding.
slot_equal :: proc(a, b: mln_mtl.TESTING_Slot) -> bool {
	return a.index == b.index && a.vertex == b.vertex && a.fragment == b.fragment
}

// The slot that `table` binds `resource` to.
binding_slot :: proc(table: ^$T, resource: mln_mtl.TESTING_Resource) -> (slot: mln_mtl.TESTING_Slot, ok: bool) {
	for binding in table.bindings {
		if binding.resource == resource {
			return binding.slot, true
		}
	}
	return {}, false
}

// Whether `table` binds `resource` to `slot`.
binds :: proc(table: ^$T, resource: mln_mtl.TESTING_Resource, slot: mln_mtl.TESTING_Slot) -> bool {
	for binding in table.bindings {
		if binding.resource == resource && slot_equal(binding.slot, slot) {
			return true
		}
	}
	return false
}

@(test)
gpu__tests__shader_tables_fit_before_vertex_buffers_for_every_program :: proc(t: ^testing.T) {
	testkit.begin(t)
	programs := mln_builtins.every_program()
	for program in mln_builtins.every_program_next(&programs) {
		if program.sources.msl == nil {
			continue
		}
		first, has_first := mln_mtl.testing_first_vertex_buffer(program)
		for projection in mln_builtins.projection_variants(program) {
			for uniforms in ([2][]mln_gfx.Property{{}, program.properties}) {
				key := mln_gfx.program_variant_key(program, uniforms, projection)
				table := mln_mtl.testing_shader_table(&key, true, context.temp_allocator)
				storage_vertex := false
				storage_fragment := false
				buffers := mln_gfx.shader_key_buffers(&key)
				for buffer in mln_gfx.shader_key_buffers_next(&buffers) {
					if _, storage := buffer.kind.(mln_gfx.Buffer_Kind_Storage); storage {
						storage_vertex |= mln_gfx.stages_vertex(buffer.stages)
						storage_fragment |= mln_gfx.stages_fragment(buffer.stages)
					}
					if has_first && mln_gfx.stages_vertex(buffer.stages) {
						testing.expectf(
							t,
							mln_gfx.buffer_binding_index(buffer.id) < first,
							"%s: buffer %s collides with first vertex buffer %d",
							program.name,
							buffer.name,
							first,
						)
					}
				}
				global, has_global := binding_slot(&table, mln_mtl.TESTING_Resource_Global_Index{})
				expects_global := storage_vertex || storage_fragment
				expected_global: mln_mtl.TESTING_Slot
				if expects_global {
					expected_global = {
						index    = mln_gfx.buffer_binding_index(mln_gfx.GLOBAL_INDEX_ID),
						vertex   = storage_vertex,
						fragment = storage_fragment,
					}
				}
				testing.expectf(
					t,
					has_global == expects_global && slot_equal(global, expected_global),
					"%s: expected %v %v, got %v %v",
					shader_key_text(&key),
					expects_global,
					expected_global,
					has_global,
					global,
				)
				textures := mln_gfx.shader_key_textures(&key)
				for slot, texture in mln_gfx.shader_key_textures_next(&textures) {
					_, has_tex := binding_slot(&table, mln_mtl.TESTING_Resource_Texture(slot))
					_, has_sampler := binding_slot(&table, mln_mtl.TESTING_Resource_Sampler(slot))
					testing.expectf(t, has_tex, "%s missing texture %d", shader_key_text(&key), slot)
					testing.expectf(
						t,
						has_sampler == mln_gfx.program_texture_sampled(texture),
						"%s sampler mismatch for %d",
						shader_key_text(&key),
						slot,
					)
				}
			}
		}
	}
}

@(test)
gpu__tests__shader_table_respects_variants_and_texel_reads :: proc(t: ^testing.T) {
	testkit.begin(t)
	circle := &mln_builtins.programs_circle
	mercator_key := mln_gfx.program_variant_key(circle, {}, .Mercator)
	mercator := mln_mtl.testing_shader_table(&mercator_key, true, context.temp_allocator)
	ground_slot, has_ground := mln_gfx.program_texture_slot(circle, "ground_depth")
	if !testing.expect(t, has_ground, "the program has no texture ground_depth") do return
	_, reads_ground := binding_slot(&mercator, mln_mtl.TESTING_Resource_Texture(ground_slot))
	testing.expect(t, !reads_ground)
	global_index := mln_gfx.buffer_binding_index(mln_gfx.GLOBAL_INDEX_ID)
	testing.expect(
		t,
		binds(
			&mercator,
			mln_mtl.TESTING_Resource_Global_Index{},
			{index = global_index, vertex = true, fragment = false},
		),
	)

	terrain_key := mln_gfx.program_variant_key(circle, {}, .Terrain)
	terrain := mln_mtl.testing_shader_table(&terrain_key, true, context.temp_allocator)
	testing.expect(
		t,
		binds(
			&terrain,
			mln_mtl.TESTING_Resource_Texture(ground_slot),
			{index = int(ground_slot), vertex = true, fragment = false},
		),
	)
	_, samples_ground := binding_slot(&terrain, mln_mtl.TESTING_Resource_Sampler(ground_slot))
	testing.expect(t, !samples_ground)

	pulled := &mln_builtins.programs_fill_extrusion_pulled
	paint_id, has_paint := mln_gfx.program_buffer_id(pulled, "featureRows")
	if !testing.expect(t, has_paint, "the program has no buffer featureRows") do return
	per_vertex_key := mln_gfx.program_variant_key(pulled, {}, .Mercator)
	per_vertex := mln_mtl.testing_shader_table(&per_vertex_key, true, context.temp_allocator)
	_, reads_paint := binding_slot(&per_vertex, mln_mtl.TESTING_Resource_Buffer(paint_id))
	testing.expect(t, reads_paint)

	all_uniform_key := mln_gfx.program_variant_key(pulled, pulled.properties, .Mercator)
	all_uniform := mln_mtl.testing_shader_table(&all_uniform_key, true, context.temp_allocator)
	_, reads_paint = binding_slot(&all_uniform, mln_mtl.TESTING_Resource_Buffer(paint_id))
	testing.expect(t, !reads_paint)
}

// The comparison that the shader tables' tests rely on tells every field.
@(test)
port__gpu__slots_compare_by_field :: proc(t: ^testing.T) {
	testkit.begin(t)
	slot := mln_mtl.TESTING_Slot {
		index    = 1,
		vertex   = true,
		fragment = false,
	}
	testing.expect(t, slot_equal(slot, slot))
	testing.expect(t, !slot_equal(slot, {index = 2, vertex = true, fragment = false}))
	testing.expect(t, !slot_equal(slot, {index = 1, vertex = false, fragment = false}))
	testing.expect(t, !slot_equal(slot, {index = 1, vertex = true, fragment = true}))
}

when mln_builtins.FEATURE_GPU_CONFORMANCE {
	// Each check passes on a backend of its own. Metal doesn't run
	// `wall_quads`: its devices never rasterize on the CPU
	// (`mln_gfx.Caps.cpu_rasterizer`), so the program of wall quads has no MSL.
	@(test)
	gpu__tests__the_backend_passes_the_conformance_checks :: proc(t: ^testing.T) {
		testkit.begin(t)
		device, ok := metal_device(t)
		if !ok do return
		defer mln_mtl.device_destroy(&device)
		own := [?]mln_builtins.Checks_Result{{"copied_targets", mln_builtins.copied_targets}}
		failures := mln_builtins.assert_checks_pass(own[:], proc(device: ^mln_mtl.Device) -> ^mln_gfx.Gpu {
				gpu := new(mln_mtl.Metal_Gpu)
				gpu^ = mln_mtl.metal_gpu_make(device)
				return &gpu.gpu
			}, &device, proc(gpu: ^mln_gfx.Gpu) {
				self := container_of(gpu, mln_mtl.Metal_Gpu, "gpu")
				allocator := self.allocator
				mln_mtl.metal_gpu_destroy(self)
				free(self, allocator)
			}, context.temp_allocator)
		testing.expectf(t, len(failures) == 0, "%s", strings.join(failures[:], "\n", context.temp_allocator))
	}

	@(test)
	gpu__tests__a_backend_rejects_another_backends_ids :: proc(t: ^testing.T) {
		testkit.begin(t)
		device, ok := metal_device(t)
		if !ok do return
		defer mln_mtl.device_destroy(&device)
		first := mln_mtl.metal_gpu_make(&device)
		defer mln_mtl.metal_gpu_destroy(&first)
		second := mln_mtl.metal_gpu_make(&device)
		defer mln_mtl.metal_gpu_destroy(&second)
		expect_ok(t, mln_builtins.foreign_ids(&first.gpu, &second.gpu), "the valid calls")
	}

	@(test)
	gpu__tests__custom_layers_get_the_backends_encoder_and_pass :: proc(t: ^testing.T) {
		testkit.begin(t)
		device, ok := metal_device(t)
		if !ok do return
		defer mln_mtl.device_destroy(&device)
		gpu := mln_mtl.metal_gpu_make(&device)
		defer mln_mtl.metal_gpu_destroy(&gpu)
		err := mln_builtins.custom_layers(&gpu.gpu, {
			call = proc(env: rawptr, lent: any) {
				t := (^testing.T)(env)
				_, encoder := lent.(mln_mtl.Custom_Layer_Encoder)
				testing.expect(t, encoder)
			},
			env = t,
		}, {
			call = proc(env: rawptr, lent: any) {
				t := (^testing.T)(env)
				pass, is_pass := &lent.(mln_mtl.Custom_Layer_Pass)
				if !testing.expect(t, is_pass, "a Metal pass") do return
				testing.expect_value(t, pass.formats.color, .RGBA8Unorm)
				testing.expect_value(t, pass.formats.depth, nil)
			},
			env = t,
		})
		expect_ok(t, err, "the frames")
	}

	@(test)
	gpu__tests__imported_textures_draw_like_the_backends_own :: proc(t: ^testing.T) {
		testkit.begin(t)
		device, ok := metal_device(t)
		if !ok do return
		defer mln_mtl.device_destroy(&device)
		gpu := mln_mtl.metal_gpu_make(&device)
		defer mln_mtl.metal_gpu_destroy(&gpu)
		err := mln_builtins.imported_textures(
		&gpu.gpu,
		proc(gpu: ^mln_gfx.Gpu, texture: mln_gfx.Texture_Id) -> (id: mln_gfx.Texture_Id, err: mln_gfx.Gpu_Error) {
			self := container_of(gpu, mln_mtl.Metal_Gpu, "gpu")
			entry := mln_mtl.testing_metal_gpu_texture(self, texture) or_return
			// The import may move the entry.
			native, format := entry.texture->retain(), entry.format
			defer native->release()
			return mln_mtl.metal_gpu_import_texture(self, native, format)
		},
		)
		expect_ok(t, err, "the frames")
	}
}

#+test
package mln_backends_vulkan

import "core:testing"
import mln_gfx "mln:gfx"
import "mln:support/testkit"
import vk "vendor:vulkan"

@(test)
port__every_descriptor_set_has_a_layout_and_together_a_pipeline_layout :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_device := test_device(t)
	if !has_device do return
	defer finish_device(t, &device)
	vulkan := device_vulkan(&device)
	limits := device.shared.properties.limits
	for vertex_buffers in ([2]bool{false, true}) {
		if vertex_buffers && int(limits.maxPerStageDescriptorStorageBuffers) < VERTEX_STAGE_STORAGE_BUFFERS {
			continue
		}
		layouts: [len(mln_gfx.Descriptor_Set_Type)]vk.DescriptorSetLayout
		defer for layout in layouts {
			vulkan.DestroyDescriptorSetLayout(vulkan.handle, layout, nil)
		}
		for type in mln_gfx.Descriptor_Set_Type {
			problem: Maybe(string)
			layouts[int(type)], problem = descriptor_set_layout_create(&device, type, vertex_buffers)
			testing.expect_value(t, problem, nil)
		}
		pipeline_layout, problem := pipeline_layout_create(&device, layouts[:], 128, "a test's")
		testing.expect_value(t, problem, nil)
		vulkan.DestroyPipelineLayout(vulkan.handle, pipeline_layout, nil)
	}
}

@(test)
port__a_pool_that_runs_out_makes_a_larger_one_and_reuses_what_it_gets_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_device := test_device(t)
	if !has_device do return
	defer finish_device(t, &device)
	vulkan := device_vulkan(&device)
	layout, problem := descriptor_set_layout_create(&device, .Global, false)
	if !testing.expect_value(t, problem, nil) do return
	defer vulkan.DestroyDescriptorSetLayout(vulkan.handle, layout, nil)
	shape := buffer_shape(.Global, false)
	storage, uniforms: u32
	for binding in 0 ..< mln_gfx.buffer_set_shape_len(shape) {
		if mln_gfx.buffer_set_shape_is_storage(shape, binding) {
			storage += 1
		} else {
			uniforms += 1
		}
	}
	pools := descriptor_pool_growable_make(2, storage, uniforms, 0)
	defer descriptor_pool_growable_destroy(&pools, vulkan)
	// Pools of 2, 3 and 4 sets.
	want := [?]int{0, 0, 1, 1, 1, 2}
	sets: [len(want)]vk.DescriptorSet
	for pool, i in want {
		index: int
		ok: bool
		sets[i], index, ok = descriptor_pool_growable_allocate(&pools, vulkan, layout)
		testing.expect(t, ok)
		testing.expect_value(t, index, pool)
		for set in sets[:i] {
			testing.expect(t, set != sets[i])
		}
	}
	descriptor_pool_growable_give_back(&pools, 0, sets[1])
	// The current pool has room, so it goes first.
	for _ in 0 ..< 3 {
		_, index, ok := descriptor_pool_growable_allocate(&pools, vulkan, layout)
		testing.expect(t, ok)
		testing.expect_value(t, index, 2)
	}
	set, index, ok := descriptor_pool_growable_allocate(&pools, vulkan, layout)
	testing.expect(t, ok)
	testing.expect_value(t, index, 0)
	testing.expect_value(t, set, sets[1])
	testing.expect_value(t, len(pools.pools), 3)
}

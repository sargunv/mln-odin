#+test
package mln_backends_vulkan

import "core:os"
import "core:slice"
import "core:sync"
import "core:testing"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"
import vk "vendor:vulkan"

// Each test uses UUIDs of its own: the caches in memory are the process's.
@(private = "file")
test_properties :: proc(uuid: u8) -> (properties: vk.PhysicalDeviceProperties) {
	properties.vendorID = 0x1234
	properties.deviceID = 0x5678
	properties.driverVersion = 42
	slice.fill(properties.pipelineCacheUUID[:], uuid)
	return
}

@(private = "file")
expect_seed :: proc(
	t: ^testing.T,
	properties: ^vk.PhysicalDeviceProperties,
	disk: ^mln_gfx.Disk_Cache,
	want: string,
	loc := #caller_location,
) {
	seed := pipeline_cache_seed_from(properties, disk, context.temp_allocator)
	testing.expect_value(t, string(seed), want, loc)
}

@(private = "file")
save_to :: proc(properties: ^vk.PhysicalDeviceProperties, data: string, disk: ^mln_gfx.Disk_Cache) {
	pipeline_cache_save_to(properties, transmute([]u8)data, disk)
}

// The disk cache's data for the GPU of `properties`. Temp-allocated.
@(private = "file")
stored :: proc(properties: ^vk.PhysicalDeviceProperties) -> (data: string, ok: bool) {
	key := pipeline_cache_key(properties)
	disk := mln_gfx.disk_cache_open("vulkan", context.temp_allocator) or_return
	bytes := mln_gfx.disk_cache_load(&disk, pipeline_cache_entry_name(key), key[:], context.temp_allocator) or_return
	return string(bytes), true
}

@(private = "file")
entry_path :: proc(directory: string, properties: ^vk.PhysicalDeviceProperties) -> string {
	name := pipeline_cache_entry_name(pipeline_cache_key(properties))
	return support.path_join(directory, name, context.temp_allocator)
}

// Forgets the data in memory, as a new process has none.
@(private = "file")
forget :: proc(properties: ^vk.PhysicalDeviceProperties) {
	sync.mutex_guard(&saved_pipelines.mutex)
	_, saved := delete_key(&saved_pipelines.gpus, pipeline_cache_key(properties))
	delete(saved.data, support.process_allocator())
	delete(saved.persisted_in, support.process_allocator())
}

@(test)
pipeline_cache__tests__saved_data_seeds_the_next_process :: proc(t: ^testing.T) {
	testkit.begin(t)
	disk := mln_gfx.disk_cache_at(testkit.temp_dir(t))
	gpu := test_properties(1)
	expect_seed(t, &gpu, &disk, "")
	save_to(&gpu, "pipelines", &disk)
	expect_seed(t, &gpu, &disk, "pipelines")

	forget(&gpu)
	expect_seed(t, &gpu, &disk, "pipelines")
	forget(&gpu)
}

@(test)
pipeline_cache__tests__data_of_another_gpu_or_driver_is_not_a_seed :: proc(t: ^testing.T) {
	testkit.begin(t)
	disk := mln_gfx.disk_cache_at(testkit.temp_dir(t))
	gpu := test_properties(2)
	save_to(&gpu, "pipelines", &disk)
	other_uuid := test_properties(3)
	other_driver, other_device := gpu, gpu
	other_driver.driverVersion = 43
	other_device.deviceID = 0x5679
	for &other in ([]vk.PhysicalDeviceProperties{other_uuid, other_driver, other_device}) {
		expect_seed(t, &other, &disk, "")
	}
	forget(&gpu)
}

@(test)
pipeline_cache__tests__an_entry_of_another_key_under_the_same_name_is_not_a_seed :: proc(t: ^testing.T) {
	testkit.begin(t)
	disk := mln_gfx.disk_cache_at(testkit.temp_dir(t))
	gpu := test_properties(4)
	name := pipeline_cache_entry_name(pipeline_cache_key(&gpu))
	another_key, pipelines := "another key", "pipelines"
	testing.expect(t, mln_gfx.disk_cache_store(&disk, name, transmute([]u8)another_key, transmute([]u8)pipelines))
	expect_seed(t, &gpu, &disk, "")
}

@(test)
pipeline_cache__tests__data_of_the_saved_length_is_not_written_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	directory := testkit.temp_dir(t)
	disk := mln_gfx.disk_cache_at(directory)
	gpu := test_properties(5)
	save_to(&gpu, "pipelines", &disk)
	path := entry_path(directory, &gpu)
	testing.expect_value(t, os.remove(path), nil)
	save_to(&gpu, "pipelines", &disk)
	save_to(&gpu, "linespipe", &disk)
	testing.expect(t, !os.exists(path))
	save_to(&gpu, "more pipelines", &disk)
	testing.expect(t, os.exists(path))
	forget(&gpu)
}

@(test)
pipeline_cache__tests__without_a_disk_cache_data_stays_in_memory :: proc(t: ^testing.T) {
	testkit.begin(t)
	gpu := test_properties(6)
	save_to(&gpu, "pipelines", nil)
	expect_seed(t, &gpu, nil, "pipelines")
	forget(&gpu)
}

@(test)
pipeline_cache__tests__data_saved_while_the_disk_cache_was_off_is_written_once_it_is_on :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Turns the disk cache off, as the rest of the tests want it.
	setup()
	gpu := test_properties(7)
	pipelines := "pipelines"
	pipeline_cache_save(&gpu, transmute([]u8)pipelines)
	mln_gfx.set_directory(testkit.temp_dir(t))
	defer mln_gfx.set_directory(nil)
	pipeline_cache_save(&gpu, transmute([]u8)pipelines)
	data, ok := stored(&gpu)
	testing.expect(t, ok)
	testing.expect_value(t, data, "pipelines")
	forget(&gpu)
}

@(test)
pipeline_cache__tests__data_is_written_to_each_directory_the_disk_cache_moves_to :: proc(t: ^testing.T) {
	testkit.begin(t)
	directories := [2]string{testkit.temp_dir(t), testkit.temp_dir(t)}
	gpu := test_properties(8)
	for directory in directories {
		disk := mln_gfx.disk_cache_at(directory)
		save_to(&gpu, "pipelines", &disk)
	}
	for directory in directories {
		testing.expect(t, os.exists(entry_path(directory, &gpu)), directory)
	}
	forget(&gpu)
}

@(test)
pipeline_cache__tests__a_failed_write_is_retried_by_the_next_save :: proc(t: ^testing.T) {
	testkit.begin(t)
	gpu := test_properties(9)
	// A disk cache whose directory is a file, which can't be made.
	blocked := support.path_join(testkit.temp_dir(t), "blocked", context.temp_allocator)
	testing.expect_value(t, os.write_entire_file(blocked, []u8{}), nil)
	disk := mln_gfx.disk_cache_at(blocked)
	save_to(&gpu, "pipelines", &disk)
	testing.expect_value(t, os.remove(blocked), nil)
	save_to(&gpu, "pipelines", &disk)
	testing.expect(t, os.exists(entry_path(blocked, &gpu)))
	forget(&gpu)
}

@(test)
port__a_destroyed_device_saves_the_pipelines_of_a_pending_save :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_device := test_device(t)
	if !has_device do return
	defer finish_device(t, &device)
	vulkan := device_vulkan(&device)
	// A GPU of the test's own, which the driver's data doesn't name: it may take the
	// seed or not, but it never fails.
	gpu := device.shared.properties
	gpu.driverVersion = 0xfeed
	defer forget(&gpu)
	saved :: proc(gpu: ^vk.PhysicalDeviceProperties) -> int {
		return len(pipeline_cache_seed_from(gpu, nil, context.temp_allocator))
	}
	for scheduled in ([2]bool{false, true}) {
		cache := device_pipeline_cache_make(.Shared)
		handle, result := device_pipeline_cache_get(&cache, vulkan, &gpu)
		testing.expect_value(t, result, vk.Result.SUCCESS)
		again, _ := device_pipeline_cache_get(&cache, vulkan, &gpu)
		testing.expect_value(t, again, handle)
		device_pipeline_cache_mark_dirty(&cache)
		if scheduled {
			device_pipeline_cache_schedule_save(&cache, vulkan, &gpu)
		}
		forget(&gpu)
		device_pipeline_cache_destroy(&cache, vulkan, &gpu)
		// The data has a header, at least.
		testing.expectf(t, saved(&gpu) > 0, "%v bytes, scheduled: %v", saved(&gpu), scheduled)
	}
	// Nothing new to save.
	cache := device_pipeline_cache_make(.Shared)
	_, result := device_pipeline_cache_get(&cache, vulkan, &gpu)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	forget(&gpu)
	device_pipeline_cache_schedule_save(&cache, vulkan, &gpu)
	device_pipeline_cache_destroy(&cache, vulkan, &gpu)
	testing.expect_value(t, saved(&gpu), 0)
}

@(test)
port__renderers_share_the_devices_pipeline_cache :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_device := test_device(t)
	if !has_device do return
	defer finish_device(t, &device)
	clone := device_clone(&device)
	defer device_destroy(&clone)
	cache, result := device_pipeline_cache(&device)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	testing.expect(t, cache != 0)
	of_clone, clone_result := device_pipeline_cache(&clone)
	testing.expect_value(t, clone_result, vk.Result.SUCCESS)
	testing.expect_value(t, of_clone, cache)
	when ODIN_OS == .Darwin {
		testing.expect_value(t, device.shared.pipeline_cache.persistence, Persistence.Device_Only)
	}
}

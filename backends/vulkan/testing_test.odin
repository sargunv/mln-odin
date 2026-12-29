#+test
package mln_backends_vulkan

import "core:log"
import "core:sync"
import "core:testing"
import mln_gfx "mln:gfx"
import "mln:support/testkit"
import vk "vendor:vulkan"

// What the package's tests share: a device where there is Vulkan, and what the
// validation layer says about how they use it.

@(private = "file")
set_up: sync.Once

// Has the process collect what the validation layer says, find a driver and the
// layer, and keep pipelines off the user's disk. Every test that makes an instance
// calls it first.
setup :: proc() {
	sync.once_do(&set_up, proc() {
		mln_gfx.set_directory(nil)
		testing_collect_validation_messages()
		testkit.vulkan_environment(testing_make_instance)
	})
}

// Whether a test that needs a device goes on: `testkit.require_vulkan` with `err`.
require_vulkan :: proc(t: ^testing.T, err: mln_gfx.Error, loc := #caller_location) -> bool {
	if err == nil {
		return true
	}
	return testkit.require_vulkan(t, err.kind == .Unsupported, err.message, loc)
}

// A device, or not `ok` where a test ends early. Free it with `finish_device`.
test_device :: proc(t: ^testing.T, loc := #caller_location) -> (device: Device, ok: bool) {
	setup()
	err: mln_gfx.Error
	device, err = device_make(nil)
	return device, require_vulkan(t, err, loc)
}

// Destroys `device` and fails the test when the validation layer has said anything
// since the process started.
finish_device :: proc(t: ^testing.T, device: ^Device, loc := #caller_location) {
	testing.expect_value(t, device_lost(device), nil, loc)
	device_destroy(device)
	expect_no_validation_messages(t, loc)
}

expect_no_validation_messages :: proc(t: ^testing.T, loc := #caller_location) {
	for message in testing_validation_messages() {
		testing.expect(t, false, message, loc = loc)
	}
}

// Whether the validation layer watches the test: false, with a line in the log,
// where only MoltenVK is installed.
is_validated :: proc(device: ^Device, loc := #caller_location) -> bool {
	validated := device.shared.debug_utils != nil
	if !validated {
		log.info("not validated: no Vulkan validation layer", location = loc)
	}
	return validated
}

// Submits what `record` records with `data`, and waits for it.
run_commands :: proc(
	t: ^testing.T,
	device: ^Device,
	data: ^$T,
	record: proc(vulkan: ^Vulkan_Device, commands: vk.CommandBuffer, data: ^T),
	loc := #caller_location,
) {
	vulkan := device_vulkan(device)
	pool_info := vk.CommandPoolCreateInfo {
		sType            = .COMMAND_POOL_CREATE_INFO,
		queueFamilyIndex = device_raw(device).queue_family_index,
	}
	pool: vk.CommandPool
	testing.expect_value(t, vulkan.CreateCommandPool(vulkan.handle, &pool_info, nil, &pool), vk.Result.SUCCESS, loc)
	defer vulkan.DestroyCommandPool(vulkan.handle, pool, nil)
	device_set_debug_name(device, .COMMAND_POOL, u64(pool), "test commands")
	info := vk.CommandBufferAllocateInfo {
		sType              = .COMMAND_BUFFER_ALLOCATE_INFO,
		commandPool        = pool,
		level              = .PRIMARY,
		commandBufferCount = 1,
	}
	commands: vk.CommandBuffer
	testing.expect_value(t, vulkan.AllocateCommandBuffers(vulkan.handle, &info, &commands), vk.Result.SUCCESS, loc)
	begin := vk.CommandBufferBeginInfo {
		sType = .COMMAND_BUFFER_BEGIN_INFO,
		flags = {.ONE_TIME_SUBMIT},
	}
	testing.expect_value(t, vulkan.BeginCommandBuffer(commands, &begin), vk.Result.SUCCESS, loc)
	device_begin_debug_label(device, commands, "test", {1, 0, 0, 1})
	record(vulkan, commands, data)
	device_end_debug_label(device, commands)
	testing.expect_value(t, vulkan.EndCommandBuffer(commands), vk.Result.SUCCESS, loc)
	submit := vk.SubmitInfo {
		sType              = .SUBMIT_INFO,
		commandBufferCount = 1,
		pCommandBuffers    = &commands,
	}
	queue, result := device_begin_queue(device)
	if result == .SUCCESS {
		result = device_end_queue(device, vulkan.QueueSubmit(queue, 1, &submit, 0))
	}
	testing.expect_value(t, result, vk.Result.SUCCESS, loc)
	device_wait_idle(device, "a test")
}

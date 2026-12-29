#+test
package mln_backends_vulkan

import "core:log"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"
import vk "vendor:vulkan"

// What the package's tests share: a device where there is Vulkan, and what the
// validation layer says about how they use it.

// Homebrew's MoltenVK, whose manifest its loader doesn't find by itself. Only the
// loader has the validation layer, so the tests point it there.
MOLTENVK_MANIFEST :: "/opt/homebrew/opt/molten-vk/etc/vulkan/icd.d/MoltenVK_icd.json"

// Homebrew's validation layer, whose manifest names a library that the system
// doesn't look for in Homebrew's directory.
@(private = "file")
VALIDATION_MANIFEST :: "/opt/homebrew/share/vulkan/explicit_layer.d/VkLayer_khronos_validation.json"
@(private = "file")
VALIDATION_LIBRARY :: "libVkLayer_khronos_validation.dylib"

@(private = "file")
validation: struct {
	once:       sync.Once,
	subscriber: support.Subscriber,
	mutex:      sync.Mutex,
	messages:   [dynamic]string, // guarded by mutex
}

// Has the process collect what the validation layer says, find a driver and the
// layer, and keep pipelines off the user's disk. Every test that makes an instance
// calls it first.
setup :: proc() {
	sync.once_do(&validation.once, proc() {
		mln_gfx.set_directory(nil)
		if _, set := os.lookup_env("VK_DRIVER_FILES", context.temp_allocator); !set && os.exists(MOLTENVK_MANIFEST) {
			_ = os.set_env("VK_DRIVER_FILES", MOLTENVK_MANIFEST)
		}
		validation.messages.allocator = support.process_allocator()
		validation.subscriber = {
			event = proc(data: rawptr, event: ^support.Event) {
				if event.level < .Warn || event.message != "Vulkan validation message" {
					return
				}
				sync.mutex_guard(&validation.mutex)
				text := strings.builder_make(support.process_allocator())
				support.event_write_line(&text, event^)
				append(&validation.messages, strings.to_string(text))
			},
		}
		support.log_set_global(&validation.subscriber)
		instance_with_homebrews_layer()
	})
}

// Makes the library's instance with a copy of Homebrew's manifest that names the
// layer's library by its path, if there is one. Without, or when that fails, the
// first device makes the instance.
@(private = "file")
instance_with_homebrews_layer :: proc() {
	manifest, read_err := os.read_entire_file(VALIDATION_MANIFEST, context.temp_allocator)
	if _, set := os.lookup_env("VK_LAYER_PATH", context.temp_allocator); set || read_err != nil {
		return
	}
	directory, err := testkit.temp_dir_make(context.temp_allocator)
	if err != nil do return
	defer testkit.temp_dir_destroy(&directory)
	by_path, _ := strings.replace_all(
		string(manifest),
		`"` + VALIDATION_LIBRARY,
		`"/opt/homebrew/lib/` + VALIDATION_LIBRARY,
		context.temp_allocator,
	)
	path := support.path_join(directory.path, "validation.json", context.temp_allocator)
	if os.write_entire_file(path, by_path) != nil do return
	_ = os.set_env("VK_LAYER_PATH", directory.path)
	defer os.unset_env("VK_LAYER_PATH")
	_, _ = library_instance()
}

// Whether a test that needs a device goes on: with `err`, only a machine without
// Vulkan skips, and not when `MLN_RENDER_BACKEND` asks for `vulkan`.
require_vulkan :: proc(t: ^testing.T, err: mln_gfx.Error, loc := #caller_location) -> bool {
	if err == nil {
		return true
	}
	backend := os.get_env("MLN_RENDER_BACKEND", context.temp_allocator)
	if err.kind == .Unsupported && !strings.equal_fold(backend, "vulkan") {
		log.infof("skipped: %s", err.message, location = loc)
	} else {
		testing.expectf(t, false, "Vulkan device: %s", err.message, loc = loc)
	}
	return false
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
	for message in validation_messages() {
		testing.expect(t, false, message, loc = loc)
	}
}

// Temp-allocated.
validation_messages :: proc() -> []string {
	sync.mutex_guard(&validation.mutex)
	messages := make([]string, len(validation.messages), context.temp_allocator)
	copy(messages, validation.messages[:])
	return messages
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

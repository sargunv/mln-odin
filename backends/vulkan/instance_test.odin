#+test
package mln_backends_vulkan

import "core:os"
import "core:strings"
@(require) import win32 "core:sys/windows"
import "core:testing"
import mln_gfx "mln:gfx"
import "mln:support/testkit"
import vk "vendor:vulkan"

@(test)
port__devices_share_an_instance_of_the_surface_extensions_that_the_loader_has :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_device := test_device(t)
	if !has_device do return
	defer finish_device(t, &device)
	instance, err := library_instance()
	testing.expect_value(t, err, nil)
	testing.expect_value(t, device_vulkan_instance(&device).handle, instance.instance.handle)
	testing.expect(t, instance.api_version >= vk.API_VERSION_1_1)
	available, result := enumerate_instance_extensions(instance.entry)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	for surface in SURFACE_EXTENSIONS {
		testing.expect_value(
			t,
			device_has_instance_extension(&device, surface.name),
			has_extension(available, surface.name),
		)
	}
}

// Without a device, nothing else shows whether the layer watches the tests.
@(test)
port__a_misuse_is_logged_when_the_validation_layer_is_on :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.in_child_run() {
		run, ran := testkit.child_run(
			t,
			{"mln_backends_vulkan.port__a_misuse_is_logged_when_the_validation_layer_is_on"},
			{"MLN_VULKAN_VALIDATION=1"},
		)
		if !ran do return
		testing.expectf(t, run.exited && run.exit_code == 0, "%s", run.output)
		return
	}
	device, has_device := test_device(t)
	if !has_device do return
	defer device_destroy(&device)
	if !is_validated(&device) do return
	testing.expect_value(t, len(testing_validation_messages()), 0)
	misuse(&device)
	messages := testing_validation_messages()
	testing.expect_value(t, len(messages), 1)
	for message in messages {
		testing.expectf(t, strings.contains(message, "VkBufferCreateInfo"), "%s", message)
	}
}

@(test)
port__a_misuse_ends_the_process_when_validation_asks_for_abort :: proc(t: ^testing.T) {
	testkit.begin(t)
	ENDED :: "the misuse went unnoticed"
	if !testkit.in_child_run() {
		probe, has_device := test_device(t)
		if !has_device do return
		validated := is_validated(&probe)
		finish_device(t, &probe)
		if !validated do return
		run, ran := testkit.child_run(
			t,
			{"mln_backends_vulkan.port__a_misuse_ends_the_process_when_validation_asks_for_abort"},
			{"MLN_VULKAN_VALIDATION=abort"},
		)
		if !ran do return
		testing.expectf(t, !run.exited || run.exit_code != 0, "%s", run.output)
		testing.expectf(t, strings.contains(run.output, "Vulkan validation error"), "%s", run.output)
		testing.expectf(t, !strings.contains(run.output, ENDED), "%s", run.output)
		return
	}
	device, has_device := test_device(t)
	if !has_device do return
	defer device_destroy(&device)
	misuse(&device)
	testing.expect(t, false, ENDED)
}

// A buffer without a usage, which Vulkan forbids.
@(private = "file")
misuse :: proc(device: ^Device) {
	vulkan := device_vulkan(device)
	info := vk.BufferCreateInfo {
		sType = .BUFFER_CREATE_INFO,
		size  = 16,
	}
	buffer: vk.Buffer
	if vulkan.CreateBuffer(vulkan.handle, &info, nil, &buffer) == .SUCCESS {
		vulkan.DestroyBuffer(vulkan.handle, buffer, nil)
	}
}

@(test)
port__moltenvk_serves_without_a_drivers_manifest :: proc(t: ^testing.T) {
	testkit.begin(t)
	if ODIN_OS != .Darwin do return
	if !testkit.in_child_run() {
		run, ran := testkit.child_run(
			t,
			{"mln_backends_vulkan.port__moltenvk_serves_without_a_drivers_manifest"},
			{"MLN_VULKAN_VALIDATION=off"},
		)
		if !ran do return
		testing.expectf(t, run.exited && run.exit_code == 0, "%s", run.output)
		return
	}
	for variable in ([]string{"VK_DRIVER_FILES", "VK_ICD_FILENAMES"}) {
		os.unset_env(variable)
	}
	device, err := device_make(nil)
	if !require_vulkan(t, err) do return
	defer device_destroy(&device)
	device_wait_idle(&device, "a test")
	testing.expect_value(t, device_lost(&device), nil)
}

// Whether the loader reads its environment variables, which on Windows it doesn't in a
// process that runs as administrator, and Android's never does.
loader_reads_the_environment :: proc() -> bool {
	when ODIN_OS == .Windows {
		token: win32.HANDLE
		if !win32.OpenProcessToken(win32.GetCurrentProcess(), win32.TOKEN_QUERY, &token) do return true
		defer win32.CloseHandle(token)
		elevated: win32.DWORD
		size: win32.DWORD
		read := win32.GetTokenInformation(token, .TokenElevation, &elevated, size_of(elevated), &size)
		return !read || elevated == 0
	} else {
		return ODIN_PLATFORM_SUBTARGET != .Android
	}
}

@(test)
port__a_driver_that_the_host_chose_has_no_replacement :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, loader_reads_the_environment(), "a Vulkan loader that reads the environment") do return
	if !testkit.in_child_run() {
		run, ran := testkit.child_run(
			t,
			{"mln_backends_vulkan.port__a_driver_that_the_host_chose_has_no_replacement"},
			{"VK_DRIVER_FILES=/nonexistent/driver.json"},
		)
		if !ran do return
		testing.expectf(t, run.exited && run.exit_code == 0, "%s", run.output)
		return
	}
	if _, loader_err := entry_load_first(loader_candidates()); loader_err != nil do return
	device, err := device_make(nil)
	defer if err == nil {
		device_destroy(&device)
	}
	if testing.expect(t, err != nil) {
		testing.expect_value(t, err.kind, mln_gfx.Error_Kind.Unsupported)
	}
}

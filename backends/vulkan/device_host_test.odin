#+test
package mln_backends_vulkan

import "core:strings"
import "core:testing"
import mln_gfx "mln:gfx"
import "mln:support/testkit"
import vk "vendor:vulkan"

// The objects of `device` as a host's.
@(private = "file")
host_of :: proc(device: ^Device) -> Host_Device {
	raw := device_raw(device)
	return {
		get_instance_proc_addr = raw.get_instance_proc_addr,
		get_device_proc_addr = raw.get_device_proc_addr,
		instance = raw.instance,
		physical_device = raw.physical_device,
		device = raw.device,
		queue_family_index = raw.queue_family_index,
		queue = raw.queue,
		enabled_extensions = device_enabled_extensions(device),
		enabled_features = device_enabled_features(device),
	}
}

@(test)
port__a_hosts_device_has_what_the_host_enabled :: proc(t: ^testing.T) {
	testkit.begin(t)
	ours, has_device := test_device(t)
	if !has_device do return
	defer finish_device(t, &ours)
	host := host_of(&ours)
	device, err := device_from_raw(host)
	if !testing.expect_value(t, err, nil) do return
	testing.expect_value(t, device_raw(&device), device_raw(&ours))
	testing.expect_value(t, device.shared.queue_mutex, ours.shared.queue_mutex)
	// Drivers of other systems may list Android's extension without its functions.
	when ODIN_PLATFORM_SUBTARGET != .Android {
		ours.shared.features -= {.Android_Hardware_Buffer}
	}
	testing.expect_value(t, device.shared.features, ours.shared.features)
	testing.expect_value(t, device_enabled_features(&device), device_enabled_features(&ours))
	testing.expect_value(t, device_presents(&device), device_presents(&ours))
	testing.expect_value(t, device_sync_kinds(&device), device_sync_kinds(&ours))
	for surface in SURFACE_EXTENSIONS {
		testing.expect_value(
			t,
			device_presents_through(&device, surface.name),
			device_presents_through(&ours, surface.name),
		)
	}
	testing.expect_value(t, device.shared.pipeline_cache.persistence, ours.shared.pipeline_cache.persistence)
	device_wait_idle(&device, "a test")
	testing.expect_value(t, device_lost(&device), nil)
	// The host's objects outlive it: `ours` goes on.
	device_destroy(&device)
	device_wait_idle(&ours, "a test")

	bare_host := host
	bare_host.get_device_proc_addr = nil
	bare_host.enabled_extensions, bare_host.enabled_features = nil, {}
	bare, bare_err := device_from_raw(bare_host)
	if !testing.expect_value(t, bare_err, nil) do return
	defer device_destroy(&bare)
	testing.expect_value(t, bare.shared.features, Device_Features{})
	testing.expect_value(t, device_export_kinds(&bare), mln_gfx.Export_Kinds{})
}

@(test)
port__a_hosts_wrong_report_is_an_invalid_argument :: proc(t: ^testing.T) {
	testkit.begin(t)
	ours, has_device := test_device(t)
	if !has_device do return
	defer finish_device(t, &ours)
	refused :: proc(t: ^testing.T, host: Host_Device, names: string, loc := #caller_location) {
		device, err := device_from_raw(host)
		if err == nil {
			device_destroy(&device)
		}
		if testing.expect(t, err != nil, loc = loc) {
			testing.expect_value(t, err.kind, mln_gfx.Error_Kind.Invalid_Argument, loc)
			testing.expect(t, strings.contains(err.message, names), err.message, loc = loc)
		}
	}
	host := host_of(&ours)
	host.queue_family_index = 1000
	refused(t, host, "queue family 1000")

	supported: vk.PhysicalDeviceFeatures
	device_vulkan_instance(&ours).GetPhysicalDeviceFeatures(host.physical_device, &supported)
	if !supported.wideLines {
		host = host_of(&ours)
		host.enabled_features.features.wideLines = true
		refused(t, host, "wideLines")
	}
}

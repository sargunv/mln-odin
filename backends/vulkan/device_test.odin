#+test
package mln_backends_vulkan

import "core:slice"
import "core:testing"
import mln_gfx "mln:gfx"
import "mln:support/testkit"
import vk "vendor:vulkan"

@(test)
device__tests__the_library_device_tries_gpus_in_the_order_its_power_preference_asks :: proc(t: ^testing.T) {
	testkit.begin(t)
	Type :: vk.PhysicalDeviceType
	// The device types in the order that the library's device tries them for
	// `preference`.
	tried :: proc(preference: mln_gfx.Power_Preference) -> (types: [4]Type) {
		Ranked :: struct {
			type: Type,
			rank: int,
		}
		ranked: [4]Ranked
		for type, i in ([4]Type{.CPU, .DISCRETE_GPU, .VIRTUAL_GPU, .INTEGRATED_GPU}) {
			ranked[i] = {type, rank(type, preference)}
		}
		slice.stable_sort_by(ranked[:], proc(a, b: Ranked) -> bool {return a.rank < b.rank})
		for r, i in ranked {
			types[i] = r.type
		}
		return
	}
	discrete_first := [4]Type{.DISCRETE_GPU, .INTEGRATED_GPU, .CPU, .VIRTUAL_GPU}
	testing.expect_value(t, tried(.Default), discrete_first)
	testing.expect_value(t, tried(.High_Performance), discrete_first)
	testing.expect_value(t, tried(.Low_Power), [4]Type{.INTEGRATED_GPU, .DISCRETE_GPU, .CPU, .VIRTUAL_GPU})
}

@(test)
port__a_gpu_is_found_by_index_preference_and_id :: proc(t: ^testing.T) {
	testkit.begin(t)
	first, has_device := test_device(t)
	if !has_device do return
	defer finish_device(t, &first)
	gpu := device_raw(&first).physical_device
	same_gpu :: proc(
		t: ^testing.T,
		device: Device,
		err: mln_gfx.Error,
		gpu: vk.PhysicalDevice,
		loc := #caller_location,
	) {
		device := device
		if testing.expect_value(t, err, nil, loc) {
			testing.expect_value(t, device_raw(&device).physical_device, gpu, loc)
			device_destroy(&device)
		}
	}
	instance := device_vulkan_instance(&first)
	gpus, result := enumerate_physical_devices(instance)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	for other, i in gpus {
		by_index, index_err := device_make(i)
		same_gpu(t, by_index, index_err, other)
		ids := vk.PhysicalDeviceIDProperties {
			sType = .PHYSICAL_DEVICE_ID_PROPERTIES,
		}
		properties := vk.PhysicalDeviceProperties2 {
			sType = .PHYSICAL_DEVICE_PROPERTIES_2,
			pNext = &ids,
		}
		instance.GetPhysicalDeviceProperties2(other, &properties)
		by_id, id_err := device_with_adapter_id(Adapter_Uuid(ids.deviceUUID))
		same_gpu(t, by_id, id_err, other)
	}
	preferred, preferred_err := device_with_power_preference(.High_Performance)
	same_gpu(t, preferred, preferred_err, gpu)

	not_found :: proc(t: ^testing.T, device: Device, err: mln_gfx.Error, loc := #caller_location) {
		if testing.expect(t, err != nil, loc = loc) {
			testing.expect_value(t, err.kind, mln_gfx.Error_Kind.Not_Found, loc)
		}
	}
	for index in ([]int{len(gpus), -1}) {
		device, err := device_make(index)
		not_found(t, device, err)
	}
	for id in ([]Adapter_Id{Adapter_Uuid{0 = 0xff}, Adapter_Luid{0 = 0xff}}) {
		device, err := device_with_adapter_id(id)
		not_found(t, device, err)
	}
}

@(test)
device__tests__android_prefers_gles_for_mali_g72_with_or_without_a_core_count :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, prefers_gles_on_android("Mali-G72"))
	testing.expect(t, prefers_gles_on_android("Mali-G72 MP3"))
	testing.expect(t, !prefers_gles_on_android("Mali-G720"))
	testing.expect(t, !prefers_gles_on_android("Mali-G76 MP10"))
	testing.expect(t, !prefers_gles_on_android("Adreno (TM) 619"))
}

@(test)
port__a_device_reports_what_it_enabled :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_device := test_device(t)
	if !has_device do return
	defer finish_device(t, &device)
	extensions := device_enabled_extensions(&device)
	features := device.shared.features
	testing.expect_value(
		t,
		device_presents(&device),
		slice.contains(extensions, vk.KHR_SWAPCHAIN_EXTENSION_NAME) &&
		device_has_instance_extension(&device, vk.KHR_SURFACE_EXTENSION_NAME),
	)
	testing.expect(t, !device_presents_through(&device, "VK_KHR_no_such_surface"))
	sync_kinds := device_sync_kinds(&device)
	for kinds in ([2]mln_gfx.Sync_Kinds{sync_kinds.producer, sync_kinds.consumer}) {
		testing.expect(t, kinds >= {.Cpu_Complete, .Queue_Order})
		testing.expect_value(t, .Vulkan_Timeline_Semaphore in kinds, .Timeline_Semaphores in features)
	}
	testing.expect_value(t, device_enabled_features(&device).timeline_semaphore, .Timeline_Semaphores in features)
	// Every GPU has one of the two.
	formats := device_depth_stencil_formats(&device)
	testing.expect(t, formats != {})
	for format in formats {
		found, ok := depth_stencil_format(depth_vk_format(format))
		testing.expect(t, ok)
		testing.expect_value(t, found, format)
	}
	_, ok := depth_stencil_format(.R8G8B8A8_UNORM)
	testing.expect(t, !ok)
}

@(test)
port__a_lost_device_keeps_its_first_reason :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_device := test_device(t)
	if !has_device do return
	defer {
		device_destroy(&device)
		expect_no_validation_messages(t)
	}
	testing.expect_value(t, device_note_loss(&device, "resting", .TIMEOUT), vk.Result.TIMEOUT)
	testing.expect_value(t, device_lost(&device), nil)
	testing.expect_value(t, device_note_loss(&device, "drawing", .ERROR_DEVICE_LOST), vk.Result.ERROR_DEVICE_LOST)
	_ = device_note_loss(&device, "presenting", .ERROR_DEVICE_LOST)
	clone := device_clone(&device)
	defer device_destroy(&clone)
	testing.expect_value(t, device_lost(&clone), "the Vulkan device was lost while drawing")
}

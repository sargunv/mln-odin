#+test
#+private file
package mln_ffi_runtime_tests_integration

// What a wrap of the host's Vulkan device exports and which syncs it takes.

@(require) import "core:testing" // feature: vulkan
@(require) import mln_vulkan "mln:backends/vulkan" // feature: vulkan
@(require) import mln_engine "mln:engine" // feature: vulkan
@(require) import mln_runtime "mln:ffi/runtime" // feature: vulkan
@(require) import mln_gfx "mln:gfx" // feature: vulkan
@(require) import "mln:support" // feature: vulkan
@(require) import "mln:support/testkit" // feature: vulkan

when mln_runtime.HAS_VULKAN {
	// Fails the test for each of `kinds` that `device` signals or waits for.
	expect_no_sync :: proc(
		t: ^testing.T,
		device: ^mln_vulkan.Device,
		kinds: mln_gfx.Sync_Kinds,
		loc := #caller_location,
	) {
		plan := mln_vulkan.device_sync_kinds(device)
		testing.expect_value(t, plan.producer & kinds, mln_gfx.SYNC_KINDS_NONE, loc = loc)
		testing.expect_value(t, plan.consumer & kinds, mln_gfx.SYNC_KINDS_NONE, loc = loc)
	}

	expect_same_sync :: proc(t: ^testing.T, a, b: ^mln_vulkan.Device, loc := #caller_location) {
		left, right := mln_vulkan.device_sync_kinds(a), mln_vulkan.device_sync_kinds(b)
		testing.expect_value(t, left.producer, right.producer, loc = loc)
		testing.expect_value(t, left.consumer, right.consumer, loc = loc)
	}

	// A wrap of the host's device offers sync files, D3D12 fences and exports only through
	// the extensions that the host lists, since Vulkan can't say which it enabled.
	@(test)
	exported__a_wrapped_device_exports_through_the_extensions_that_the_host_lists :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		device, has_device := device_of(.Vulkan)
		if !has_device do return
		defer mln_engine.target_device_destroy(&device)
		library := &device.(mln_engine.Target_Device_Vulkan)
		features := mln_vulkan.device_enabled_features(library)
		unlisted := vulkan_wrap(library, {}, features)
		defer mln_vulkan.device_destroy(&unlisted)
		testing.expect_value(t, mln_vulkan.device_export_kinds(&unlisted), mln_gfx.Export_Kinds{})
		expect_no_sync(t, &unlisted, {.Sync_Fd, .D3d12_Fence})
		listed := vulkan_wrap(library, mln_vulkan.device_enabled_extensions(library), features)
		defer mln_vulkan.device_destroy(&listed)
		testing.expect_value(t, mln_vulkan.device_export_kinds(&listed), mln_vulkan.device_export_kinds(library))
		expect_same_sync(t, &listed, library)
	}

	// A wrap of the host's device uses only the features that the host reports, since
	// Vulkan can't say which it enabled either.
	@(test)
	exported__a_wrapped_device_uses_only_the_features_that_the_host_reports :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		device, has_device := device_of(.Vulkan)
		if !has_device do return
		defer mln_engine.target_device_destroy(&device)
		library := &device.(mln_engine.Target_Device_Vulkan)
		extensions := mln_vulkan.device_enabled_extensions(library)
		unreported := vulkan_wrap(library, extensions, {})
		defer mln_vulkan.device_destroy(&unreported)
		features := mln_vulkan.device_enabled_features(&unreported)
		testing.expect_value(t, features.features.samplerAnisotropy, b32(false))
		testing.expect_value(t, features.features.wideLines, b32(false))
		testing.expect(t, !features.timeline_semaphore)
		expect_no_sync(t, &unreported, {.Vulkan_Timeline_Semaphore, .D3d12_Fence, .Metal_Shared_Event})
		expected := mln_vulkan.device_enabled_features(library)
		reported := vulkan_wrap(library, extensions, expected)
		defer mln_vulkan.device_destroy(&reported)
		features = mln_vulkan.device_enabled_features(&reported)
		testing.expect_value(t, features.features.samplerAnisotropy, expected.features.samplerAnisotropy)
		testing.expect_value(t, features.features.wideLines, expected.features.wideLines)
		testing.expect_value(t, features.timeline_semaphore, expected.timeline_semaphore)
		expect_same_sync(t, &reported, library)
	}
}

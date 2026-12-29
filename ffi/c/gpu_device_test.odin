#+test
#+private file
package mln_ffi_c

import "core:testing"
@(require) import mln_vulkan "mln:backends/vulkan" // feature: vulkan
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"
@(require) import vk "vendor:vulkan" // feature: vulkan

options :: proc(fields: mln_gpu_device_option_fields) -> mln_gpu_device_options {
	return mln_gpu_device_options{size = size_of(mln_gpu_device_options), fields = fields}
}

view :: proc(bytes_: []u8) -> mln_buffer_view {
	return mln_buffer_view{data = raw_data(bytes_), size = uint(len(bytes_))}
}

// The status of `err`; `.OK` for none.
status_of :: proc(err: Error) -> mln_status {
	return error_status(err) if err != nil else .OK
}

@(test)
gpu_device__tests__options_name_a_backend_and_at_most_one_gpu :: proc(t: ^testing.T) {
	testkit.begin(t)
	uuid: [16]u8 = 7
	named := options({.BACKEND, .ADAPTER_UUID})
	named.backend = .VULKAN
	named.adapter_uuid = view(uuid[:])
	named_request, err := request(&named)
	if !testing.expect(t, err == nil) {
		return
	}
	testing.expect_value(t, named_request.backend, mln_gfx.Type.Vulkan)
	adapter, ok := named_request.options.adapter.?
	testing.expect(t, ok)
	adapter_uuid, is_uuid := adapter.([16]u8)
	testing.expect(t, is_uuid)
	testing.expect_value(t, adapter_uuid, uuid)
	null_request, null_err := request(nil)
	testing.expect(t, null_err == nil)
	testing.expect(t, null_request.options.adapter == nil)

	invalid :: proc(options_: ^mln_gpu_device_options) -> mln_status {
		_, invalid_err := request(options_)
		return status_of(invalid_err)
	}
	short := options({.ADAPTER_LUID})
	short.adapter_luid = view(uuid[:7])
	testing.expect_value(t, invalid(&short), mln_status.INVALID_ARGUMENT)
	twice := options({.ADAPTER_INDEX, .ADAPTER_UUID})
	twice.adapter_uuid = view(uuid[:])
	testing.expect_value(t, invalid(&twice), mln_status.INVALID_ARGUMENT)
	zeroed := options({.BACKEND})
	testing.expect_value(t, invalid(&zeroed), mln_status.INVALID_ARGUMENT)
	zeroed = options({.OPEN_GL_CLIENT_API})
	testing.expect_value(t, invalid(&zeroed), mln_status.INVALID_ARGUMENT)
	zeroed = options({.POWER_PREFERENCE})
	testing.expect_value(t, invalid(&zeroed), mln_status.INVALID_ARGUMENT)
	zeroed = options(transmute(mln_gpu_device_option_fields)(u32(1) << 31))
	testing.expect_value(t, invalid(&zeroed), mln_status.INVALID_ARGUMENT)
}

@(test)
gpu_device__tests__open_gl_options_need_an_open_gl_device :: proc(t: ^testing.T) {
	testkit.begin(t)
	status_with :: proc(
		client_api: Maybe(mln_open_gl_client_api),
		single_context: Maybe(bool),
		backend: mln_gfx.Type,
	) -> mln_status {
		request_ := REQUEST_DEFAULT
		request_.client_api = client_api
		request_.single_context = single_context
		return status_of(check_open_gl_options(&request_, backend))
	}
	testing.expect_value(t, status_with(.GLES, false, .Open_GL), mln_status.OK)
	testing.expect_value(t, status_with(.GL, true, .Open_GL), mln_status.OK)
	testing.expect_value(t, status_with(.GLES, nil, .Vulkan), mln_status.UNSUPPORTED)
	testing.expect_value(t, status_with(nil, false, .Vulkan), mln_status.UNSUPPORTED)
}

@(test)
gpu_device__tests__open_gl_options_reach_the_device_options :: proc(t: ^testing.T) {
	testkit.begin(t)
	desktop := options({.OPEN_GL_CLIENT_API, .OPEN_GL_SINGLE_CONTEXT})
	desktop.open_gl_client_api = .GL
	desktop.open_gl_single_context = true
	desktop_request, err := request(&desktop)
	if !testing.expect(t, err == nil) {
		return
	}
	testing.expect_value(t, desktop_request.options.gl_api, mln_engine.Gl_Api.Gl)
	testing.expect(t, desktop_request.options.gl_single_context)
	empty := options({})
	empty_request, empty_err := request(&empty)
	testing.expect(t, empty_err == nil)
	// Field by field: Odin's `==` compares a struct's padding too.
	got, expected := empty_request.options, mln_engine.DEVICE_OPTIONS_DEFAULT
	testing.expect(t, got.adapter == expected.adapter)
	testing.expect_value(t, got.gl_api, expected.gl_api)
	testing.expect_value(t, got.gl_single_context, expected.gl_single_context)
	testing.expect_value(t, got.power_preference, expected.power_preference)
}

@(test)
gpu_device__tests__a_power_preference_reaches_the_device_options :: proc(t: ^testing.T) {
	testkit.begin(t)
	preference :: proc(
		t: ^testing.T,
		value: mln_gpu_power_preference,
		loc := #caller_location,
	) -> mln_gfx.Power_Preference {
		options_ := options({.POWER_PREFERENCE})
		options_.power_preference = value
		preference_request, err := request(&options_)
		testing.expect(t, err == nil, loc = loc)
		return preference_request.options.power_preference
	}
	testing.expect_value(t, preference(t, .LOW_POWER), mln_gfx.Power_Preference.Low_Power)
	testing.expect_value(t, preference(t, .HIGH_PERFORMANCE), mln_gfx.Power_Preference.High_Performance)
	empty := options({})
	empty_request, empty_err := request(&empty)
	testing.expect(t, empty_err == nil)
	testing.expect_value(t, empty_request.options.power_preference, mln_gfx.Power_Preference.Default)
}

@(test)
gpu_device__tests__the_mask_names_each_backend_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	mask := supported_backend_mask()
	testing.expect_value(t, card(mask), len(backends))
	testing.expect_value(t, .METAL in mask, BACKEND_METAL)
}

@(test)
gpu_device__tests__wrap_rejects_malformed_descriptors :: proc(t: ^testing.T) {
	testkit.begin(t)
	descriptor :: proc(kind: mln_gpu_device_kind, data: mln_gpu_device_descriptor_data) -> mln_gpu_device_descriptor {
		return mln_gpu_device_descriptor{size = size_of(mln_gpu_device_descriptor), kind = kind, data = data}
	}
	wrap_ :: proc(t: ^testing.T, desc: ^mln_gpu_device_descriptor, loc := #caller_location) -> mln_status {
		out: mln_gpu_device = NULL
		result := _export_mln_gpu_device_wrap(desc, &out, nil)
		testing.expect_value(t, out, NULL, loc = loc)
		return result
	}
	fake := rawptr(uintptr(1))
	zero: mln_gpu_device_descriptor_data
	Case :: struct {
		name:     string,
		desc:     mln_gpu_device_descriptor,
		expected: mln_status,
	}
	cases := [?]Case {
		{
			"undersized",
			{size = size_of(mln_gpu_device_descriptor) - 1, kind = .WEB_GL, data = {web_gl = {context_ = 1}}},
			.INVALID_ARGUMENT,
		},
		{"zero kind", descriptor(mln_gpu_device_kind(0), zero), .INVALID_ARGUMENT},
		{"unknown kind", descriptor(mln_gpu_device_kind(max(u32)), zero), .INVALID_ARGUMENT},
		{"vulkan null handles", descriptor(.VULKAN, zero), .INVALID_ARGUMENT},
		{"metal null device", descriptor(.METAL, zero), .INVALID_ARGUMENT},
		{"d3d12 null handles", descriptor(.D3D12, zero), .INVALID_ARGUMENT},
		{"d3d12 null queue", descriptor(.D3D12, {d3d12 = {device = fake, command_queue = nil}}), .INVALID_ARGUMENT},
		{"wgl null handles", descriptor(.WGL, zero), .INVALID_ARGUMENT},
		{"egl null handles", descriptor(.EGL, zero), .INVALID_ARGUMENT},
		{"web_gl zero handle", descriptor(.WEB_GL, zero), .INVALID_ARGUMENT},
		{"web_gpu zero handle", descriptor(.WEB_GPU, zero), .INVALID_ARGUMENT},
	}
	testing.expect_value(t, wrap_(t, nil), mln_status.INVALID_ARGUMENT)
	for &c in cases {
		result := wrap_(t, &c.desc)
		testing.expectf(t, result == c.expected, "%s: %v", c.name, result)
	}
}

when BACKEND_VULKAN {
	@(test)
	gpu_device__tests__a_vulkan_hosts_features_come_from_its_features2_chain :: proc(t: ^testing.T) {
		testkit.begin(t)
		read :: proc(
			t: ^testing.T,
			features: ^vk.PhysicalDeviceFeatures2,
			loc := #caller_location,
		) -> mln_vulkan.Enabled_Features {
			enabled, err := vulkan_features(features)
			testing.expect(t, err == nil, loc = loc)
			return enabled
		}
		none := read(t, nil)
		testing.expect_value(t, none.features.samplerAnisotropy, b32(false))
		testing.expect(t, !none.timeline_semaphore)

		timeline := vk.PhysicalDeviceTimelineSemaphoreFeatures {
			sType             = .PHYSICAL_DEVICE_TIMELINE_SEMAPHORE_FEATURES,
			timelineSemaphore = true,
		}
		skipped := vk.PhysicalDeviceVulkan11Features {
			sType     = .PHYSICAL_DEVICE_VULKAN_1_1_FEATURES,
			pNext     = &timeline,
			multiview = true,
		}
		features := vk.PhysicalDeviceFeatures2 {
			sType = .PHYSICAL_DEVICE_FEATURES_2,
			pNext = &skipped,
			features = {samplerAnisotropy = true},
		}
		enabled := read(t, &features)
		testing.expect_value(t, enabled.features.samplerAnisotropy, b32(true))
		testing.expect_value(t, enabled.features.wideLines, b32(false))
		testing.expect(t, enabled.timeline_semaphore)

		vulkan_12 := vk.PhysicalDeviceVulkan12Features {
			sType             = .PHYSICAL_DEVICE_VULKAN_1_2_FEATURES,
			timelineSemaphore = true,
		}
		features = {
			sType = .PHYSICAL_DEVICE_FEATURES_2,
			pNext = &vulkan_12,
		}
		testing.expect(t, read(t, &features).timeline_semaphore)

		features = {
			sType = .PHYSICAL_DEVICE_FEATURES_2,
		}
		testing.expect(t, !read(t, &features).timeline_semaphore)
	}

	@(test)
	gpu_device__tests__wrap_rejects_vulkan_features_that_arent_a_features2 :: proc(t: ^testing.T) {
		testkit.begin(t)
		fake := rawptr(uintptr(1))
		vulkan_12 := vk.PhysicalDeviceVulkan12Features {
			sType             = .PHYSICAL_DEVICE_VULKAN_1_2_FEATURES,
			timelineSemaphore = true,
		}
		descriptor := mln_gpu_device_descriptor {
			size = size_of(mln_gpu_device_descriptor),
			kind = .VULKAN,
		}
		descriptor.data.vulkan = {
			context_ = {instance = fake, physical_device = fake, device = fake, graphics_queue = fake},
			enabled_features = &vulkan_12,
		}
		out: mln_gpu_device = NULL
		// It fails before it reads the fake handles.
		testing.expect_value(t, _export_mln_gpu_device_wrap(&descriptor, &out, nil), mln_status.INVALID_ARGUMENT)
		testing.expect_value(t, out, NULL)
	}
}

// A queue lock whose release counts in `releases`.
counted_lock :: proc(releases: ^int) -> mln_queue_lock {
	return mln_queue_lock {
		lock = proc "c" (_: rawptr) {},
		unlock = proc "c" (_: rawptr) {},
		user_data = releases,
		release_user_data = proc "c" (user_data: rawptr) {(^int)(user_data)^ += 1},
	}
}

// Which locks are refused, and when one that no device took releases its user
// data.
@(test)
port__gpu_device__a_queue_lock_releases_accepted_user_data_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	releases := 0
	raw := counted_lock(&releases)

	// The user data of a lock that isn't accepted stays the caller's.
	made, err := host_queue_lock_make(&raw)
	testing.expect(t, err == nil)
	lock, ok := &made.?
	if !testing.expect(t, ok) {
		return
	}
	host_queue_lock_destroy(lock)
	testing.expect_value(t, releases, 0)

	made, err = host_queue_lock_make(&raw)
	testing.expect(t, err == nil)
	lock, ok = &made.?
	if !testing.expect(t, ok) {
		return
	}
	host_queue_lock_accept(lock)
	testing.expect_value(t, releases, 0)
	host_queue_lock_destroy(lock)
	testing.expect_value(t, releases, 1)
	host_queue_lock_destroy(lock)
	testing.expect_value(t, releases, 1)

	// No lock, and the malformed ones.
	none: mln_queue_lock
	made, err = host_queue_lock_make(&none)
	testing.expect(t, err == nil && made == nil)
	retaining := mln_queue_lock {
		release_user_data = raw.release_user_data,
	}
	_, err = host_queue_lock_make(&retaining)
	testing.expect_value(t, status_of(err), mln_status.INVALID_ARGUMENT)
	half := raw
	half.unlock = nil
	_, err = host_queue_lock_make(&half)
	testing.expect_value(t, status_of(err), mln_status.INVALID_ARGUMENT)
	testing.expect_value(t, releases, 1)
}

// A call that fails leaves the queue lock's user data with its caller,
// whether it fails before it makes a device or after: only a Vulkan device
// takes a lock.
@(test)
port__gpu_device__a_failed_create_keeps_the_queue_lock_with_its_caller :: proc(t: ^testing.T) {
	testkit.begin(t)
	releases := 0
	for fields in ([?]mln_gpu_device_option_fields{{.BACKEND}, {}}) {
		// Elsewhere the default device may be a Vulkan one.
		if ODIN_OS != .Darwin && .BACKEND not_in fields do continue
		options_ := options(fields)
		options_.backend = .METAL
		options_.queue_lock = counted_lock(&releases)
		device: mln_gpu_device = NULL
		testing.expect_value(t, _export_mln_gpu_device_create(&options_, &device, nil), mln_status.UNSUPPORTED)
		testing.expect_value(t, device, NULL)
		testing.expect_value(t, releases, 0)
	}
}

// A view's scope is a reference to the texture, so its native objects outlive
// the handle.
@(test)
port__texture__a_view_keeps_a_disposed_texture :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	device: mln_gpu_device = NULL
	created := _export_mln_gpu_device_create(nil, &device, nil)
	if !testing.expect_value(t, created, mln_status.OK) do return
	defer testing.expect(t, gpu_device_dispose(device) == nil)
	texture: mln_gpu_texture = NULL
	if !testing.expect_value(t, _export_mln_gpu_texture_create(device, 4, 4, nil, &texture, nil), mln_status.OK) {
		return
	}
	scope: rawptr
	if !testing.expect_value(t, _export_mln_gpu_texture_view_begin(texture, &scope, nil), mln_status.OK) {
		return
	}
	object := (^Gpu_Texture_Object)(scope)
	testing.expect_value(t, support.arc_strong_count(object), 2)
	info := mln_gpu_texture_info {
		size = size_of(mln_gpu_texture_info),
	}
	testing.expect_value(t, _export_mln_gpu_texture_get_info(texture, .METAL, &info, nil), mln_status.OK)
	testing.expect(t, info.data.metal.texture != nil)

	testing.expect(t, texture_dispose(texture) == nil)
	testing.expect_value(t, support.arc_strong_count(object), 1)
	testing.expect_value(t, _export_mln_gpu_texture_get_info(texture, .METAL, &info, nil), mln_status.INVALID_STATE)
	_export_mln_gpu_texture_view_end(scope)
	_export_mln_gpu_texture_view_end(nil)
}

// A valid descriptor of a backend that this build lacks is unsupported, once
// each of its members is checked.
@(test)
port__gpu_device__wrap_checks_a_descriptor_before_its_backend :: proc(t: ^testing.T) {
	testkit.begin(t)
	fake := rawptr(uintptr(1))
	name := "VK_KHR_external_semaphore_fd"
	extensions := [2]mln_buffer_view{view(transmute([]u8)name), view(transmute([]u8)name)}
	descriptor := mln_gpu_device_descriptor {
		size = size_of(mln_gpu_device_descriptor),
		kind = .VULKAN,
	}
	descriptor.data.vulkan = {
		context_ = {instance = fake, physical_device = fake, device = fake, graphics_queue = fake},
		enabled_extensions = &extensions[0],
		enabled_extension_count = len(extensions),
	}
	out: mln_gpu_device = NULL
	when !BACKEND_VULKAN {
		testing.expect_value(t, status_of(mln_gpu_device_wrap(&descriptor, &out)), mln_status.UNSUPPORTED)
	}
	nul := "VK\x00KHR"
	extensions[1] = view(transmute([]u8)nul)
	testing.expect_value(t, status_of(mln_gpu_device_wrap(&descriptor, &out)), mln_status.INVALID_ARGUMENT)
	descriptor.data.vulkan.enabled_extensions = nil
	testing.expect_value(t, status_of(mln_gpu_device_wrap(&descriptor, &out)), mln_status.INVALID_ARGUMENT)
	testing.expect_value(t, out, NULL)
}

// What a library-made Metal device reports.
@(test)
port__gpu_device__a_metal_device_reports_what_it_can_do :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	device: mln_gpu_device = NULL
	if !testing.expect_value(t, _export_mln_gpu_device_create(nil, &device, nil), mln_status.OK) do return
	defer testing.expect(t, gpu_device_dispose(device) == nil)
	native := mln_gpu_device_native_context {
		size = size_of(mln_gpu_device_native_context),
	}
	testing.expect_value(t, _export_mln_gpu_device_get_native_context(device, &native, nil), mln_status.UNSUPPORTED)
	value := mln_gpu_device_capabilities {
		size = size_of(mln_gpu_device_capabilities),
	}
	testing.expect_value(t, _export_mln_gpu_device_get_capabilities(device, &value, nil), mln_status.OK)
	testing.expect_value(t, value.backend, mln_render_backend.METAL)
	testing.expect_value(
		t,
		value.target_kinds,
		mln_render_target_kind_flags{.OFFSCREEN, .METAL_LAYER, .METAL_BORROWED_TEXTURES, .EXPORTED_RING},
	)
	testing.expect_value(t, value.export_kinds, mln_gpu_export_kind_flags{.IO_SURFACE})
	// Without a queue of the host's, no sync by queue order.
	testing.expect_value(t, value.sync_kinds, mln_gpu_sync_kind_flags{.CPU_COMPLETE, .METAL_SHARED_EVENT})
	testing.expect_value(t, value.depth_stencil_formats, mln_depth_stencil_format_flags{.DEPTH32_FLOAT_STENCIL8})
	testing.expect_value(t, value.depth_export_kinds, mln_gpu_export_kind_flags{})
}

// A texture over an IOSurface names both, and one without names only its
// Metal texture.
@(test)
port__texture__an_exported_texture_names_its_io_surface :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	device: mln_gpu_device = NULL
	if !testing.expect_value(t, _export_mln_gpu_device_create(nil, &device, nil), mln_status.OK) do return
	defer testing.expect(t, gpu_device_dispose(device) == nil)

	Case :: struct {
		kind:     mln_gpu_texture_export_kind,
		created:  mln_status,
		exported: mln_status,
	}
	for c in ([?]Case{{.NONE, .OK, .UNSUPPORTED}, {.IO_SURFACE, .OK, .OK}, {.DMA_BUF, .UNSUPPORTED, .OK}, {mln_gpu_texture_export_kind(99), .INVALID_ARGUMENT, .OK}}) {
		formats := [1]mln_dma_buf_format{{fourcc = 1, modifier = 2}}
		texture_options := mln_gpu_texture_options {
			size = size_of(mln_gpu_texture_options),
			fields = {.EXPORT},
			export_mode = {kind = c.kind},
		}
		if c.kind == .DMA_BUF {
			texture_options.export_mode.data.dma_buf = {
				formats      = &formats[0],
				format_count = len(formats),
			}
		}
		texture: mln_gpu_texture = NULL
		created := _export_mln_gpu_texture_create(device, 4, 4, &texture_options, &texture, nil)
		testing.expectf(t, created == c.created, "%v: %v", c.kind, created)
		if created != .OK {
			testing.expect_value(t, texture, NULL)
			continue
		}
		info := mln_gpu_texture_info {
			size = size_of(mln_gpu_texture_info),
		}
		testing.expect_value(t, _export_mln_gpu_texture_get_info(texture, .METAL, &info, nil), mln_status.OK)
		testing.expect(t, info.data.metal.texture != nil)
		exported := _export_mln_gpu_texture_get_info(texture, .IO_SURFACE, &info, nil)
		testing.expectf(t, exported == c.exported, "%v: %v", c.kind, exported)
		testing.expect(t, exported != .OK || info.data.io_surface.surface != nil)
		testing.expect_value(t, _export_mln_gpu_texture_get_info(texture, .VULKAN, &info, nil), mln_status.UNSUPPORTED)
		testing.expect_value(
			t,
			_export_mln_gpu_texture_get_info(texture, mln_gpu_texture_kind(0), &info, nil),
			mln_status.INVALID_ARGUMENT,
		)
		testing.expect(t, texture_dispose(texture) == nil)
		// Disposing twice does nothing.
		testing.expect(t, texture_dispose(texture) == nil)
	}
	texture: mln_gpu_texture = NULL
	testing.expect_value(
		t,
		_export_mln_gpu_texture_create(device, 0, 4, nil, &texture, nil),
		mln_status.INVALID_ARGUMENT,
	)
}

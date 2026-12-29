#+test
#+private file
package mln_ffi_c

import "core:fmt"
import "core:testing"
import "mln:support/testkit"

// A map with an exported ring and one acquired frame, or `ok` false when the
// default GPU device exports no ring image kind on this machine.
acquired_exported_frame :: proc(
	loc := #caller_location,
) -> (
	runtime_: mln_runtime_,
	map_: mln_map,
	frame: mln_acquired_frame,
	ok: bool,
) {
	device_options := sized(mln_gpu_device_options)
	device := mln_gpu_device(0)
	if _export_mln_gpu_device_create(&device_options, &device, nil) != .OK {
		return
	}
	capabilities_ := sized(mln_gpu_device_capabilities)
	status_ := _export_mln_gpu_device_get_capabilities(device, &capabilities_, nil)
	fmt.assertf(status_ == .OK, "mln_gpu_device_get_capabilities(): %v", status_, loc = loc)
	if capabilities_.export_kinds == {} {
		tests_dispose(device)
		return
	}
	runtime_ = create()
	map_options_ := tests_options(1.0)
	map_ = create_map(runtime_, &map_options_)
	// `DRM_FORMAT_ABGR8888`.
	fourcc := u32('A') | u32('B') << 8 | u32('2') << 16 | u32('4') << 24
	dma_buf_formats := [1]mln_dma_buf_format{{fourcc = fourcc, modifier = 0}}
	target_ := sized(mln_render_target)
	target_.kind = .EXPORTED_RING
	target_.data.exported_ring = {
		logical_size = {width = 16, height = 16},
		texture_count = 2,
		export_kinds = capabilities_.export_kinds,
		dma_buf_formats = &dma_buf_formats[0],
		dma_buf_format_count = len(dma_buf_formats),
		android_hardware_buffer_usage = 0,
	}
	attached := waiter_make()
	attach_ := tests_attach_options()
	status_ = _export_mln_map_attach_target(map_, &target_, device, &attach_, &attached.descriptor, nil)
	tests_dispose(device)
	fmt.assertf(status_ == .OK, "mln_map_attach_target(): %v", status_, loc = loc)
	status_ = waiter_status(attached)
	fmt.assertf(status_ == .OK, "the attach: %v", status_, loc = loc)
	status_ = demand(map_, {.FORCE}, 1)
	fmt.assertf(status_ == .OK, "mln_map_demand_frame(): %v", status_, loc = loc)
	result := wait_for_result(map_)
	fmt.assertf(result.disposition == .RENDERED, "%v", result.disposition, loc = loc)
	status_ = _export_mln_map_acquire_frame(map_, &frame, nil)
	fmt.assertf(status_ == .OK, "mln_map_acquire_frame(): %v", status_, loc = loc)
	fmt.assertf(frame != NULL, "no frame", loc = loc)
	return runtime_, map_, frame, true
}

@(test)
binding_support__tests__the_integer_message_has_dart_s_layout :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, offset_of(Dart_Integer_Message, value), 8)
	testing.expect_value(t, size_of(Dart_Integer_Message), 48)
}

@(test)
binding_support__tests__a_finalized_map_is_released_and_frees_its_runtime :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) {
		return
	}
	runtime_, map_ := rendered_map()
	// A token from `mln_binding_owner_token_create`, used once.
	_export_mln_binding_owner_finalize(_export_mln_binding_owner_token_create(u64(map_)))
	_, status_ := snapshot(map_)
	testing.expect_value(t, status_, mln_status.INVALID_STATE)
	release(runtime_)
}

@(test)
binding_support__tests__a_finalized_acquired_frame_is_discarded_before_or_after_its_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) {
		return
	}
	for map_first in ([2]bool{false, true}) {
		runtime_, map_, frame, ok := acquired_exported_frame()
		if !ok {
			return
		}
		snapshot_, status_ := snapshot(map_)
		testing.expect_value(t, status_, mln_status.OK)
		testing.expect_value(t, snapshot_.acquired_frame_count, 1)
		if map_first {
			// A token from `mln_binding_owner_token_create`, used once.
			_export_mln_binding_owner_finalize(_export_mln_binding_owner_token_create(u64(map_)))
			_, status_ = snapshot(map_)
			testing.expect_value(t, status_, mln_status.INVALID_STATE)
		}
		// A token from `mln_binding_owner_token_create`, used once.
		_export_mln_binding_owner_finalize(_export_mln_binding_owner_token_create(u64(frame)))
		result := sized(mln_render_frame_result)
		// `frame` was discarded and retired.
		testing.expect_value(t, _export_mln_acquired_frame_get_result(frame, &result, nil), mln_status.INVALID_STATE)
		if !map_first {
			snapshot_, status_ = snapshot(map_)
			testing.expect_value(t, status_, mln_status.OK)
			testing.expect_value(t, snapshot_.acquired_frame_count, 0)
			release_map(map_)
		}
		release(runtime_)
	}
}

// What `post_message` got.
Posted :: struct {
	kinds:  [4]i32,
	values: [4]i64,
	count:  int,
}

// A `Dart_PostCObject` whose port is the address of a `Posted`.
post_message :: proc "c" (port: i64, message_: ^Dart_Integer_Message) -> bool {
	posted := (^Posted)(uintptr(port))
	posted.kinds[posted.count] = message_.kind
	posted.values[posted.count] = message_.value.as_int64
	posted.count += 1
	return true
}

// A wake posts 0, and its release 1, which frees its user data.
@(test)
port__binding_support__a_dart_wake_posts_0_and_its_release_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	posted: Posted
	wake_: mln_wake
	testing.expect_value(
		t,
		_export_mln_binding_dart_wake_create(rawptr(post_message), i64(uintptr(&posted)), &wake_, nil),
		mln_status.OK,
	)
	testing.expect_value(t, wake_.queue, NULL)
	if !testing.expect(t, wake_.callback != nil && wake_.release_user_data != nil) {
		return
	}
	testing.expect_value(t, posted.count, 0)
	wake_.callback(wake_.user_data)
	testing.expect_value(t, posted.count, 1)
	wake_.release_user_data(wake_.user_data)
	testing.expect_value(t, posted.count, 2)
	testing.expect_value(t, posted.kinds, [4]i32{3, 3, 0, 0})
	testing.expect_value(t, posted.values, [4]i64{0, 1, 0, 0})
	wake_.callback(nil)
	wake_.release_user_data(nil)
	testing.expect_value(t, posted.count, 2)
}

// What `mln_binding_dart_wake_create()` refuses, and the tokens that dispose of
// nothing.
@(test)
port__binding_support__null_arguments_are_refused_or_ignored :: proc(t: ^testing.T) {
	testkit.begin(t)
	wake_: mln_wake
	diagnostic_ := sized(mln_diagnostic)
	message_ :: proc(diagnostic_: ^mln_diagnostic) -> string {
		return string(cstring(raw_data(diagnostic_.message[:])))
	}
	testing.expect_value(
		t,
		_export_mln_binding_dart_wake_create(nil, 1, &wake_, &diagnostic_),
		mln_status.INVALID_ARGUMENT,
	)
	testing.expect_value(t, message_(&diagnostic_), "post_cobject must not be null")
	testing.expect_value(
		t,
		_export_mln_binding_dart_wake_create(rawptr(post_message), 1, nil, &diagnostic_),
		mln_status.INVALID_ARGUMENT,
	)
	testing.expect_value(t, message_(&diagnostic_), "out_wake must not be null")
	testing.expect_value(
		t,
		_export_mln_binding_dart_wake_create(rawptr(post_message), 0, &wake_, &diagnostic_),
		mln_status.INVALID_ARGUMENT,
	)
	testing.expect_value(t, message_(&diagnostic_), "port must not be zero")
	testing.expect(t, wake_.callback == nil)
	_export_mln_binding_owner_token_destroy(nil)
	_export_mln_binding_owner_finalize(nil)
	_export_mln_binding_owner_token_destroy(_export_mln_binding_owner_token_create(1))
}

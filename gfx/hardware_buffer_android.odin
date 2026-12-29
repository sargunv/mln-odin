#+build linux:android
package mln_gfx

import "core:sys/android"

// The Android hardware buffers that exported rings render into.

// A reference to an `AHardwareBuffer`; nil is none. Release it with
// `hardware_buffer_release`, on any thread.
Hardware_Buffer :: ^android.AHardwareBuffer

// A buffer of `size` pixels of `AHARDWAREBUFFER_FORMAT_R8G8B8A8_UNORM` that the
// GPU renders into and samples, with the extra `AHARDWAREBUFFER_USAGE_*` bits
// `usage`.
//
// Fails with `Error_Kind.Failed` when Android allocates no such buffer.
@(require_results)
hardware_buffer_allocate :: proc(size: Size, usage: u64) -> (buffer: Hardware_Buffer, err: Error) {
	RENDERED := transmute(u64)(android.AHARDWAREBUFFER_USAGE_GPU_COLOR_OUTPUT)
	SAMPLED := transmute(u64)(android.AHARDWAREBUFFER_USAGE_GPU_SAMPLED_IMAGE)
	all_usage := RENDERED | SAMPLED | usage
	desc := android.AHardwareBuffer_Desc {
		width  = size.width,
		height = size.height,
		layers = 1,
		format = .R8G8B8A8_UNORM,
		usage  = transmute(android.AHardwareBuffer_UsageFlags)all_usage,
	}
	if result := android.AHardwareBuffer_allocate(&desc, &buffer); result != 0 || buffer == nil {
		return nil, error_failedf(
			"Allocating a %dx%d Android hardware buffer of usage %#x failed: %d",
			size.width,
			size.height,
			all_usage,
			result,
		)
	}
	return buffer, nil
}

// The size of `buffer`, which is live.
//
// Fails with `Error_Kind.Invalid_Argument` for a buffer of another format than
// `AHARDWAREBUFFER_FORMAT_R8G8B8A8_UNORM`.
@(require_results)
hardware_buffer_size :: proc(buffer: Hardware_Buffer) -> (size: Size, err: Error) {
	desc: android.AHardwareBuffer_Desc
	android.AHardwareBuffer_describe(buffer, &desc)
	if desc.format != .R8G8B8A8_UNORM {
		return {}, error_invalid_argument("expected an AHARDWAREBUFFER_FORMAT_R8G8B8A8_UNORM AHardwareBuffer")
	}
	return {desc.width, desc.height}, nil
}

// Takes a reference to `buffer`, which `hardware_buffer_release` lets go of.
hardware_buffer_acquire :: proc(buffer: Hardware_Buffer) {
	android.AHardwareBuffer_acquire(buffer)
}

// Nil is allowed.
hardware_buffer_release :: proc(buffer: Hardware_Buffer) {
	if buffer != nil {
		android.AHardwareBuffer_release(buffer)
	}
}

package mln_gfx

import "core:fmt"
import "mln:sys/platform"

// An Android hardware buffer that a host fills, as the source of a `Gpu_Image`:
// Vulkan and OpenGL copy from it on the GPU. Its first row is the top of the
// image. Make one with `hardware_buffer_image_make`.
Hardware_Buffer_Image :: struct {
	buffer:    Hardware_Buffer, // Strong.
	size:      Size,
	// The sync file that each copy waits for, which it duplicates; nil for
	// none.
	sync_file: Maybe(platform.FD), // Owned.
}

// The image of `buffer`, a live `AHardwareBuffer`, which it takes a reference
// to. Takes ownership of `sync_file` if it succeeds.
//
// Fails with `Error_Kind.Unsupported` on another system than Android, and with
// `Error_Kind.Invalid_Argument` for a buffer of another format than
// `AHARDWAREBUFFER_FORMAT_R8G8B8A8_UNORM`, or without pixels.
@(require_results)
hardware_buffer_image_make :: proc(
	buffer: Hardware_Buffer,
	sync_file: Maybe(platform.FD),
) -> (
	image: Hardware_Buffer_Image,
	err: Error,
) {
	size := hardware_buffer_size(buffer) or_return
	if size_is_empty(size) {
		return {}, error_invalid_argument("AHardwareBuffer dimensions must be positive")
	}
	hardware_buffer_acquire(buffer)
	return {buffer, size, sync_file}, nil
}

hardware_buffer_image_destroy :: proc(self: ^Hardware_Buffer_Image) {
	hardware_buffer_release(self.buffer)
	if file, waits := self.sync_file.?; waits {
		platform.fd_close(file)
	}
	self^ = {}
}

// A duplicate of the sync file, for one copy; nil for none. The caller closes
// it. Fails with `Gpu_Error_Invalid` when the system duplicates none, in temp
// memory.
@(require_results)
hardware_buffer_image_sync_file :: proc(self: ^Hardware_Buffer_Image) -> (file: Maybe(platform.FD), err: Gpu_Error) {
	own, waits := self.sync_file.?
	if !waits {
		return nil, nil
	}
	copy_, dup_err := platform.fd_clone(own)
	if dup_err != platform.NO_ERROR {
		return nil, Gpu_Error_Invalid(fmt.tprintf("duplicating sync fd failed: %s", platform.error_string(dup_err)))
	}
	return copy_, nil
}

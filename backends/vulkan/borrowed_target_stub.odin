#+build !darwin
#+build !windows
package mln_backends_vulkan

import mln_gfx "mln:gfx"
import vk "vendor:vulkan"

// The system has no GPU API of its own to share timelines with: other processes and
// APIs wait for sync files.

@(private)
@(require_results)
is_shared_timeline :: proc(kind: mln_gfx.Sync_Kind) -> bool {
	return false
}

@(private)
@(require_results)
vulkan_ring_share_timeline :: proc(self: ^Vulkan_Ring) -> mln_gfx.Error {
	return mln_gfx.error_unsupported("the system shares no Vulkan timelines")
}

@(private)
vulkan_ring_unshare_timeline :: proc(self: ^Vulkan_Ring) {}

@(private)
@(require_results)
import_shared_timeline :: proc(device: ^Device, handle: u64) -> (semaphore: vk.Semaphore, err: mln_gfx.Error) {
	return 0, mln_gfx.error_unsupported("the system shares no Vulkan timelines")
}

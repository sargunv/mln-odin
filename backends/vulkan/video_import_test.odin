#+test
package mln_backends_vulkan

import "core:slice"
import "core:testing"
import mln_gfx "mln:gfx"
import "mln:support/testkit"
import vk "vendor:vulkan"

@(test)
video_import__tests__discarding_the_last_plane_removes_only_its_frames_waits :: proc(t: ^testing.T) {
	testkit.begin(t)
	y, uv, rgb := vk.Image(1), vk.Image(2), vk.Image(3)
	first, second := vk.Semaphore(1), vk.Semaphore(2)
	list :: proc(items: ..$T) -> [dynamic]T {
		all := make([dynamic]T, 0, len(items))
		append(&all, ..items)
		return all
	}
	sync := video_sync_make()
	defer video_sync_destroy(&sync)
	append(&sync.pending, Pending_Import{images = list(y, uv), waits = list(first)})
	append(&sync.pending, Pending_Import{images = list(rgb), waits = list(second)})
	waits, pending := video_sync_discard(&sync, y)
	testing.expect(t, pending && len(waits) == 0)
	testing.expect(t, slice.equal(video_sync_waits(&sync, context.temp_allocator), []vk.Semaphore{first, second}))
	waits, pending = video_sync_discard(&sync, uv)
	testing.expect(t, pending && slice.equal(waits[:], []vk.Semaphore{first}))
	delete(waits)
	testing.expect(t, slice.equal(video_sync_acquires(&sync, context.temp_allocator), []vk.Image{rgb}))
	testing.expect(t, slice.equal(video_sync_waits(&sync, context.temp_allocator), []vk.Semaphore{second}))
}

@(test)
video_import__tests__xrgb_and_xbgr_swizzle_unused_alpha_to_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	for code in ([?]string{"XR24", "XB24", "AR24", "AB24", "NV12"}) {
		fourcc := u32(code[0]) | u32(code[1]) << 8 | u32(code[2]) << 16 | u32(code[3]) << 24
		count := 2 if code == "NV12" else 1
		_, planes, err := mln_gfx.validate_dma_buf(fourcc, 0, {8, 8}, count)
		testing.expectf(t, err == nil, "%s: %v", code, err)
		testing.expect_value(t, len(planes), count)
		alpha := vk.ComponentSwizzle.ONE if code[0] == 'X' else vk.ComponentSwizzle.IDENTITY
		for plane in planes {
			testing.expect_value(t, plane_components(plane).a, alpha)
		}
	}
}

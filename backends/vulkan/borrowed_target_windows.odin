package mln_backends_vulkan

import win32 "core:sys/windows"
import mln_gfx "mln:gfx"
import vk "vendor:vulkan"

// The D3D12 fences that a ring's frames signal and that the host's reads end with,
// through `VK_KHR_external_semaphore_win32`.

// The kind of sync that names a timeline shared with the system's own GPU API.
@(private)
@(require_results)
is_shared_timeline :: proc(kind: mln_gfx.Sync_Kind) -> bool {
	return kind == .D3d12_Fence
}

// Makes a timeline that frames signal, and the NT handle that shares it as a D3D12 fence.
//
// Fails with `mln_gfx.Error_Kind.Unsupported` on a device without the extension, and with
// `mln_gfx.Error_Kind.Failed` when Vulkan makes no timeline or exports no handle of it.
@(private)
@(require_results)
vulkan_ring_share_timeline :: proc(self: ^Vulkan_Ring) -> mln_gfx.Error {
	functions, exports := &self.device.shared.semaphore_win32.?
	if !exports || functions.GetSemaphoreWin32HandleKHR == nil {
		return mln_gfx.error_unsupported("the Vulkan device exports no D3D12 fences")
	}
	export := vk.ExportSemaphoreCreateInfo {
		sType       = .EXPORT_SEMAPHORE_CREATE_INFO,
		handleTypes = {.D3D12_FENCE},
	}
	self.timeline = semaphore_make(&self.device, "a shareable timeline", &export, true) or_return
	info := vk.SemaphoreGetWin32HandleInfoKHR {
		sType      = .SEMAPHORE_GET_WIN32_HANDLE_INFO_KHR,
		semaphore  = self.timeline,
		handleType = {.D3D12_FENCE},
	}
	handle: vk.HANDLE
	result := functions.GetSemaphoreWin32HandleKHR(device_vulkan(&self.device).handle, &info, &handle)
	if result != .SUCCESS {
		return mln_gfx.error_failedf("Failed to share the timeline as a D3D12 fence: %s", result_string(result))
	}
	self.shared_timeline = u64(uintptr(handle))
	return nil
}

// Closes the handle of the ring's timeline, if it has one.
@(private)
vulkan_ring_unshare_timeline :: proc(self: ^Vulkan_Ring) {
	if self.producer == .D3d12_Fence && self.shared_timeline != 0 {
		win32.CloseHandle(win32.HANDLE(uintptr(self.shared_timeline)))
	}
	self.shared_timeline = 0
}

// The host's D3D12 fence whose NT handle is `handle`, imported into a new timeline
// semaphore, which the caller destroys. The handle stays the host's.
//
// Fails with `mln_gfx.Error_Kind.Failed` when Vulkan can't import it.
@(private)
@(require_results)
import_shared_timeline :: proc(device: ^Device, handle: u64) -> (semaphore: vk.Semaphore, err: mln_gfx.Error) {
	functions, imports := &device.shared.semaphore_win32.?
	if !imports || functions.ImportSemaphoreWin32HandleKHR == nil {
		return 0, mln_gfx.error_failed("the Vulkan device imports no D3D12 fences")
	}
	semaphore = semaphore_make(device, "a timeline semaphore", timeline = true) or_return
	info := vk.ImportSemaphoreWin32HandleInfoKHR {
		sType      = .IMPORT_SEMAPHORE_WIN32_HANDLE_INFO_KHR,
		semaphore  = semaphore,
		handleType = {.D3D12_FENCE},
		handle     = vk.HANDLE(uintptr(handle)),
	}
	vulkan := device_vulkan(device)
	if result := functions.ImportSemaphoreWin32HandleKHR(vulkan.handle, &info); result != .SUCCESS {
		vulkan.DestroySemaphore(vulkan.handle, semaphore, nil)
		return 0, mln_gfx.error_failedf("Failed to import the host's D3D12 fence: %s", result_string(result))
	}
	return semaphore, nil
}

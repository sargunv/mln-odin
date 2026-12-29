package mln_backends_vulkan

import mln_gfx "mln:gfx"
import vk "vendor:vulkan"

// The `MTLSharedEvent`s that a ring's frames signal and that the host's reads end with,
// through `VK_EXT_metal_objects`.

// The kind of sync that names a timeline shared with the system's own GPU API.
@(private)
@(require_results)
is_shared_timeline :: proc(kind: mln_gfx.Sync_Kind) -> bool {
	return kind == .Metal_Shared_Event
}

// Makes a timeline that frames signal, over an `MTLSharedEvent` that the host waits for.
//
// Fails with `mln_gfx.Error_Kind.Unsupported` on a device without the extension, and with
// `mln_gfx.Error_Kind.Failed` when Vulkan makes no timeline or exports no event of it.
@(private)
@(require_results)
vulkan_ring_share_timeline :: proc(self: ^Vulkan_Ring) -> mln_gfx.Error {
	functions, exports := &self.device.shared.metal_objects.?
	if !exports {
		return mln_gfx.error_unsupported("the Vulkan device exports no Metal shared events")
	}
	export := vk.ExportMetalObjectCreateInfoEXT {
		sType            = .EXPORT_METAL_OBJECT_CREATE_INFO_EXT,
		exportObjectType = {.METAL_SHARED_EVENT},
	}
	self.timeline = semaphore_make(&self.device, "a Metal-shareable timeline", &export, true) or_return
	event := vk.ExportMetalSharedEventInfoEXT {
		sType     = .EXPORT_METAL_SHARED_EVENT_INFO_EXT,
		semaphore = self.timeline,
	}
	objects := vk.ExportMetalObjectsInfoEXT {
		sType = .EXPORT_METAL_OBJECTS_INFO_EXT,
		pNext = &event,
	}
	functions.ExportMetalObjectsEXT(device_vulkan(&self.device).handle, &objects)
	if event.mtlSharedEvent == nil {
		return mln_gfx.error_failed("Failed to export a Metal shared event from the timeline")
	}
	self.shared_timeline = u64(uintptr(event.mtlSharedEvent))
	return nil
}

// The event is the timeline's, which destroys it.
@(private)
vulkan_ring_unshare_timeline :: proc(self: ^Vulkan_Ring) {
	self.shared_timeline = 0
}

// The host's `MTLSharedEvent` `handle`, which must be live, imported into a new timeline
// semaphore, which retains the event and the caller destroys.
//
// Fails with `mln_gfx.Error_Kind.Failed` when Vulkan can't import it.
@(private)
@(require_results)
import_shared_timeline :: proc(device: ^Device, handle: u64) -> (semaphore: vk.Semaphore, err: mln_gfx.Error) {
	if .Metal_Shared_Event not_in device.shared.features {
		return 0, mln_gfx.error_failed("the Vulkan device imports no Metal shared events")
	}
	imported := vk.ImportMetalSharedEventInfoEXT {
		sType          = .IMPORT_METAL_SHARED_EVENT_INFO_EXT,
		mtlSharedEvent = vk.MTLSharedEvent_id(uintptr(handle)),
	}
	return semaphore_make(device, "a timeline of the host's Metal shared event", &imported, true)
}

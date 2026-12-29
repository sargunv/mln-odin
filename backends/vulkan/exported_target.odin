package mln_backends_vulkan

import "base:runtime"
import "core:slice"
import mln_gfx "mln:gfx"
import "mln:support"
import vk "vendor:vulkan"

// A ring of the target's own images whose memory it exports to the host
// (exported_memory.odin). Frames draw into the images as into a borrowed ring's, and
// are queued for the host to acquire.
//
// The ring target (`mln_gfx`'s ring.odin) keeps the generations of images that a resize
// leaves to the frames the host holds.

// The kind of `ring` that `device` shares its images in: the first of the host's kinds,
// by `mln_gfx.EXPORT_KIND_BY_PREFERENCE`, that the device exports, and for a dmabuf one
// of the host's formats, and for a hardware buffer one that Android allocates with the
// host's usage.
//
// Fails with `mln_gfx.Error_Kind.Unsupported` when the device exports none of them.
plan :: proc(device: ^Device, ring: ^mln_gfx.Exported_Ring) -> (kind: mln_gfx.Export_Kind, err: mln_gfx.Error) {
	shared := device_export_kinds(device) & ring.kinds
	for candidate in mln_gfx.EXPORT_KIND_BY_PREFERENCE {
		if candidate not_in shared {
			continue
		}
		#partial switch candidate {
		case .Dma_Buf:
			_ = dma_buf_layout(device, ring.dma_buf_formats[:]) or_continue
		case .Android_Hardware_Buffer:
			// Android may refuse the usage that the host's reads need.
			buffer, buffer_err := mln_gfx.hardware_buffer_allocate({1, 1}, ring.android_hardware_buffer_usage)
			if buffer_err != nil {
				continue
			}
			mln_gfx.hardware_buffer_release(buffer)
		}
		return candidate, nil
	}
	return {}, mln_gfx.error_unsupported("the Vulkan device exports none of the ring's kinds of image")
}

// The kinds of sync with which the host waits for an exported image's frame, and the
// target for the host's reads: a finished frame, or the sync that crosses APIs on the
// platform: a sync file, or on Windows, a D3D12 fence.
@(require_results)
sync_kinds :: proc(device: ^Device) -> mln_gfx.Sync_Plan {
	crossing := mln_gfx.Sync_Kinds{.Cpu_Complete, .Sync_Fd, .D3d12_Fence}
	kinds := device_sync_kinds(device)
	return {producer = kinds.producer & crossing, consumer = kinds.consumer & crossing}
}

// Frames drawn into images of the target's own, which it exports, and queued for the
// host to acquire. Make one with `mln_gfx.exported_target_make(vulkan_exporter_type, ..)`;
// free it with `mln_gfx.exported_target_destroy`.
Exported_Target :: mln_gfx.Exported_Target(
	Vulkan_Exporter,
	Exported_Images,
	Vulkan_Ring,
	Borrowed_Images,
	Borrowed_Image,
	Vulkan_Ring_Wait,
	Vulkan_Ring_Handed,
)

// An `Exported_Target`'s part on Vulkan: it allocates images with memory of their own in
// the ring's layout, and with the ring's depth, a depth image beside each, which an
// opaque file descriptor shares where `device_depth_export_kinds` has the ring's kind.
@(private)
Vulkan_Exporter :: struct {
	layout:    Export_Layout, // Owned: a dmabuf's lists.
	depth:     int,
	// The depth images, when the ring keeps depth.
	keeps:     Maybe(Kept_Depth),
	allocator: runtime.Allocator, // `layout`'s
}

@(private = "file")
Kept_Depth :: struct {
	format:   vk.Format,
	exported: bool,
}

// A generation's images, and each slot's depth image when the ring keeps depth.
@(private)
Exported_Images :: struct {
	device:       Device, // Owned, so that it outlives the images.
	images:       [dynamic]Exported_Memory, // Owned.
	depth_images: [dynamic]Depth_Memory, // Owned.
}

// The frames that drew into the images are done.
@(private = "file")
exported_images_destroy :: proc(self: ^Exported_Images) {
	support.destroy_list(&self.images, exported_memory_destroy)
	support.destroy_list(&self.depth_images, depth_memory_destroy)
	device_destroy(&self.device)
	self^ = {}
}

@(private = "file", rodata)
vulkan_exporter_table := mln_gfx.Exporter_VTable(
	Vulkan_Exporter,
	Exported_Images,
	Vulkan_Ring,
	Borrowed_Images,
	Borrowed_Image,
	Vulkan_Ring_Wait,
	Vulkan_Ring_Handed,
) {
	ring           = VULKAN_RING_TABLE,
	make           = vulkan_exporter_make,
	allocate       = vulkan_exporter_allocate,
	release_images = vulkan_exporter_release_images,
	frame          = vulkan_exporter_frame,
	destroy        = vulkan_exporter_destroy,
	destroy_images = exported_images_destroy,
}

// The `mln_gfx.Exporter` of `Vulkan_Exporter`, which `mln_gfx.exported_target_make`
// takes. Not written after start.
vulkan_exporter_type := mln_gfx.Exporter(
	Vulkan_Exporter,
	Exported_Images,
	Vulkan_Ring,
	Borrowed_Images,
	Borrowed_Image,
	Vulkan_Ring_Wait,
	Vulkan_Ring_Handed,
) {
	vtable = &vulkan_exporter_table,
}

// The kind `kind` is one that `plan` picked, and `producer` one of `sync_kinds`'s.
//
// Fails with `mln_gfx.Error_Kind.Unsupported` when the device can't export `kind` or
// `producer`, or keep the ring's depth.
@(private = "file")
vulkan_exporter_make :: proc(
	backend: ^mln_gfx.Renderer_Backend,
	ring: ^mln_gfx.Exported_Ring,
	kind: mln_gfx.Export_Kind,
	producer: mln_gfx.Sync_Kind,
) -> (
	exporter: Vulkan_Exporter,
	err: mln_gfx.Error,
) {
	device := renderer_backend_device(container_of(backend, Renderer_Backend, "renderer_backend"))
	if kind not_in device_export_kinds(device) {
		return {}, mln_gfx.error_unsupportedf("the Vulkan device exports no %s", mln_gfx.export_kind_debug_names[kind])
	}
	if producer not_in sync_kinds(device).producer {
		return {}, mln_gfx.error_unsupportedf("an exported image hands no frame over with %s", mln_gfx.sync_kind_debug_names[producer])
	}
	exporter = {
		depth     = ring.depth,
		allocator = context.allocator,
	}
	if ring.keep_depth {
		exported := kind in device_depth_export_kinds(device)
		format, found := depth_format(device, exported)
		if !found {
			return {}, mln_gfx.error_unsupported("the Vulkan device keeps no depth of an exported ring")
		}
		exporter.keeps = Kept_Depth{format, exported}
	}
	#partial switch kind {
	case .Dma_Buf:
		layout, found := dma_buf_layout(device, ring.dma_buf_formats[:])
		if !found {
			return {}, mln_gfx.error_unsupported("the Vulkan device exports a dmabuf of none of the formats")
		}
		layout.modifiers = slice.clone(layout.modifiers, exporter.allocator)
		layout.plane_counts = slice.clone(layout.plane_counts, exporter.allocator)
		exporter.layout = layout
	case .Opaque_Fd:
		exporter.layout = Export_Layout_Opaque_Fd{}
	case .Android_Hardware_Buffer:
		exporter.layout = Export_Layout_Hardware_Buffer{ring.android_hardware_buffer_usage}
	case .Dxgi_Shared_Handle:
		exporter.layout = Export_Layout_Dxgi{}
	case:
		return {}, mln_gfx.error_unsupportedf("the Vulkan device exports no %s", mln_gfx.export_kind_debug_names[kind])
	}
	return exporter, nil
}

@(private = "file")
vulkan_exporter_destroy :: proc(self: ^Vulkan_Exporter) {
	if layout, is_dma_buf := self.layout.(Export_Layout_Dma_Buf); is_dma_buf {
		delete(layout.modifiers, self.allocator)
		delete(layout.plane_counts, self.allocator)
	}
	self^ = {}
}

// Fails with `mln_gfx.Error_Kind.Failed` when Vulkan can't make the images.
//
// Returns memory from `allocator`; free with `exported_images_destroy` and
// `borrowed_images_destroy`.
@(private = "file")
vulkan_exporter_allocate :: proc(
	self: ^Vulkan_Exporter,
	backend: ^mln_gfx.Renderer_Backend,
	size: mln_gfx.Size,
	allocator: runtime.Allocator,
) -> (
	generation: Exported_Images,
	ring: Borrowed_Images,
	err: mln_gfx.Error,
) {
	device := renderer_backend_device(container_of(backend, Renderer_Backend, "renderer_backend"))
	extent := vk.Extent2D{size.width, size.height}
	generation = {
		device       = device_clone(device),
		images       = make([dynamic]Exported_Memory, 0, self.depth, allocator),
		depth_images = make([dynamic]Depth_Memory, allocator),
	}
	// A dmabuf's or hardware buffer's readers are outside the device, for which the
	// foreign queue family stands; another API of the driver is external.
	owner := Image_Owner.External
	#partial switch _ in self.layout {
	case Export_Layout_Dma_Buf, Export_Layout_Hardware_Buffer:
		if .Foreign_Queue_Family in device.shared.features {
			owner = .Foreign
		}
	}
	ring = {
		images       = make([dynamic]Borrowed_Image, 0, self.depth, allocator),
		size         = size,
		format       = export_layout_format(self.layout),
		final_layout = .GENERAL,
		owner        = owner,
	}
	defer if err != nil {
		borrowed_images_destroy(&ring)
		exported_images_destroy(&generation)
	}
	for _ in 0 ..< self.depth {
		image := exported_memory_make(device, extent, self.layout, {}, allocator) or_return
		append(&generation.images, image)
		append(&ring.images, Borrowed_Image{image.image, image.view})
	}
	if keeps, keeps_depth := self.keeps.?; keeps_depth {
		depth := Borrowed_Depth {
			images       = make([dynamic]Borrowed_Image, 0, self.depth, allocator),
			format       = keeps.format,
			final_layout = .GENERAL,
		}
		// `ring` owns the list, which stays in place: it has the room.
		ring.depth = depth
		for _ in 0 ..< self.depth {
			image := depth_memory_make(device, extent, keeps.format, keeps.exported, allocator) or_return
			append(&generation.depth_images, image)
			append(&depth.images, Borrowed_Image{image.image, image.view})
			ring.depth = depth
		}
	}
	return generation, ring, nil
}

// The images go once the frames that drew into them are done.
@(private = "file")
vulkan_exporter_release_images :: proc(gpu: ^mln_gfx.Gpu, images: Exported_Images) {
	gpu := container_of(gpu, Vulkan_Gpu, "gpu")
	vulkan_gpu_destroy_later(
		gpu,
		support.task_make(
			images,
			proc(images: ^Exported_Images, vulkan: ^Vulkan_Device) {},
			exported_images_destroy,
			gpu.allocator,
		),
	)
}

// The images of the frame at `slot`. Returns memory from `allocator`; the frame's
// handles are Borrowed: valid until `generation` is destroyed.
@(private = "file")
vulkan_exporter_frame :: proc(
	self: ^Vulkan_Exporter,
	generation: ^Exported_Images,
	images: ^Borrowed_Images,
	slot: int,
	allocator: runtime.Allocator,
) -> (
	frame: mln_gfx.Exported_Frame,
	ok: bool,
) {
	native :: proc(image: ^Dedicated_Image, format: vk.Format) -> mln_gfx.Native_Texture {
		return mln_gfx.Native_Texture_Vulkan {
			image = u64(image.image),
			view = u64(image.view),
			format = i32(format),
			layout = i32(vk.ImageLayout.GENERAL),
		}
	}
	if slot < 0 || slot >= len(generation.images) {
		return {}, false
	}
	image := &generation.images[slot]
	frame = {
		size    = images.size,
		image   = mln_gfx.exported_image_clone(&image.export, allocator),
		texture = native(&image.objects, images.format),
	}
	if slot < len(generation.depth_images) {
		depth := &generation.depth_images[slot]
		kept := mln_gfx.Frame_Depth {
			texture = native(&depth.objects, depth.format),
		}
		if export, exported := &depth.export.?; exported {
			kept.export = mln_gfx.exported_image_clone(export, allocator)
		}
		frame.depth = kept
	}
	return frame, true
}

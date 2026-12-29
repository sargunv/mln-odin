package mln_backends_vulkan

import "base:runtime"
import "core:fmt"
import mln_gfx "mln:gfx"
import "mln:support"
@(require) import "mln:sys/platform"
import vk "vendor:vulkan"

// A ring of the host's images that frames are drawn into and given back to the host,
// and the ring target's Vulkan part (`mln_gfx`'s ring.odin): the semaphores that the
// host waits on before it reads an image, and the host's syncs that the target waits
// for before it draws into an image the host read.

// One of the host's images, and a 2D view of it with one mip level and one layer.
Borrowed_Image :: struct {
	image: vk.Image, // Borrowed: valid until the ring lets go of it.
	view:  vk.ImageView, // Borrowed: as `image`.
}

// A ring of the host's images, all of `size` physical pixels and `format`, with
// `VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT`. Copy it with `borrowed_images_clone`; free it
// with `borrowed_images_destroy`.
Borrowed_Images :: struct {
	images:       [dynamic]Borrowed_Image, // Owned.
	size:         mln_gfx.Size,
	format:       vk.Format,
	// The layout that each frame leaves its image in.
	final_layout: vk.ImageLayout,
	owner:        Image_Owner,
	// The images that frames draw their depth and stencil into and store, or nil for
	// depth of the target's own, which frames discard.
	depth:        Maybe(Borrowed_Depth), // Owned.
}

// The host's depth and stencil images of a ring, one for the color image of each slot,
// of the ring's size, with `VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT`, and views of
// both aspects. They go to the ring's owner as its color images do.
Borrowed_Depth :: struct {
	images:       [dynamic]Borrowed_Image, // Owned.
	format:       vk.Format,
	// The layout that each frame leaves its depth image in.
	final_layout: vk.ImageLayout,
}

// The same images. Returns memory from `allocator`; free with
// `borrowed_images_destroy`.
@(require_results)
borrowed_images_clone :: proc(self: ^Borrowed_Images, allocator := context.allocator) -> Borrowed_Images {
	list :: proc(images: []Borrowed_Image, allocator: runtime.Allocator) -> [dynamic]Borrowed_Image {
		copied := make([dynamic]Borrowed_Image, 0, len(images), allocator)
		append(&copied, ..images)
		return copied
	}
	images := self^
	images.images = list(self.images[:], allocator)
	if depth, has_depth := &images.depth.?; has_depth {
		depth.images = list(depth.images[:], allocator)
	}
	return images
}

// The images stay the host's.
borrowed_images_destroy :: proc(self: ^Borrowed_Images) {
	delete(self.images)
	if depth, has_depth := &self.depth.?; has_depth {
		delete(depth.images)
	}
	self^ = {}
}

@(require_results)
borrowed_images_equal :: proc(a, b: ^Borrowed_Images) -> bool {
	list :: proc(a, b: []Borrowed_Image) -> bool {
		if len(a) != len(b) {
			return false
		}
		for image, i in a {
			if image != b[i] {
				return false
			}
		}
		return true
	}
	if !list(a.images[:], b.images[:]) ||
	   a.size != b.size ||
	   a.format != b.format ||
	   a.final_layout != b.final_layout ||
	   a.owner != b.owner {
		return false
	}
	x, a_depth := &a.depth.?
	y, b_depth := &b.depth.?
	if !a_depth || !b_depth {
		return a_depth == b_depth
	}
	return x.format == y.format && x.final_layout == y.final_layout && list(x.images[:], y.images[:])
}

// Checks what the images need of `device`.
//
// Fails with `mln_gfx.Error_Kind.Unsupported` for images that go to the foreign queue
// family on a device without `VK_EXT_queue_family_foreign`, or depth images of a format
// that the device draws no depth into, and with `mln_gfx.Error_Kind.Invalid_Argument`
// for a size that is zero or larger than the device's largest image, or for depth
// images that aren't one for each image.
borrowed_images_check :: proc(self: ^Borrowed_Images, device: ^Device) -> mln_gfx.Error {
	largest := device.shared.properties.limits.maxImageDimension2D
	width, height := self.size.width, self.size.height
	if width == 0 || height == 0 || width > largest || height > largest {
		return mln_gfx.error_invalid_argumentf(
			"a ring's images of %dx%d, where the Vulkan device's are 1 to %d on a side",
			width,
			height,
			largest,
		)
	}
	if self.owner == .Foreign && .Foreign_Queue_Family not_in device.shared.features {
		return mln_gfx.error_unsupported("the Vulkan device has no foreign queue family")
	}
	depth, has_depth := &self.depth.?
	if !has_depth {
		return nil
	}
	if len(depth.images) != len(self.images) {
		return mln_gfx.error_invalid_argument("a ring's depth images must be one for each of its images")
	}
	format, known := depth_stencil_format(depth.format)
	if !known || format not_in device_depth_stencil_formats(device) {
		return mln_gfx.error_unsupportedf("the Vulkan device draws no depth and stencil into %v", depth.format)
	}
	return nil
}

// A constant, which `VULKAN_RING_TABLE` embeds.
@(private = "file")
BORROWED_IMAGES_TABLE :: mln_gfx.Ring_Textures_VTable(Borrowed_Images, Borrowed_Image) {
	images = proc(images: ^Borrowed_Images) -> []Borrowed_Image {
		return images.images[:]
	},
	same_image = proc(a, b: ^Borrowed_Image) -> bool {
		return a.image == b.image
	},
	size = proc(images: ^Borrowed_Images) -> mln_gfx.Size {
		return images.size
	},
	has_depth = proc(images: ^Borrowed_Images) -> bool {
		return images.depth != nil
	},
	destroy = borrowed_images_destroy,
}

// Frames drawn into the host's images, each given back to the host. Make one with
// `mln_gfx.borrowed_target_make(vulkan_ring_type, ..)`; free it with
// `mln_gfx.borrowed_target_destroy`.
Borrowed_Target :: mln_gfx.Borrowed_Target(
	Vulkan_Ring,
	Borrowed_Images,
	Borrowed_Image,
	Vulkan_Ring_Wait,
	Vulkan_Ring_Handed,
)

// A `Borrowed_Target`'s part on Vulkan: the semaphores that its frames signal. A
// tear-down destroys them once the frames are done, and destroying the ring without one
// once the target waited for them.
Vulkan_Ring :: struct {
	device:           Device, // Owned.
	producer:         mln_gfx.Sync_Kind,
	has_depth:        bool,
	// The timeline that frames signal, for a producer that names a value; null for
	// another.
	timeline:         vk.Semaphore, // Owned.
	timeline_value:   u64,
	// What shares `timeline` with the host: the NT handle of a D3D12 fence, which is
	// Owned, or the `MTLSharedEvent` behind it, which is the timeline's. 0 for another
	// producer.
	shared_timeline:  u64,
	// The binary semaphore that frames signal, for a sync file producer; null for
	// another.
	export_semaphore: vk.Semaphore, // Owned.
}

// What the next frame drawn into a slot's image waits for: the host's reads of it.
@(private)
Vulkan_Ring_Wait :: struct {
	device:         Device, // Owned.
	semaphore:      vk.Semaphore, // Owned when `owns_semaphore`, else the host's.
	// The value of a timeline; nil for a binary semaphore, which holds a sync file.
	value:          Maybe(u64),
	// Whether the ring made the semaphore, to import the host's sync into.
	owns_semaphore: bool,
	stages:         vk.PipelineStageFlags,
}

// A frame hands the host nothing for the slot to keep, so no value of this is ever made.
@(private)
Vulkan_Ring_Handed :: struct {}

// A constant, which exported_target.odin's table embeds.
@(private)
VULKAN_RING_TABLE :: mln_gfx.Ring_Backend_VTable(
	Vulkan_Ring,
	Borrowed_Images,
	Borrowed_Image,
	Vulkan_Ring_Wait,
	Vulkan_Ring_Handed,
) {
	textures                    = BORROWED_IMAGES_TABLE,
	make                        = vulkan_ring_make,
	check_replacement           = vulkan_ring_check_replacement,
	targets                     = vulkan_ring_targets,
	import_                     = vulkan_ring_import,
	wait_for                    = vulkan_ring_wait_for,
	wait_before_using           = vulkan_ring_wait_before_using,
	take_waits_into_next_submit = vulkan_ring_take_waits_into_next_submit,
	forget_waits                = vulkan_ring_forget_waits,
	waited                      = vulkan_ring_waited,
	signal_after_next_submit    = vulkan_ring_signal_after_next_submit,
	producer_sync               = vulkan_ring_producer_sync,
	tear_down                   = vulkan_ring_tear_down,
	wait_for_frames             = vulkan_ring_wait_for_frames,
	forget                      = vulkan_ring_forget,
	destroy                     = vulkan_ring_destroy,
	destroy_wait                = vulkan_ring_wait_destroy,
}

@(private = "file", rodata)
vulkan_ring_table := VULKAN_RING_TABLE

// The `mln_gfx.Ring_Backend` of `Vulkan_Ring`, which `mln_gfx.borrowed_target_make`
// takes. Not written after start.
vulkan_ring_type := mln_gfx.Ring_Backend(
	Vulkan_Ring,
	Borrowed_Images,
	Borrowed_Image,
	Vulkan_Ring_Wait,
	Vulkan_Ring_Handed,
) {
	vtable = &vulkan_ring_table,
}

// Fails as `borrowed_images_check` does, with `mln_gfx.Error_Kind.Unsupported` for a
// producer kind that isn't one of `device_sync_kinds`'s, and with
// `mln_gfx.Error_Kind.Failed` when a Vulkan call fails.
@(private = "file")
vulkan_ring_make :: proc(
	backend: ^mln_gfx.Renderer_Backend,
	images: ^Borrowed_Images,
	producer: mln_gfx.Sync_Kind,
) -> (
	ring: Vulkan_Ring,
	err: mln_gfx.Error,
) {
	device := renderer_backend_device(container_of(backend, Renderer_Backend, "renderer_backend"))
	borrowed_images_check(images, device) or_return
	if producer not_in device_sync_kinds(device).producer {
		return {}, mln_gfx.error_unsupportedf("the Vulkan device can't hand frames over with %s", mln_gfx.sync_kind_debug_names[producer])
	}
	ring = {
		device    = device_clone(device),
		producer  = producer,
		has_depth = images.depth != nil,
	}
	if err = vulkan_ring_create_sync(&ring); err != nil {
		vulkan_ring_destroy(&ring)
	}
	return
}

// Makes what frames signal for the target's producer kind, which the device has.
@(private = "file")
vulkan_ring_create_sync :: proc(self: ^Vulkan_Ring) -> mln_gfx.Error {
	#partial switch self.producer {
	case .Vulkan_Timeline_Semaphore:
		self.timeline = semaphore_make(&self.device, "a timeline semaphore", timeline = true) or_return
	case .Sync_Fd:
		export := vk.ExportSemaphoreCreateInfo {
			sType       = .EXPORT_SEMAPHORE_CREATE_INFO,
			handleTypes = {.SYNC_FD},
		}
		self.export_semaphore = semaphore_make(&self.device, "an exportable semaphore", &export) or_return
	case .D3d12_Fence, .Metal_Shared_Event:
		return vulkan_ring_share_timeline(self)
	}
	return nil
}

// A semaphore, a timeline from zero when `timeline`, with the create info `next` in its
// chain. `name` is what it is in the error.
@(private)
@(require_results)
semaphore_make :: proc(
	device: ^Device,
	name: string,
	next: rawptr = nil,
	timeline := false,
) -> (
	semaphore: vk.Semaphore,
	err: mln_gfx.Error,
) {
	vulkan := device_vulkan(device)
	type := vk.SemaphoreTypeCreateInfo {
		sType         = .SEMAPHORE_TYPE_CREATE_INFO,
		pNext         = next,
		semaphoreType = .TIMELINE,
	}
	info := vk.SemaphoreCreateInfo {
		sType = .SEMAPHORE_CREATE_INFO,
		pNext = &type if timeline else next,
	}
	if result := vulkan.CreateSemaphore(vulkan.handle, &info, nil, &semaphore); result != .SUCCESS {
		return 0, mln_gfx.error_failedf("Failed to create %s: %s", name, result_string(result))
	}
	return semaphore, nil
}

// Destroys the semaphores that no tear-down took, which the target's frames are done
// with.
@(private = "file")
vulkan_ring_destroy :: proc(self: ^Vulkan_Ring) {
	vulkan := device_vulkan(&self.device)
	if self.timeline != 0 {
		vulkan.DestroySemaphore(vulkan.handle, self.timeline, nil)
	}
	if self.export_semaphore != 0 {
		vulkan.DestroySemaphore(vulkan.handle, self.export_semaphore, nil)
	}
	vulkan_ring_unshare_timeline(self)
	device_destroy(&self.device)
	self^ = {}
}

// Fails with `mln_gfx.Error_Kind.Unsupported` for another format, final layout or owner,
// or depth images of another format or final layout or where the ring has none, and as
// `borrowed_images_check` does.
@(private = "file")
vulkan_ring_check_replacement :: proc(
	self: ^Vulkan_Ring,
	current: ^Borrowed_Images,
	next: ^Borrowed_Images,
) -> mln_gfx.Error {
	if next.format != current.format || next.final_layout != current.final_layout || next.owner != current.owner {
		return mln_gfx.error_unsupported("a ring keeps its format, final layout and owner")
	}
	next_depth, next_has := next.depth.?
	current_depth, current_has := current.depth.?
	if next_has != current_has ||
	   next_depth.format != current_depth.format ||
	   next_depth.final_layout != current_depth.final_layout {
		return mln_gfx.error_unsupported("a ring keeps its depth images' format and final layout")
	}
	return borrowed_images_check(next, &self.device)
}

// Fails with `mln_gfx.Error_Kind.Unsupported` for a format that `Vulkan_Gpu` has no
// texture of.
@(private = "file")
vulkan_ring_targets :: proc(
	gpu: ^mln_gfx.Gpu,
	images: ^Borrowed_Images,
) -> (
	formats: mln_gfx.Target_Formats,
	err: mln_gfx.Error,
) {
	self := container_of(gpu, Vulkan_Gpu, "gpu")
	color, known := vulkan_gpu_texture_format(self, images.format)
	if !known {
		return {}, mln_gfx.error_unsupportedf("the Vulkan target draws into no %v", images.format)
	}
	formats.color = color
	if depth, has_depth := &images.depth.?; has_depth {
		if format, found := vulkan_gpu_texture_format(self, depth.format); found {
			formats.depth_stencil = format
		}
	} else {
		formats.depth_stencil = .Depth24_Plus_Stencil8
	}
	return formats, nil
}

@(private = "file")
vulkan_ring_import :: proc(
	gpu: ^mln_gfx.Gpu,
	images: ^Borrowed_Images,
	slot: int,
	depth: bool,
) -> (
	texture: mln_gfx.Texture_Id,
	err: mln_gfx.Gpu_Error,
) {
	release_to: Maybe(u32)
	switch images.owner {
	case .Graphics_Queue:
	case .External:
		release_to = vk.QUEUE_FAMILY_EXTERNAL
	case .Foreign:
		release_to = QUEUE_FAMILY_FOREIGN
	}
	ring, format, layout := images.images[:], images.format, images.final_layout
	if depth {
		depths, has_depth := &images.depth.?
		if !has_depth {
			return {}, mln_gfx.Gpu_Error_Invalid("the ring has no depth images")
		}
		ring, format, layout = depths.images[:], depths.format, depths.final_layout
	}
	if slot < 0 || slot >= len(ring) {
		return {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("the ring has no slot %d", slot))
	}
	return vulkan_gpu_import_image(
		container_of(gpu, Vulkan_Gpu, "gpu"),
		{
			image = ring[slot].image,
			view = ring[slot].view,
			format = format,
			size = images.size,
			usage = {render_target = true},
			layout = layout,
			release_to = release_to,
		},
	)
}

// Fails with `mln_gfx.Error_Kind.Failed` when the target can't wait for `consumer`, such
// as for a sync file Vulkan can't import, and with `mln_gfx.Error_Kind.Unsupported` for
// another kind than `device_sync_kinds`'s consumer kinds. The host's GPU may then still
// read the image. Takes ownership of `consumer`.
@(private = "file")
vulkan_ring_wait_for :: proc(
	self: ^Vulkan_Ring,
	gpu: ^mln_gfx.Gpu,
	consumer: mln_gfx.Consumer_Sync,
) -> (
	wait: Maybe(Vulkan_Ring_Wait),
	err: mln_gfx.Error,
) {
	consumer := consumer
	defer mln_gfx.consumer_sync_destroy(&consumer)
	sync_ := consumer.sync
	waiting := Vulkan_Ring_Wait {
		value  = sync_.value,
		stages = {.COLOR_ATTACHMENT_OUTPUT},
	}
	if self.has_depth {
		waiting.stages += {.EARLY_FRAGMENT_TESTS, .LATE_FRAGMENT_TESTS}
	}
	shared_timeline, shares_timelines := Maybe(mln_gfx.Sync_Kind)(SHARED_TIMELINE).?
	switch {
	case sync_.kind == .Cpu_Complete:
		return nil, nil
	case sync_.kind == .Queue_Order:
		// The host's reads went to the queue before the next frame, which waits for them
		// before it clears the image.
		if failed := vulkan_gpu_wait_for_queue(container_of(gpu, Vulkan_Gpu, "gpu")); failed != nil {
			return nil, mln_gfx.error_failedf("Waiting for the host's reads failed: %s", gpu_error_text(failed))
		}
		return nil, nil
	case sync_.kind == .Vulkan_Timeline_Semaphore:
		waiting.semaphore = vk.Semaphore(sync_.handle)
	case sync_.kind == .Sync_Fd && UNIX:
		waiting.semaphore = import_consumer_sync_file(&self.device, &consumer) or_return
		waiting.value = nil
		waiting.owns_semaphore = true
	case shares_timelines && sync_.kind == shared_timeline:
		waiting.semaphore = import_shared_timeline(&self.device, sync_.handle) or_return
		waiting.owns_semaphore = true
	case:
		return nil, mln_gfx.error_unsupportedf(
			"the Vulkan target waits for no %s",
			mln_gfx.sync_kind_debug_names[sync_.kind],
		)
	}
	waiting.device = device_clone(&self.device)
	return waiting, nil
}

// The host's sync file, imported into a new semaphore, which the caller destroys. Vulkan
// takes the file of `consumer` once the import succeeds.
@(private = "file")
@(require_results)
import_consumer_sync_file :: proc(
	device: ^Device,
	consumer: ^mln_gfx.Consumer_Sync,
) -> (
	semaphore: vk.Semaphore,
	err: mln_gfx.Error,
) {
	fd, has_file := consumer.sync_file.?
	if !has_file {
		return 0, mln_gfx.error_invalid_argument("a sync file release names no file")
	}
	functions, imports := &device.shared.semaphore_fd.?
	if !imports || functions.ImportSemaphoreFdKHR == nil {
		return 0, mln_gfx.error_failed("the Vulkan device imports no sync files")
	}
	semaphore = semaphore_make(device, "a semaphore") or_return
	vulkan := device_vulkan(device)
	if result := import_sync_file(vulkan, functions, semaphore, fd); result != .SUCCESS {
		vulkan.DestroySemaphore(vulkan.handle, semaphore, nil)
		return 0, mln_gfx.error_failedf("Failed to import the host's sync file: %s", result_string(result))
	}
	consumer.sync_file = nil
	return semaphore, nil
}

@(private = "file")
vulkan_ring_wait_before_using :: proc(
	gpu: ^mln_gfx.Gpu,
	texture: mln_gfx.Texture_Id,
	wait: ^Vulkan_Ring_Wait,
) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Vulkan_Gpu, "gpu")
	return vulkan_gpu_wait_before_using(self, texture, wait.semaphore, wait.value, wait.stages)
}

@(private = "file")
vulkan_ring_take_waits_into_next_submit :: proc(gpu: ^mln_gfx.Gpu, texture: mln_gfx.Texture_Id) {
	vulkan_gpu_take_waits_into_next_submit(container_of(gpu, Vulkan_Gpu, "gpu"), texture)
}

@(private = "file")
vulkan_ring_forget_waits :: proc(gpu: ^mln_gfx.Gpu, texture: mln_gfx.Texture_Id) -> bool {
	return vulkan_gpu_forget_waits(container_of(gpu, Vulkan_Gpu, "gpu"), texture)
}

// A semaphore of the ring's own goes once the submit is done.
@(private = "file")
vulkan_ring_waited :: proc(gpu: ^mln_gfx.Gpu, wait: Vulkan_Ring_Wait) {
	wait := wait
	if wait.owns_semaphore {
		destroy_semaphore_later(container_of(gpu, Vulkan_Gpu, "gpu"), wait.semaphore)
	}
	vulkan_ring_wait_destroy(&wait)
}

// No submit waits on the semaphore.
@(private = "file")
vulkan_ring_forget :: proc(wait: Vulkan_Ring_Wait) {
	wait := wait
	if wait.owns_semaphore {
		vulkan := device_vulkan(&wait.device)
		vulkan.DestroySemaphore(vulkan.handle, wait.semaphore, nil)
	}
	vulkan_ring_wait_destroy(&wait)
}

// Leaves the semaphore, which a submit may have taken, to `vulkan_ring_waited` and
// `vulkan_ring_forget`.
@(private = "file")
vulkan_ring_wait_destroy :: proc(wait: ^Vulkan_Ring_Wait) {
	device_destroy(&wait.device)
	wait^ = {}
}

// Destroys `semaphore` once the submits so far, and the next one, are done.
@(private = "file")
destroy_semaphore_later :: proc(gpu: ^Vulkan_Gpu, semaphore: vk.Semaphore) {
	vulkan_gpu_destroy_later(gpu, support.task_make(semaphore, proc(semaphore: ^vk.Semaphore, vulkan: ^Vulkan_Device) {
				vulkan.DestroySemaphore(vulkan.handle, semaphore^, nil)
			}, gpu.allocator))
}

@(private = "file")
vulkan_ring_signal_after_next_submit :: proc(self: ^Vulkan_Ring, gpu: ^mln_gfx.Gpu) {
	gpu := container_of(gpu, Vulkan_Gpu, "gpu")
	if self.timeline != 0 {
		self.timeline_value += 1
		vulkan_gpu_signal_after_next_submit(gpu, self.timeline, self.timeline_value)
	} else if self.export_semaphore != 0 {
		vulkan_gpu_signal_after_next_submit(gpu, self.export_semaphore, nil)
	}
}

@(private = "file")
vulkan_ring_producer_sync :: proc(
	self: ^Vulkan_Ring,
	gpu: ^mln_gfx.Gpu,
) -> (
	sync_: mln_gfx.Producer_Sync,
	handed: Maybe(Vulkan_Ring_Handed),
	ok: bool,
) {
	#partial switch self.producer {
	case .Vulkan_Timeline_Semaphore:
		return mln_gfx.Producer_Sync_Vulkan_Timeline{u64(self.timeline), self.timeline_value}, nil, true
	case .D3d12_Fence:
		handle := mln_gfx.Shared_Handle(self.shared_timeline)
		return mln_gfx.Producer_Sync_D3d12_Fence{handle, self.timeline_value}, nil, true
	case .Metal_Shared_Event:
		return mln_gfx.Producer_Sync_Metal_Shared_Event{self.shared_timeline, self.timeline_value}, nil, true
	case .Sync_Fd:
		when UNIX {
			sync_, ok = vulkan_ring_export_sync_file(self)
			return sync_, nil, ok
		}
	}
	return {}, nil, false
}

when UNIX {
	// Exports the sync file that the submitted frame signals.
	@(private = "file")
	vulkan_ring_export_sync_file :: proc(self: ^Vulkan_Ring) -> (sync_: mln_gfx.Producer_Sync, ok: bool) {
		functions := (&self.device.shared.semaphore_fd.?) or_return
		info := vk.SemaphoreGetFdInfoKHR {
			sType      = .SEMAPHORE_GET_FD_INFO_KHR,
			semaphore  = self.export_semaphore,
			handleType = {.SYNC_FD},
		}
		// The export unsignals the semaphore for the next frame.
		fd: i32
		result := functions.GetSemaphoreFdKHR(self.device.shared.device.handle, &info, &fd)
		if result != .SUCCESS {
			support.log_event(
				.Error,
				LOG_TARGET_RENDER,
				"Exporting a frame's sync file failed",
				{"error", result_string(result)},
			)
			return {}, false
		}
		// A semaphore that signaled already exports no descriptor: the frame is complete.
		if fd == -1 {
			return mln_gfx.Producer_Sync_Cpu_Complete{}, true
		}
		return mln_gfx.shared_fd_create(platform.FD(fd)), true
	}
}

// The semaphores go once the frames that signal them are done.
@(private = "file")
vulkan_ring_tear_down :: proc(self: ^Vulkan_Ring, gpu: ^mln_gfx.Gpu) {
	gpu := container_of(gpu, Vulkan_Gpu, "gpu")
	for semaphore in ([2]vk.Semaphore{self.timeline, self.export_semaphore}) {
		if semaphore != 0 {
			destroy_semaphore_later(gpu, semaphore)
		}
	}
	self.timeline, self.export_semaphore = 0, 0
}

// Waits for the work submitted to the device's queue.
@(private = "file")
vulkan_ring_wait_for_frames :: proc(self: ^Vulkan_Ring, what: string) {
	device_wait_idle(&self.device, what)
}

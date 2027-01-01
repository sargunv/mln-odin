package mln_backends_vulkan

import "core:fmt"
import "core:mem"
import "core:slice"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:sys/platform"
import vk "vendor:vulkan"

// The buffers, textures, samplers, bindings and geometry of a `Vulkan_Gpu`: making,
// writing and destroying them.

// The largest write that goes into the command buffer itself (`vkCmdUpdateBuffer`)
// rather than through a staging buffer.
@(private = "file")
MAX_INLINE_WRITE :: 65536

@(private)
vulkan_gpu_create_buffer :: proc(
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Buffer_Desc,
) -> (
	id: mln_gfx.Buffer_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Vulkan_Gpu, "gpu")
	usage: vk.BufferUsageFlags
	switch desc.usage {
	case .Vertex:
		usage = {.VERTEX_BUFFER}
		if self.caps.binds_vertex_buffers {
			// A shader may read a vertex buffer as a storage buffer.
			usage += {.STORAGE_BUFFER}
		}
	case .Index:
		usage = {.INDEX_BUFFER}
	case .Uniform:
		usage = {.UNIFORM_BUFFER}
	case .Storage:
		usage = {.STORAGE_BUFFER}
	}
	refused := mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s: Vulkan couldn't make the buffer", desc.label))
	WINDOWS_MAX :: 32
	if desc.size > u64(max(int)) / WINDOWS_MAX - u64(self.caps.buffer_offset_alignment) {
		return {}, refused
	}
	size := u64(mem.align_forward_uint(uint(max(desc.size, 4)), 4))
	vulkan := &self.device.shared.device
	made := Buffer {
		size  = size,
		usage = desc.usage,
	}
	ok: bool
	if desc.usage == .Uniform || desc.usage == .Storage {
		alignment := u64(self.caps.buffer_offset_alignment)
		windows := mln_gfx.window_ring_make_buffer(&self.windows, size, alignment, self.allocator)
		total := int(windows.stride) * self.windows.count
		made.allocation, ok = buffer_allocation_make(vulkan, &self.memory, total, usage, .Cpu_To_Gpu, desc.label)
		if !ok {
			mln_gfx.buffer_windows_destroy(&windows)
			return {}, refused
		}
		// The mapping holds every window, which nothing reads yet.
		mem.zero(made.allocation.mapped_buffer, total)
		made.windows = windows
	} else {
		usage += {.TRANSFER_DST}
		made.allocation, ok = buffer_allocation_make(vulkan, &self.memory, int(size), usage, .Gpu_Only, desc.label)
		if !ok {
			return {}, refused
		}
	}
	device_set_debug_name(&self.device, .BUFFER, u64(made.allocation.buffer), desc.label)
	return mln_gfx.slot_map_insert(&self.buffers, made), nil
}

@(private)
vulkan_gpu_write_buffer :: proc(
	gpu: ^mln_gfx.Gpu,
	buffer: mln_gfx.Buffer_Id,
	offset: u64,
	data: []u8,
) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Vulkan_Gpu, "gpu")
	entry := mln_gfx.slot_map_require(&self.buffers, buffer) or_return
	mln_gfx.check_write(offset, len(data), entry.size) or_return
	if len(data) == 0 {
		return nil
	}
	start := int(offset)
	if windows, windowed := &entry.windows.?; windowed {
		if mln_gfx.buffer_windows_matches(windows, start, data) {
			return nil
		}
		window := vulkan_gpu_open_window(self) or_return
		at, bytes_ := mln_gfx.window_ring_write(&self.windows, buffer, windows, window, start, data)
		copy_mapped(&entry.allocation, at, bytes_)
		return nil
	}
	vulkan := &self.device.shared.device
	uploads := vulkan_gpu_uploads(self) or_return
	// After the writes recorded before it to the buffer, which may overlap it. Writes
	// to other buffers don't.
	if entry.written == self.uploads_epoch {
		memory_barrier(vulkan, uploads, {.TRANSFER}, {.TRANSFER}, {.TRANSFER_WRITE}, {.TRANSFER_WRITE})
		self.uploads_epoch += 1
	}
	entry.written = self.uploads_epoch
	target := entry.allocation.buffer
	if len(data) <= MAX_INLINE_WRITE {
		// The write fits the buffer in multiples of 4.
		vulkan.CmdUpdateBuffer(uploads, target, vk.DeviceSize(offset), vk.DeviceSize(len(data)), raw_data(data))
		return nil
	}
	staging, from := vulkan_gpu_stage(self, data) or_return
	region := vk.BufferCopy {
		srcOffset = from,
		dstOffset = vk.DeviceSize(offset),
		size      = vk.DeviceSize(len(data)),
	}
	vulkan.CmdCopyBuffer(uploads, staging, target, 1, &region)
	return nil
}

@(private)
vulkan_gpu_create_texture :: proc(
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Texture_Desc,
) -> (
	id: mln_gfx.Texture_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Vulkan_Gpu, "gpu")
	sample_count := mln_gfx.check_samples(desc, self.caps.sample_counts) or_return
	mip_levels := mln_gfx.check_mips(desc) or_return
	format, usage := desc.format, desc.usage
	format_name := mln_gfx.texture_format_debug_names[format]
	vk_format := vulkan_gpu_vk_format(self, format)
	aspect := format_aspect(format)
	if usage.sampled && mln_gfx.texture_format_has_stencil(format) {
		return {}, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("sampling a %s texture", format_name))
	}
	is_depth := mln_gfx.texture_format_is_depth(format)
	vk_usage: vk.ImageUsageFlags
	features: vk.FormatFeatureFlags
	if usage.sampled {
		vk_usage += {.SAMPLED}
		if !is_depth {
			vk_usage += {.TRANSFER_DST}
		}
		features += {.SAMPLED_IMAGE}
	}
	if usage.render_target {
		if is_depth {
			vk_usage += {.DEPTH_STENCIL_ATTACHMENT}
			features += {.DEPTH_STENCIL_ATTACHMENT}
		} else {
			vk_usage += {.COLOR_ATTACHMENT}
			features += {.COLOR_ATTACHMENT}
		}
	}
	if usage.copy_src {
		vk_usage += {.TRANSFER_SRC}
	}
	if desc.mipmapped {
		// Each level is blitted from the one before.
		vk_usage += {.TRANSFER_SRC, .TRANSFER_DST}
		features += {.BLIT_SRC, .BLIT_DST, .SAMPLED_IMAGE_FILTER_LINEAR}
	}
	if vk_usage == {} {
		return {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s: a texture without a usage", desc.label))
	}
	if !(device_optimal_features(&self.device, vk_format) >= features) {
		return {}, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("%s textures for %v, %d levels", format_name, usage, mip_levels))
	}
	max_size, size := self.caps.max_texture_size, desc.size
	if size.width == 0 || size.height == 0 || size.width > max_size || size.height > max_size {
		return {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s: a texture of %dx%d", desc.label, size.width, size.height))
	}

	vulkan := &self.device.shared.device
	image_info := image_info_2d({size.width, size.height}, vk_format, vk_usage)
	image_info.mipLevels = mip_levels
	image_info.samples = vk_sample_count(sample_count)
	image: Image_Allocation
	ok: bool
	if usage.transient && self.lazily_allocated_memory {
		transient_info := image_info
		transient_info.usage += {.TRANSIENT_ATTACHMENT}
		image, ok = image_allocation_make_lazily_allocated(vulkan, &self.memory_properties, transient_info)
	}
	if !ok {
		image, ok = image_allocation_make(vulkan, &self.memory, image_info, .Gpu_Only, desc.label)
	}
	if !ok {
		return {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s: Vulkan couldn't make the texture", desc.label))
	}
	defer if err != nil {
		image_allocation_destroy(&image, vulkan, &self.memory)
	}
	if !image_allocation_create_view(&image, vulkan, vk_format, aspect, mip_levels) {
		return {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s: Vulkan couldn't make the texture's view", desc.label))
	}
	device_set_debug_name(&self.device, .IMAGE, u64(image.image), desc.label)

	layout := resting_layout(format, usage)
	uploads := vulkan_gpu_uploads(self) or_return
	dst_stage, dst_access := texture_dst_sync(format, usage, desc.mipmapped)
	transition_image(
		vulkan,
		uploads,
		image.image,
		mip_levels_range(aspect, 0, mip_levels),
		{
			old_layout = .UNDEFINED,
			new_layout = layout,
			dst_access = dst_access,
			src_stage = {.TOP_OF_PIPE},
			dst_stage = dst_stage,
		},
	)
	return mln_gfx.slot_map_insert(
			&self.textures,
			Texture {
				image = image,
				format = format,
				vk_format = vk_format,
				size = size,
				usage = usage,
				aspect = aspect,
				mipmapped = desc.mipmapped,
				mip_levels = mip_levels,
				sample_count = sample_count,
				layout = layout,
				waits = make([dynamic]Texture_Wait, self.allocator),
			},
		),
		nil
}

@(private)
vulkan_gpu_write_texture :: proc(
	gpu: ^mln_gfx.Gpu,
	texture: mln_gfx.Texture_Id,
	region: mln_gfx.Texture_Region,
	data: []u8,
) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Vulkan_Gpu, "gpu")
	region := region
	entry := mln_gfx.slot_map_require(&self.textures, texture) or_return
	if !entry.usage.sampled {
		return mln_gfx.Gpu_Error_Invalid("a write to a texture that isn't sampled")
	}
	if _, is_video := entry.image.(Image_Video); is_video {
		return mln_gfx.Gpu_Error_Invalid("a write to a video frame's plane")
	}
	mln_gfx.texture_region_write_bytes_per_row(&region, entry.size, entry.format, data) or_return
	if len(data) == 0 {
		return nil
	}
	uploads := vulkan_gpu_uploads(self) or_return
	staging, from := vulkan_gpu_stage(self, data) or_return

	vulkan := &self.device.shared.device
	image := image_handle(&entry.image)
	range := mip_levels_range(entry.aspect, 0, 1)
	transition_image(
		vulkan,
		uploads,
		image,
		range,
		{entry.layout, .TRANSFER_DST_OPTIMAL, {.TRANSFER_WRITE}, {.TRANSFER_WRITE}, {.TRANSFER}, {.TRANSFER}},
	)
	copy_ := vk.BufferImageCopy {
		bufferOffset     = from,
		imageSubresource = mip_level_layers(entry.aspect, 0),
		imageOffset      = {i32(region.x), i32(region.y), 0},
		imageExtent      = {region.size.width, region.size.height, 1},
	}
	vulkan.CmdCopyBufferToImage(uploads, staging, image, .TRANSFER_DST_OPTIMAL, 1, &copy_)
	transition_image(
		vulkan,
		uploads,
		image,
		range,
		{.TRANSFER_DST_OPTIMAL, entry.layout, {.TRANSFER_WRITE}, {}, {.TRANSFER}, {.TRANSFER}},
	)
	return nil
}

@(private)
vulkan_gpu_copy_texture :: proc(
	gpu: ^mln_gfx.Gpu,
	texture: mln_gfx.Texture_Id,
	source: mln_gfx.Copy_Source,
	regions: []mln_gfx.Texture_Copy,
) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Vulkan_Gpu, "gpu")
	if self.pass != nil {
		return mln_gfx.open_pass("copying an image")
	}
	switch from in source {
	case mln_gfx.Texture_Id:
		return vulkan_gpu_copy_own_texture(self, texture, from, regions)
	case ^mln_gfx.Gpu_Image:
		return vulkan_gpu_copy_image(self, texture, from, regions)
	}
	return nil
}

// Copies `regions` from `source`, a texture of the backend's, after the passes that the
// frame has recorded.
@(private = "file")
vulkan_gpu_copy_own_texture :: proc(
	self: ^Vulkan_Gpu,
	destination, source: mln_gfx.Texture_Id,
	regions: []mln_gfx.Texture_Copy,
) -> mln_gfx.Gpu_Error {
	src := mln_gfx.slot_map_require(&self.textures, source) or_return
	dst := mln_gfx.slot_map_require(&self.textures, destination) or_return
	if _, is_video := dst.image.(Image_Video); is_video {
		return mln_gfx.Gpu_Error_Invalid("a write to a video frame's plane")
	}
	from, to := image_handle(&src.image), image_handle(&dst.image)
	if from == to ||
	   !src.usage.copy_src ||
	   !dst.usage.sampled ||
	   src.format != .Rgba8_Unorm ||
	   dst.format != .Rgba8_Unorm {
		return mln_gfx.Gpu_Error_Invalid("incompatible Vulkan texture copy")
	}
	layers, range := mip_level_layers({.COLOR}, 0), mip_levels_range({.COLOR}, 0, 1)
	copies := make([]vk.ImageCopy, len(regions), context.temp_allocator)
	for &copy_, i in regions {
		mln_gfx.texture_copy_validate(&copy_, src.size, dst.size) or_return
		copies[i] = image_copy(copy_, layers)
	}
	if len(copies) == 0 {
		return nil
	}
	src_layout, dst_layout := src.layout, dst.layout
	frame := vulkan_gpu_frame(self) or_return
	acquired := vulkan_gpu_acquire(self, frame, {{source, true}})
	vulkan_gpu_take_waits(self, source, acquired)
	vulkan := &self.device.shared.device
	EVERY :: vk.AccessFlags{.MEMORY_READ, .MEMORY_WRITE}
	FROM :: vk.ImageLayout.TRANSFER_SRC_OPTIMAL
	TO :: vk.ImageLayout.TRANSFER_DST_OPTIMAL
	transition_image(
		vulkan,
		frame,
		from,
		range,
		{src_layout, FROM, EVERY, {.TRANSFER_READ}, {.ALL_COMMANDS}, {.TRANSFER}},
	)
	transition_image(
		vulkan,
		frame,
		to,
		range,
		{dst_layout, TO, EVERY, {.TRANSFER_WRITE}, {.ALL_COMMANDS}, {.TRANSFER}},
	)
	vulkan.CmdCopyImage(frame, from, FROM, to, TO, u32(len(copies)), raw_data(copies))
	transition_image(
		vulkan,
		frame,
		from,
		range,
		{FROM, src_layout, {.TRANSFER_READ}, EVERY, {.TRANSFER}, {.ALL_COMMANDS}},
	)
	transition_image(
		vulkan,
		frame,
		to,
		range,
		{TO, dst_layout, {.TRANSFER_WRITE}, EVERY, {.TRANSFER}, {.ALL_COMMANDS}},
	)
	return nil
}

@(private = "file")
image_copy :: proc(region: mln_gfx.Texture_Copy, layers: vk.ImageSubresourceLayers) -> vk.ImageCopy {
	from := region.source
	return {
		srcSubresource = layers,
		srcOffset = {i32(from.x), i32(from.y), 0},
		dstSubresource = layers,
		dstOffset = {i32(region.x), i32(region.y), 0},
		extent = {from.size.width, from.size.height, 1},
	}
}

@(private = "file")
vulkan_gpu_copy_image :: proc(
	self: ^Vulkan_Gpu,
	texture: mln_gfx.Texture_Id,
	source: ^mln_gfx.Gpu_Image,
	regions: []mln_gfx.Texture_Copy,
) -> (
	err: mln_gfx.Gpu_Error,
) {
	dst := mln_gfx.slot_map_require(&self.textures, texture) or_return
	if _, is_video := dst.image.(Image_Video); is_video {
		return mln_gfx.Gpu_Error_Invalid("a write to a video frame's plane")
	}
	if !dst.usage.sampled || dst.format != .Rgba8_Unorm {
		return mln_gfx.Gpu_Error_Invalid("incompatible Vulkan image destination")
	}
	image := image_handle(&dst.image)

	// Checked before anything is recorded or imported, so that a failure leaves
	// nothing behind.
	vulkan := &self.device.shared.device
	hardware_buffer := mln_gfx.gpu_image_downcast(source, mln_gfx.Hardware_Buffer_Image)
	src: Vulkan_Image // Borrowed: valid while `source` is.
	if hardware_buffer != nil {
		// Its image is imported below, and its producer is outside the device.
		src = {
			size   = hardware_buffer.size,
			layout = .GENERAL,
			owner  = .Foreign,
		}
		if file, waits := hardware_buffer.sync_file.?; waits {
			src.ready = Vulkan_Ready_Sync_Fd(file)
		}
	} else {
		own := mln_gfx.gpu_image_downcast(source, Vulkan_Image)
		if own == nil {
			return mln_gfx.Gpu_Error_Unsupported("expected a Vulkan image or an Android hardware buffer")
		}
		src = own^
		if src.device != vulkan.handle || src.image == image || src.image == 0 {
			return mln_gfx.Gpu_Error_Invalid("incompatible Vulkan image")
		}
	}
	queue_family := self.device.shared.queue_family_index
	owner_family: Maybe(u32)
	switch src.owner {
	case .Graphics_Queue:
	case .External:
		owner_family = vk.QUEUE_FAMILY_EXTERNAL
	case .Foreign:
		owned := .Foreign_Queue_Family in self.device.shared.features
		owner_family = QUEUE_FAMILY_FOREIGN if owned else vk.QUEUE_FAMILY_EXTERNAL
	}
	layers := mip_level_layers(dst.aspect, 0)
	copies := make([]vk.ImageCopy, len(regions), context.temp_allocator)
	for &copy_, i in regions {
		mln_gfx.texture_copy_validate(&copy_, src.size, dst.size) or_return
		copies[i] = image_copy(copy_, layers)
	}
	if len(copies) == 0 {
		return nil
	}

	uploads := vulkan_gpu_uploads(self) or_return
	imported: vk.Semaphore
	imported_image: Dedicated_Image
	defer if err != nil && imported_image.device != nil {
		dedicated_image_destroy(&imported_image)
	}
	if hardware_buffer != nil {
		import_err: mln_gfx.Error
		imported_image, import_err = hardware_buffer_copy_source(&self.device, hardware_buffer)
		if import_err != nil {
			if import_err.kind == .Unsupported {
				return mln_gfx.Gpu_Error_Unsupported(import_err.message)
			}
			return mln_gfx.Gpu_Error_Invalid(import_err.message)
		}
		src.image = imported_image.image
	}
	ready_stages := vk.PipelineStageFlags{.TRANSFER} if owner_family == nil else {.ALL_COMMANDS}
	switch ready in src.ready {
	case Vulkan_Ready_Timeline_Semaphore:
		if ready.semaphore != 0 {
			self.timeline = true
			append(&self.waits, Submit_Semaphore{ready.semaphore, ready.value, ready_stages})
		}
	case Vulkan_Ready_Sync_Fd:
		// Duplicated, so that each copy of the image can wait for it.
		fd, dup_err := platform.fd_clone(platform.FD(ready))
		if dup_err != platform.NO_ERROR {
			text := os_error_text(dup_err)
			return mln_gfx.Gpu_Error_Invalid(fmt.tprintf("duplicating sync fd failed: %s", text))
		}
		imported = vulkan_gpu_import_sync_fd(self, fd) or_return
		append(&self.waits, Submit_Semaphore{imported, 0, ready_stages})
	}

	range := mip_levels_range(dst.aspect, 0, 1)
	acquire := vk.ImageMemoryBarrier {
		sType               = .IMAGE_MEMORY_BARRIER,
		dstAccessMask       = {.TRANSFER_READ},
		oldLayout           = src.layout,
		newLayout           = .TRANSFER_SRC_OPTIMAL,
		dstQueueFamilyIndex = queue_family,
		image               = src.image,
		subresourceRange    = range,
	}
	if family, owned := owner_family.?; owned {
		acquire.srcQueueFamilyIndex = family
		image_barriers(vulkan, uploads, {.TOP_OF_PIPE}, {.TRANSFER}, {acquire})
	} else if src.layout != .TRANSFER_SRC_OPTIMAL {
		transition_image(
			vulkan,
			uploads,
			src.image,
			range,
			{src.layout, .TRANSFER_SRC_OPTIMAL, {.MEMORY_WRITE}, {.TRANSFER_READ}, {.ALL_COMMANDS}, {.TRANSFER}},
		)
	}
	transition_image(
		vulkan,
		uploads,
		image,
		range,
		{dst.layout, .TRANSFER_DST_OPTIMAL, {.TRANSFER_WRITE}, {.TRANSFER_WRITE}, {.TRANSFER}, {.TRANSFER}},
	)
	// The host keeps the source and allows transfer reads of it (`vulkan_image_make`).
	vulkan.CmdCopyImage(
		uploads,
		src.image,
		.TRANSFER_SRC_OPTIMAL,
		image,
		.TRANSFER_DST_OPTIMAL,
		u32(len(copies)),
		raw_data(copies),
	)
	if family, owned := owner_family.?; owned {
		release := vk.ImageMemoryBarrier {
			sType               = .IMAGE_MEMORY_BARRIER,
			srcAccessMask       = {.TRANSFER_READ},
			oldLayout           = .TRANSFER_SRC_OPTIMAL,
			newLayout           = src.layout,
			srcQueueFamilyIndex = queue_family,
			dstQueueFamilyIndex = family,
			image               = src.image,
			subresourceRange    = range,
		}
		image_barriers(vulkan, uploads, {.TRANSFER}, {.BOTTOM_OF_PIPE}, {release})
	} else if src.layout != .TRANSFER_SRC_OPTIMAL {
		transition_image(
			vulkan,
			uploads,
			src.image,
			range,
			{.TRANSFER_SRC_OPTIMAL, src.layout, {.TRANSFER_READ}, {}, {.TRANSFER}, {.BOTTOM_OF_PIPE}},
		)
	}
	transition_image(
		vulkan,
		uploads,
		image,
		range,
		{.TRANSFER_DST_OPTIMAL, dst.layout, {.TRANSFER_WRITE}, {}, {.TRANSFER}, {.TRANSFER}},
	)
	// What the copy uses until its submission is done.
	Lease :: struct {
		source:    ^mln_gfx.Gpu_Image, // Strong.
		semaphore: vk.Semaphore, // Owned; null for none.
		image:     Dedicated_Image, // Owned: a hardware buffer's; zero for none.
	}
	end_lease :: proc(lease: ^Lease, device: ^Vulkan_Device) {
		if lease.semaphore != 0 {
			device.DestroySemaphore(device.handle, lease.semaphore, nil)
		}
		if lease.image.device != nil {
			dedicated_image_destroy(&lease.image)
		}
	}
	release_lease :: proc(lease: ^Lease) {
		support.arc_release(lease.source)
	}
	lease := Lease{support.arc_clone(source), imported, imported_image}
	vulkan_gpu_destroy_later(self, support.task_make(lease, end_lease, release_lease, self.allocator))
	return nil
}

// A binary semaphore of the sync file `fd`, which the caller destroys. Takes
// ownership of `fd`.
@(private = "file")
vulkan_gpu_import_sync_fd :: proc(
	self: ^Vulkan_Gpu,
	fd: platform.FD,
) -> (
	semaphore: vk.Semaphore,
	err: mln_gfx.Gpu_Error,
) {
	defer if err != nil {
		platform.fd_close(fd)
	}
	semaphore_fd, imports := &self.device.shared.semaphore_fd.?
	if !imports {
		return 0, mln_gfx.Gpu_Error_Unsupported("the Vulkan device imports no sync file descriptors")
	}
	vulkan := &self.device.shared.device
	create_info := vk.SemaphoreCreateInfo {
		sType = .SEMAPHORE_CREATE_INFO,
	}
	result := vulkan.CreateSemaphore(vulkan.handle, &create_info, nil, &semaphore)
	vk_error(
		"creating a sync-fd semaphore",
		device_note_loss(&self.device, "creating a sync-fd semaphore", result),
	) or_return
	result = import_sync_file(vulkan, semaphore_fd, semaphore, fd)
	if device_note_loss(&self.device, "importing a sync file descriptor", result) != .SUCCESS {
		vulkan.DestroySemaphore(vulkan.handle, semaphore, nil)
		return 0, vk_error("importing a sync file descriptor", result)
	}
	return semaphore, nil
}

// Has `semaphore`, which is unsignaled, take the state of the sync file `fd` for its
// next wait. Vulkan takes ownership of `fd` on success.
@(private)
@(require_results)
import_sync_file :: proc(
	device: ^Vulkan_Device,
	functions: ^Semaphore_Fd_Device,
	semaphore: vk.Semaphore,
	fd: platform.FD,
) -> vk.Result {
	info := vk.ImportSemaphoreFdInfoKHR {
		sType      = .IMPORT_SEMAPHORE_FD_INFO_KHR,
		semaphore  = semaphore,
		flags      = {.TEMPORARY},
		handleType = {.SYNC_FD},
		fd         = i32(fd),
	}
	return functions.ImportSemaphoreFdKHR(device.handle, &info)
}

// Blits each level from the one before, in the frame's commands.
@(private)
vulkan_gpu_generate_mipmaps :: proc(gpu: ^mln_gfx.Gpu, texture: mln_gfx.Texture_Id) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Vulkan_Gpu, "gpu")
	if self.pass != nil {
		return mln_gfx.open_pass("generating mips")
	}
	entry := mln_gfx.slot_map_require(&self.textures, texture) or_return
	if !entry.mipmapped {
		return mln_gfx.Gpu_Error_Invalid("generating the mips of a texture without them")
	}
	if entry.mip_levels == 1 {
		return nil
	}
	frame := vulkan_gpu_frame(self) or_return
	vulkan := &self.device.shared.device
	image := image_handle(&entry.image)
	barrier :: proc(
		image: vk.Image,
		range: vk.ImageSubresourceRange,
		old_layout, new_layout: vk.ImageLayout,
		src_access, dst_access: vk.AccessFlags,
	) -> vk.ImageMemoryBarrier {
		return {
			sType = .IMAGE_MEMORY_BARRIER,
			srcAccessMask = src_access,
			dstAccessMask = dst_access,
			oldLayout = old_layout,
			newLayout = new_layout,
			srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
			dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
			image = image,
			subresourceRange = range,
		}
	}
	// The corners of a level.
	extent :: proc(size: mln_gfx.Size, level: u32) -> [2]vk.Offset3D {
		return {{}, {i32(max(size.width >> level, 1)), i32(max(size.height >> level, 1)), 1}}
	}
	SHADER_STAGES :: vk.PipelineStageFlags{.VERTEX_SHADER, .FRAGMENT_SHADER}
	COLOR :: vk.ImageAspectFlags{.COLOR}
	count := entry.mip_levels
	// After the passes that drew level 0 and the shaders that read any level, level 0
	// is the first blit's source and the others its destinations.
	first := [2]vk.ImageMemoryBarrier {
		barrier(
			image,
			mip_levels_range(COLOR, 0, 1),
			entry.layout,
			.TRANSFER_SRC_OPTIMAL,
			{.COLOR_ATTACHMENT_WRITE, .TRANSFER_WRITE},
			{.TRANSFER_READ},
		),
		barrier(
			image,
			mip_levels_range(COLOR, 1, count - 1),
			entry.layout,
			.TRANSFER_DST_OPTIMAL,
			{},
			{.TRANSFER_WRITE},
		),
	}
	image_barriers(vulkan, frame, SHADER_STAGES + {.COLOR_ATTACHMENT_OUTPUT, .TRANSFER}, {.TRANSFER}, first[:])
	for level in 1 ..< count {
		blit := vk.ImageBlit {
			srcSubresource = mip_level_layers(COLOR, level - 1),
			srcOffsets     = extent(entry.size, level - 1),
			dstSubresource = mip_level_layers(COLOR, level),
			dstOffsets     = extent(entry.size, level),
		}
		vulkan.CmdBlitImage(frame, image, .TRANSFER_SRC_OPTIMAL, image, .TRANSFER_DST_OPTIMAL, 1, &blit, .LINEAR)
		written := barrier(
			image,
			mip_levels_range(COLOR, level, 1),
			.TRANSFER_DST_OPTIMAL,
			.TRANSFER_SRC_OPTIMAL,
			{.TRANSFER_WRITE},
			{.TRANSFER_READ},
		)
		image_barriers(vulkan, frame, {.TRANSFER}, {.TRANSFER}, {written})
	}
	last := barrier(
		image,
		mip_levels_range(COLOR, 0, count),
		.TRANSFER_SRC_OPTIMAL,
		entry.layout,
		{.TRANSFER_WRITE},
		{.SHADER_READ},
	)
	image_barriers(vulkan, frame, {.TRANSFER}, SHADER_STAGES, {last})
	forget_texture_id(&self.pending_vertex_sync, texture)
	return nil
}

@(private)
vulkan_gpu_create_sampler :: proc(
	gpu: ^mln_gfx.Gpu,
	state: mln_gfx.Sampler_State,
) -> (
	id: mln_gfx.Sampler_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Vulkan_Gpu, "gpu")
	shared := self.device.shared
	filter := vk.Filter.NEAREST
	if state.filter == .Linear && (state.compare == nil || self.depth16_linear_filtering) {
		filter = .LINEAR
	}
	address_mode :: proc(wrap: mln_gfx.Texture_Wrap_Type) -> vk.SamplerAddressMode {
		return .REPEAT if wrap == .Repeat else .CLAMP_TO_EDGE
	}
	mipmapped := mln_gfx.sampler_state_uses_mipmaps(state)
	create_info := vk.SamplerCreateInfo {
		sType        = .SAMPLER_CREATE_INFO,
		magFilter    = filter,
		minFilter    = filter,
		mipmapMode   = .LINEAR if mipmapped else .NEAREST,
		addressModeU = address_mode(state.wrap_u),
		addressModeV = address_mode(state.wrap_v),
		addressModeW = .CLAMP_TO_EDGE,
		// Without mips, level 0 only.
		maxLod       = vk.LOD_CLAMP_NONE if mipmapped else 0,
	}
	if anisotropy := mln_gfx.sampler_state_anisotropy(state);
	   anisotropy > 1 && shared.enabled_features.samplerAnisotropy {
		create_info.anisotropyEnable = true
		create_info.maxAnisotropy = min(shared.properties.limits.maxSamplerAnisotropy, f32(anisotropy))
	}
	if compare, compares := state.compare.?; compares {
		create_info.compareEnable = true
		create_info.compareOp = COMPARE_OPS[compare]
	}
	sampler: vk.Sampler
	vk_error("sampler", shared.device.CreateSampler(shared.device.handle, &create_info, nil, &sampler)) or_return
	return mln_gfx.slot_map_insert(&self.samplers, Sampler{sampler, state.compare != nil}), nil
}

// The bytes of `resources`, by which sets of equal resources are found.
@(private = "file")
set_resources_key :: proc(resources: []Set_Resource) -> string {
	return string(slice.to_bytes(resources))
}

@(private)
descriptor_set_free :: proc(self: ^Descriptor_Set, allocator := context.allocator) {
	delete(self.resources, allocator)
	delete(self.sets)
	free(self, allocator)
}

@(private = "file")
find_resource :: proc(resources: []Set_Resource, binding: u32) -> ^Set_Resource {
	for &resource in resources {
		if resource.binding == binding {
			return &resource
		}
	}
	return nil
}

// Takes a share of the descriptor set of `resources`, which live bindings share, made
// on first use. `vulkan_gpu_release_set` gives it back.
@(private = "file")
vulkan_gpu_take_set :: proc(
	self: ^Vulkan_Gpu,
	kind: mln_gfx.Descriptor_Set_Type,
	resources: []Set_Resource,
) -> (
	shared_set: ^Descriptor_Set,
	err: mln_gfx.Gpu_Error,
) {
	if made, ok := self.descriptor_sets[kind][set_resources_key(resources)]; ok {
		made.users += 1
		return made, nil
	}

	// A descriptor of the set, in binding order.
	Descriptor :: struct {
		binding: u32,
		type:    vk.DescriptorType,
		image:   vk.DescriptorImageInfo,
		buffer:  vk.DescriptorBufferInfo,
		// The bytes between the windows of the buffer, 0 for one without.
		stride:  u64,
	}
	MAX_DESCRIPTORS :: max(2 * mln_gfx.MAX_TEXTURES, MAX_BUFFER_BINDINGS)
	descriptors: [dynamic; MAX_DESCRIPTORS]Descriptor
	windowed: bool
	if kind == .Drawable_Image {
		for i in 0 ..< mln_gfx.MAX_TEXTURES {
			slot := mln_gfx.Texture_Slot(i)
			image := Descriptor {
				binding = mln_gfx.image_texture_binding(slot),
				type = .SAMPLED_IMAGE,
				image = {imageView = self.placeholder_image.image_view, imageLayout = .SHADER_READ_ONLY_OPTIMAL},
			}
			if resource := find_resource(resources, image.binding); resource != nil {
				texture := mln_gfx.slot_map_require(&self.textures, mln_gfx.Texture_Id(resource.id)) or_return
				image.image = {
					imageView   = image_view(&texture.image),
					imageLayout = texture.layout,
				}
			}
			sampler := Descriptor {
				binding = mln_gfx.image_sampler_binding(slot),
				type = .SAMPLER,
				image = {sampler = self.placeholder_sampler},
			}
			if resource := find_resource(resources, sampler.binding); resource != nil {
				entry := mln_gfx.slot_map_require(&self.samplers, mln_gfx.Sampler_Id(resource.id)) or_return
				sampler.image.sampler = entry.sampler
			}
			append(&descriptors, image, sampler)
		}
	} else {
		shape := buffer_shape(kind, self.caps.binds_vertex_buffers)
		for binding in 0 ..< mln_gfx.buffer_set_shape_len(shape) {
			descriptor := Descriptor {
				binding = u32(binding),
				type = .STORAGE_BUFFER if mln_gfx.buffer_set_shape_is_storage(shape, binding) else .UNIFORM_BUFFER,
				buffer = {buffer = self.placeholder_buffer.buffer, range = vk.DeviceSize(vk.WHOLE_SIZE)},
			}
			if resource := find_resource(resources, u32(binding)); resource != nil {
				buffer := mln_gfx.slot_map_require(&self.buffers, mln_gfx.Buffer_Id(resource.id)) or_return
				expected := mln_gfx.Buffer_Usage.Vertex
				if binding < shape.storage {
					expected = .Storage
				} else if binding < shape.storage + shape.uniform {
					expected = .Uniform
				}
				if buffer.usage != expected {
					return nil, mln_gfx.Gpu_Error_Invalid(
						fmt.tprintf("a %v buffer bound where the shader reads a %v buffer", buffer.usage, expected),
					)
				}
				if windows, has_windows := &buffer.windows.?; has_windows {
					descriptor.stride = windows.stride
					windowed = true
				}
				descriptor.buffer = {
					buffer = buffer.allocation.buffer,
					offset = vk.DeviceSize(resource.offset),
					range  = vk.DeviceSize(resource.size),
				}
			}
			append(&descriptors, descriptor)
		}
	}

	vulkan := &self.device.shared.device
	pool := &self.descriptor_pools[kind]
	windows := self.windows.count if windowed else 1
	sets := make([dynamic]Pooled_Set, 0, windows, self.allocator)
	for window in 0 ..< windows {
		set, pool_index, ok := descriptor_pool_growable_allocate(pool, vulkan, self.set_layouts[kind])
		if !ok {
			for made in sets {
				descriptor_pool_growable_give_back(pool, made.pool, made.set)
			}
			delete(sets)
			return nil, mln_gfx.Gpu_Error_Invalid("Vulkan couldn't allocate a descriptor set")
		}
		writes: [dynamic; MAX_DESCRIPTORS]vk.WriteDescriptorSet
		for &descriptor in descriptors {
			write := vk.WriteDescriptorSet {
				sType           = .WRITE_DESCRIPTOR_SET,
				dstSet          = set,
				dstBinding      = descriptor.binding,
				descriptorCount = 1,
				descriptorType  = descriptor.type,
			}
			if kind == .Drawable_Image {
				write.pImageInfo = &descriptor.image
			} else {
				if window > 0 {
					descriptor.buffer.offset += vk.DeviceSize(descriptor.stride)
				}
				write.pBufferInfo = &descriptor.buffer
			}
			append(&writes, write)
		}
		vulkan.UpdateDescriptorSets(vulkan.handle, u32(len(writes)), raw_data(writes[:]), 0, nil)
		append(&sets, Pooled_Set{set, pool_index})
	}
	shared_set = new_clone(
		Descriptor_Set{kind = kind, resources = slice.clone(resources, self.allocator), sets = sets, users = 1},
		self.allocator,
	)
	self.descriptor_sets[kind][set_resources_key(shared_set.resources)] = shared_set
	return shared_set, nil
}

// Gives back a share of `set`: a set that no live bindings share goes back to its pool
// once the submits that may use it have finished.
@(private = "file")
vulkan_gpu_release_set :: proc(self: ^Vulkan_Gpu, set: ^Descriptor_Set) {
	set.users -= 1
	if set.users > 0 {
		return
	}
	delete_key(&self.descriptor_sets[set.kind], set_resources_key(set.resources))
	for pooled in set.sets {
		vulkan_gpu_discard(self, Garbage_Descriptor_Set{set.kind, pooled})
	}
	descriptor_set_free(set, self.allocator)
}

// Gives back the shares of `sets`, nil for none.
@(private = "file")
vulkan_gpu_release_sets :: proc(self: ^Vulkan_Gpu, sets: [mln_gfx.Descriptor_Set_Type]^Descriptor_Set) {
	for set in sets {
		if set != nil {
			vulkan_gpu_release_set(self, set)
		}
	}
}

// Takes a share of each descriptor set of `shader` that binds what `desc` binds, for
// `vulkan_gpu_release_sets`.
@(private = "file")
vulkan_gpu_take_sets :: proc(
	self: ^Vulkan_Gpu,
	shader: ^Shader,
	desc: ^mln_gfx.Bindings_Desc,
) -> (
	sets: [mln_gfx.Descriptor_Set_Type]^Descriptor_Set,
	err: mln_gfx.Gpu_Error,
) {
	defer if err != nil {
		vulkan_gpu_release_sets(self, sets)
		sets = {}
	}
	unbound :: proc(name: string, what: string, slot: int) -> mln_gfx.Gpu_Error {
		return mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s reads %s %d, which no entry binds", name, what, slot))
	}
	name := shader.program.name
	for bindings, kind in shader.bindings {
		if len(bindings) == 0 {
			continue
		}
		resources := make([dynamic]Set_Resource, 0, len(bindings), context.temp_allocator)
		for entry in bindings {
			resource := Set_Resource {
				binding = entry.binding,
			}
			switch read in entry.resource {
			case mln_gfx.Buffer_Binding:
				range, bound := mln_gfx.bindings_desc_buffer(desc, read)
				if !bound {
					return sets, unbound(name, "buffer", mln_gfx.buffer_binding_index(read))
				}
				resource.kind = .Buffer
				resource.id = mln_gfx.Id_Data(range.buffer)
				resource.offset, resource.size = range.offset, range.size
			case mln_gfx.Resource_Texture:
				texture, _, bound := mln_gfx.bindings_desc_texture(desc, mln_gfx.Texture_Slot(read))
				if !bound {
					return sets, unbound(name, "texture", int(read))
				}
				resource.kind, resource.id = .Texture, mln_gfx.Id_Data(texture)
			case mln_gfx.Resource_Sampler:
				_, sampler, bound := mln_gfx.bindings_desc_texture(desc, mln_gfx.Texture_Slot(read))
				if !bound {
					return sets, unbound(name, "sampler", int(read))
				}
				resource.kind, resource.id = .Sampler, mln_gfx.Id_Data(sampler)
			}
			append(&resources, resource)
		}
		sets[kind] = vulkan_gpu_take_set(self, kind, resources[:]) or_return
	}
	return sets, nil
}

@(private)
vulkan_gpu_create_bindings :: proc(
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Bindings_Desc,
) -> (
	id: mln_gfx.Bindings_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Vulkan_Gpu, "gpu")
	shader := mln_gfx.slot_map_require(&self.shaders, desc.shader) or_return
	lookup := mln_gfx.Lookup {
		buffer  = vulkan_gpu_buffer_info,
		texture = vulkan_gpu_texture_info,
		sampler = vulkan_gpu_sampler_info,
		data    = self,
	}
	elements := mln_gfx.check_bindings(
		desc,
		shader.reads[:],
		self.caps.buffer_offset_alignment,
		self.caps.binds_vertex_buffers,
		&lookup,
	) or_return
	sets := vulkan_gpu_take_sets(self, shader, desc) or_return
	handles := make([dynamic]Set_Handles, self.windows.count, self.allocator)
	for set, kind in sets {
		if set == nil {
			continue
		}
		for &window_handles, window in handles {
			window_handles[kind] = set.sets[window % len(set.sets)].set
		}
	}
	bindings := Bindings {
		sets = sets,
		handles = handles,
		tags = {shader = desc.shader, elements = elements},
	}
	for slot in shader.vertex_texture_slots {
		texture, _, bound := mln_gfx.bindings_desc_texture(desc, mln_gfx.Texture_Slot(slot))
		if !bound || slice.contains(bindings.vertex_render_targets[:], texture) {
			continue
		}
		if entry := mln_gfx.slot_map_get(&self.textures, texture); entry != nil && entry.usage.render_target {
			append(&bindings.vertex_render_targets, texture)
		}
	}
	return mln_gfx.dependents_insert_bindings(&self.dependents, &self.bindings, desc, bindings), nil
}

@(private)
vulkan_gpu_create_geometry :: proc(
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Geometry_Desc,
) -> (
	id: mln_gfx.Geometry_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Vulkan_Gpu, "gpu")
	mln_gfx.slot_map_check(&self.shaders, desc.shader) or_return
	ranges := mln_gfx.check_geometry(desc, vulkan_gpu_buffer_info, rawptr(self)) or_return
	count := len(desc.vertex_buffers)
	geometry := Geometry {
		buffers = make([dynamic]vk.Buffer, 0, count, self.allocator),
		offsets = make([dynamic]vk.DeviceSize, 0, count, self.allocator),
	}
	defer if err != nil {
		geometry_destroy(&geometry)
	}
	layouts := make([]^mln_gfx.Vertex_Buffer_Layout, count, context.temp_allocator)
	for binding, i in desc.vertex_buffers {
		layouts[i] = binding.layout
		buffer := mln_gfx.slot_map_require(&self.buffers, binding.slice.buffer) or_return
		append(&geometry.buffers, buffer.allocation.buffer)
		append(&geometry.offsets, vk.DeviceSize(binding.slice.offset))
	}
	index_buffer := mln_gfx.slot_map_require(&self.buffers, desc.index_buffer) or_return
	geometry.index_buffer = index_buffer.allocation.buffer
	geometry.tags = {
		layout = mln_gfx.layout_tags_tag(&self.layout_tags, desc.shader, layouts),
		ranges = ranges,
	}
	return mln_gfx.dependents_insert_geometry(&self.dependents, &self.geometries, desc, geometry), nil
}

// Forgets `resource`, whose native objects go once the submits that may use them have
// finished. A shader's modules go at once: the pipelines made of them don't need them.
@(private)
vulkan_gpu_destroy_resource :: proc(gpu: ^mln_gfx.Gpu, resource: mln_gfx.Resource_Id) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Vulkan_Gpu, "gpu")
	mln_gfx.dependents_remove(&self.dependents, resource) or_return
	switch id in resource {
	case mln_gfx.Buffer_Id:
		if removed, ok := mln_gfx.slot_map_remove(&self.buffers, id); ok {
			if windows, windowed := &removed.windows.?; windowed {
				mln_gfx.buffer_windows_destroy(windows)
			}
			vulkan_gpu_discard(self, removed.allocation)
		}
	case mln_gfx.Texture_Id:
		forget_texture_id(&self.pending_vertex_sync, id)
		forget_texture_id(&self.vertex_read_textures, id)
		if removed, ok := mln_gfx.slot_map_remove(&self.textures, id); ok {
			vulkan_gpu_forget_texture(self, id, &removed)
		}
	case mln_gfx.Sampler_Id:
		if removed, ok := mln_gfx.slot_map_remove(&self.samplers, id); ok {
			vulkan_gpu_discard(self, removed.sampler)
		}
	case mln_gfx.Shader_Id:
		// The jobs that build pipelines of its modules finish or never start.
		kept := 0
		for &entry in self.prepared_pipelines {
			if entry.key.shader == id {
				mln_gfx.pipeline_key_destroy(&entry.key)
				vulkan_gpu_discard_prepared(self, &entry.prepared)
			} else {
				self.prepared_pipelines[kept] = entry
				kept += 1
			}
		}
		resize(&self.prepared_pipelines, kept)
		if removed, ok := mln_gfx.slot_map_remove(&self.shaders, id); ok {
			vulkan_gpu_destroy_shader(self, &removed)
		}
	case mln_gfx.Pipeline_Id:
		if removed, ok := mln_gfx.slot_map_remove(&self.pipelines, id); ok {
			vulkan_gpu_discard(self, removed.pipeline)
		}
	case mln_gfx.Bindings_Id:
		if removed, ok := mln_gfx.slot_map_remove(&self.bindings, id); ok {
			vulkan_gpu_release_sets(self, removed.sets)
			bindings_destroy(&removed)
		}
	case mln_gfx.Geometry_Id:
		if removed, ok := mln_gfx.slot_map_remove(&self.geometries, id); ok {
			geometry_destroy(&removed)
		}
	case mln_gfx.Readback_Id:
		if removed, ok := mln_gfx.slot_map_remove(&self.readbacks, id); ok {
			vulkan_gpu_discard(self, removed.staging)
		}
	}
	return nil
}

// Takes `id` out of `ids`, which has it once at most.
@(private = "file")
forget_texture_id :: proc(ids: ^[dynamic]mln_gfx.Texture_Id, id: mln_gfx.Texture_Id) {
	if at, found := slice.linear_search(ids[:], id); found {
		unordered_remove(ids, at)
	}
}

// Destroys what `texture`, which was `id`'s, holds, and the framebuffers over it, once
// the submits that may use them have finished.
@(private = "file")
vulkan_gpu_forget_texture :: proc(self: ^Vulkan_Gpu, id: mln_gfx.Texture_Id, texture: ^Texture) {
	delete(texture.waits)
	over := make([dynamic]Framebuffer_Key, context.temp_allocator)
	for key, framebuffer in self.framebuffers {
		if key.color == id || key.resolve == id || key.depth_stencil == id {
			append(&over, key)
			vulkan_gpu_discard(self, framebuffer)
		}
	}
	for key in over {
		delete_key(&self.framebuffers, key)
	}
	switch image in texture.image {
	case Image_Allocation:
		vulkan_gpu_discard(self, image)
	case Image_Imported:
	case Image_Video:
		vulkan_gpu_forget_video_plane(self, image)
	}
}

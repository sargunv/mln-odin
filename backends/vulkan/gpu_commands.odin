package mln_backends_vulkan

import "core:container/queue"
import "core:fmt"
import mln_gfx "mln:gfx"
import "mln:support"
import vk "vendor:vulkan"

// How a `Vulkan_Gpu` records and submits its batches, what they wait for and
// signal, and what goes once they have finished.

// Runs `destroy` with the device once the submits so far, and the next one, have
// finished, or when the `Gpu` is destroyed: for objects of the caller's that their
// commands use. Takes ownership of `destroy`.
vulkan_gpu_destroy_later :: proc(self: ^Vulkan_Gpu, destroy: Destroy_Task) {
	vulkan_gpu_discard(self, destroy)
}

// Destroys `garbage` once the submits so far, and the next one, have finished.
// Takes ownership of `garbage`.
@(private)
vulkan_gpu_discard :: proc(self: ^Vulkan_Gpu, garbage: Garbage) {
	append(&self.garbage, Dated_Garbage{self.next_serial, garbage})
}

// Destroys the pipeline of a job that nobody takes, once it is built.
@(private)
vulkan_gpu_discard_prepared :: proc(self: ^Vulkan_Gpu, prepared: ^mln_gfx.Prepared(Pipeline_Result)) {
	result, built := mln_gfx.prepared_take(prepared^)
	prepared^ = {}
	if !built {
		return
	}
	if result.err == nil {
		vulkan_gpu_discard(self, result.pipeline)
	}
	pipeline_result_destroy(&result)
}

// Has the next flush whose passes draw into `texture`, or the next readback of it,
// wait for `semaphore` before the commands of `stages` run: a timeline until it
// reaches `value`, or a binary semaphore, whose `value` is nil, until it is
// signaled. The flushes before it don't wait.
vulkan_gpu_wait_before_using :: proc(
	self: ^Vulkan_Gpu,
	texture: mln_gfx.Texture_Id,
	semaphore: vk.Semaphore,
	value: Maybe(u64),
	stages: vk.PipelineStageFlags,
) -> mln_gfx.Gpu_Error {
	entry := mln_gfx.slot_map_require(&self.textures, texture) or_return
	append(&entry.waits, Texture_Wait{semaphore, value, stages})
	return nil
}

// Has the batch being built wait for what `texture` waits for. With
// `after_acquire`, a barrier that acquires it from its queue family was recorded for
// the pass, so waits are widened to all commands: without `VK_KHR_maintenance8`,
// the source stages of the barrier are ignored.
@(private)
vulkan_gpu_take_waits :: proc(self: ^Vulkan_Gpu, texture: mln_gfx.Texture_Id, after_acquire: bool) {
	entry := mln_gfx.slot_map_get(&self.textures, texture)
	if entry == nil {
		return
	}
	for wait in entry.waits {
		value, timeline := wait.value.?
		self.timeline |= timeline
		stages := vk.PipelineStageFlags{.ALL_COMMANDS} if after_acquire else wait.stages
		append(&self.waits, Submit_Semaphore{wait.semaphore, value, stages})
	}
	clear(&entry.waits)
}

// Has the next flush signal `semaphore` once its commands and those submitted
// before it finish: a timeline with `value`, or a binary semaphore, whose `value` is
// nil. A flush without passes signals it too.
vulkan_gpu_signal_after_next_submit :: proc(self: ^Vulkan_Gpu, semaphore: vk.Semaphore, value: Maybe(u64)) {
	reached, timeline := value.?
	self.timeline |= timeline
	append(&self.signals, Submit_Semaphore{semaphore = semaphore, value = reached})
}

// A texture that a command uses, and whether it reads what the texture holds.
@(private)
Texture_Use :: struct {
	texture: mln_gfx.Texture_Id,
	load:    bool,
}

// Acquires each texture of `uses` whose contents are read back from the queue
// family that a submit released it to. Returns whether any barrier was recorded for
// it. A use that reads nothing of it needs it in no queue family's hands.
@(private)
vulkan_gpu_acquire :: proc(
	self: ^Vulkan_Gpu,
	command_buffer: vk.CommandBuffer,
	uses: []Texture_Use,
) -> (
	acquired: bool,
) {
	queue_family := self.device.shared.queue_family_index
	barriers := make([dynamic]vk.ImageMemoryBarrier, 0, len(uses), context.temp_allocator)
	for use in uses {
		texture := mln_gfx.slot_map_get(&self.textures, use.texture)
		if texture == nil {
			continue
		}
		released := texture.released
		texture.released = false
		from, owned := texture.release_to.?
		if !owned || !released || !use.load {
			continue
		}
		access := vk.AccessFlags{.COLOR_ATTACHMENT_READ, .COLOR_ATTACHMENT_WRITE}
		if mln_gfx.texture_format_is_depth(texture.format) {
			access = {.DEPTH_STENCIL_ATTACHMENT_READ, .DEPTH_STENCIL_ATTACHMENT_WRITE}
		}
		append(&barriers, ownership_barrier(texture, from, queue_family, {}, access))
	}
	if len(barriers) == 0 {
		return false
	}
	image_barriers(
		&self.device.shared.device,
		command_buffer,
		{.TOP_OF_PIPE},
		{.COLOR_ATTACHMENT_OUTPUT, .EARLY_FRAGMENT_TESTS, .TRANSFER},
		barriers[:],
	)
	return true
}

// Releases the textures that the passes since the last flush drew into and that go
// to another queue family, after those passes.
@(private = "file")
vulkan_gpu_release :: proc(self: ^Vulkan_Gpu, command_buffer: vk.CommandBuffer) {
	queue_family := self.device.shared.queue_family_index
	barriers := make([dynamic]vk.ImageMemoryBarrier, 0, len(self.drawn), context.temp_allocator)
	for id in self.drawn {
		texture := mln_gfx.slot_map_get(&self.textures, id)
		if texture == nil {
			continue
		}
		to, owned := texture.release_to.?
		if !owned || texture.released {
			continue
		}
		texture.released = true
		access := vk.AccessFlags{.COLOR_ATTACHMENT_WRITE}
		if mln_gfx.texture_format_is_depth(texture.format) {
			access = {.DEPTH_STENCIL_ATTACHMENT_WRITE}
		}
		append(&barriers, ownership_barrier(texture, queue_family, to, access, {}))
	}
	clear(&self.drawn)
	if len(barriers) == 0 {
		return
	}
	image_barriers(
		&self.device.shared.device,
		command_buffer,
		{.COLOR_ATTACHMENT_OUTPUT, .LATE_FRAGMENT_TESTS},
		{.BOTTOM_OF_PIPE},
		barriers[:],
	)
}

// A command buffer, recording.
@(private = "file")
vulkan_gpu_begin_command_buffer :: proc(
	self: ^Vulkan_Gpu,
) -> (
	command_buffer: vk.CommandBuffer,
	err: mln_gfx.Gpu_Error,
) {
	vulkan := &self.device.shared.device
	free: bool
	command_buffer, free = pop_safe(&self.free_command_buffers)
	if !free {
		allocate_info := vk.CommandBufferAllocateInfo {
			sType              = .COMMAND_BUFFER_ALLOCATE_INFO,
			commandPool        = self.command_pool,
			level              = .PRIMARY,
			commandBufferCount = 1,
		}
		vk_error(
			"allocating a command buffer",
			vulkan.AllocateCommandBuffers(vulkan.handle, &allocate_info, &command_buffer),
		) or_return
	}
	begin_info := vk.CommandBufferBeginInfo {
		sType = .COMMAND_BUFFER_BEGIN_INFO,
		flags = {.ONE_TIME_SUBMIT},
	}
	// The command buffer is new, or its submission's fence has signaled; beginning it
	// resets it, as its pool allows.
	if result := vulkan.BeginCommandBuffer(command_buffer, &begin_info); result != .SUCCESS {
		append(&self.free_command_buffers, command_buffer)
		return nil, vk_error("beginning a command buffer", result)
	}
	return command_buffer, nil
}

// The command buffer of the writes since the last flush, which waits for the
// submits before it.
@(private)
vulkan_gpu_uploads :: proc(self: ^Vulkan_Gpu) -> (uploads: vk.CommandBuffer, err: mln_gfx.Gpu_Error) {
	if self.uploads != nil {
		return self.uploads, nil
	}
	uploads = vulkan_gpu_begin_command_buffer(self) or_return
	memory_barrier(
		&self.device.shared.device,
		uploads,
		{.ALL_COMMANDS},
		{.TRANSFER},
		{.MEMORY_WRITE},
		{.TRANSFER_READ, .TRANSFER_WRITE},
	)
	self.uploads = uploads
	self.uploads_epoch += 1
	return uploads, nil
}

// The command buffer of the passes since the last flush.
@(private)
vulkan_gpu_frame :: proc(self: ^Vulkan_Gpu) -> (frame: vk.CommandBuffer, err: mln_gfx.Gpu_Error) {
	if self.frame == nil {
		self.frame = vulkan_gpu_begin_command_buffer(self) or_return
	}
	return self.frame, nil
}

// Frees memory of `staging` that no submit in flight reads.
@(private)
vulkan_gpu_free_staging :: proc(memory: Buffer_Allocation, self: ^Vulkan_Gpu) {
	memory := memory
	buffer_allocation_destroy(&memory, &self.device.shared.device, &self.memory)
}

// Copies `data` into staging memory that the next submit's copies read, at an
// offset that every texel size divides: the buffer and the offset.
@(private)
vulkan_gpu_stage :: proc(
	self: ^Vulkan_Gpu,
	data: []u8,
) -> (
	staging: vk.Buffer,
	from: vk.DeviceSize,
	err: mln_gfx.Gpu_Error,
) {
	new_staging :: proc(size: u64, self: ^Vulkan_Gpu) -> (memory: Buffer_Allocation, err: mln_gfx.Gpu_Error) {
		ok: bool
		memory, ok = buffer_allocation_make(
			&self.device.shared.device,
			&self.memory,
			int(size),
			{.TRANSFER_SRC},
			.Cpu_To_Gpu,
			"Gpu_Staging",
		)
		if !ok {
			return {}, mln_gfx.Gpu_Error_Invalid("Vulkan couldn't make a staging buffer")
		}
		return memory, nil
	}
	memory, offset := mln_gfx.staging_pages_take(
		&self.staging,
		self.next_serial,
		self.finished_serial,
		u64(len(data)),
		16,
		new_staging,
		self,
	) or_return
	copy_mapped(memory, int(offset), data)
	return memory.buffer, vk.DeviceSize(offset), nil
}

// The window of uniform and storage buffers that the batch being built reads. Its
// first call in a batch waits for the batch that read the window before, then brings
// the window up to date.
@(private)
vulkan_gpu_open_window :: proc(self: ^Vulkan_Gpu) -> (window: int, err: mln_gfx.Gpu_Error) {
	serial := self.next_serial
	if opened, ok := mln_gfx.window_ring_opened(&self.windows, serial); ok {
		return opened, nil
	}
	if earlier, ok := mln_gfx.window_ring_wait_serial(&self.windows, serial); ok {
		vulkan_gpu_wait_for(self, earlier) or_return
	}
	visit :: proc(
		id: mln_gfx.Buffer_Id,
		sync_: ^mln_gfx.Window_Sync,
		buffers: ^mln_gfx.Slot_Map(mln_gfx.Buffer_Id, Buffer),
	) {
		entry := mln_gfx.slot_map_get(buffers, id)
		if entry == nil {
			return
		}
		if windows, windowed := &entry.windows.?; windowed {
			if at, bytes_, stale := mln_gfx.window_sync_sync(sync_, windows); stale {
				copy_mapped(&entry.allocation, at, bytes_)
			}
		}
	}
	return mln_gfx.window_ring_activate(&self.windows, serial, visit, &self.buffers), nil
}

// Takes back what the finished submits used, and destroys what waited for them.
@(private)
vulkan_gpu_collect_garbage :: proc(self: ^Vulkan_Gpu) {
	vulkan := &self.device.shared.device
	for queue.len(self.in_flight) > 0 {
		status := vulkan.GetFenceStatus(vulkan.handle, queue.front(&self.in_flight).fence)
		if device_note_loss(&self.device, "checking a fence", status) != .SUCCESS {
			break
		}
		submission := queue.pop_front(&self.in_flight)
		self.finished_serial = submission.serial
		append(&self.free_command_buffers, ..submission.command_buffers[:])
		append(&self.free_fences, submission.fence)
	}
	when FEATURE_BENCH {
		if timer, times := &self.timer.?; times {
			timer_finished(timer, vulkan, self.finished_serial)
		}
	}
	mln_gfx.staging_pages_trim(&self.staging, self.finished_serial, vulkan_gpu_free_staging, self)
	// The serials only grow, so what is done comes first.
	done := 0
	for done < len(self.garbage) && self.garbage[done].serial <= self.finished_serial {
		garbage := self.garbage[done].garbage
		done += 1
		vulkan_gpu_destroy_now(self, &garbage)
	}
	remove_range(&self.garbage, 0, done)
}

// Destroys `garbage`, which no submit still uses and nothing recorded names.
@(private)
vulkan_gpu_destroy_now :: proc(self: ^Vulkan_Gpu, garbage: ^Garbage) {
	vulkan := &self.device.shared.device
	switch &it in garbage {
	case Buffer_Allocation:
		buffer_allocation_destroy(&it, vulkan, &self.memory)
	case Image_Allocation:
		image_allocation_destroy(&it, vulkan, &self.memory)
	case vk.Sampler:
		vulkan.DestroySampler(vulkan.handle, it, nil)
	case vk.Pipeline:
		vulkan.DestroyPipeline(vulkan.handle, it, nil)
	case vk.Framebuffer:
		vulkan.DestroyFramebuffer(vulkan.handle, it, nil)
	case Garbage_Descriptor_Set:
		descriptor_pool_growable_give_back(&self.descriptor_pools[it.kind], it.set.pool, it.set.set)
	case Destroy_Task:
		support.task_run(&it, vulkan)
	}
}

// A command buffer, recording, for a target to record native commands into, such as
// an overlay's: `vulkan_gpu_submit_recording` submits it after the work recorded
// before then, and `vulkan_gpu_abandon_recording` drops it.
@(private)
vulkan_gpu_begin_recording :: proc(self: ^Vulkan_Gpu) -> (command_buffer: vk.CommandBuffer, err: mln_gfx.Gpu_Error) {
	return vulkan_gpu_begin_command_buffer(self)
}

// Flushes the work recorded so far, then `command_buffer`, of
// `vulkan_gpu_begin_recording`. Fails while a pass is open.
@(private)
vulkan_gpu_submit_recording :: proc(self: ^Vulkan_Gpu, command_buffer: vk.CommandBuffer) -> mln_gfx.Gpu_Error {
	if self.pass != nil {
		vulkan_gpu_abandon_recording(self, command_buffer)
		return mln_gfx.open_pass("a flush")
	}
	vulkan_gpu_collect_garbage(self)
	return vulkan_gpu_submit_batch(self, command_buffer)
}

// Discards an unsubmitted command buffer, whether or not recording ended.
@(private)
vulkan_gpu_abandon_recording :: proc(self: ^Vulkan_Gpu, command_buffer: vk.CommandBuffer) {
	vulkan := &self.device.shared.device
	if vulkan.ResetCommandBuffer(command_buffer, {}) == .SUCCESS {
		append(&self.free_command_buffers, command_buffer)
	} else {
		command_buffer := command_buffer
		vulkan.FreeCommandBuffers(vulkan.handle, self.command_pool, 1, &command_buffer)
	}
}

// The render pass that draws over `texture`, a color render target, keeping what it
// holds, and its framebuffer and extent: for native commands, such as an overlay's,
// recorded into a command buffer of `vulkan_gpu_begin_recording`. The pass leaves the
// texture in the layout it found it in.
@(private)
vulkan_gpu_load_pass :: proc(
	self: ^Vulkan_Gpu,
	texture: mln_gfx.Texture_Id,
) -> (
	render_pass: vk.RenderPass,
	framebuffer: vk.Framebuffer,
	extent: vk.Extent2D,
	err: mln_gfx.Gpu_Error,
) {
	entry := mln_gfx.slot_map_require(&self.textures, texture) or_return
	size, sample_count := entry.size, entry.sample_count
	color := Attachment_Key {
		format = entry.vk_format,
		layout = entry.layout,
		load   = true,
		store  = true,
	}
	render_pass = vulkan_gpu_render_pass(self, {sample_count = sample_count, color = color}) or_return
	framebuffer = vulkan_gpu_framebuffer(self, {render_pass = render_pass, color = texture}, size) or_return
	return render_pass, framebuffer, {size.width, size.height}, nil
}

// Drops what `texture` still waits for, which no flush takes now. Returns whether it
// waited for something, which no pass took.
@(private)
vulkan_gpu_forget_waits :: proc(self: ^Vulkan_Gpu, texture: mln_gfx.Texture_Id) -> bool {
	entry := mln_gfx.slot_map_get(&self.textures, texture)
	if entry == nil {
		return false
	}
	waited := len(entry.waits) > 0
	clear(&entry.waits)
	return waited
}

// Has the next flush wait for what `texture` still waits for
// (`vulkan_gpu_wait_before_using`), as when nothing of a frame used it.
@(private)
vulkan_gpu_take_waits_into_next_submit :: proc(self: ^Vulkan_Gpu, texture: mln_gfx.Texture_Id) {
	vulkan_gpu_take_waits(self, texture, false)
}

// Has the commands submitted from now on wait for every command submitted to the
// queue before then, such as a host's reads of an image that they draw into.
@(private)
vulkan_gpu_wait_for_queue :: proc(self: ^Vulkan_Gpu) -> mln_gfx.Gpu_Error {
	uploads := vulkan_gpu_uploads(self) or_return
	// An execution dependency is enough: the earlier work only reads what the later
	// work writes.
	image_barriers(&self.device.shared.device, uploads, {.ALL_COMMANDS}, {.ALL_COMMANDS}, nil)
	return nil
}

// The serial of the last submit, 0 before the first.
@(private)
@(require_results)
vulkan_gpu_last_serial :: proc(self: ^Vulkan_Gpu) -> u64 {
	return self.next_serial - 1
}

// Has the pipelines made since the last save saved off this thread once no new one
// has come for a while, even if nothing is drawn after.
@(private)
vulkan_gpu_schedule_pipeline_cache_save :: proc(self: ^Vulkan_Gpu) {
	shared := self.device.shared
	device_pipeline_cache_schedule_save(&shared.pipeline_cache, &shared.device, &shared.properties)
}

// Submits a batch of the writes since the last flush, the passes since then, which
// release what they drew into to its queue family, then `recorded` if it isn't nil,
// with the waits and signals of the next submit.
@(private)
vulkan_gpu_submit_batch :: proc(self: ^Vulkan_Gpu, recorded: vk.CommandBuffer) -> mln_gfx.Gpu_Error {
	vulkan := &self.device.shared.device
	acquires := video_sync_acquires(&self.video, context.temp_allocator)
	if len(acquires) > 0 {
		vulkan_gpu_uploads(self) or_return
	}
	if len(self.video.releases) > 0 {
		vulkan_gpu_frame(self) or_return
	}
	command_buffers: Batch_Command_Buffers
	if uploads := self.uploads; uploads != nil {
		self.uploads = nil
		vulkan_gpu_record_video_barriers(self, uploads, acquires, true)
		memory_barrier(
			vulkan,
			uploads,
			{.TRANSFER},
			{.VERTEX_INPUT, .VERTEX_SHADER, .FRAGMENT_SHADER},
			{.TRANSFER_WRITE},
			{.INDEX_READ, .VERTEX_ATTRIBUTE_READ, .SHADER_READ},
		)
		append(&command_buffers, uploads)
	}
	if frame := self.frame; frame != nil {
		self.frame = nil
		vulkan_gpu_release(self, frame)
		vulkan_gpu_record_video_barriers(self, frame, self.video.releases[:], false)
		append(&command_buffers, frame)
		when FEATURE_BENCH {
			if timer, times := &self.timer.?; times {
				timer_submitted(timer, self.next_serial)
			}
		}
	}
	if recorded != nil {
		append(&command_buffers, recorded)
	}
	fence, err := vulkan_gpu_submit_commands(self, command_buffers[:])
	// The batch consumes its surface semaphores even on failure. The surface can
	// destroy them before the next submit.
	clear(&self.waits)
	clear(&self.signals)
	self.timeline = false
	if err != nil {
		// Only planes both acquired and released in the abandoned frame can be
		// forgotten. The rest are tried again with the next submit.
		kept := 0
		for image in self.video.releases {
			if !vulkan_gpu_discard_pending_video(self, image) {
				self.video.releases[kept] = image
				kept += 1
			}
		}
		resize(&self.video.releases, kept)
		// A fence failure can leave buffers recording. A lost device can still have
		// the submission pending, so those buffers stay with their pool until it goes.
		if device_lost(&self.device) == nil {
			for command_buffer in command_buffers {
				vulkan_gpu_abandon_recording(self, command_buffer)
			}
		}
		return err
	}
	vulkan_gpu_video_submitted(self)
	queue.push_back(&self.in_flight, Submission{self.next_serial, fence, command_buffers})
	self.next_serial += 1
	vulkan_gpu_schedule_pipeline_cache_save(self)
	return nil
}

// Ends and submits the batch, returning the fence that tracks it.
@(private = "file")
vulkan_gpu_submit_commands :: proc(
	self: ^Vulkan_Gpu,
	command_buffers: []vk.CommandBuffer,
) -> (
	fence: vk.Fence,
	err: mln_gfx.Gpu_Error,
) {
	vulkan := &self.device.shared.device
	result: vk.Result
	if free, ok := pop_safe(&self.free_fences); ok {
		// Its submission has finished.
		fence = free
		result = device_note_loss(&self.device, "resetting a fence", vulkan.ResetFences(vulkan.handle, 1, &fence))
	} else {
		info := vk.FenceCreateInfo {
			sType = .FENCE_CREATE_INFO,
		}
		result = device_note_loss(
			&self.device,
			"making a fence",
			vulkan.CreateFence(vulkan.handle, &info, nil, &fence),
		)
	}
	vk_error("making a fence", result) or_return
	for command_buffer in command_buffers {
		result = device_note_loss(&self.device, "ending a command buffer", vulkan.EndCommandBuffer(command_buffer))
		if result != .SUCCESS {
			break
		}
	}

	video_waits := video_sync_waits(&self.video, context.temp_allocator)
	wait_count := len(self.waits) + len(video_waits)
	wait_semaphores := make([dynamic]vk.Semaphore, 0, wait_count, context.temp_allocator)
	wait_values := make([dynamic]u64, 0, wait_count, context.temp_allocator)
	wait_stages := make([dynamic]vk.PipelineStageFlags, 0, wait_count, context.temp_allocator)
	for wait in self.waits {
		append(&wait_semaphores, wait.semaphore)
		append(&wait_values, wait.value)
		append(&wait_stages, wait.stages)
	}
	for semaphore in video_waits {
		append(&wait_semaphores, semaphore)
		append(&wait_values, 0)
		append(&wait_stages, vk.PipelineStageFlags{.ALL_COMMANDS})
	}
	signal_semaphores := make([]vk.Semaphore, len(self.signals), context.temp_allocator)
	signal_values := make([]u64, len(self.signals), context.temp_allocator)
	for signal, i in self.signals {
		signal_semaphores[i], signal_values[i] = signal.semaphore, signal.value
	}
	timeline_info := vk.TimelineSemaphoreSubmitInfo {
		sType                     = .TIMELINE_SEMAPHORE_SUBMIT_INFO,
		waitSemaphoreValueCount   = u32(len(wait_values)),
		pWaitSemaphoreValues      = raw_data(wait_values),
		signalSemaphoreValueCount = u32(len(signal_values)),
		pSignalSemaphoreValues    = raw_data(signal_values),
	}
	submit_info := vk.SubmitInfo {
		sType                = .SUBMIT_INFO,
		// A timeline semaphore needs its value, even zero.
		pNext                = &timeline_info if self.timeline else nil,
		waitSemaphoreCount   = u32(len(wait_semaphores)),
		pWaitSemaphores      = raw_data(wait_semaphores),
		pWaitDstStageMask    = raw_data(wait_stages),
		commandBufferCount   = u32(len(command_buffers)),
		pCommandBuffers      = raw_data(command_buffers),
		signalSemaphoreCount = u32(len(signal_semaphores)),
		pSignalSemaphores    = raw_data(signal_semaphores),
	}
	if result == .SUCCESS {
		queue_: vk.Queue
		queue_, result = device_begin_queue(&self.device)
		if result == .SUCCESS {
			result = device_end_queue(&self.device, vulkan.QueueSubmit(queue_, 1, &submit_info, fence))
		}
	}
	if result != .SUCCESS {
		append(&self.free_fences, fence)
		return 0, vk_error("submitting", result)
	}
	return fence, nil
}

// Blocks until the submit of `serial` has finished.
@(private)
vulkan_gpu_wait_for :: proc(self: ^Vulkan_Gpu, serial: u64) -> mln_gfx.Gpu_Error {
	if serial <= self.finished_serial {
		return nil
	}
	// Those before it too: they finish first, but a driver may signal their fences
	// after its own.
	fences := make([dynamic]vk.Fence, 0, queue.len(self.in_flight), context.temp_allocator)
	made := false
	for i in 0 ..< queue.len(self.in_flight) {
		submission := queue.get(&self.in_flight, i)
		append(&fences, submission.fence)
		if submission.serial == serial {
			made = true
			break
		}
	}
	if !made {
		return mln_gfx.Gpu_Error_Invalid(fmt.tprintf("submit %d was never made", serial))
	}
	vulkan := &self.device.shared.device
	waited := vulkan.WaitForFences(vulkan.handle, u32(len(fences)), raw_data(fences), true, max(u64))
	vk_error("waiting for a submit", device_note_loss(&self.device, "waiting for a submit", waited)) or_return
	vulkan_gpu_collect_garbage(self)
	return nil
}

@(private)
vulkan_gpu_flush :: proc(gpu: ^mln_gfx.Gpu, wait: mln_gfx.Wait) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Vulkan_Gpu, "gpu")
	if self.pass != nil {
		return mln_gfx.open_pass("a flush")
	}
	vulkan_gpu_collect_garbage(self)
	vulkan_gpu_submit_batch(self, nil) or_return
	if wait == .Until_Done {
		return vulkan_gpu_wait_for(self, vulkan_gpu_last_serial(self))
	}
	return nil
}

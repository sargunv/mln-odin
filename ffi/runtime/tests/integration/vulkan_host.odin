#+test
package mln_ffi_runtime_tests_integration

// The host's side of a Vulkan device, in the tests of rings and surfaces on it: images
// that it makes, timelines, and work that it submits to the queue that sessions share.

@(require) import "core:fmt" // feature: vulkan
@(require) import "core:sync" // feature: vulkan
@(require) import mln_vulkan "mln:backends/vulkan" // feature: vulkan
@(require) import mln_engine "mln:engine" // feature: vulkan
@(require) import mln_runtime "mln:ffi/runtime" // feature: vulkan
@(require) import mln_gfx "mln:gfx" // feature: vulkan
@(require) import "mln:support" // feature: vulkan
@(require) import vk "vendor:vulkan" // feature: vulkan

when mln_runtime.HAS_VULKAN {
	// A host's lock on a queue that it shares with sessions.
	@(private)
	Host_Queue_Lock :: struct {
		using arc:  support.Arc,
		queue_lock: mln_vulkan.Queue_Lock,
		mutex:      sync.Mutex,
		unlocked:   sync.Cond,
		locked:     bool, // guarded by mutex
	}

	@(private = "file", rodata)
	host_queue_lock_vtable := mln_vulkan.Queue_Lock_VTable {
		lock   = host_queue_lock_lock,
		unlock = host_queue_lock_unlock,
	}

	// A strong reference; let go of it with `support.arc_release`.
	@(private = "file")
	host_queue_lock_create :: proc() -> ^Host_Queue_Lock {
		self := support.arc_create(Host_Queue_Lock{}, support.process_allocator())
		self.queue_lock = {
			owner  = &self.arc,
			vtable = &host_queue_lock_vtable,
		}
		return self
	}

	// The lock isn't the thread's that took it, as a host's may not be either.
	@(private = "file")
	host_queue_lock_lock :: proc(queue_lock: ^mln_vulkan.Queue_Lock) -> bool {
		self := container_of(queue_lock, Host_Queue_Lock, "queue_lock")
		sync.guard(&self.mutex)
		for self.locked {
			sync.cond_wait(&self.unlocked, &self.mutex)
		}
		self.locked = true
		return true
	}

	@(private = "file")
	host_queue_lock_unlock :: proc(queue_lock: ^mln_vulkan.Queue_Lock) {
		self := container_of(queue_lock, Host_Queue_Lock, "queue_lock")
		if sync.guard(&self.mutex) {
			self.locked = false
		}
		sync.cond_signal(&self.unlocked)
	}

	// An image of the host's with its view and memory.
	@(private)
	Vulkan_Host_Image :: struct {
		using borrowed: mln_vulkan.Borrowed_Image,
		memory:         vk.DeviceMemory,
	}

	@(private)
	Vulkan_Host_Buffer :: struct {
		buffer: vk.Buffer,
		memory: vk.DeviceMemory,
	}

	// The host's side of a Vulkan device: what it makes, and the work it submits to the
	// queue, under its lock. No session uses the objects once `vulkan_host_destroy` runs.
	@(private)
	Vulkan_Host :: struct {
		device:     mln_vulkan.Device, // Owned.
		lock:       ^Host_Queue_Lock, // Strong.
		pool:       vk.CommandPool, // Owned.
		images:     [dynamic]Vulkan_Host_Image, // Owned.
		semaphores: [dynamic]vk.Semaphore, // Owned.
		buffers:    [dynamic]Vulkan_Host_Buffer, // Owned.
		fences:     [dynamic]vk.Fence, // Owned.
	}

	@(private)
	vulkan_expect :: proc(result: vk.Result, loc := #caller_location) {
		fmt.assertf(result == .SUCCESS, "Vulkan: %v", result, loc = loc)
	}

	// The library's Vulkan device, with the host's lock on its queue, and the host's side
	// of it. Not `ok` where there is none. Free both, the device with
	// `mln_engine.target_device_destroy`.
	@(private)
	vulkan_host_make :: proc(
		loc := #caller_location,
	) -> (
		device: mln_engine.Target_Device,
		host_: Vulkan_Host,
		ok: bool,
	) {
		device = device_of(.Vulkan) or_return
		vulkan := &device.(mln_engine.Target_Device_Vulkan)
		allocator := support.process_allocator()
		host_.lock = host_queue_lock_create()
		locked := mln_vulkan.device_set_queue_lock(vulkan, &host_.lock.queue_lock)
		fmt.assertf(locked == nil, "%v", locked, loc = loc)
		host_.device = mln_vulkan.device_clone(vulkan)
		host_.images = make([dynamic]Vulkan_Host_Image, allocator)
		host_.semaphores = make([dynamic]vk.Semaphore, allocator)
		host_.buffers = make([dynamic]Vulkan_Host_Buffer, allocator)
		host_.fences = make([dynamic]vk.Fence, allocator)
		functions := mln_vulkan.device_vulkan(&host_.device)
		info := vk.CommandPoolCreateInfo {
			sType            = .COMMAND_POOL_CREATE_INFO,
			queueFamilyIndex = mln_vulkan.device_raw(&host_.device).queue_family_index,
		}
		vulkan_expect(functions.CreateCommandPool(functions.handle, &info, nil, &host_.pool), loc)
		return device, host_, true
	}

	// Waits for the host's own work first.
	@(private)
	vulkan_host_destroy :: proc(self: ^Vulkan_Host) {
		vulkan := mln_vulkan.device_vulkan(&self.device)
		device := vulkan.handle
		if len(self.fences) != 0 {
			vulkan.WaitForFences(device, u32(len(self.fences)), raw_data(self.fences), true, max(u64))
		}
		for fence in self.fences {
			vulkan.DestroyFence(device, fence, nil)
		}
		vulkan.DestroyCommandPool(device, self.pool, nil)
		for buffer in self.buffers {
			vulkan.DestroyBuffer(device, buffer.buffer, nil)
			vulkan.FreeMemory(device, buffer.memory, nil)
		}
		for semaphore in self.semaphores {
			vulkan.DestroySemaphore(device, semaphore, nil)
		}
		for image in self.images {
			vulkan.DestroyImageView(device, image.view, nil)
			vulkan.DestroyImage(device, image.image, nil)
			vulkan.FreeMemory(device, image.memory, nil)
		}
		delete(self.images)
		delete(self.semaphores)
		delete(self.buffers)
		delete(self.fences)
		mln_vulkan.device_destroy(&self.device)
		support.arc_release(self.lock)
		self^ = {}
	}

	@(private = "file")
	vulkan_host_memory :: proc(
		self: ^Vulkan_Host,
		requirements: vk.MemoryRequirements,
		flags: vk.MemoryPropertyFlags,
		loc := #caller_location,
	) -> (
		memory: vk.DeviceMemory,
	) {
		vulkan := mln_vulkan.device_vulkan(&self.device)
		instance := mln_vulkan.device_vulkan_instance(&self.device)
		properties: vk.PhysicalDeviceMemoryProperties
		instance.GetPhysicalDeviceMemoryProperties(mln_vulkan.device_raw(&self.device).physical_device, &properties)
		for type, index in properties.memoryTypes[:properties.memoryTypeCount] {
			if requirements.memoryTypeBits & (1 << u32(index)) == 0 || !(flags <= type.propertyFlags) {
				continue
			}
			info := vk.MemoryAllocateInfo {
				sType           = .MEMORY_ALLOCATE_INFO,
				allocationSize  = requirements.size,
				memoryTypeIndex = u32(index),
			}
			vulkan_expect(vulkan.AllocateMemory(vulkan.handle, &info, nil, &memory), loc)
			return memory
		}
		fmt.panicf("no memory of %v", flags, loc = loc)
	}

	// An image of `size` and `format`, with a view of `aspect`, that sessions draw into,
	// as `usage` says, and the host copies from.
	@(private)
	vulkan_host_image :: proc(
		self: ^Vulkan_Host,
		size: mln_gfx.Size,
		format: vk.Format,
		usage: vk.ImageUsageFlags,
		aspect: vk.ImageAspectFlags,
		loc := #caller_location,
	) -> mln_vulkan.Borrowed_Image {
		vulkan := mln_vulkan.device_vulkan(&self.device)
		device := vulkan.handle
		info := vk.ImageCreateInfo {
			sType         = .IMAGE_CREATE_INFO,
			imageType     = .D2,
			format        = format,
			extent        = {size.width, size.height, 1},
			mipLevels     = 1,
			arrayLayers   = 1,
			samples       = {._1},
			tiling        = .OPTIMAL,
			usage         = usage + {.TRANSFER_SRC},
			initialLayout = .UNDEFINED,
		}
		image: Vulkan_Host_Image
		vulkan_expect(vulkan.CreateImage(device, &info, nil, &image.image), loc)
		requirements: vk.MemoryRequirements
		vulkan.GetImageMemoryRequirements(device, image.image, &requirements)
		image.memory = vulkan_host_memory(self, requirements, {}, loc)
		vulkan_expect(vulkan.BindImageMemory(device, image.image, image.memory, 0), loc)
		view_info := vk.ImageViewCreateInfo {
			sType = .IMAGE_VIEW_CREATE_INFO,
			image = image.image,
			viewType = .D2,
			format = format,
			subresourceRange = {aspectMask = aspect, levelCount = 1, layerCount = 1},
		}
		vulkan_expect(vulkan.CreateImageView(device, &view_info, nil, &image.view), loc)
		append(&self.images, image)
		return image.borrowed
	}

	// A buffer that the host copies images to.
	@(private)
	vulkan_host_buffer :: proc(
		self: ^Vulkan_Host,
		size: vk.DeviceSize,
		flags: vk.MemoryPropertyFlags,
		loc := #caller_location,
	) -> (
		buffer: Vulkan_Host_Buffer,
	) {
		vulkan := mln_vulkan.device_vulkan(&self.device)
		device := vulkan.handle
		info := vk.BufferCreateInfo {
			sType = .BUFFER_CREATE_INFO,
			size  = size,
			usage = {.TRANSFER_DST},
		}
		vulkan_expect(vulkan.CreateBuffer(device, &info, nil, &buffer.buffer), loc)
		requirements: vk.MemoryRequirements
		vulkan.GetBufferMemoryRequirements(device, buffer.buffer, &requirements)
		buffer.memory = vulkan_host_memory(self, requirements, flags, loc)
		vulkan_expect(vulkan.BindBufferMemory(device, buffer.buffer, buffer.memory, 0), loc)
		append(&self.buffers, buffer)
		return buffer
	}

	// A timeline semaphore of the host's, at zero, on a device with timelines.
	@(private)
	vulkan_host_timeline :: proc(self: ^Vulkan_Host, loc := #caller_location) -> (semaphore: vk.Semaphore) {
		vulkan := mln_vulkan.device_vulkan(&self.device)
		type_info := vk.SemaphoreTypeCreateInfo {
			sType         = .SEMAPHORE_TYPE_CREATE_INFO,
			semaphoreType = .TIMELINE,
		}
		info := vk.SemaphoreCreateInfo {
			sType = .SEMAPHORE_CREATE_INFO,
			pNext = &type_info,
		}
		vulkan_expect(vulkan.CreateSemaphore(vulkan.handle, &info, nil, &semaphore), loc)
		append(&self.semaphores, semaphore)
		return semaphore
	}

	@(private)
	vulkan_host_counter :: proc(self: ^Vulkan_Host, semaphore: vk.Semaphore) -> (value: u64) {
		vulkan := mln_vulkan.device_vulkan(&self.device)
		vulkan_expect(vulkan.GetSemaphoreCounterValue(vulkan.handle, semaphore, &value))
		return value
	}

	// Signals a timeline that is below `value`.
	@(private)
	vulkan_host_signal :: proc(self: ^Vulkan_Host, semaphore: vk.Semaphore, value: u64) {
		vulkan := mln_vulkan.device_vulkan(&self.device)
		info := vk.SemaphoreSignalInfo {
			sType     = .SEMAPHORE_SIGNAL_INFO,
			semaphore = semaphore,
			value     = value,
		}
		vulkan_expect(vulkan.SignalSemaphore(vulkan.handle, &info))
	}

	// Submits what `record` records with `data` to the queue that sessions share, without
	// waiting for it, and returns the fence that it signals, which is the host's.
	@(private)
	vulkan_host_submit :: proc(
		self: ^Vulkan_Host,
		data: ^$T,
		record: proc(vulkan: ^mln_vulkan.Vulkan_Device, commands: vk.CommandBuffer, data: ^T),
		loc := #caller_location,
	) -> (
		fence: vk.Fence,
	) {
		vulkan := mln_vulkan.device_vulkan(&self.device)
		allocate_info := vk.CommandBufferAllocateInfo {
			sType              = .COMMAND_BUFFER_ALLOCATE_INFO,
			commandPool        = self.pool,
			level              = .PRIMARY,
			commandBufferCount = 1,
		}
		commands: vk.CommandBuffer
		vulkan_expect(vulkan.AllocateCommandBuffers(vulkan.handle, &allocate_info, &commands), loc)
		begin_info := vk.CommandBufferBeginInfo {
			sType = .COMMAND_BUFFER_BEGIN_INFO,
		}
		vulkan_expect(vulkan.BeginCommandBuffer(commands, &begin_info), loc)
		record(vulkan, commands, data)
		vulkan_expect(vulkan.EndCommandBuffer(commands), loc)
		fence_info := vk.FenceCreateInfo {
			sType = .FENCE_CREATE_INFO,
		}
		vulkan_expect(vulkan.CreateFence(vulkan.handle, &fence_info, nil, &fence), loc)
		append(&self.fences, fence)
		submit := vk.SubmitInfo {
			sType              = .SUBMIT_INFO,
			commandBufferCount = 1,
			pCommandBuffers    = &commands,
		}
		assert(host_queue_lock_lock(&self.lock.queue_lock))
		submitted := vulkan.QueueSubmit(mln_vulkan.device_raw(&self.device).queue, 1, &submit, fence)
		host_queue_lock_unlock(&self.lock.queue_lock)
		vulkan_expect(submitted, loc)
		return fence
	}

	// A wrap of the library's device as a host's, with `enabled_extensions`,
	// `enabled_features` and `lock`, nil for none. `library` outlives it. Free it with
	// `mln_vulkan.device_destroy`.
	@(private)
	vulkan_wrap :: proc(
		library: ^mln_vulkan.Device,
		enabled_extensions: []string,
		enabled_features: mln_vulkan.Enabled_Features,
		lock: ^mln_vulkan.Queue_Lock = nil,
		loc := #caller_location,
	) -> mln_vulkan.Device {
		raw := mln_vulkan.device_raw(library)
		wrap, err := mln_vulkan.device_from_raw(
			{
				get_instance_proc_addr = raw.get_instance_proc_addr,
				get_device_proc_addr = raw.get_device_proc_addr,
				instance = raw.instance,
				physical_device = raw.physical_device,
				device = raw.device,
				queue_family_index = raw.queue_family_index,
				queue = raw.queue,
				queue_lock = lock,
				enabled_extensions = enabled_extensions,
				enabled_features = enabled_features,
			},
			support.process_allocator(),
		)
		fmt.assertf(err == nil, "%v", err, loc = loc)
		return wrap
	}
}

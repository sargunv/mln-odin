#+test
#+private file
package mln_third_party_gpu_allocator

import "core:math/rand"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import vk "vendor:vulkan"

// A page size that keeps no two allocations apart.
NO_PAGES :: u64(1)

@(test)
port__free_parts_join_their_neighbors :: proc(t: ^testing.T) {
	testkit.begin(t)
	parts := free_list_allocator_make(1024)
	defer free_list_allocator_destroy(&parts)
	ids: [4]Chunk_ID
	for &id, i in ids {
		offset, chunk_id, err := free_list_allocator_allocate(&parts, 256, 16, .Linear, NO_PAGES, "quarter")
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, offset, u64(i) * 256)
		id = chunk_id
	}
	_, _, full := free_list_allocator_allocate(&parts, 1, 1, .Linear, NO_PAGES, "past the end")
	testing.expect_value(t, full, Error.Out_Of_Memory)

	// The middle two, then all: each time one part is left where they were.
	testing.expect_value(t, free_list_allocator_free(&parts, ids[1]), Error.None)
	testing.expect_value(t, free_list_allocator_free(&parts, ids[2]), Error.None)
	testing.expect_value(t, len(parts.free_chunks), 1)
	offset, middle, err := free_list_allocator_allocate(&parts, 512, 16, .Linear, NO_PAGES, "half")
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, offset, 256)
	for id in ([3]Chunk_ID{ids[0], ids[3], middle}) {
		testing.expect_value(t, free_list_allocator_free(&parts, id), Error.None)
	}
	testing.expect_value(t, len(parts.chunks), 1)
	testing.expect_value(t, parts.allocated, 0)
}

@(test)
port__a_part_is_freed_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	parts := free_list_allocator_make(1024)
	defer free_list_allocator_destroy(&parts)
	_, id, _ := free_list_allocator_allocate(&parts, 1024, 1, .Linear, NO_PAGES, "all")
	testing.expect_value(t, free_list_allocator_free(&parts, id), Error.None)
	testing.expect_value(t, free_list_allocator_free(&parts, id), Error.Internal)
	testing.expect_value(t, free_list_allocator_free(&parts, 0), Error.Internal)
	testing.expect_value(t, free_list_allocator_free(&parts, 99), Error.Internal)
	testing.expect_value(t, parts.allocated, 0)
}

@(test)
port__the_smallest_free_part_that_fits_is_taken :: proc(t: ^testing.T) {
	testkit.begin(t)
	parts := free_list_allocator_make(1000)
	defer free_list_allocator_destroy(&parts)
	ids: [5]Chunk_ID
	for size, i in ([5]u64{300, 10, 100, 10, 200}) {
		_, ids[i], _ = free_list_allocator_allocate(&parts, size, 1, .Linear, NO_PAGES, "part")
	}
	free_list_allocator_free(&parts, ids[0]) // 300 free at 0
	free_list_allocator_free(&parts, ids[2]) // 100 free at 310
	offset, _, _ := free_list_allocator_allocate(&parts, 90, 1, .Linear, NO_PAGES, "fits both")
	testing.expect_value(t, offset, 310)
	offset, _, _ = free_list_allocator_allocate(&parts, 110, 1, .Linear, NO_PAGES, "fits one")
	testing.expect_value(t, offset, 0)
}

@(test)
port__linear_and_other_resources_share_no_page :: proc(t: ^testing.T) {
	testkit.begin(t)
	PAGE :: 1024
	parts := free_list_allocator_make(8 * PAGE)
	defer free_list_allocator_destroy(&parts)
	allocate :: proc(parts: ^Free_List_Allocator, type: Allocation_Type) -> u64 {
		offset, _, _ := free_list_allocator_allocate(parts, 100, 4, type, PAGE, "part")
		return offset
	}
	testing.expect_value(t, allocate(&parts, .Linear), 0)
	testing.expect_value(t, allocate(&parts, .Linear), 100)
	testing.expect_value(t, allocate(&parts, .Non_Linear), PAGE)
	testing.expect_value(t, allocate(&parts, .Non_Linear), PAGE + 100)
}

// The allocator's rules, whatever the order of its calls: parts lie in the
// block, at their alignment, and no two overlap.
@(test)
port__live_parts_never_overlap :: proc(t: ^testing.T) {
	testkit.begin(t)
	SIZE :: 1 << 16
	Part :: struct {
		id:     Chunk_ID,
		offset: u64,
		size:   u64,
		type:   Allocation_Type,
	}
	state := rand.create(0x5eed)
	context.random_generator = rand.default_random_generator(&state)
	parts := free_list_allocator_make(SIZE)
	defer free_list_allocator_destroy(&parts)
	live: [dynamic]Part
	defer delete(live)
	PAGE :: u64(256)
	for _ in 0 ..< 4000 {
		if len(live) > 0 && rand.int_max(5) < 2 {
			index := rand.int_max(len(live))
			testing.expect_value(t, free_list_allocator_free(&parts, live[index].id), Error.None)
			unordered_remove(&live, index)
			continue
		}
		part := Part {
			size = u64(1 + rand.int_max(2000)),
			type = .Linear if rand.int_max(2) == 0 else .Non_Linear,
		}
		alignment := u64(1) << uint(rand.int_max(9))
		err: Error
		part.offset, part.id, err = free_list_allocator_allocate(&parts, part.size, alignment, part.type, PAGE, "part")
		if err != .None {
			testing.expect_value(t, err, Error.Out_Of_Memory)
			continue
		}
		testing.expect(t, part.offset % alignment == 0 && part.offset + part.size <= SIZE)
		for other in live {
			first, second := part, other
			if second.offset < first.offset {
				first, second = second, first
			}
			end := first.offset + first.size
			testing.expect(t, end <= second.offset, "two parts overlap")
			if first.type != second.type {
				testing.expect(t, (end - 1) / PAGE < second.offset / PAGE, "two types share a page")
			}
		}
		append(&live, part)
	}
	for part in live {
		testing.expect_value(t, free_list_allocator_free(&parts, part.id), Error.None)
	}
	testing.expect_value(t, len(parts.chunks), 1)
	testing.expect_value(t, parts.allocated, 0)
}

@(test)
port__block_sizes_are_multiples_of_4_mb_and_double_to_the_most :: proc(t: ^testing.T) {
	testkit.begin(t)
	sizes := allocation_sizes_make(16 * MB, 256 * MB, 1, 10 * MB)
	for size, count in ([6]u64{16, 32, 64, 128, 256, 256}) {
		testing.expect_value(t, allocation_sizes_get_memblock_size(sizes, false, count), size * MB)
	}
	for size, count in ([4]u64{4, 8, 12, 12}) {
		testing.expect_value(t, allocation_sizes_get_memblock_size(sizes, true, count), size * MB)
	}
}

// A device without a driver, whose memory objects are numbers. Each test uses it
// through a `vk.Device` that points at it.
Fake_Device :: struct {
	allocated:   map[vk.DeviceMemory]vk.DeviceSize,
	next:        vk.DeviceMemory,
	// The memory type whose allocations fail, or -1.
	full_type:   i64,
	refuses_map: bool,
	mapped:      int,
	bytes_:      [16]u8, // what every mapping starts at
}

fake_functions :: proc() -> Vulkan_Functions {
	return {
		AllocateMemory = proc "system" (
			device: vk.Device,
			info: ^vk.MemoryAllocateInfo,
			_: ^vk.AllocationCallbacks,
			memory: ^vk.DeviceMemory,
		) -> vk.Result {
			context = support.thread_context(support.process_allocator())
			self := (^Fake_Device)(device)
			if self.full_type == i64(info.memoryTypeIndex) {
				return .ERROR_OUT_OF_DEVICE_MEMORY
			}
			self.next += 1
			self.allocated[self.next] = info.allocationSize
			memory^ = self.next
			return .SUCCESS
		},
		FreeMemory = proc "system" (device: vk.Device, memory: vk.DeviceMemory, _: ^vk.AllocationCallbacks) {
			context = support.thread_context(support.process_allocator())
			delete_key(&(^Fake_Device)(device).allocated, memory)
		},
		MapMemory = proc "system" (
			device: vk.Device,
			_: vk.DeviceMemory,
			_, _: vk.DeviceSize,
			_: vk.MemoryMapFlags,
			data: ^rawptr,
		) -> vk.Result {
			self := (^Fake_Device)(device)
			if self.refuses_map {
				return .ERROR_MEMORY_MAP_FAILED
			}
			self.mapped += 1
			data^ = &self.bytes_
			return .SUCCESS
		},
		UnmapMemory = proc "system" (device: vk.Device, _: vk.DeviceMemory) {
			(^Fake_Device)(device).mapped -= 1
		},
	}
}

// A discrete GPU's memory: its own, the CPU's, and a small part of its own that
// the CPU reaches.
GPU_MEMORY :: 0
CPU_MEMORY :: 1
SHARED_MEMORY :: 2

fake_allocator :: proc(device: ^Fake_Device) -> Allocator {
	properties: vk.PhysicalDeviceMemoryProperties
	properties.memoryTypeCount = 3
	properties.memoryTypes[GPU_MEMORY] = {
		propertyFlags = {.DEVICE_LOCAL},
		heapIndex     = 0,
	}
	properties.memoryTypes[CPU_MEMORY] = {
		propertyFlags = {.HOST_VISIBLE, .HOST_COHERENT},
		heapIndex     = 1,
	}
	properties.memoryTypes[SHARED_MEMORY] = {
		propertyFlags = {.DEVICE_LOCAL, .HOST_VISIBLE, .HOST_COHERENT},
		heapIndex     = 2,
	}
	properties.memoryHeapCount = 3
	properties.memoryHeaps[0].size = vk.DeviceSize(1024 * MB)
	properties.memoryHeaps[1].size = vk.DeviceSize(1024 * MB)
	properties.memoryHeaps[2].size = vk.DeviceSize(16 * MB)
	return allocator_make(
		{
			device = vk.Device(device),
			functions = fake_functions(),
			memory_properties = properties,
			buffer_image_granularity = 1024,
			allocation_sizes = allocation_sizes_make(8 * MB, 8 * MB, 4 * MB, 4 * MB),
		},
	)
}

fake_device_make :: proc() -> Fake_Device {
	return {full_type = -1, allocated = make(map[vk.DeviceMemory]vk.DeviceSize, support.process_allocator())}
}

fake_device_destroy :: proc(t: ^testing.T, device: ^Fake_Device, loc := #caller_location) {
	testing.expect_value(t, len(device.allocated), 0, loc)
	testing.expect_value(t, device.mapped, 0, loc)
	delete(device.allocated)
}

request :: proc(size: u64, location: Memory_Location, types: u32 = 0b111) -> Allocation_Create_Desc {
	return {
		name = "request",
		requirements = {size = vk.DeviceSize(size), alignment = 256, memoryTypeBits = types},
		location = location,
		linear = true,
	}
}

@(test)
port__small_allocations_share_a_block :: proc(t: ^testing.T) {
	testkit.begin(t)
	device := fake_device_make()
	defer fake_device_destroy(t, &device)
	memory := fake_allocator(&device)
	defer allocator_destroy(&memory)

	allocations: [16]Allocation
	for &allocation, i in allocations {
		err: Error
		allocation, err = allocator_allocate(&memory, request(1000, .Gpu_Only))
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, allocation.memory, allocations[0].memory)
		testing.expect_value(t, allocation.offset, u64(i) * 1024)
		testing.expect(t, allocation.mapped_ptr == nil)
	}
	testing.expect_value(t, len(device.allocated), 1)
	testing.expect_value(t, allocator_capacity(&memory), 8 * MB)

	// A type's last block of many allocations stays.
	for &allocation in allocations {
		testing.expect_value(t, allocator_free(&memory, &allocation), Error.None)
		testing.expect_value(t, allocation, Allocation{})
		testing.expect_value(t, allocator_free(&memory, &allocation), Error.None)
	}
	testing.expect_value(t, allocator_capacity(&memory), 8 * MB)
}

@(test)
port__a_large_allocation_has_a_block_of_its_own :: proc(t: ^testing.T) {
	testkit.begin(t)
	device := fake_device_make()
	defer fake_device_destroy(t, &device)
	memory := fake_allocator(&device)
	defer allocator_destroy(&memory)
	large, err := allocator_allocate(&memory, request(20 * MB, .Gpu_Only))
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, device.allocated[large.memory], vk.DeviceSize(20 * MB))
	testing.expect_value(t, allocator_free(&memory, &large), Error.None)
	testing.expect_value(t, len(device.allocated), 0)
}

@(test)
port__the_cpu_writes_to_the_gpus_memory_until_it_is_full :: proc(t: ^testing.T) {
	testkit.begin(t)
	device := fake_device_make()
	defer fake_device_destroy(t, &device)
	memory := fake_allocator(&device)
	defer allocator_destroy(&memory)

	upload, err := allocator_allocate(&memory, request(1000, .Cpu_To_Gpu))
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, upload.memory_type_index, SHARED_MEMORY)
	testing.expect(t, upload.mapped_ptr == &device.bytes_)
	second, _ := allocator_allocate(&memory, request(1000, .Cpu_To_Gpu))
	testing.expect_value(t, uintptr(second.mapped_ptr) - uintptr(upload.mapped_ptr), 1024)

	// The first type whose flags the location needs is the CPU's.
	device.full_type = SHARED_MEMORY
	large, large_err := allocator_allocate(&memory, request(10 * MB, .Cpu_To_Gpu))
	testing.expect_value(t, large_err, Error.None)
	testing.expect_value(t, large.memory_type_index, CPU_MEMORY)
	larger, larger_err := allocator_allocate(&memory, request(20 * MB, .Cpu_To_Gpu))
	testing.expect_value(t, larger_err, Error.None)
	testing.expect_value(t, larger.memory_type_index, CPU_MEMORY)

	for allocation in ([]^Allocation{&upload, &second, &large, &larger}) {
		testing.expect_value(t, allocator_free(&memory, allocation), Error.None)
	}
}

@(test)
port__a_refused_allocation_leaves_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	device := fake_device_make()
	defer fake_device_destroy(t, &device)
	memory := fake_allocator(&device)
	defer allocator_destroy(&memory)
	refused :: proc(
		t: ^testing.T,
		memory: ^Allocator,
		desc: Allocation_Create_Desc,
		want: Error,
		loc := #caller_location,
	) {
		allocation, err := allocator_allocate(memory, desc)
		testing.expect_value(t, err, want, loc)
		testing.expect_value(t, allocation, Allocation{}, loc)
	}
	refused(t, &memory, request(0, .Gpu_Only), .Invalid_Allocation_Create_Desc)
	unaligned := request(16, .Gpu_Only)
	unaligned.requirements.alignment = 3
	refused(t, &memory, unaligned, .Invalid_Allocation_Create_Desc)
	refused(t, &memory, request(16, .Gpu_Only, 1 << CPU_MEMORY), .No_Compatible_Memory_Type_Found)
	refused(t, &memory, request(2048 * MB, .Gpu_Only), .Out_Of_Memory)
	device.full_type = GPU_MEMORY
	refused(t, &memory, request(16, .Gpu_Only), .Out_Of_Memory)
	device.refuses_map = true
	refused(t, &memory, request(16, .Gpu_To_Cpu), .Failed_To_Map)
}

@(test)
port__a_destroyed_allocator_frees_what_was_left :: proc(t: ^testing.T) {
	testkit.begin(t)
	capture := support.capture_make()
	defer support.capture_destroy(&capture)
	subscriber := support.capture_subscriber(&capture)
	context.logger = support.subscriber_logger(&subscriber)
	device := fake_device_make()
	defer fake_device_destroy(t, &device)
	memory := fake_allocator(&device)
	_, _ = allocator_allocate(&memory, request(16, .Gpu_Only))
	_, _ = allocator_allocate(&memory, request(20 * MB, .Gpu_Only))
	allocator_destroy(&memory)
	testing.expect_value(t, len(capture.events), 2)
	for event in capture.events {
		testing.expect_value(t, event.level, support.Level.Warn)
		testing.expect_value(t, event.target, LOG_TARGET)
	}
}

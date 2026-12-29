// Package mln_third_party_gpu_allocator places many buffers and images in few
// blocks of a GPU's memory, as the gpu-allocator crate 0.28.0 (MIT or
// Apache-2.0 license) does: drivers allow only some thousands of allocations,
// and each is slow.
//
// - `Allocator`: the blocks of a Vulkan device's memory types, which grow with
//   what is allocated (vulkan.odin).
// - `D3d12_Allocator`: the heaps of a D3D12 device, on Windows
//   (d3d12_windows.odin).
// - `Free_List_Allocator`: the parts of one block (free_list.odin). It knows no
//   graphics API.
//
// It leaves out dedicated allocations on request, device addresses, stack traces
// and reports. Nothing here locks: an allocator belongs to one thread at a time.
package mln_third_party_gpu_allocator

import "mln:support"

// The log target of this package's events.
@(private)
LOG_TARGET :: "gpu_allocator"

@(private)
MB :: u64(1024 * 1024)

// Where the memory of an allocation is.
Memory_Location :: enum {
	// Wherever the driver likes.
	Unknown,
	// Memory that only the GPU reaches, usually its fastest.
	Gpu_Only,
	// Mapped memory for what the CPU writes and the GPU reads.
	Cpu_To_Gpu,
	// Mapped memory for what the GPU writes and the CPU reads.
	Gpu_To_Cpu,
}

// Why an allocation or a release failed.
Error :: enum {
	None,
	// The block, the heap or the driver has no room.
	Out_Of_Memory,
	// The driver can't map the memory of a block that the CPU reaches.
	Failed_To_Map,
	// No memory type suits both the requirements and the location.
	No_Compatible_Memory_Type_Found,
	// A size of zero, or an alignment that is no power of two.
	Invalid_Allocation_Create_Desc,
	// The driver failed in another way, or the allocation isn't one of this
	// allocator's.
	Internal,
}

// The error's text.
@(require_results)
error_string :: proc(err: Error) -> string {
	switch err {
	case .None:
		return "no error"
	case .Out_Of_Memory:
		return "Out of memory"
	case .Failed_To_Map:
		return "Failed to map memory"
	case .No_Compatible_Memory_Type_Found:
		return "No compatible memory type available"
	case .Invalid_Allocation_Create_Desc:
		return "Invalid AllocationCreateDesc"
	case .Internal:
		return "Internal error"
	}
	return ""
}

// The sizes of the blocks that hold many allocations. The first block of a
// memory type has the least size, and each further one twice as much, up to the
// most; as blocks go, the next one is smaller again. An allocation larger than
// the next block gets a block of its own, whatever its size.
//
// Make one with `allocation_sizes_make`, which keeps every size between 4 MB and
// 256 MB, and a multiple of 4 MB.
Allocation_Sizes :: struct {
	min_device_memblock_size: u64,
	max_device_memblock_size: u64,
	min_host_memblock_size:   u64,
	max_host_memblock_size:   u64,
}

// The sizes of blocks that only the GPU reaches (`device`) and that the CPU
// reaches too (`host`): the least, and the most, which are no less.
@(require_results)
allocation_sizes_make :: proc(
	min_device_memblock_size, max_device_memblock_size: u64,
	min_host_memblock_size, max_host_memblock_size: u64,
) -> Allocation_Sizes {
	min_device := adjust_memblock_size(min_device_memblock_size, "Device")
	min_host := adjust_memblock_size(min_host_memblock_size, "Host")
	return {
		min_device_memblock_size = min_device,
		max_device_memblock_size = max(min_device, adjust_memblock_size(max_device_memblock_size, "Device")),
		min_host_memblock_size = min_host,
		max_host_memblock_size = max(min_host, adjust_memblock_size(max_host_memblock_size, "Host")),
	}
}

@(private = "file")
adjust_memblock_size :: proc(size: u64, kind: string) -> u64 {
	clamped := clamp(size, 4 * MB, 256 * MB)
	if clamped % (4 * MB) == 0 {
		return clamped
	}
	rounded := (clamped / (4 * MB) + 1) * 4 * MB
	support.log_event(
		.Warn,
		LOG_TARGET,
		"memory block size must be a multiple of 4MB",
		{"kind", kind},
		{"rounded_to_mb", rounded / MB},
	)
	return rounded
}

// The size of the next block of a memory type that has `count` blocks of many
// allocations already.
@(private)
allocation_sizes_get_memblock_size :: proc(self: Allocation_Sizes, is_host: bool, count: int) -> u64 {
	min_size, max_size := self.min_device_memblock_size, self.max_device_memblock_size
	if is_host {
		min_size, max_size = self.min_host_memblock_size, self.max_host_memblock_size
	}
	// 4 MB becomes 256 MB in six steps.
	return min(min_size << uint(min(count, 7)), max_size)
}

package mln_backends_d3d12

// The descriptor heaps of a `D3d12_Gpu`: CPU-only heaps that views are made in, the
// shader-visible heap of texture tables, and the shader-visible sampler heap.

import "base:runtime"
import "core:fmt"
import mln_gfx "mln:gfx"
import "vendor:directx/d3d12"

// The descriptors of each CPU-only heap.
@(private = "file")
CPU_HEAP_SIZE :: u32(256)
// The texture tables of the shader-visible heap: as many bindings with textures as a
// `D3d12_Gpu` has at once.
@(private = "file")
TABLES :: u32(32 << 10)
// The descriptors of a texture table: one for each texture a shader reads.
@(private)
TABLE_SIZE :: u32(mln_gfx.IMAGE_TEXTURE_COUNT)

@(private = "file")
create_heap :: proc(
	device: ^d3d12.IDevice,
	kind: d3d12.DESCRIPTOR_HEAP_TYPE,
	count: u32,
	shader_visible: bool,
) -> (
	heap: ^d3d12.IDescriptorHeap,
	err: mln_gfx.Gpu_Error,
) {
	desc := d3d12.DESCRIPTOR_HEAP_DESC {
		Type           = kind,
		NumDescriptors = count,
		Flags          = {.SHADER_VISIBLE} if shader_visible else {},
	}
	code := device->CreateDescriptorHeap(&desc, d3d12.IDescriptorHeap_UUID, (^rawptr)(&heap))
	call_error("CreateDescriptorHeap", code) or_return
	return heap, nil
}

@(private = "file")
cpu_start :: proc(heap: ^d3d12.IDescriptorHeap) -> (handle: d3d12.CPU_DESCRIPTOR_HANDLE) {
	heap->GetCPUDescriptorHandleForHeapStart(&handle)
	return handle
}

@(private = "file")
descriptor_at :: proc(start: d3d12.CPU_DESCRIPTOR_HANDLE, increment, index: u32) -> d3d12.CPU_DESCRIPTOR_HANDLE {
	return {ptr = start.ptr + d3d12.SIZE_T(increment * index)}
}

// A descriptor of a CPU-only heap.
@(private)
Cpu_Slot :: struct {
	handle: d3d12.CPU_DESCRIPTOR_HANDLE,
	heap:   u32,
	index:  u32,
}

// Descriptors of one type in CPU-only heaps, which grow a heap at a time.
@(private)
Cpu_Descriptors :: struct {
	kind:      d3d12.DESCRIPTOR_HEAP_TYPE,
	increment: u32,
	heaps:     [dynamic]^d3d12.IDescriptorHeap, // Owned: one reference each.
	// The descriptors given back, then the next of the last heap.
	free:      [dynamic]Cpu_Slot, // Owned.
	next:      u32,
}

// No heaps yet. Returns memory from `allocator`; free it with
// `cpu_descriptors_destroy`.
@(private)
@(require_results)
cpu_descriptors_make :: proc(
	device: ^d3d12.IDevice,
	kind: d3d12.DESCRIPTOR_HEAP_TYPE,
	allocator := context.allocator,
) -> Cpu_Descriptors {
	return {
		kind = kind,
		increment = device->GetDescriptorHandleIncrementSize(kind),
		heaps = make([dynamic]^d3d12.IDescriptorHeap, allocator),
		free = make([dynamic]Cpu_Slot, allocator),
		next = CPU_HEAP_SIZE,
	}
}

@(private)
cpu_descriptors_destroy :: proc(self: ^Cpu_Descriptors) {
	for &heap in self.heaps {
		com_release(&heap)
	}
	delete(self.heaps)
	delete(self.free)
	self^ = {}
}

@(private)
cpu_descriptors_allocate :: proc(
	self: ^Cpu_Descriptors,
	device: ^d3d12.IDevice,
) -> (
	slot: Cpu_Slot,
	err: mln_gfx.Gpu_Error,
) {
	if free, ok := pop_safe(&self.free); ok {
		return free, nil
	}
	if self.next == CPU_HEAP_SIZE {
		append(&self.heaps, create_heap(device, self.kind, CPU_HEAP_SIZE, false) or_return)
		self.next = 0
	}
	index := self.next
	self.next += 1
	heap := u32(len(self.heaps)) - 1
	return {descriptor_at(cpu_start(self.heaps[heap]), self.increment, index), heap, index}, nil
}

@(private)
cpu_descriptors_free :: proc(self: ^Cpu_Descriptors, slot: Cpu_Slot) {
	append(&self.free, slot)
}

// The shader-visible heap of texture tables, each `TABLE_SIZE` descriptors, which a
// draw's bindings point at.
@(private)
Table_Heap :: struct {
	heap:      ^d3d12.IDescriptorHeap, // Owned: one reference.
	increment: u32,
	cpu_start: d3d12.CPU_DESCRIPTOR_HANDLE,
	gpu_start: d3d12.GPU_DESCRIPTOR_HANDLE,
	free:      [dynamic]u32, // Owned.
	next:      u32,
	// A view of no texture, which a table holds where its shader reads no texture.
	null:      ^d3d12.IDescriptorHeap, // Owned: one reference.
}

// Returns memory from `allocator`; free it with `table_heap_destroy`.
@(private)
table_heap_make :: proc(
	device: ^d3d12.IDevice,
	allocator := context.allocator,
) -> (
	self: Table_Heap,
	err: mln_gfx.Gpu_Error,
) {
	self.free = make([dynamic]u32, allocator)
	defer if err != nil {
		table_heap_destroy(&self)
	}
	self.heap = create_heap(device, .CBV_SRV_UAV, TABLES * TABLE_SIZE, true) or_return
	self.null = create_heap(device, .CBV_SRV_UAV, 1, false) or_return
	null_view := d3d12.SHADER_RESOURCE_VIEW_DESC {
		Format                  = .R8G8B8A8_UNORM,
		ViewDimension           = .TEXTURE2D,
		Shader4ComponentMapping = d3d12.DEFAULT_SHADER_4_COMPONENT_MAPPING,
	}
	null_view.Texture2D = {
		MipLevels = 1,
	}
	device->CreateShaderResourceView(nil, &null_view, cpu_start(self.null))
	self.increment = device->GetDescriptorHandleIncrementSize(.CBV_SRV_UAV)
	self.cpu_start = cpu_start(self.heap)
	self.heap->GetGPUDescriptorHandleForHeapStart(&self.gpu_start)
	return self, nil
}

@(private)
table_heap_destroy :: proc(self: ^Table_Heap) {
	com_release(&self.heap)
	com_release(&self.null)
	delete(self.free)
	self^ = {}
}

// A table whose descriptors view `views`, by the texture index, and no texture where
// the handle is null.
@(private)
table_heap_allocate :: proc(
	self: ^Table_Heap,
	device: ^d3d12.IDevice,
	views: [TABLE_SIZE]d3d12.CPU_DESCRIPTOR_HANDLE,
) -> (
	table: u32,
	err: mln_gfx.Gpu_Error,
) {
	reused: bool
	if table, reused = pop_safe(&self.free); !reused {
		if self.next == TABLES {
			return 0, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("more than %d bindings with textures", TABLES))
		}
		table = self.next
		self.next += 1
	}
	// The table's descriptors aren't in use: it was never handed out, or the work of
	// its bindings has finished.
	null := cpu_start(self.null)
	for view, index in views {
		dest := descriptor_at(self.cpu_start, self.increment, table * TABLE_SIZE + u32(index))
		device->CopyDescriptorsSimple(1, dest, view if view.ptr != 0 else null, .CBV_SRV_UAV)
	}
	return table, nil
}

// The start of `table` for `SetGraphicsRootDescriptorTable`.
@(private)
@(require_results)
table_heap_gpu :: proc(self: ^Table_Heap, table: u32) -> d3d12.GPU_DESCRIPTOR_HANDLE {
	return {ptr = self.gpu_start.ptr + u64(self.increment * table * TABLE_SIZE)}
}

// Takes back `table`, whose bindings' work has finished.
@(private)
table_heap_free :: proc(self: ^Table_Heap, table: u32) {
	append(&self.free, table)
}

// The shader-visible sampler heap: a sampler for each state, kept as long as the
// heap, as there are few states.
@(private)
Sampler_Heap :: struct {
	heap:      ^d3d12.IDescriptorHeap, // Owned: one reference.
	increment: u32,
	slots:     map[mln_gfx.Sampler_State]u32, // Owned.
}

// Returns memory from `allocator`; free it with `sampler_heap_destroy`.
@(private)
sampler_heap_make :: proc(
	device: ^d3d12.IDevice,
	allocator: runtime.Allocator,
) -> (
	self: Sampler_Heap,
	err: mln_gfx.Gpu_Error,
) {
	heap := create_heap(device, .SAMPLER, SAMPLER_HEAP_SIZE, true) or_return
	return {
			heap = heap,
			increment = device->GetDescriptorHandleIncrementSize(.SAMPLER),
			slots = make(map[mln_gfx.Sampler_State]u32, allocator),
		},
		nil
}

@(private)
sampler_heap_destroy :: proc(self: ^Sampler_Heap) {
	com_release(&self.heap)
	delete(self.slots)
	self^ = {}
}

// The index in the heap of the sampler of `state`, made on first use.
@(private)
sampler_heap_slot :: proc(
	self: ^Sampler_Heap,
	device: ^d3d12.IDevice,
	state: mln_gfx.Sampler_State,
) -> (
	slot: u32,
	err: mln_gfx.Gpu_Error,
) {
	if made, ok := self.slots[state]; ok {
		return made, nil
	}
	slot = u32(len(self.slots))
	if slot == SAMPLER_HEAP_SIZE {
		return 0, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("more than %d sampler states", SAMPLER_HEAP_SIZE))
	}
	linear := state.filter == .Linear
	mipmapped := mln_gfx.sampler_state_uses_mipmaps(state)
	anisotropy := mln_gfx.sampler_state_anisotropy(state)
	filter: d3d12.FILTER
	comparison := d3d12.COMPARISON_FUNC.NEVER
	if compare, compares := state.compare.?; compares {
		filter = .COMPARISON_MIN_MAG_LINEAR_MIP_POINT if linear else .COMPARISON_MIN_MAG_MIP_POINT
		comparison = COMPARISON_FUNCS[compare]
	} else if anisotropy > 1 {
		filter = .ANISOTROPIC
	} else if linear {
		filter = .MIN_MAG_MIP_LINEAR if mipmapped else .MIN_MAG_LINEAR_MIP_POINT
	} else {
		filter = .MIN_MAG_POINT_MIP_LINEAR if mipmapped else .MIN_MAG_MIP_POINT
	}
	address :: proc(wrap: mln_gfx.Texture_Wrap_Type) -> d3d12.TEXTURE_ADDRESS_MODE {
		return .WRAP if wrap == .Repeat else .CLAMP
	}
	desc := d3d12.SAMPLER_DESC {
		Filter         = filter,
		AddressU       = address(state.wrap_u),
		AddressV       = address(state.wrap_v),
		AddressW       = .CLAMP,
		// D3D12's most.
		MaxAnisotropy  = u32(min(anisotropy, 16)),
		ComparisonFunc = comparison,
		// Without mips, level 0 only.
		MaxLOD         = max(f32) if state.mipmapped else 0,
	}
	// The slot is past every sampler handed out, so no work reads it.
	device->CreateSampler(&desc, descriptor_at(cpu_start(self.heap), self.increment, slot))
	self.slots[state] = slot
	return slot, nil
}

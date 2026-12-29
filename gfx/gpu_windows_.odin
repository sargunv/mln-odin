package mln_gfx

import "core:slice"

// CPU-mirrored multi-window ring for host-visible uniform and storage buffers.
//
// Backends that write uniform and storage buffers directly from the CPU into
// mapped memory allocate one window per batch that may be in flight, so the
// CPU updates the window of the batch being recorded while the GPU reads the
// other windows. `Buffer_Windows` holds a buffer's CPU mirror and per-window
// currency bitmask; `Window_Ring` tracks the open batch window and the
// buffers whose other windows still need to catch up.

// A uniform or storage buffer's CPU mirror and per-window currency mask.
// Free it with `buffer_windows_destroy`.
Buffer_Windows :: struct {
	contents: [dynamic]u8, // Owned.
	// The bytes from the start of one window to the next in GPU memory.
	stride:   u64,
	// Bit `i` is set when window `i` in GPU memory holds `contents`.
	current:  u32,
}

// Frees the mirror.
buffer_windows_destroy :: proc(self: ^Buffer_Windows) {
	delete(self.contents)
	self^ = {}
}

// Whether `contents` already holds `data` at `offset`.
@(require_results)
buffer_windows_matches :: proc(self: ^Buffer_Windows, offset: int, data: []u8) -> bool {
	return slice.equal(self.contents[offset:offset + len(data)], data)
}

// Coordinates a ring of `count` buffer windows across batches. Free it with
// `window_ring_destroy`.
Window_Ring :: struct {
	count: int,
	// The serial of the batch whose window is open, and its window index.
	open:  Window_Ring_Open,
	// Buffers whose windows do not all hold their latest contents.
	stale: [dynamic]Buffer_Id, // Owned.
}

// The submission of a ring's open batch, and the window it writes.
@(private = "file")
Window_Ring_Open :: struct {
	serial: u64,
	window: int,
}

// What `window_ring_activate` gives its callback for each stale buffer.
Window_Sync :: struct {
	window:      int,
	all:         u32,
	still_stale: bool,
}

// Marks `windows`'s copy of the activated window as up to date. When it was
// stale, the caller copies `bytes_` into host-visible memory at `at`. `bytes_`
// is borrowed: valid until `windows` changes.
@(require_results)
window_sync_sync :: proc(self: ^Window_Sync, windows: ^Buffer_Windows) -> (at: int, bytes_: []u8, stale: bool) {
	bit := u32(1) << u32(self.window)
	if windows.current & bit == 0 {
		at, bytes_, stale = self.window * int(windows.stride), windows.contents[:], true
		windows.current |= bit
	}
	self.still_stale = windows.current != self.all
	return
}

// A ring of `count` windows (clamped to `1..=32`). Returns memory from
// `allocator`; free with `window_ring_destroy`.
@(require_results)
window_ring_make :: proc(count: int, allocator := context.allocator) -> Window_Ring {
	return Window_Ring{count = clamp(count, 1, 32), stale = make([dynamic]Buffer_Id, allocator)}
}

// Frees the stale list.
window_ring_destroy :: proc(self: ^Window_Ring) {
	delete(self.stale)
	self^ = {}
}

// Creates a zero-initialized `Buffer_Windows` of `size` bytes whose
// per-window stride is rounded up to `alignment`. All windows start
// marked current (the caller zeroes the GPU allocation across all
// `stride * count` bytes). Returns memory from `allocator`; free with
// `buffer_windows_destroy`.
@(require_results)
window_ring_make_buffer :: proc(
	self: ^Window_Ring,
	size: u64,
	alignment: u64,
	allocator := context.allocator,
) -> Buffer_Windows {
	align := max(alignment, 1)
	rem := size % align
	stride := size if rem == 0 else size + (align - rem)
	return Buffer_Windows {
		contents = make([dynamic]u8, int(size), allocator),
		stride = stride,
		current = window_ring_all_mask(self),
	}
}

// The window index if batch `serial` already has its window open.
@(require_results)
window_ring_opened :: proc(self: ^Window_Ring, serial: u64) -> (window: int, ok: bool) {
	if self.open.serial == serial {
		return self.open.window, true
	}
	return {}, false
}

// The earlier batch serial that must finish before batch `serial` may
// overwrite its window; not `ok` when the window has not been used yet.
@(require_results)
window_ring_wait_serial :: proc(self: ^Window_Ring, serial: u64) -> (earlier: u64, ok: bool) {
	count := u64(self.count)
	if serial > count {
		return serial - count, true
	}
	return {}, false
}

// Activates the window for batch `serial` after the caller has waited for
// `window_ring_wait_serial`. Visits every buffer with stale windows;
// buffers whose callback does not call `window_sync_sync` (e.g. destroyed
// buffers) are pruned from the stale list.
window_ring_activate :: proc {
	window_ring_activate_plain,
	window_ring_activate_data,
}

window_ring_activate_plain :: proc(
	self: ^Window_Ring,
	serial: u64,
	visit: proc(id: Buffer_Id, sync_: ^Window_Sync),
) -> int {
	return window_ring_activate_data(
		self,
		serial,
		proc(id: Buffer_Id, sync_: ^Window_Sync, visit: proc(id: Buffer_Id, sync_: ^Window_Sync)) {visit(id, sync_)},
		visit,
	)
}

window_ring_activate_data :: proc(
	self: ^Window_Ring,
	serial: u64,
	visit: proc(id: Buffer_Id, sync_: ^Window_Sync, data: $D),
	data: D,
) -> int {
	window := int(serial % u64(self.count))
	all := window_ring_all_mask(self)
	// The buffers still stale keep their order.
	kept := 0
	for id in self.stale {
		sync_ := Window_Sync {
			window = window,
			all    = all,
		}
		visit(id, &sync_, data)
		if sync_.still_stale {
			self.stale[kept] = id
			kept += 1
		}
	}
	resize(&self.stale, kept)
	self.open = {serial, window}
	return window
}

// Updates `windows` with `data` at `offset` for the open `window`, and
// records `id` as stale if other windows now lag behind. The caller copies
// `bytes_` into the buffer's memory at `at`: the written range (when `window`
// already held the rest of `contents`) or the entire buffer (when `window`
// was stale). `bytes_` is borrowed: valid until `windows` changes.
@(require_results)
window_ring_write :: proc(
	self: ^Window_Ring,
	id: Buffer_Id,
	windows: ^Buffer_Windows,
	window: int,
	offset: int,
	data: []u8,
) -> (
	at: int,
	bytes_: []u8,
) {
	end := offset + len(data)
	copy(windows.contents[offset:end], data)
	bit := u32(1) << u32(window)
	start, stop := offset, end
	if windows.current & bit == 0 {
		start, stop = 0, len(windows.contents)
	}
	if self.count > 1 && windows.current == window_ring_all_mask(self) {
		append(&self.stale, id)
	}
	windows.current = bit
	return window * int(windows.stride) + start, windows.contents[start:stop]
}

@(private = "file")
window_ring_all_mask :: proc(self: ^Window_Ring) -> u32 {
	return max(u32) >> (32 - u32(self.count))
}

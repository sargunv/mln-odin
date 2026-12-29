package mln_ffi_c

import "base:intrinsics"
import "base:runtime"
import "core:sync"
import "mln:support"

// The `u64` handles that name the library's objects, each kind in a table of
// its own.
//
// A handle is laid out most significant bit first as
//
//     bits 63..56  kind        1..255, so 0 is the null handle of every kind
//     bits 55..36  index       slot in the kind's table
//     bits 35..0   generation  how often the slot was filled, from 1
//
// Releasing a handle advances its slot's generation, and a slot whose
// generation runs out is never filled again, so no handle value ever names a
// second object.
//
// A table takes and gives handles as `u64`: a caller converts the header's
// handle types, as in `mln_map(handle)`.

// `MLN_HANDLE_NULL`: the handle that names no object. Untyped, so it compares
// with every handle type.
@(private)
NULL :: 0

@(private = "file")
GENERATION_BITS :: u32(36)
@(private = "file")
INDEX_BITS :: u32(20)
@(private)
MAX_GENERATION :: (u64(1) << GENERATION_BITS) - 1
@(private = "file")
MAX_INDEX :: (u64(1) << INDEX_BITS) - 1

// The kind of object a handle names, as its top byte.
@(private)
Handle_Kind :: enum u8 {
	Runtime                    = 1,
	Map                        = 2,
	Resource_Request           = 12,
	Resource_Transform_Request = 13,
	Acquired_Frame             = 20,
	Render_Frame_Batch         = 21,
	Delivery_Queue             = 23,
	Style_Expression           = 25,
	Gpu_Device                 = 26,
	Gesture_Recognizer         = 27,
	Registry_Builder           = 28,
	Registry                   = 29,
	Tile_Request               = 31,
	Gpu_Texture                = 32,
}

// The kind that `handle`'s top byte names, if any.
@(private, require_results)
handle_kind_of :: proc(handle: u64) -> (kind: Handle_Kind, ok: bool) {
	byte_ := u8(handle >> (INDEX_BITS + GENERATION_BITS))
	for named in Handle_Kind {
		if u8(named) == byte_ {
			return named, true
		}
	}
	return
}

// The C type's name, such as `mln_map`.
@(private, require_results)
handle_kind_name :: proc(self: Handle_Kind) -> string {
	switch self {
	case .Runtime:
		return "mln_runtime"
	case .Map:
		return "mln_map"
	case .Resource_Request:
		return "mln_resource_request"
	case .Resource_Transform_Request:
		return "mln_resource_transform_request"
	case .Acquired_Frame:
		return "mln_acquired_frame"
	case .Render_Frame_Batch:
		return "mln_render_frame_batch"
	case .Delivery_Queue:
		return "mln_delivery_queue"
	case .Style_Expression:
		return "mln_style_expression"
	case .Gpu_Device:
		return "mln_gpu_device"
	case .Gesture_Recognizer:
		return "mln_gesture_recognizer"
	case .Registry_Builder:
		return "mln_registry_builder"
	case .Registry:
		return "mln_registry"
	case .Tile_Request:
		return "mln_tile_request"
	case .Gpu_Texture:
		return "mln_gpu_texture"
	}
	return ""
}

@(private, require_results)
encode :: proc(kind: Handle_Kind, index: u64, generation: u64) -> u64 {
	return u64(kind) << (INDEX_BITS + GENERATION_BITS) | index << GENERATION_BITS | generation
}

@(private, require_results)
index_of :: proc(handle: u64) -> int {
	return int((handle >> GENERATION_BITS) & MAX_INDEX)
}

@(private = "file", require_results)
generation_of :: proc(handle: u64) -> u64 {
	return handle & MAX_GENERATION
}

// The objects of one handle kind, each a strong reference: `T` starts with
// `using arc: support.Arc`, and the last release runs the arc's `destroy`. The
// table's lock is never held while code outside the table runs, so an object's
// destroy and host callbacks are free to use any table.
//
// The library's tables live as long as the process, in the process allocator's
// memory. A test's own table sets `allocator` and is freed with
// `handle_table_destroy`.
//
// Crosses threads.
@(private)
Handle_Table :: struct($T: typeid) {
	kind:        Handle_Kind,
	slots_mutex: sync.Mutex,
	slots:       Slots(T), // guarded by slots_mutex
	// The allocator of the slots; zero: the process allocator, which the
	// first `insert` asks for.
	allocator:   runtime.Allocator,
}

@(private)
Slots :: struct($T: typeid) {
	slots: [dynamic]Slot(T), // Owned.
	free:  [dynamic]u32 `debug:"free"`, // Owned.
}

// `generation` is the one the slot issued last while `object` is set, and
// the one it issues next while it is empty. A retired slot's exceeds
// `MAX_GENERATION`.
@(private)
Slot :: struct($T: typeid) {
	generation: u64,
	object:     ^T, // Strong; nil: the slot is empty.
}

// Releases every object, then frees the slots, and leaves an empty table of the
// kind. No other thread may use the table.
@(private)
handle_table_destroy :: proc(self: ^Handle_Table($T)) {
	slots_destroy(&self.slots)
}

@(private = "file")
slots_destroy :: proc(self: ^Slots($T)) {
	for &slot in self.slots {
		slot_destroy(&slot)
	}
	delete(self.slots)
	delete(self.free)
	self^ = {}
}

@(private = "file")
slot_destroy :: proc(self: ^Slot($T)) {
	support.arc_release(self.object)
	self^ = {}
}

// Stores `object` and returns its new handle. Takes ownership of the strong
// reference `object` on every path.
@(private)
handle_table_insert :: proc(self: ^Handle_Table($T), object: ^T) -> (handle: u64, err: Error) {
	sync.mutex_lock(&self.slots_mutex)
	table := &self.slots
	if table.slots.allocator.procedure == nil {
		if self.allocator.procedure == nil {
			self.allocator = support.process_allocator()
		}
		table.slots = make([dynamic]Slot(T), self.allocator)
		table.free = make([dynamic]u32, self.allocator)
	}
	if len(table.free) > 0 {
		index := pop(&table.free)
		slot := &table.slots[index]
		slot.object = object
		handle = encode(self.kind, u64(index), slot.generation)
		sync.mutex_unlock(&self.slots_mutex)
		return handle, nil
	}
	index := u64(len(table.slots))
	if index > MAX_INDEX {
		sync.mutex_unlock(&self.slots_mutex)
		support.arc_release(object)
		return NULL, error_failedf("the %s handle table is full", handle_kind_name(self.kind))
	}
	append(&table.slots, Slot(T){generation = 1, object = object})
	sync.mutex_unlock(&self.slots_mutex)
	return encode(self.kind, index, 1), nil
}

// The object that `handle` names: a new strong reference, which the caller
// releases with `support.arc_release`.
@(private)
handle_table_get :: proc(self: ^Handle_Table($T), handle: u64) -> (object: ^T, err: Error) {
	sync.guard(&self.slots_mutex)
	table := &self.slots
	if live := slots_live(table, self.kind, handle); live != nil {
		return support.arc_clone(live.object), nil
	}
	return nil, handle_table_fault(self, table, handle)
}

// Retires `handle` and returns the object it named: the table's strong
// reference, which the caller now owns. Every copy of the handle is stale from
// here on.
@(private)
handle_table_remove :: proc(self: ^Handle_Table($T), handle: u64) -> (object: ^T, err: Error) {
	sync.guard(&self.slots_mutex)
	table := &self.slots
	slot := slots_live(table, self.kind, handle)
	if slot == nil {
		return nil, handle_table_fault(self, table, handle)
	}
	object = slot.object
	slot.object = nil
	slot.generation += 1
	if slot.generation <= MAX_GENERATION {
		append(&table.free, u32(index_of(handle)))
	}
	return object, nil
}

// The object that `handle` names, a new strong reference, or nil when the
// object was retired. A null handle, or one that names no object of the kind
// and never did, is an error.
@(private)
handle_table_find :: proc(self: ^Handle_Table($T), handle: u64) -> (object: ^T, err: Error) {
	sync.guard(&self.slots_mutex)
	table := &self.slots
	if live := slots_live(table, self.kind, handle); live != nil {
		return support.arc_clone(live.object), nil
	}
	if slots_issued(table, self.kind, handle) {
		return nil, nil
	}
	return nil, handle_table_fault(self, table, handle)
}

// Retires `handle` as `handle_table_remove` does, or returns nil when it was
// retired before. A null handle, or one that names no object of the kind and
// never did, is an error.
@(private)
handle_table_retire :: proc(self: ^Handle_Table($T), handle: u64) -> (object: ^T, err: Error) {
	object, err = handle_table_remove(self, handle)
	if err == nil {
		return object, nil
	}
	// A retired handle stays retired, so the second lock sees what the removal
	// saw.
	sync.guard(&self.slots_mutex)
	if slots_issued(&self.slots, self.kind, handle) {
		return nil, nil
	}
	return nil, err
}

// Why `handle` names no object of the table, whose lock the caller holds:
// `table` is what it guards.
@(private = "file", require_results)
handle_table_fault :: proc(self: ^Handle_Table($T), table: ^Slots(T), handle: u64) -> Error {
	expected := handle_kind_name(self.kind)
	if handle == NULL {
		return error_invalid_argumentf("%s handle must not be null", expected)
	}
	kind, ok := handle_kind_of(handle)
	if !ok {
		return error_invalid_argumentf("0x%x is not a valid %s handle", handle, expected)
	}
	if kind != self.kind {
		return error_invalid_argumentf(
			"handle 0x%x is an %s handle, not an %s handle",
			handle,
			handle_kind_name(kind),
			expected,
		)
	}
	if slots_issued(table, self.kind, handle) {
		// The handle once named a live object, so the call is out of order with
		// that object's life rather than a bad argument.
		return error_makef(
			.Invalid_State,
			"%s handle 0x%x is stale; the object it named has been released",
			expected,
			handle,
		)
	}
	return error_invalid_argumentf("%s handle 0x%x was never created by this process", expected, handle)
}

// Whether `handle` once named an object of the table, which has been
// retired since.
@(private = "file", require_results)
slots_issued :: proc(self: ^Slots($T), kind: Handle_Kind, handle: u64) -> bool {
	named, ok := handle_kind_of(handle)
	if !ok || named != kind || index_of(handle) >= len(self.slots) {
		return false
	}
	generation := generation_of(handle)
	return generation != 0 && generation < self.slots[index_of(handle)].generation
}

// Borrowed: valid while the table's lock is held.
@(private = "file", require_results)
slots_live :: proc(self: ^Slots($T), kind: Handle_Kind, handle: u64) -> ^Slot(T) {
	named, ok := handle_kind_of(handle)
	if !ok || named != kind || index_of(handle) >= len(self.slots) {
		return nil
	}
	slot := &self.slots[index_of(handle)]
	if slot.object == nil || slot.generation != generation_of(handle) {
		return nil
	}
	return slot
}

// Checks a handle out-parameter, which must point to the null handle so that a
// caller can't leak the handle it already holds there. The caller writes `out^`
// itself.
//
// `out` is null or points to a writable, initialized handle.
@(private, require_results)
out_handle :: proc(out: ^$H, name: string) -> Error where intrinsics.type_core_type(H) == u64 {
	if out != nil && out^ == NULL {
		return nil
	}
	return error_invalid_argumentf("%s must point to the null handle", name)
}

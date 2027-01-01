package mln_engine

import "core:slice"

import mln_gfx "mln:gfx"
import mln_wire "mln:wire"

// The indexes of draws. A draw owns indexes of its own (`Indexes`), and
// holds those it shares with other draws, such as a tile's bucket's or a
// layer's quad, in the context's store (`Index_Buffer`). The first
// draw's upload writes them to a buffer of the context's `Gpu`, freeing
// their data, unless they are dynamic: those keep it, and the uploads after
// their updates write them over the same buffer.

// The indexes before their upload.
@(private = "file")
Index_Data :: union #no_nil {
	[dynamic]u16, // Owned.
	// The indexes in the JavaScript array they arrived in, which the upload
	// writes from there.
	mln_wire.Host_Bytes, // Owned.
}

@(private = "file")
index_data_destroy :: proc(self: ^Index_Data) {
	switch &data in self {
	case [dynamic]u16:
		delete(data)
	case mln_wire.Host_Bytes:
		mln_wire.host_bytes_destroy(&data)
	}
	self^ = {}
}

// Indexes that `indexes_update` replaces, and the buffer that holds them from
// their first upload.
@(private = "file")
Dynamic_Indexes :: struct {
	data:     [dynamic]u16, // Owned.
	// The most indexes the buffer has room for.
	capacity: int,
	buffer:   Maybe(Buffer), // Owned.
	// Whether the next upload writes the data over the buffer.
	dirty:    bool,
}

@(private = "file")
dynamic_indexes_destroy :: proc(self: ^Dynamic_Indexes) {
	delete(self.data)
	if buffer, ok := &self.buffer.?; ok {
		buffer_destroy(buffer)
	}
	self^ = {}
}

// Where the indexes are.
@(private = "file")
Place :: union #no_nil {
	Index_Data, // Owned.
	Buffer, // Owned.
	Dynamic_Indexes, // Owned.
}

@(private = "file")
place_destroy :: proc(self: ^Place) {
	switch &place in self {
	case Index_Data:
		index_data_destroy(&place)
	case Buffer:
		buffer_destroy(&place)
	case Dynamic_Indexes:
		dynamic_indexes_destroy(&place)
	}
	self^ = {}
}

// Indexes: static ones, which an upload moves into their buffer, or dynamic
// ones, which updates replace in the same buffer. Free them with
// `indexes_destroy`.
@(private)
Indexes :: struct {
	len:   int,
	place: Place, // Owned.
}

@(private)
indexes_destroy :: proc(self: ^Indexes) {
	place_destroy(&self.place)
	self^ = {}
}

// Indexes holding `indexes`. Takes ownership of `indexes`.
@(private, require_results)
indexes_make :: proc(indexes: [dynamic]u16) -> Indexes {
	return {len = len(indexes), place = Index_Data(indexes)}
}

// Dynamic indexes holding a copy of `indexes`, in a buffer with room for
// `capacity` of them, so that updates write over it. Returns memory from
// `allocator`; free it with `indexes_destroy`.
@(private, require_results)
indexes_dynamic :: proc(indexes: []u16, capacity: int, allocator := context.allocator) -> Indexes {
	return {
		len = len(indexes),
		place = Dynamic_Indexes {
			data = slice.clone_to_dynamic(indexes, allocator),
			capacity = max(capacity, len(indexes)),
			dirty = len(indexes) > 0,
		},
	}
}

// Replaces dynamic indexes with a copy of `indexes`, which the next upload
// writes over their buffer. Returns false, leaving the indexes be, where they
// are static or the buffer has no room for as many.
@(private, require_results)
indexes_update :: proc(self: ^Indexes, indexes: []u16) -> bool {
	dynamic_ := (&self.place.(Dynamic_Indexes)) or_return
	if len(indexes) > dynamic_.capacity {
		return false
	}
	if !slice.equal(dynamic_.data[:], indexes) {
		resize(&dynamic_.data, len(indexes))
		copy(dynamic_.data[:], indexes)
		dynamic_.dirty = len(indexes) > 0
		self.len = len(indexes)
	}
	return true
}

// Whether updates may replace the indexes.
@(private = "file", require_results)
indexes_is_dynamic :: proc(self: ^Indexes) -> bool {
	_, ok := self.place.(Dynamic_Indexes)
	return ok
}

// Whether the next upload makes or writes the indexes' buffer.
@(private, require_results)
indexes_needs_upload :: proc(self: ^Indexes) -> bool {
	switch &place in self.place {
	case Index_Data:
		return true
	case Buffer:
		return false
	case Dynamic_Indexes:
		return place.dirty || place.buffer == nil && place.capacity > 0
	}
	return false
}

// Makes the next upload write dynamic indexes over their buffer, whose writes
// so far the GPU may not have taken.
@(private)
indexes_write_all_again :: proc(self: ^Indexes) {
	if dynamic_, ok := &self.place.(Dynamic_Indexes); ok && dynamic_.buffer != nil {
		dynamic_.dirty = len(dynamic_.data) > 0
	}
}

// Indexes holding those in a JavaScript array. Takes ownership of `indexes`.
@(private, require_results)
indexes_from_host :: proc(indexes: mln_wire.Host_Bytes) -> Indexes {
	return {len = indexes.len / size_of(u16), place = Index_Data(indexes)}
}

when ODIN_TEST {
	// Whether the CPU copy of the indexes is still there.
	@(private, require_results)
	indexes_has_data :: proc(self: ^Indexes) -> bool {
		_, ok := self.place.(Index_Data)
		return ok
	}
}

// The buffer of the indexes, once uploaded.
@(private = "file", require_results)
indexes_buffer :: proc(self: ^Indexes) -> (id: mln_gfx.Buffer_Id, ok: bool) {
	switch &place in self.place {
	case Index_Data:
	case Buffer:
		return place.id, true
	case Dynamic_Indexes:
		buffer := place.buffer.? or_return
		return buffer.id, true
	}
	return
}

// Writes the indexes to a buffer of `gpu` through `device`, unless they have
// one that holds them, and frees static ones. Indexes that fail to upload stay
// for the next try.
@(private)
indexes_upload :: proc(self: ^Indexes, gpu: ^mln_gfx.Gpu, device: ^Resources_Device) -> mln_gfx.Gpu_Error {
	if dynamic_, ok := &self.place.(Dynamic_Indexes); ok {
		return dynamic_indexes_upload(dynamic_, gpu, device)
	}
	data, ok := &self.place.(Index_Data)
	if !ok {
		return nil
	}
	buffer: Buffer
	switch &indexes in data {
	case [dynamic]u16:
		// Whole words go up in one write, where there is room for another index.
		padded := len(indexes) % 2 != 0 && cap(indexes) > len(indexes)
		if padded {
			append(&indexes, 0)
		}
		err: mln_gfx.Gpu_Error
		buffer, err = resources_device_buffer(device, gpu, .Index, slice.reinterpret([]u8, indexes[:]))
		if err != nil {
			if padded {
				pop(&indexes)
			}
			return err
		}
	case mln_wire.Host_Bytes:
		buffer = resources_device_buffer_from_host(device, gpu, .Index, &indexes) or_return
	}
	place_destroy(&self.place)
	self.place = buffer
	return nil
}

@(private = "file")
dynamic_indexes_upload :: proc(
	self: ^Dynamic_Indexes,
	gpu: ^mln_gfx.Gpu,
	device: ^Resources_Device,
) -> mln_gfx.Gpu_Error {
	data := slice.reinterpret([]u8, self.data[:])
	if buffer, made := &self.buffer.?; made {
		if self.dirty {
			resources_device_write(device, gpu, buffer, data) or_return
		}
	} else if self.capacity > 0 {
		size := self.capacity * size_of(u16)
		self.buffer = resources_device_buffer_of_size(device, gpu, .Index, data, size) or_return
	}
	self.dirty = false
	return nil
}

// The indexes a draw binds: its own, or those it shares through the
// context's store. Free them with `draw_indexes_destroy`.
@(private)
Draw_Indexes :: union #no_nil {
	Indexes, // Owned.
	Index_Buffer, // Owned.
}

// Frees the draw's own indexes, or gives up its handle of the shared ones.
@(private)
draw_indexes_destroy :: proc(self: ^Draw_Indexes) {
	switch &indexes in self {
	case Indexes:
		indexes_destroy(&indexes)
	case Index_Buffer:
		store_shared_destroy(&indexes)
	}
	self^ = {}
}

// The indexes, the draw's own or the store's; nil where the store has none.
// Borrowed: valid until `self` or the store's entry goes.
@(private = "file", require_results)
draw_indexes_indexes :: proc(self: ^Draw_Indexes, context_: ^Draw_Context) -> ^Indexes {
	switch &indexes in self {
	case Indexes:
		return &indexes
	case Index_Buffer:
		return draw_context_indexes(context_, &indexes)
	}
	return nil
}

// The number of indexes, which stays once the upload freed them.
@(private, require_results)
draw_indexes_len :: proc(self: ^Draw_Indexes, context_: ^Draw_Context) -> int {
	indexes := draw_indexes_indexes(self, context_)
	return indexes.len if indexes != nil else 0
}

when ODIN_TEST {
	// Whether the CPU copy of the indexes is still there.
	@(private, require_results)
	draw_indexes_has_data :: proc(self: ^Draw_Indexes, context_: ^Draw_Context) -> bool {
		indexes := draw_indexes_indexes(self, context_)
		return indexes != nil && indexes_has_data(indexes)
	}
}

// Writes the indexes to a buffer of `gpu`, unless they have one.
@(private)
draw_indexes_upload :: proc(self: ^Draw_Indexes, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) -> mln_gfx.Gpu_Error {
	switch &indexes in self {
	case Indexes:
		return indexes_upload(&indexes, gpu, &context_.device)
	case Index_Buffer:
		return draw_context_upload_indexes(context_, gpu, &indexes)
	}
	return nil
}

// The buffer of the indexes, once uploaded.
@(private, require_results)
draw_indexes_buffer :: proc(self: ^Draw_Indexes, context_: ^Draw_Context) -> (id: mln_gfx.Buffer_Id, ok: bool) {
	indexes := draw_indexes_indexes(self, context_)
	if indexes == nil {
		return
	}
	return indexes_buffer(indexes)
}

// Whether updates may replace the indexes.
@(private, require_results)
draw_indexes_is_dynamic :: proc(self: ^Draw_Indexes, context_: ^Draw_Context) -> bool {
	indexes := draw_indexes_indexes(self, context_)
	return indexes != nil && indexes_is_dynamic(indexes)
}

// What geometry made of the indexes holds: the store's indexes, which
// other draws share. The draw keeps its own. The caller owns the handle.
@(private, require_results)
draw_indexes_held :: proc(self: ^Draw_Indexes) -> Maybe(Held) {
	switch &indexes in self {
	case Indexes:
		return nil
	case Index_Buffer:
		return Held(store_shared_clone(&indexes))
	}
	return nil
}

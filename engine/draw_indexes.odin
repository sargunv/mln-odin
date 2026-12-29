package mln_engine

import "core:slice"

import mln_gfx "mln:gfx"
import mln_wire "mln:wire"

// The indexes of draws. A draw owns indexes of its own (`Indexes`), and
// holds those it shares with other draws, such as a tile's bucket's or a
// layer's quad, in the context's store (`Index_Buffer`). The first
// draw's upload writes them to a buffer of the context's `Gpu`, freeing
// their data.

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

// Where the indexes are.
@(private = "file")
Place :: union #no_nil {
	Index_Data, // Owned.
	Buffer, // Owned.
}

@(private = "file")
place_destroy :: proc(self: ^Place) {
	switch &place in self {
	case Index_Data:
		index_data_destroy(&place)
	case Buffer:
		buffer_destroy(&place)
	}
	self^ = {}
}

// Indexes, which don't change once made: an upload moves them into their
// buffer. Free them with `indexes_destroy`.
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
	buffer := (&self.place.(Buffer)) or_return
	return buffer.id, true
}

// Writes the indexes to a buffer of `gpu` through `device`, unless
// they have one, and frees them. Indexes that fail to upload stay for
// the next try.
@(private)
indexes_upload :: proc(self: ^Indexes, gpu: ^mln_gfx.Gpu, device: ^Resources_Device) -> mln_gfx.Gpu_Error {
	data, ok := &self.place.(Index_Data)
	if !ok {
		return nil
	}
	buffer: Buffer
	switch &indexes in data {
	case [dynamic]u16:
		buffer = resources_device_buffer(device, gpu, .Index, slice.reinterpret([]u8, indexes[:])) or_return
	case mln_wire.Host_Bytes:
		buffer = resources_device_buffer_from_host(device, gpu, .Index, &indexes) or_return
	}
	place_destroy(&self.place)
	self.place = buffer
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

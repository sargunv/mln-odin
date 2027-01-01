// derive_gen's fixture of the forms of a derived Wire read beyond a plain struct's: a read that
// starts from a generic default and keeps a container's drop procs, a stored allocator, boxed
// and `with` union variants and a polymorphic union; and the Debug of a wide flag enum.
package mln_style

import "base:runtime"
import mln_wire "../wire"

// A sequence whose items `drop` frees. Its read leaves `drop` nil.
Drop_List :: struct($T: typeid) {
	items: [dynamic]T, // Owned.
	drop:  proc(item: ^T),
}

drop_list_destroy :: proc(list: ^Drop_List($T)) {
	if list.drop != nil {
		for &item in list.items {
			list.drop(&item)
		}
	}
	delete(list.items)
}

// impl(Wire)
drop_list_write :: proc(self: ^Drop_List($T), w: ^mln_wire.Writer) {
	mln_wire.write_varint(w, u64(len(self.items)))
	for &item in self.items {
		wire_write(&item, w)
	}
}

// impl(Wire)
drop_list_read :: proc($L: typeid/Drop_List($T), r: ^mln_wire.Reader) -> (value: L, ok: bool) {
	n := mln_wire.reader_length(r) or_return
	value.items = make([dynamic]T, n)
	for &item in value.items {
		item, ok = wire_read(T, r)
		if !ok {
			delete(value.items)
			return {}, false
		}
	}
	return value, true
}

// A Rust struct generic over its items, whose `Default` the port can't write without the proc
// that drops them: its read takes `drop` too, and keeps it in `entries`.
// derive(Wire)
Keyed :: struct($T: typeid) {
	name:      string, // Owned.
	entries:   Drop_List(T),
	count:     u32,
	allocator: runtime.Allocator,
}

keyed_default :: proc($T: typeid, drop: proc(item: ^T), capacity := 0) -> Keyed(T) {
	return {entries = {items = make([dynamic]T, 0, capacity), drop = drop}, allocator = context.allocator}
}

keyed_destroy :: proc(self: ^Keyed($T)) {
	delete(self.name, self.allocator)
	drop_list_destroy(&self.entries)
}

// Rust `enum Shape { Number, Array(Box<ShapeArray>), Tally(#[wire(with = "tally_wire")] u32) }`.
// derive(Wire)
Shape :: union #no_nil {
	Shape_Number,
	^Shape_Array, // Owned.
	Shape_Tally, // wire:"with=tally_wire"
}
Shape_Number :: struct {}
Shape_Tally :: distinct u32

// A variant that a build has by its feature, a constant of the package.
FEATURE_LABEL :: true
FEATURE_ARROW :: false

// Rust's variants under `#[cfg(feature = "label")]` and `#[cfg(feature = "arrow")]`.
// derive(Wire)
Mark :: union #no_nil {
	Mark_Dot,
	Mark_Label, // wire:"when=FEATURE_LABEL"
	^Shape_Array, // Owned. wire:"when=FEATURE_ARROW"
	f32,
}
Mark_Dot :: struct {}
Mark_Label :: struct {
	size: u32,
}

mark_destroy :: proc(mark: ^Mark) {
	if array, is := mark.(^Shape_Array); is {
		shape_array_destroy(array)
		free(array)
	}
}

shape_destroy :: proc(shape: ^Shape) {
	if array, is := shape.(^Shape_Array); is {
		shape_array_destroy(array)
		free(array)
	}
}

// derive(Wire)
Shape_Array :: struct {
	item: Shape,
	n:    u32,
}

shape_array_destroy :: proc(array: ^Shape_Array) {
	shape_destroy(&array.item)
}

// Rust's `mod tally_wire`: a tally crosses as one byte.
tally_wire_write :: proc(self: ^Shape_Tally, w: ^mln_wire.Writer) {
	mln_wire.writer_push(w, u8(self^))
}

tally_wire_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == Shape_Tally {
	byte := mln_wire.reader_byte(r) or_return
	return T(byte), true
}

// Rust `enum Either<T> { Many(Vec<T>), One(T), Pair { a: T, b: T } }`.
// derive(Wire)
Either :: union($T: typeid) #no_nil {
	[dynamic]T, // Owned.
	T,
	Either_Pair(T),
}
Either_Pair :: struct($T: typeid) {
	a, b: T,
}

either_destroy :: proc(either: ^Either($T)) {
	if many, is := either.([dynamic]T); is {
		delete(many)
	}
}

// Look-around flags with values past the reach of a table indexed by them.
// derive(Debug)
Look :: enum u32 {
	Start        = 1 << 0,
	End          = 1 << 1,
	Word_Unicode = 1 << 17,
}

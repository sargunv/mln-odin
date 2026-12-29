package mln_third_party_geojson

import "base:runtime"
import "core:slice"

import serde_json "mln:third_party/serde_json"

// Positions
//
// [GeoJSON Format Specification § 3.1.1](https://tools.ietf.org/html/rfc7946#section-3.1.1)
//
// A position of up to two numbers holds them itself, and one of more holds a
// block, so that the coordinates of a large geometry are one array and not a
// block each. Read the numbers through `position_as_slice`.
//
//	position_1 := position_from_array2_f64({1.0, 2.0})
//	assert(position_as_slice(&position_1)[0] == 1.0)
//
// Free it with `position_destroy`.
Position :: struct {
	_inline: [2]f64, // the numbers, while there are at most two
	_len:    int,
	_heap:   ^Position_Heap, // Owned. nil: the numbers are in `_inline`.
}

// The numbers of a position of more than two, which follow the header.
@(private = "file")
Position_Heap :: struct {
	allocator: runtime.Allocator,
	capacity:  int,
}

@(private = "file")
position_heap_numbers :: proc(heap: ^Position_Heap) -> []f64 {
	return ([^]f64)(([^]Position_Heap)(heap)[1:])[:heap.capacity]
}

// The numbers. Borrowed: valid until the position changes, moves or is
// destroyed.
position_as_slice :: proc(p: ^Position) -> []f64 {
	numbers := p._inline[:] if p._heap == nil else position_heap_numbers(p._heap)
	return numbers[:p._len]
}

position_len :: proc(p: ^Position) -> int {
	return p._len
}

// Appends a number; the third moves the numbers to a block from `allocator`.
@(private)
position_push :: proc(p: ^Position, x: f64, allocator: runtime.Allocator) {
	capacity := len(p._inline) if p._heap == nil else p._heap.capacity
	if p._len == capacity {
		position_move_to_heap(p, 2 * capacity, allocator if p._heap == nil else p._heap.allocator)
	}
	p._len += 1
	position_as_slice(p)[p._len - 1] = x
}

// Moves the numbers to a new block of `capacity` numbers from `allocator`.
@(private = "file")
position_move_to_heap :: proc(p: ^Position, capacity: int, allocator: runtime.Allocator) {
	size := size_of(Position_Heap) + capacity * size_of(f64)
	block, _ := runtime.mem_alloc_non_zeroed(size, align_of(Position_Heap), allocator)
	heap := (^Position_Heap)(raw_data(block))
	heap^ = {
		allocator = allocator,
		capacity  = capacity,
	}
	copy(position_heap_numbers(heap), position_as_slice(p))
	previous := p._heap
	p._heap = heap
	if previous != nil {
		free(previous, previous.allocator)
	}
}

// The position of the numbers of `value`. Returns memory from `allocator`; free
// it with `position_destroy`.
position_from_slice :: proc(value: []f64, allocator := context.allocator) -> (p: Position) {
	if len(value) > len(p._inline) {
		position_move_to_heap(&p, len(value), allocator)
	}
	p._len = len(value)
	copy(position_as_slice(&p), value)
	return p
}

// Holds no memory of its own.
position_from_array2_f64 :: proc(value: [2]f64) -> Position {
	return {_inline = value, _len = 2}
}

// Returns memory from `allocator`; free it with `position_destroy`.
position_from_array3_f64 :: proc(value: [3]f64, allocator := context.allocator) -> Position {
	value := value
	return position_from_slice(value[:], allocator)
}

// Returns memory from `allocator`; free it with `position_destroy`.
position_clone :: proc(p: ^Position, allocator := context.allocator) -> Position {
	return position_from_slice(position_as_slice(p), allocator)
}

// Whether they have the same numbers (a NaN equals nothing).
position_equal :: proc(a, b: ^Position) -> bool {
	return slice.equal(position_as_slice(a), position_as_slice(b))
}

// Frees the block, if any.
position_destroy :: proc(p: ^Position) {
	if p._heap != nil {
		free(p._heap, p._heap.allocator)
	}
	p^ = {}
}

// Writes the numbers as a JSON array.
position_to_json :: proc(s: ^serde_json.Serializer, p: ^Position) {
	f64_seq_to_json(s, position_as_slice(p))
}

// Returns memory from `allocator`; free it with `position_destroy`.
position_deserialize :: proc(
	d: ^serde_json.Deserializer,
	allocator := context.allocator,
) -> (
	p: Position,
	err: serde_json.Error,
) {
	serde_json.deserializer_begin_seq(d, "a sequence") or_return
	first := true
	visit_err := position_deserialize_rest(d, &first, &p, allocator)
	if err = serde_json.deserializer_finish_seq(d, visit_err); err != nil {
		position_destroy(&p)
		return {}, err
	}
	return p, nil
}

// Returns memory from `allocator`; free it with `position_destroy`.
position_from_json :: proc(
	v: serde_json.Value,
	allocator := context.allocator,
) -> (
	p: Position,
	err: serde_json.Error,
) {
	array, ok := v.(serde_json.Array)
	if !ok {
		return {}, serde_json.error_invalid_type(serde_json.value_unexpected(v), "a sequence")
	}
	if err = position_extend_from_json(&p, array[:], allocator); err != nil {
		position_destroy(&p)
		return {}, err
	}
	return p, nil
}

// Appends the array's other numbers to `p`. On error the caller frees `p`.
@(private)
position_deserialize_rest :: proc(
	d: ^serde_json.Deserializer,
	first: ^bool,
	p: ^Position,
	allocator: runtime.Allocator,
) -> serde_json.Error {
	for serde_json.deserializer_seq_has_next_element(d, first) or_return {
		position_push(p, deserialize_f64(d) or_return, allocator)
	}
	return nil
}

// Appends the numbers of `elements` to `p`. On error the caller frees `p`.
@(private)
position_extend_from_json :: proc(
	p: ^Position,
	elements: []serde_json.Value,
	allocator: runtime.Allocator,
) -> serde_json.Error {
	for element in elements {
		position_push(p, f64_from_json(element) or_return, allocator)
	}
	return nil
}

@(private)
f64_seq_to_json :: proc(s: ^serde_json.Serializer, numbers: []f64) {
	serde_json.serializer_begin_array(s)
	for x in numbers {
		serde_json.serializer_element(s)
		serde_json.serializer_f64(s, x)
	}
	serde_json.serializer_end_array(s)
}

// Any JSON number, rounded to the nearest `f64`.
@(private)
deserialize_f64 :: proc(d: ^serde_json.Deserializer) -> (x: f64, err: serde_json.Error) {
	n := serde_json.deserializer_number(d, "f64") or_return
	x, _ = serde_json.value_as_f64(n)
	return x, nil
}

@(private)
f64_from_json :: proc(v: serde_json.Value) -> (x: f64, err: serde_json.Error) {
	ok: bool
	if x, ok = serde_json.value_as_f64(v); !ok {
		return 0, serde_json.error_invalid_type(serde_json.value_unexpected(v), "f64")
	}
	return x, nil
}

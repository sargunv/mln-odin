package mln_third_party_mlt_core

// Memory-limit enforcement shared by every layer format.

import "base:intrinsics"
import "mln:support"

// Default memory budget: 64 MiB.
@(private = "file")
DEFAULT_MAX_BYTES :: u32(64 * 1024 * 1024)

// Stateful decoder that enforces a per-tile memory budget during decoding.
//
// Each decoding proc charges the budget before performing heap allocations, so
// the total heap used never exceeds `max_bytes` (in bytes).
Decoder :: struct {
	// Keep track of the memory used when decoding a tile: raw->parsed transition
	budget:     Mem_Budget,
	// Reusable scratch buffer for the physical u32 decode pass.
	// Held here so its heap allocation is reused across streams without extra cost.
	buffer_u32: [dynamic]u32,
	// Reusable scratch buffer for the physical u64 decode pass.
	// Held here so its heap allocation is reused across streams without extra cost.
	buffer_u64: [dynamic]u64,
}

// A decoder with the default 64 MiB budget.
//
// Free with `decoder_destroy`.
@(require_results)
decoder_default :: proc(allocator := context.allocator) -> Decoder {
	return decoder_with_max_size(DEFAULT_MAX_BYTES, allocator)
}

// Create a decoder with a custom memory budget (in bytes).
//
// Free with `decoder_destroy`.
@(require_results)
decoder_with_max_size :: proc(max_bytes: u32, allocator := context.allocator) -> Decoder {
	return Decoder {
		budget = mem_budget_with_max_size(max_bytes),
		buffer_u32 = make([dynamic]u32, allocator),
		buffer_u64 = make([dynamic]u64, allocator),
	}
}

// Frees the scratch buffers.
decoder_destroy :: proc(self: ^Decoder) {
	delete(self.buffer_u32)
	delete(self.buffer_u64)
	self^ = {}
}

// Allocate a `[dynamic]T` with the given capacity, charging the decoder's budget for `capacity * size_of(T)` bytes.
// Use this instead of `make` in decode paths.
//
// Returns memory from `allocator`.
@(private)
decoder_alloc :: #force_inline proc(
	$T: typeid,
	self: ^Decoder,
	capacity: int,
	allocator := context.allocator,
) -> (
	buf: [dynamic]T,
	err: Mlt_Error,
) {
	bytes, overflow := intrinsics.overflow_mul(capacity, size_of(T))
	maybe_or_overflow(bytes, !overflow && capacity >= 0) or_return
	bytes_u32 := maybe_or_overflow(u32(bytes), bytes <= int(max(u32))) or_return
	mem_budget_consume(&self.budget, bytes_u32) or_return
	return make([dynamic]T, 0, capacity, allocator), nil
}

// Charge the budget for `size` raw bytes.
// Prefer `decoder_consume_items` when charging for a known-type collection.
@(private)
decoder_consume :: #force_inline proc(self: ^Decoder, size: u32) -> Mlt_Error {
	return mem_budget_consume(&self.budget, size)
}

// Charge the budget for `bytes` of copies, saturating at the largest charge.
@(private)
decoder_consume_copies :: #force_inline proc(self: ^Decoder, bytes_: int) -> Mlt_Error {
	size := u32(bytes_) if bytes_ >= 0 && bytes_ <= int(max(u32)) else max(u32)
	return mem_budget_consume(&self.budget, size)
}

// Charge the budget for `count` items of type `T` (`count * size_of(T)` bytes).
@(private)
decoder_consume_items :: #force_inline proc($T: typeid, self: ^Decoder, count: int) -> Mlt_Error {
	bytes, overflow := intrinsics.overflow_mul(count, size_of(T))
	maybe_or_overflow(bytes, !overflow && count >= 0) or_return
	size := maybe_or_overflow(u32(bytes), bytes <= int(max(u32))) or_return
	return mem_budget_consume(&self.budget, size)
}

// Return the unused portion of a pre-charged allocation budget.
//
// Call this after fully populating a `[dynamic]T` that was pre-allocated with `decoder_alloc`,
// passing the same `alloc_size` that was given to `decoder_alloc`.
//
// Returns an error if the array grew beyond `alloc_size` (malformed input caused more items
// than declared). Subtracts `(alloc_size - len(buf)) * size_of(T)` from the budget.
@(private)
decoder_adjust_alloc :: #force_inline proc(self: ^Decoder, buf: []$T, alloc_size: int) -> Mlt_Error {
	if len(buf) > alloc_size {
		return Mlt_Error_Invalid_Decoding_Stream_Size{len(buf), alloc_size}
	}
	// Return the unused portion of the pre-charged budget.
	unused := (alloc_size - len(buf)) * size_of(T)
	// unused fits in u32: it's at most alloc_size * size_of(T), which was checked to fit
	// in u32 when decoder_alloc() was called, so the truncating cast keeps it whole.
	mem_budget_adjust(&self.budget, u32(unused))
	return nil
}

// Reset the memory budget to zero, keeping scratch buffers allocated.
//
// Call this between tiles when reusing a single `Decoder` for multiple
// decodes - the per-tile budget is enforced fresh, but the internal
// scratch buffers are retained so they don't need to be re-allocated.
//
// Correctness precondition: only call this after freeing any decoded
// allocations returned from the previous tile. Resetting the budget while
// earlier decoded outputs are still alive makes the budget enforceable only
// per-tile and can bypass the stronger guarantee that total live heap tracked
// by this decoder never exceeds the configured maximum.
decoder_reset_budget :: proc(self: ^Decoder) {
	self.budget.bytes_used = 0
}

// Stateful parser that enforces a memory budget during parsing (binary -> raw structures).
//
// The parse chain reserves memory before allocations so total heap stays within the limit.
//
// ```odin
// parser_ := parser_default()
// layers, err := parser_parse_layers(&parser_, bytes_)
// ```
Parser :: struct {
	budget: Mem_Budget,
}

// A parser with the default 64 MiB budget.
@(require_results)
parser_default :: proc() -> Parser {
	return Parser{budget = mem_budget_with_max_size(DEFAULT_MAX_BYTES)}
}

// Parse a sequence of binary layers, reserving decoded memory against this parser's budget.
//
// The layers borrow `input`: valid until the tile bytes are freed. Returns
// memory from `allocator`; free each layer with `layer_destroy` and the array
// with `delete`.
parser_parse_layers :: proc(
	self: ^Parser,
	input: []u8,
	allocator := context.allocator,
) -> (
	layers: [dynamic]Layer,
	err: Mlt_Error,
) {
	input := input
	result := make([dynamic]Layer, allocator)
	when FEATURE_UNSTABLE_V2 {
		v2_names: map[string]struct{}
		v2_names.allocator = context.temp_allocator
	}
	for len(input) != 0 {
		rest, layer, layer_err := layer_from_bytes(input, self, allocator)
		if layer_err != nil {
			support.destroy_list(&result, layer_destroy)
			return nil, layer_err
		}
		input = rest
		append(&result, layer)
		when FEATURE_UNSTABLE_V2 {
			// v1 tiles repeat names.
			if v2, ok := layer.(Layer02); ok {
				name := v2.layer.name
				if name in v2_names {
					support.destroy_list(&result, layer_destroy)
					return nil, Mlt_Error_Duplicate_Layer_Name(name)
				}
				v2_names[name] = {}
			}
		}
	}
	return result, nil
}

// Reserve `size` bytes from the parse budget. Used internally by the parse chain.
@(private)
parser_reserve :: #force_inline proc(self: ^Parser, size: u32) -> Mlt_Error {
	return mem_budget_consume(&self.budget, size)
}

@(private)
Mem_Budget :: struct {
	// Hard ceiling: total decoded bytes may not exceed this value.
	max_bytes:  u32,
	// Running total of used bytes so far.
	bytes_used: u32,
}

// Create a budget with a custom limit (in bytes).
@(private = "file")
mem_budget_with_max_size :: proc(max_bytes: u32) -> Mem_Budget {
	return Mem_Budget{max_bytes = max_bytes}
}

// Take `adjustment` bytes off what is used, down to 0 at the least.
@(private = "file")
mem_budget_adjust :: #force_inline proc(self: ^Mem_Budget, adjustment: u32) {
	used, underflow := intrinsics.overflow_sub(self.bytes_used, adjustment)
	self.bytes_used = 0 if underflow else used
}

// Take `size` bytes from the allocation budget. Call this before the actual allocation.
@(private)
mem_budget_consume :: #force_inline proc(self: ^Mem_Budget, size: u32) -> Mlt_Error {
	used, overflow := intrinsics.overflow_add(self.bytes_used, size)
	if overflow || used > self.max_bytes {
		return Mlt_Error_Memory_Limit_Exceeded{limit = self.max_bytes, used = self.bytes_used, requested = size}
	}
	self.bytes_used = used
	return nil
}

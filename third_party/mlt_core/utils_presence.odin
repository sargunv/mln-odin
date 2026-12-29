package mln_third_party_mlt_core

import "base:intrinsics"
import "core:mem"
import "core:slice"

// `len` bits over `bytes`, bit `i` in byte `i / 8` at position `i % 8`, as on the
// wire.
//
// `bytes` is borrowed from the tile (valid until the tile bytes are freed)
// unless `owned` is set, when `allocator` owns it.
Bit_Slice :: struct {
	bytes:     []u8,
	len:       int,
	owned:     bool,
	allocator: mem.Allocator,
}

// Bit `idx`, or `ok = false` when `idx` is past the end.
@(private)
bit_slice_get :: proc(self: ^Bit_Slice, idx: int) -> (bit: bool, ok: bool) {
	if idx < 0 || idx >= self.len {
		return false, false
	}
	return self.bytes[idx >> 3] & (1 << uint(idx & 7)) != 0, true
}

// How many bits in `0..<end` are set.
@(private)
bit_slice_count_ones :: proc(self: ^Bit_Slice, end: int) -> int {
	count := 0
	full := end >> 3
	for b in self.bytes[:full] {
		count += int(intrinsics.count_ones(b))
	}
	rest := uint(end & 7)
	if rest != 0 {
		count += int(intrinsics.count_ones(self.bytes[full] & u8((1 << rest) - 1)))
	}
	return count
}

// Frees the bytes when they are owned.
bit_slice_destroy :: proc(self: ^Bit_Slice) {
	if self.owned {
		delete(self.bytes, self.allocator)
	}
	self^ = {}
}

// Which features of a column have a value, paired with those values.
Present_Values :: struct($T: typeid) {
	// Bit `i` is set iff feature `i` has a value; nil when every feature has one.
	bits:   Maybe(Bit_Slice),
	// The values of the features that have one, in feature order. Owned.
	values: [dynamic]T,
}

// Only the features whose bit is set have a value.
// The caller checks that `values` holds one per set bit.
//
// Takes ownership of `bits` and `values`.
@(private)
present_values_with_bits :: proc(bits_: Bit_Slice, values: [dynamic]$T) -> Present_Values(T) {
	return {bits = bits_, values = values}
}

// Returns `true` if feature `idx` is present, `false` if absent or out of bounds.
@(require_results)
present_values_is_present :: proc(self: ^Present_Values($T), idx: int) -> bool {
	if bits, ok := &self.bits.?; ok {
		return bit_slice_get(bits, idx) or_else false
	}
	return idx < len(self.values)
}

// Total number of features (present and absent).
@(require_results)
present_values_feature_count :: proc(self: ^Present_Values($T)) -> int {
	if bits, ok := &self.bits.?; ok {
		return bits.len
	}
	return len(self.values)
}

// Returns the value for feature `idx`, or `ok = false` if absent or out of bounds.
//
// For sequential access over all features prefer `present_values_iter_optional`,
// which is O(1) per step. This one is O(idx) when a feature lacks a value.
@(require_results)
present_values_get :: proc(self: ^Present_Values($T), idx: int) -> (value: T, ok: bool) {
	bits, sparse := &self.bits.?
	if !sparse {
		return slice.get(self.values[:], idx)
	}
	if bit_slice_get(bits, idx) or_return {
		return self.values[bit_slice_count_ones(bits, idx)], true
	}
	return
}

// Expand into a `[]Maybe(T)` with one entry per feature.
//
// Allocates; prefer `present_values_get` for single-feature access or
// `present_values_iter_optional` for sequential access without allocation.
// Returns memory from `allocator`.
@(require_results)
present_values_materialize :: proc(self: ^Present_Values($T), allocator := context.allocator) -> []Maybe(T) {
	it := present_values_iter_optional(self)
	out := make([dynamic]Maybe(T), 0, presence_opt_iter_len(&it), allocator)
	for value in presence_opt_iter_next(&it) {
		append(&out, value)
	}
	return out[:]
}

// Iterate over all features in order, yielding `Maybe(T)` per feature in O(1) per step.
//
// Borrowed: valid while `self` is unchanged.
@(require_results)
present_values_iter_optional :: proc(self: ^Present_Values($T)) -> Presence_Opt_Iter(T) {
	bits, _ := &self.bits.?
	return {bits = bits, values = self.values[:], end = present_values_feature_count(self)}
}

// Frees the values and owned bits.
present_values_destroy :: proc(self: ^Present_Values($T)) {
	if bits, ok := &self.bits.?; ok {
		bit_slice_destroy(bits)
	}
	delete(self.values)
	self^ = {}
}

// O(1)-per-step iterator over all features of a `Present_Values`, yielding `Maybe(T)`.
//
// Borrowed: valid while its `Present_Values` is unchanged.
Presence_Opt_Iter :: struct($T: typeid) {
	// nil when every feature has a value.
	bits:       ^Bit_Slice,
	values:     []T,
	// Next feature index to yield from the front.
	feat_idx:   int,
	// One past the last feature index to yield from the back.
	end:        int,
	// Dense index of the value belonging to `feat_idx`.
	dense_idx:  int,
	// Dense index just past the next back value, filled in on the first
	// `presence_opt_iter_next_back` call so forward-only iteration never pays
	// for the count.
	back_dense: Maybe(int),
}

// The next feature's value (nil when absent), or `ok = false` at the end.
presence_opt_iter_next :: proc(self: ^Presence_Opt_Iter($T)) -> (value: Maybe(T), ok: bool) {
	if self.feat_idx >= self.end {
		return nil, false
	}
	idx := self.feat_idx
	self.feat_idx += 1
	if self.bits == nil {
		return self.values[idx], true
	}
	if bit, _ := bit_slice_get(self.bits, idx); bit {
		v := self.values[self.dense_idx]
		self.dense_idx += 1
		return v, true
	}
	return nil, true
}

// Both bounds are exact.
@(require_results)
presence_opt_iter_size_hint :: proc(self: ^Presence_Opt_Iter($T)) -> (lower: int, upper: Maybe(int)) {
	remaining := presence_opt_iter_len(self)
	return remaining, remaining
}

// The last feature's value (nil when absent), or `ok = false` at the end.
presence_opt_iter_next_back :: proc(self: ^Presence_Opt_Iter($T)) -> (value: Maybe(T), ok: bool) {
	if self.feat_idx >= self.end {
		return nil, false
	}
	self.end -= 1
	idx := self.end
	if self.bits == nil {
		return self.values[idx], true
	}
	// Invariant: `back_dense` counts the present features in `0..=idx`.
	dense := self.back_dense.? or_else bit_slice_count_ones(self.bits, idx + 1)
	self.back_dense = dense
	if bit, _ := bit_slice_get(self.bits, idx); bit {
		dense -= 1
		self.back_dense = dense
		return self.values[dense], true
	}
	return nil, true
}

// The features left to yield.
@(require_results)
presence_opt_iter_len :: proc(self: ^Presence_Opt_Iter($T)) -> int {
	return self.end - self.feat_idx
}

package mln_builtins

// Ranges into flat pools of a bucket's per-symbol data.

// `len` items of a pool from `start`.
//
// A symbol keeps ranges into a few long `[dynamic]`s that its bucket owns,
// rather than many short ones of its own, so that building, moving and freeing
// a bucket takes a few allocations rather than several per symbol. A range is
// valid only against the pool it was made for: another pool of the same type
// gives wrong items, which debug builds catch only when they are out of
// bounds.
// derive(Wire)
@(private)
Pool_Range :: struct {
	start: u32,
	len:   u32,
}

// An empty range at the end of `pool`, which `pool_range_push` grows.
@(private)
pool_range_at_end :: proc(pool: []$T) -> Pool_Range {
	assert(u64(len(pool)) <= u64(max(u32))) // The indexes are `u32`s.
	return {start = u32(len(pool))}
}

// Appends `items` to `pool`, and returns their range. `pool` takes over what
// the items own.
@(private)
pool_range_extend :: proc(pool: ^[dynamic]$T, items: []T) -> Pool_Range {
	range := pool_range_at_end(pool[:])
	append(pool, ..items)
	assert(u64(len(pool)) <= u64(max(u32))) // The indexes are `u32`s.
	range.len = u32(len(pool)) - range.start
	return range
}

// Appends `item` to `pool` as this range's last item. The range must end
// where `pool` does. Takes ownership of `item`.
@(private)
pool_range_push :: proc(self: ^Pool_Range, pool: ^[dynamic]$T, item: T) {
	assert(int(self.start) + int(self.len) == len(pool)) // Only the pool's last range grows.
	append(pool, item)
	self.len += 1
}

@(private)
pool_range_len :: proc(self: Pool_Range) -> int {
	return int(self.len)
}

// This range's items of `pool`. Borrowed: valid until `pool` changes.
@(private)
pool_range_of :: proc(self: Pool_Range, pool: []$T) -> []T {
	// The range of another pool fails the bounds check.
	return pool[int(self.start):][:int(self.len)]
}

package mln_engine

import "base:runtime"
import "core:hash/xxhash"
import "core:slice"
import "core:sync"

import mln_style "mln:style"
import "mln:support"

// Cached glyphs are held through `support.Weak`, in a map from hash to a
// bucket of weak references.

// The glyphs parsed from one glyph range, in the order of `glyph_id_cmp`, each
// glyph a strong reference.
@(private)
Glyph_Cache_Range :: mln_style.Sorted_Map(Glyph_ID, ^Glyph)

// A counted range: share it with `support.arc_clone` and `support.arc_release`;
// the last release releases its glyphs. Crosses threads.
@(private)
Shared_Glyph_Cache_Range :: struct {
	using arc:         support.Arc,
	glyph_cache_range: Glyph_Cache_Range, // Owned.
}

@(private = "file")
shared_glyph_cache_range_destroy :: proc(self: ^Shared_Glyph_Cache_Range) {
	mln_style.sorted_map_destroy(&self.glyph_cache_range)
}

// The table sizes below which expired entries are left in place.
@(private)
MIN_SWEEP :: 4096

// Keeps one copy of equal glyphs and glyph ranges. It only holds weak
// references, so it never keeps a glyph alive. Renderers given the same
// cache share the glyphs they parse from glyph PBFs, across maps and font
// stacks. Thread-safe.
//
// Shared, it is a strong `^Glyph_Cache`, made by
// `support.arc_create(glyph_cache_default(allocator), glyph_cache_destroy,
// allocator)`; held by value, its `arc` is zero, and `glyph_cache_destroy`
// frees it. Crosses threads.
Glyph_Cache :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	inner:     Inner, // Owned; guarded by mutex.
	// Glyphs come from the network: a seed of the cache's own (fixed only in
	// the benchmarks' builds) keeps their hashes from being chosen to collide.
	// Every hash starts with it.
	hasher:    [2]u64,
}

@(private = "file")
Inner :: struct {
	glyphs: Table(Glyph), // Owned.
	ranges: Table(Shared_Glyph_Cache_Range), // Owned.
}

// Two empty tables, their memory and that of what they intern from `allocator`.
// Free it with `inner_destroy`.
@(private = "file", require_results)
inner_default :: proc(allocator := context.allocator) -> Inner {
	return {glyphs = table_default(Glyph, allocator), ranges = table_default(Shared_Glyph_Cache_Range, allocator)}
}

@(private = "file")
inner_destroy :: proc(self: ^Inner) {
	table_destroy(&self.glyphs)
	table_destroy(&self.ranges)
}

// Weak references to values of `T`, a struct that embeds `using arc:
// support.Arc`, by hash.
@(private = "file")
Table :: struct($T: typeid) {
	buckets:    map[u64][dynamic]support.Weak(T), // Owned; each entry Weak.
	// Entries in `buckets`, expired or not.
	len:        int,
	next_sweep: int,
	// The allocator of the table and of the values it adds.
	allocator:  runtime.Allocator,
}

// An empty table. Returns memory from `allocator`; free it with
// `table_destroy`.
@(private = "file", require_results)
table_default :: proc($T: typeid, allocator := context.allocator) -> Table(T) {
	return {buckets = make(map[u64][dynamic]support.Weak(T), allocator), next_sweep = MIN_SWEEP, allocator = allocator}
}

// Releases the weak references and frees the buckets.
@(private = "file")
table_destroy :: proc(self: ^Table($T)) {
	for _, &bucket in self.buckets {
		for &weak in bucket {
			support.weak_release(&weak)
		}
		delete(bucket)
	}
	delete(self.buckets)
	self^ = {}
}

// The live entry equal to `value` by `eq`, or `value` added: a new strong
// reference, the last of which `destroy` runs with. Takes ownership of `value`,
// which it destroys when an entry equals it.
@(private = "file", require_results)
table_intern :: proc(
	self: ^Table($T),
	hash_: u64,
	value: T,
	eq: proc(a, b: ^T) -> bool,
	$destroy: proc(self: ^T),
) -> ^T {
	value := value
	bucket, found := &self.buckets[hash_]
	if !found {
		self.buckets[hash_] = make([dynamic]support.Weak(T), self.allocator)
		bucket = &self.buckets[hash_]
	}
	for weak in bucket {
		alive := support.weak_upgrade(weak)
		if alive == nil {
			continue
		}
		if eq(alive, &value) {
			destroy(&value)
			return alive
		}
		support.arc_release(alive)
	}
	added := support.arc_create(value, destroy, self.allocator)
	append(bucket, support.arc_downgrade(added))
	self.len += 1
	if self.len >= self.next_sweep {
		table_sweep(self)
	}
	return added
}

// Drops the expired entries. The next sweep waits until the table has
// doubled, so sweeping costs constant time per insertion.
@(private = "file")
table_sweep :: proc(self: ^Table($T)) {
	empty := make([dynamic]u64, context.temp_allocator)
	self.len = 0
	for hash_, &bucket in self.buckets {
		kept := 0
		for &weak in bucket {
			if support.arc_strong_count(weak.header) > 0 {
				bucket[kept] = weak
				kept += 1
			} else {
				support.weak_release(&weak)
			}
		}
		resize(&bucket, kept)
		if kept == 0 {
			delete(bucket)
			append(&empty, hash_)
		}
		self.len += kept
	}
	for hash_ in empty {
		delete_key(&self.buckets, hash_)
	}
	self.next_sweep = max(MIN_SWEEP, 2 * self.len)
}

// Ranges are the same when they point to the same glyphs.
@(private = "file", require_results)
same_range :: proc(a, b: ^Shared_Glyph_Cache_Range) -> bool {
	return(
		slice.equal(
			mln_style.sorted_map_keys(&a.glyph_cache_range),
			mln_style.sorted_map_keys(&b.glyph_cache_range),
		) &&
		slice.equal(
			mln_style.sorted_map_values(&a.glyph_cache_range),
			mln_style.sorted_map_values(&b.glyph_cache_range),
		) \
	)
}

// An empty cache with a seed of its own, whose memory and glyphs come from
// `allocator`. Free it with `glyph_cache_destroy`, or share it (`Glyph_Cache`).
@(require_results)
glyph_cache_default :: proc(allocator := context.allocator) -> Glyph_Cache {
	cache := Glyph_Cache {
		inner = inner_default(allocator),
	}
	when !mln_style.SEED_IS_FIXED {
		runtime.rand_bytes(slice.to_bytes(cache.hasher[:]))
	}
	return cache
}

// Frees the tables. Glyphs and ranges that are alive stay. Leaves the zero
// value but for `arc`.
glyph_cache_destroy :: proc(self: ^Glyph_Cache) {
	inner_destroy(&self.inner)
	arc := self.arc
	self^ = {}
	self.arc = arc
}

// The cached range of the cached glyphs equal to `glyphs`, each glyph
// cached if it wasn't. A glyph is shared by every range that has it.
//
// Takes ownership of `glyphs`. A strong reference; release it with
// `support.arc_release`. The range and its glyphs come from the cache's
// allocator, their bitmaps from the parse's.
@(private, require_results)
glyph_cache_intern_range :: proc(self: ^Glyph_Cache, glyphs: [dynamic]Glyph) -> ^Shared_Glyph_Cache_Range {
	hashes := make([]u64, len(glyphs), context.temp_allocator)
	for &glyph, i in glyphs {
		hashes[i] = glyph_cache_hash_glyph(self, &glyph)
	}
	sync.guard(&self.mutex)
	inner := &self.inner
	range := mln_style.sorted_map_make(Glyph_ID, ^Glyph, nil, proc(glyph: ^^Glyph) {
			support.arc_release(glyph^)
		}, glyph_id_cmp, inner.ranges.allocator)
	for glyph, i in glyphs {
		interned := table_intern(&inner.glyphs, hashes[i], glyph, glyph_equal, glyph_destroy)
		if old, replaced := mln_style.sorted_map_insert(&range, glyph.id, interned); replaced {
			support.arc_release(old)
		}
	}
	delete(glyphs)
	hasher := glyph_cache_build_hasher(self)
	it := mln_style.sorted_map_iter(&range)
	for id, glyph in mln_style.sorted_map_iter_next(&it) {
		support.hasher_write_u32(&hasher, glyph_id_hash(id))
		support.hasher_write_u64(&hasher, u64(uintptr(glyph^)))
	}
	return table_intern(
		&inner.ranges,
		support.hasher_finish(&hasher),
		Shared_Glyph_Cache_Range{glyph_cache_range = range},
		same_range,
		shared_glyph_cache_range_destroy,
	)
}

// A hasher that starts from the cache's seed.
@(private = "file", require_results)
glyph_cache_build_hasher :: proc(self: ^Glyph_Cache) -> support.Hasher {
	hasher := support.hasher_make()
	support.hasher_write_u64(&hasher, self.hasher[0])
	support.hasher_write_u64(&hasher, self.hasher[1])
	return hasher
}

@(private = "file", require_results)
glyph_cache_hash_glyph :: proc(self: ^Glyph_Cache, glyph: ^Glyph) -> u64 {
	hasher := glyph_cache_build_hasher(self)
	metrics := &glyph.metrics
	support.hasher_write_u32(&hasher, glyph_id_hash(glyph.id))
	support.hasher_write_u32(&hasher, metrics.width)
	support.hasher_write_u32(&hasher, metrics.height)
	support.hasher_write_u32(&hasher, transmute(u32)metrics.left)
	support.hasher_write_u32(&hasher, transmute(u32)metrics.top)
	support.hasher_write_u32(&hasher, metrics.advance)
	support.hasher_write_u8(&hasher, u8(metrics.is_double_resolution))
	support.hasher_write_u32(&hasher, glyph.bitmap.size.width)
	support.hasher_write_u32(&hasher, glyph.bitmap.size.height)
	support.hasher_write_u64(&hasher, u64(len(glyph.bitmap.data)))
	if len(glyph.bitmap.data) > 0 {
		support.hasher_write_u64(&hasher, xxhash.XXH3_64(glyph.bitmap.data[:], self.hasher[0]))
	}
	return support.hasher_finish(&hasher)
}

when ODIN_TEST {
	// The number of glyphs alive, not counting ranges. Walks the whole
	// table.
	@(private, require_results)
	glyph_cache_live_glyphs :: proc(self: ^Glyph_Cache) -> int {
		sync.guard(&self.mutex)
		count := 0
		for _, bucket in self.inner.glyphs.buckets {
			for weak in bucket {
				if support.arc_strong_count(weak.header) > 0 {
					count += 1
				}
			}
		}
		return count
	}
}

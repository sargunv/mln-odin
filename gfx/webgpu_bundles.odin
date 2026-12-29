package mln_gfx

// Render bundles of the draws that a frame repeats.
//
// Consecutive draws within one render pass that share WebGPU dynamic state
// (viewport depth range, scissor, stencil reference and blend constant) form a
// draw run. After a run of at least `WEBGPU_MIN_BUNDLE_DRAWS` draws repeats
// once, it is recorded into a render bundle, which later frames replay with a
// single call.
//
// A cached bundle knows every pipeline, bindings and geometry it is recorded
// from, so that destroying one evicts the bundle at once.

import "base:runtime"
import "core:container/queue"
import "core:slice"

// The fewest draws of a run that a bundle pays off for. In browsers, where each
// call to JavaScript costs, two do once the run repeats.
WEBGPU_MIN_BUNDLE_DRAWS :: 2

// The most bundles kept; past them, the least recently used one goes.
@(private = "file")
MAX_CACHED_BUNDLES :: 256

// The most hashes remembered of runs seen once.
@(private = "file")
MAX_SEEN_HASHES :: 512

// The attachment formats a render bundle is compatible with.
Webgpu_Bundle_Formats :: struct($F: typeid) {
	color:         Maybe(F),
	depth_stencil: Maybe(F),
}

// The state of a draw in a run, without the dynamic state that the run shares.
// It has no padding, whose bytes `==` would compare too.
Webgpu_Bundle_Draw :: struct {
	pipeline:       Pipeline_Id,
	bindings:       Bindings_Id,
	geometry:       Geometry_Id,
	first_index:    u32,
	index_count:    u32,
	base_vertex:    u32,
	first_instance: u32,
	instance_count: u32,
	global_index:   u32,
}
#assert(size_of(Webgpu_Bundle_Draw) == 3 * size_of(Id_Data) + 6 * size_of(u32))

@(require_results)
webgpu_bundle_draw_from_draw :: proc(draw: ^Draw) -> Webgpu_Bundle_Draw {
	return Webgpu_Bundle_Draw {
		pipeline = draw.pipeline,
		bindings = draw.bindings,
		geometry = draw.geometry,
		first_index = draw.first_index,
		index_count = draw.index_count,
		base_vertex = u32(draw.base_vertex),
		first_instance = draw.first_instance,
		instance_count = draw.instance_count,
		global_index = draw.global_index,
	}
}

@(private = "file")
Cached_Bundle :: struct($F, $B: typeid) {
	hash:      u64,
	formats:   Webgpu_Bundle_Formats(F),
	draws:     []Webgpu_Bundle_Draw, // Owned.
	bundle:    B, // Owned.
	last_used: u64,
	// The pipelines, bindings and geometry of `draws`, each once.
	deps:      []Resource_Id, // Owned.
}

// What `webgpu_bundle_cache_lookup` says of a run.
Webgpu_Bundle_Lookup :: enum {
	// It is seen for the first time: draw it without recording a bundle.
	First_Sight,
	// Its bundle is cached.
	Hit,
	// It has repeated: record a bundle and give it to
	// `webgpu_bundle_cache_insert`.
	Promote,
}

// The render bundles `B` of the runs that have repeated, for attachments of
// formats `F`, an integer or enum.
Webgpu_Bundle_Cache :: struct($F, $B: typeid) {
	tick:           u64,
	live:           int,
	entries:        [dynamic]Maybe(Cached_Bundle(F, B)), // Owned.
	free:           [dynamic]int, // Owned.
	// The slots of `entries` by the hash of their runs.
	buckets:        map[u64][dynamic]int, // Owned.
	// The slots of `entries` by what their runs draw with.
	dependents:     map[Resource_Id][dynamic]int, // Owned.
	seen:           map[u64]struct{}, // Owned.
	seen_order:     queue.Queue(u64), // Owned.
	// Frees a bundle that the cache drops; nil when `B` owns nothing.
	destroy_bundle: proc(bundle: ^B),
	allocator:      runtime.Allocator,
}

// An empty cache, whose memory comes from `allocator`; free it with
// `webgpu_bundle_cache_destroy`. `destroy_bundle` (nil when `B` owns nothing)
// frees the bundles that it drops.
@(require_results)
webgpu_bundle_cache_make :: proc(
	$F, $B: typeid,
	destroy_bundle: proc(bundle: ^B),
	allocator := context.allocator,
) -> (
	self: Webgpu_Bundle_Cache(F, B),
) {
	self.entries.allocator = allocator
	self.free.allocator = allocator
	self.buckets.allocator = allocator
	self.dependents.allocator = allocator
	self.seen.allocator = allocator
	self.seen_order.data.allocator = allocator
	self.destroy_bundle = destroy_bundle
	self.allocator = allocator
	return self
}

webgpu_bundle_cache_destroy :: proc(self: ^Webgpu_Bundle_Cache($F, $B)) {
	webgpu_bundle_cache_clear(self)
	delete(self.entries)
	delete(self.free)
	delete(self.buckets)
	delete(self.dependents)
	delete(self.seen)
	queue.destroy(&self.seen_order)
	self^ = {}
}

@(private = "file")
hash_run :: proc(formats: Webgpu_Bundle_Formats($F), draws: []Webgpu_Bundle_Draw) -> u64 {
	seed := u64(len(draws))
	for format in ([2]Maybe(F){formats.color, formats.depth_stencil}) {
		value, some := format.?
		word := u64(value) << 1 | 1 if some else 0
		seed = u64(runtime.default_hasher(&word, uintptr(seed), size_of(word)))
	}
	return u64(runtime.default_hasher(raw_data(draws), uintptr(seed), slice.size(draws)))
}

// Looks up the run `draws` for attachments of `formats`, without allocating
// where its bundle is cached. `bundle` is a `Hit`'s, Borrowed: valid until the
// cache next changes, and `hash_` a `Promote`'s, for
// `webgpu_bundle_cache_insert`.
webgpu_bundle_cache_lookup :: proc(
	self: ^Webgpu_Bundle_Cache($F, $B),
	formats: Webgpu_Bundle_Formats(F),
	draws: []Webgpu_Bundle_Draw,
) -> (
	lookup: Webgpu_Bundle_Lookup,
	bundle: ^B,
	hash_: u64,
) {
	hash_ = hash_run(formats, draws)
	self.tick += 1
	for slot in self.buckets[hash_] {
		entry, ok := &self.entries[slot].?
		if ok && entry.formats == formats && slice.equal(entry.draws, draws) {
			entry.last_used = self.tick
			return .Hit, &entry.bundle, hash_
		}
	}
	if hash_ in self.seen {
		return .Promote, nil, hash_
	}
	remember_seen(self, hash_)
	return .First_Sight, nil, hash_
}

// Keeps the bundle recorded from `draws` for `formats`, whose hash `lookup`
// gave. Takes ownership of `bundle` and returns where it is, Borrowed: valid
// until the cache next changes.
webgpu_bundle_cache_insert :: proc(
	self: ^Webgpu_Bundle_Cache($F, $B),
	hash_: u64,
	formats: Webgpu_Bundle_Formats(F),
	draws: []Webgpu_Bundle_Draw,
	bundle: B,
) -> ^B {
	if self.live >= MAX_CACHED_BUNDLES {
		evict_least_recently_used(self)
	}
	slot, reused := pop_safe(&self.free)
	if !reused {
		slot = len(self.entries)
		append(&self.entries, nil)
	}
	add_slot :: proc(slots: ^map[$K][dynamic]int, key: K, slot: int) {
		if key not_in slots {
			slots[key] = make([dynamic]int, slots.allocator)
		}
		append(&slots[key], slot)
	}
	deps := make([dynamic]Resource_Id, context.temp_allocator)
	seen := make(map[Resource_Id]struct{}, context.temp_allocator)
	for draw in draws {
		for dep in ([3]Resource_Id{draw.pipeline, draw.bindings, draw.geometry}) {
			if dep not_in seen {
				seen[dep] = {}
				append(&deps, dep)
				add_slot(&self.dependents, dep, slot)
			}
		}
	}
	add_slot(&self.buckets, hash_, slot)
	self.live += 1
	self.entries[slot] = Cached_Bundle(F, B) {
		hash      = hash_,
		formats   = formats,
		draws     = slice.clone(draws, self.allocator),
		bundle    = bundle,
		last_used = self.tick,
		deps      = slice.clone(deps[:], self.allocator),
	}
	inserted, _ := &self.entries[slot].?
	return &inserted.bundle
}

// Drops every bundle recorded from `resource`.
webgpu_bundle_cache_evict_resource :: proc(self: ^Webgpu_Bundle_Cache($F, $B), resource: Resource_Id) {
	_, slots := delete_key(&self.dependents, resource)
	defer delete(slots)
	for slot in slots {
		remove_slot(self, slot)
	}
}

// Drops every bundle, and forgets the runs seen once.
webgpu_bundle_cache_clear :: proc(self: ^Webgpu_Bundle_Cache($F, $B)) {
	for &entry in self.entries {
		if cached, ok := &entry.?; ok {
			cached_bundle_destroy(self, cached)
		}
	}
	for _, slots in self.buckets {
		delete(slots)
	}
	for _, slots in self.dependents {
		delete(slots)
	}
	clear(&self.entries)
	clear(&self.free)
	clear(&self.buckets)
	clear(&self.dependents)
	clear(&self.seen)
	queue.clear(&self.seen_order)
	self.live = 0
}

@(private = "file")
cached_bundle_destroy :: proc(self: ^Webgpu_Bundle_Cache($F, $B), entry: ^Cached_Bundle(F, B)) {
	if self.destroy_bundle != nil {
		self.destroy_bundle(&entry.bundle)
	}
	delete(entry.draws, self.allocator)
	delete(entry.deps, self.allocator)
	entry^ = {}
}

@(private = "file")
remember_seen :: proc(self: ^Webgpu_Bundle_Cache($F, $B), hash_: u64) {
	self.seen[hash_] = {}
	queue.push_back(&self.seen_order, hash_)
	if queue.len(self.seen_order) > MAX_SEEN_HASHES {
		delete_key(&self.seen, queue.pop_front(&self.seen_order))
	}
}

@(private = "file")
evict_least_recently_used :: proc(self: ^Webgpu_Bundle_Cache($F, $B)) {
	oldest, last_used := -1, max(u64)
	for &entry, slot in self.entries {
		if cached, ok := &entry.?; ok && (oldest < 0 || cached.last_used < last_used) {
			oldest, last_used = slot, cached.last_used
		}
	}
	if oldest >= 0 {
		remove_slot(self, oldest)
	}
}

@(private = "file")
remove_slot :: proc(self: ^Webgpu_Bundle_Cache($F, $B), slot: int) {
	remove_from :: proc(slots: ^map[$K][dynamic]int, key: K, slot: int) {
		list, ok := &slots[key]
		if !ok {
			return
		}
		if at, found := slice.linear_search(list[:], slot); found {
			unordered_remove(list, at)
		}
		if len(list) == 0 {
			delete(list^)
			delete_key(slots, key)
		}
	}
	entry, ok := &self.entries[slot].?
	if !ok {
		return
	}
	self.live -= 1
	append(&self.free, slot)
	remove_from(&self.buckets, entry.hash, slot)
	for dep in entry.deps {
		remove_from(&self.dependents, dep, slot)
	}
	cached_bundle_destroy(self, entry)
	self.entries[slot] = nil
}

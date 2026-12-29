package mln_gfx

import "base:runtime"
import "core:strings"
import "core:sync"
import "mln:support"

// Process-wide single-flight cache for shader compilation.

// One key's result, set once, shared by the cache and the callers waiting on
// it. Crosses threads.
@(private = "file")
Slot :: struct($V: typeid) {
	using arc: support.Arc,
	// Runs the first caller's `init`, which sets `value` or `err`.
	once:      sync.Once,
	// Whether `once` has run.
	done:      bool, // atomic
	// nil when it failed. Set by `once`.
	value:     ^V, // Strong.
	// Why it failed. Set by `once`.
	err:       Maybe(string), // Owned.
}

// Caches compiled artifacts per key across renderers in one process.
//
// Concurrent callers for the same key wait on a single compilation. Failures
// are evicted so a later call (or a waiter whose own `init` has not run yet)
// retries.
//
// `V` lives behind a refcount: it embeds `using arc: support.Arc` first, and
// the cache hands out strong references. Crosses threads.
Once_Cache :: struct($K, $V: typeid) {
	mutex:     sync.Mutex,
	// nil until the first `once_cache_get_or_create`.
	slots:     map[K]^Slot(V), // guarded by mutex; Owned keys, Strong slots.
	// Destroys a key the cache removes; nil when `K` owns nothing.
	destroy_k: proc(key: ^K),
	allocator: runtime.Allocator,
}

// An empty cache. `destroy_k` (nil when `K` owns nothing) destroys the keys the
// cache removes. Returns memory from `allocator` once used; free with
// `once_cache_destroy`.
@(require_results)
once_cache_make :: proc($K, $V: typeid, destroy_k: proc(key: ^K), allocator := context.allocator) -> Once_Cache(K, V) {
	return Once_Cache(K, V){destroy_k = destroy_k, allocator = allocator}
}

// Callers that hold a value keep it.
once_cache_destroy :: proc(self: ^Once_Cache($K, $V)) {
	slots := self.slots
	destroy_k := self.destroy_k
	self^ = {}
	for key, slot in slots {
		if destroy_k != nil {
			key := key
			destroy_k(&key)
		}
		support.arc_release(slot)
	}
	delete(slots)
}

// Whether `key` has already been initialized successfully.
@(require_results)
once_cache_contains :: proc(self: ^Once_Cache($K, $V), key: K) -> bool {
	sync.mutex_lock(&self.mutex)
	defer sync.mutex_unlock(&self.mutex)
	if self.slots == nil {
		return false
	}
	slot, found := self.slots[key]
	if !found || !sync.atomic_load_explicit(&slot.done, .Acquire) {
		return false
	}
	return slot.err == nil
}

// The value of `key`, from `init` the first time: a strong reference the
// caller releases with `support.arc_release`. `init` is called at most once,
// with `data`, and returns a new strong reference or the error text in temp
// memory. A failure is evicted, and a waiter whose `init` has not run retries
// with it. The error text lives in temp memory.
//
// Keys are compared with `==`, and the cache keeps `key` as it is given, not a
// copy: what it points at must live until the cache removes it.
once_cache_get_or_create :: proc(
	self: ^Once_Cache($K, $V),
	key: K,
	init: proc(data: $D) -> (value: ^V, err: Maybe(string)),
	data: D,
) -> (
	value: ^V,
	err: Maybe(string),
) {
	slot_destroy :: proc(slot: ^Slot(V)) {
		support.arc_release(slot.value)
		if text, failed := slot.err.?; failed {
			delete(text, slot.allocator)
		}
	}
	// What `run_init` works on.
	Init_Env :: struct {
		slot:       ^Slot(V),
		init:       proc(data: D) -> (value: ^V, err: Maybe(string)),
		data:       D,
		init_taken: ^bool,
	}
	// Runs `init`, unless this caller has run it.
	run_init :: proc(data: rawptr) {
		env := (^Init_Env)(data)
		if !env.init_taken^ {
			env.init_taken^ = true
			made, made_err := env.init(env.data)
			if text, failed := made_err.?; failed {
				env.slot.err = strings.clone(text, env.slot.allocator)
			} else {
				env.slot.value = made
			}
		} else {
			env.slot.err = strings.clone("compiled before", env.slot.allocator)
		}
		sync.atomic_store_explicit(&env.slot.done, true, .Release)
	}

	// Whether `init` has run.
	init_taken := false
	for {
		slot: ^Slot(V)
		sync.mutex_lock(&self.mutex)
		if self.slots == nil {
			self.slots = make(map[K]^Slot(V), self.allocator)
		}
		if kept, found := self.slots[key]; found {
			slot = support.arc_clone(kept)
		} else {
			slot = support.arc_create(Slot(V){}, slot_destroy, self.allocator)
			self.slots[key] = support.arc_clone(slot)
		}
		sync.mutex_unlock(&self.mutex)

		env := Init_Env {
			slot       = slot,
			init       = init,
			data       = data,
			init_taken = &init_taken,
		}
		sync.once_do(&slot.once, run_init, &env)
		text, failed := slot.err.?
		if !failed {
			value = support.arc_clone(slot.value)
			support.arc_release(slot)
			return value, nil
		}
		error := strings.clone(text, context.temp_allocator)

		removed := false
		removed_key: K
		removed_slot: ^Slot(V)
		sync.mutex_lock(&self.mutex)
		if self.slots != nil {
			if kept, found := self.slots[key]; found && kept == slot {
				removed_key, removed_slot = delete_key(&self.slots, key)
				removed = true
			}
		}
		sync.mutex_unlock(&self.mutex)
		// Destroyed outside the lock.
		if removed {
			if self.destroy_k != nil {
				self.destroy_k(&removed_key)
			}
			support.arc_release(removed_slot)
		}
		support.arc_release(slot)
		if init_taken {
			return nil, error
		}
	}
}

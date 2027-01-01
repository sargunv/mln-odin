// Package mln_support holds what every package of the library needs and Odin's
// core library lacks: reference counts (`Arc`, `Weak`, `Shared_String`,
// `Shared_Slice`), stored callables (`Closure`, `Task`, `Job`), a channel,
// `Erased` values, structured logging, the allocators and the crash handling of
// the library's threads.
// It also fixes results that have to be the same everywhere: float arithmetic,
// casts and formatting, Unicode classes and case mappings, and sorts and
// searches that order equal elements in one way.
// It imports no other package of the library. Helpers for tests are in
// support/testkit.
package mln_support

import "base:intrinsics"
import "base:runtime"
import "core:sync"

// The header of a reference-counted block. A type that only ever lives in such
// a block embeds it first, `using arc: support.Arc`, so that a `^T` passes
// where a `^Arc` is expected and the header's address is the block's. A type
// that is also held by value gets a wrapper, `struct {using arc: support.Arc,
// x: T}`.
//
// `strong` counts the strong references, and `weak` the weak ones plus one that
// all strong references hold together, so the block is freed once both are
// zero. Crosses threads: the counts are atomic, and the last release runs
// `destroy` on the thread that makes it.
Arc :: struct {
	strong:    int, // atomic
	weak:      int, // atomic; WEAK_LOCKED while `arc_is_unique` checks
	destroy:   proc(h: ^Arc), // frees what the value owns, not the block; nil when it owns nothing
	allocator: runtime.Allocator, // the block's allocator
}

// A weak reference: it keeps the block, not the value. `T` embeds an `Arc`, or
// is an interface struct whose `owner` field points at the header of what
// implements it. The zero value refers to nothing: it never upgrades, and
// releasing it does nothing. Two that are `==` refer to the same value.
Weak :: struct($T: typeid) {
	ptr:    ^T, // Weak.
	header: ^Arc, // the header `ptr` belongs to; nil for an empty Weak
}

// The value of `weak` while `arc_is_unique` reads `strong`.
@(private = "file")
WEAK_LOCKED :: max(int)

// A reference-counted block that holds a copy of `value`, with one strong reference: release it with `arc_release`. `T`
// embeds `using arc: Arc` as its first field. `destroy`, a constant, frees what the value owns, not the block, and leaves
// `arc` alone; it runs once, when the last strong reference is released, on the thread that releases it. Without one, the
// value owns nothing.
arc_create :: proc {
	arc_create_destroy,
	arc_create_destroy_allocator,
	arc_create_plain,
}

@(require_results)
arc_create_destroy :: proc(
	value: $T,
	$destroy: proc(self: ^T),
	allocator := context.allocator,
) -> ^T where intrinsics.type_has_field(T, "arc") {
	return arc_box(value, proc(h: ^Arc) {destroy((^T)(h))}, allocator)
}

// `destroy` gets the block's allocator.
@(require_results)
arc_create_destroy_allocator :: proc(
	value: $T,
	$destroy: proc(self: ^T, allocator: runtime.Allocator),
	allocator := context.allocator,
) -> ^T where intrinsics.type_has_field(T, "arc") {
	return arc_box(value, proc(h: ^Arc) {destroy((^T)(h), h.allocator)}, allocator)
}

@(require_results)
arc_create_plain :: proc(value: $T, allocator := context.allocator) -> ^T where intrinsics.type_has_field(T, "arc") {
	return arc_box(value, nil, allocator)
}

@(private = "file")
arc_box :: proc(
	value: $T,
	destroy: proc(h: ^Arc),
	allocator: runtime.Allocator,
) -> (
	p: ^T,
) where intrinsics.type_field_type(T, "arc") ==
	Arc {
	#assert(offset_of(T, arc) == 0, "`using arc: support.Arc` must be the first field")
	p = new(T, allocator)
	p^ = value
	p.arc = {
		strong    = 1,
		weak      = 1,
		destroy   = destroy,
		allocator = allocator,
	}
	return
}

// Adds a strong reference. Nil is allowed.
arc_retain :: proc "contextless" (h: ^Arc) {
	if h != nil {
		sync.atomic_add_explicit(&h.strong, 1, .Relaxed)
	}
}

// `arc_retain` that returns its typed argument: `x.style =
// support.arc_clone(s)`. `T` embeds `arc`, or is an interface struct with an
// `owner`. Nil is allowed.
@(require_results)
arc_clone :: proc "contextless" (
	p: ^$T,
) -> ^T where intrinsics.type_has_field(T, "arc") ||
	intrinsics.type_has_field(T, "owner") {
	if p != nil {
		arc_retain(arc_header(p))
	}
	return p
}

// Releases a strong reference. The last one runs `destroy`, once, on the
// releasing thread, and frees the block when no `Weak` is left. Nil is allowed.
arc_release :: proc(h: ^Arc) {
	if h == nil {
		return
	}
	if sync.atomic_sub_explicit(&h.strong, 1, .Release) != 1 {
		return
	}
	acquire(&h.strong)
	if h.destroy != nil {
		h.destroy(h)
	}
	arc_weak_release_header(h)
}

// Whether `h` is the only reference, strong or weak, so that the value may be
// edited in place.
@(require_results)
arc_is_unique :: proc "contextless" (h: ^Arc) -> bool {
	// Locking the weak count keeps a `Weak` from being made (by another strong
	// holder) or upgraded between the two reads.
	if _, locked := sync.atomic_compare_exchange_strong_explicit(&h.weak, 1, WEAK_LOCKED, .Acquire, .Relaxed);
	   !locked {
		return false
	}
	unique := sync.atomic_load_explicit(&h.strong, .Acquire) == 1
	sync.atomic_store_explicit(&h.weak, 1, .Release)
	return unique
}

// The number of strong references.
@(require_results)
arc_strong_count :: proc "contextless" (h: ^Arc) -> int {
	return sync.atomic_load_explicit(&h.strong, .Acquire)
}

// The number of weak references to a value that has a strong one.
@(require_results)
arc_weak_count :: proc "contextless" (h: ^Arc) -> int {
	weak := sync.atomic_load_explicit(&h.weak, .Acquire)
	return 0 if weak == WEAK_LOCKED else weak - 1
}

// Makes `p^` the only reference to its value and returns it. If it was shared,
// `p^` becomes a copy made by `clone`, with one strong reference, and the old
// reference is released. An unchanged pointer means that nothing was copied,
// which change detection by pointer relies on.
arc_make_unique :: proc(
	p: ^^$T,
	clone: proc(src: ^T) -> ^T,
) -> (
	unique: ^T,
) where intrinsics.type_has_field(T, "arc") {
	if arc_is_unique(arc_header(p^)) {
		return p^
	}
	fresh := clone(p^)
	arc_release(arc_header(p^))
	p^ = fresh
	return fresh
}

// Takes the value out when `p` is the only strong reference, without running
// `destroy`, and releases the block. The caller then owns what the value owns;
// its `arc` is zero. Otherwise not ok, and `p` stays the caller's.
@(require_results)
arc_try_take :: proc(p: ^$T) -> (value: T, ok: bool) where intrinsics.type_has_field(T, "arc") {
	h := arc_header(p)
	if _, ok = sync.atomic_compare_exchange_strong_explicit(&h.strong, 1, 0, .Relaxed, .Relaxed); !ok {
		return
	}
	acquire(&h.strong)
	value = p^
	value.arc = {}
	arc_weak_release_header(h)
	return value, true
}

// A weak reference to the value of `p`, a strong reference. Release it with
// `weak_release`.
@(require_results)
arc_downgrade :: proc "contextless" (
	p: ^$T,
) -> Weak(T) where intrinsics.type_has_field(T, "arc") ||
	intrinsics.type_has_field(T, "owner") {
	h := arc_header(p)
	n := sync.atomic_load_explicit(&h.weak, .Relaxed)
	for {
		if n == WEAK_LOCKED {
			intrinsics.cpu_relax()
			n = sync.atomic_load_explicit(&h.weak, .Relaxed)
			continue
		}
		prev, ok := sync.atomic_compare_exchange_weak_explicit(&h.weak, n, n + 1, .Acquire, .Relaxed)
		if ok {
			return {ptr = p, header = h}
		}
		n = prev
	}
}

// A new strong reference, to release with `arc_release`, or nil once the value
// is destroyed and for an empty `Weak`.
@(require_results)
weak_upgrade :: proc "contextless" (w: Weak($T)) -> ^T {
	if w.header == nil {
		return nil
	}
	n := sync.atomic_load_explicit(&w.header.strong, .Relaxed)
	for n > 0 {
		prev, ok := sync.atomic_compare_exchange_weak_explicit(&w.header.strong, n, n + 1, .Acquire, .Relaxed)
		if ok {
			return w.ptr
		}
		n = prev
	}
	return nil
}

// Another weak reference to the same value.
@(require_results)
weak_clone :: proc "contextless" (w: Weak($T)) -> Weak(T) {
	if w.header != nil {
		// A live Weak keeps the weak count above 1, so it is never locked here.
		sync.atomic_add_explicit(&w.header.weak, 1, .Relaxed)
	}
	return w
}

// Releases a weak reference. The last reference of any kind frees the block.
weak_release :: proc(w: ^Weak($T)) {
	if w.header != nil {
		arc_weak_release_header(w.header)
	}
	w^ = {}
}

// The header of `p`: its `arc`, or its `owner`.
@(private)
arc_header :: #force_inline proc "contextless" (p: ^$T) -> ^Arc {
	when intrinsics.type_has_field(T, "arc") {
		return &p.arc
	} else {
		return p.owner
	}
}

@(private)
arc_weak_release_header :: proc(h: ^Arc) {
	if sync.atomic_sub_explicit(&h.weak, 1, .Release) == 1 {
		acquire(&h.weak)
		free(h, h.allocator)
	}
}

// Makes what other threads did before their `.Release` decrements of `count`
// visible to the thread that took the last reference, before it frees anything.
// ThreadSanitizer doesn't model fences and would report the free as a race, so
// under it a load of the count does the same.
@(private = "file")
acquire :: #force_inline proc "contextless" (count: ^int) {
	when .Thread in ODIN_SANITIZER_FLAGS {
		_ = sync.atomic_load_explicit(count, .Acquire)
	} else {
		sync.atomic_thread_fence(.Acquire)
	}
}

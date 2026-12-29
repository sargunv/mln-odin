package mln_support

// Used only in generic bodies, which a library check without tests does not
// type-check; `@(require)` keeps it from reading as unused there.
@(require) import "base:runtime"

// A value whose type is known only at run time: owned when `destroy` is set,
// else borrowed. `erased_get` checks `type`; `destroy` destroys the value and
// frees its box, once, from `erased_destroy`. The zero value is empty.
Erased :: struct {
	ptr:     rawptr, // Owned when `destroy` is set, else Borrowed: valid while the lender's value lives.
	type:    typeid,
	destroy: proc(ptr: rawptr),
}

// Boxes a copy of `value` in memory from `allocator`. Takes ownership of
// `value`: `destroy_value` (nil when `T` owns nothing) frees what it owns when
// the box is destroyed. Destroy the result with `erased_destroy`.
@(require_results)
erased_make :: proc(value: $T, destroy_value: proc(value: ^T) = nil, allocator := context.allocator) -> Erased {
	Box :: struct {
		allocator:     runtime.Allocator,
		destroy_value: proc(value: ^T),
		value:         T,
	}
	destroy :: proc(ptr: rawptr) {
		box := container_of((^T)(ptr), Box, "value")
		if box.destroy_value != nil {
			box.destroy_value(&box.value)
		}
		free(box, box.allocator)
	}
	box := new(Box, allocator)
	box^ = {allocator, destroy_value, value}
	return {ptr = &box.value, type = T, destroy = destroy}
}

// A borrowed erasure of `value`, which `erased_destroy` leaves alone.
@(require_results)
erased_borrow :: proc "contextless" (value: ^$T) -> Erased {
	return {ptr = value, type = T}
}

// The value when it is a `T`, else false. The result borrows `e`'s value.
@(require_results)
erased_get :: proc "contextless" (e: Erased, $T: typeid) -> (^T, bool) {
	if e.ptr == nil || e.type != T {
		return nil, false
	}
	return (^T)(e.ptr), true
}

// The value of `e`, for the length of a call; `any{}` when `e` is empty. Read
// it with `p, ok := &lent.(T)`. The result borrows `e`'s value.
@(require_results)
erased_lend :: proc "contextless" (e: Erased) -> any {
	return any{e.ptr, e.type}
}

// Runs `destroy`; a borrowed value is left alone.
erased_destroy :: proc(e: ^Erased) {
	destroy := e.destroy
	ptr := e.ptr
	e^ = {}
	if destroy != nil {
		destroy(ptr)
	}
}

// A reference-counted erased value. Crosses threads; the value must be safe to
// read from any thread.
Arc_Erased :: struct {
	using arc: Arc,
	erased:    Erased, // Owned.
}

// Takes ownership of `erased`, whose `destroy` runs with the last
// `arc_release`. Returns memory from `allocator` with one strong reference.
@(require_results)
arc_erased_create :: proc(erased: Erased, allocator := context.allocator) -> ^Arc_Erased {
	return arc_create(Arc_Erased{erased = erased}, proc(self: ^Arc_Erased) {erased_destroy(&self.erased)}, allocator)
}

// The value when it is a `T`, else false. Nil is allowed. The result borrows
// `p`.
@(require_results)
arc_erased_get :: proc "contextless" (p: ^Arc_Erased, $T: typeid) -> (^T, bool) {
	if p == nil {
		return nil, false
	}
	return erased_get(p.erased, T)
}

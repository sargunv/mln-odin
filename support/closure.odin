package mln_support

// Used only in generic bodies, which a library check without tests does not
// type-check; `@(require)` keeps it from reading as unused there.
@(require) import "base:runtime"

// A callable stored in a field. `P` is a proc type whose first parameter is
// `env: rawptr`; call it as `c.call(c.env, ..)`. `destroy` (nil when the
// captures own nothing) frees what the captures own, once, from
// `closure_destroy`.
//
// A borrowed one is a literal, `{call = f, env = &x}`, over the caller's stack,
// without `destroy` and `allocator`: destroying it only zeroes it.
Closure :: struct($P: typeid) {
	call:      P,
	env:       rawptr, // Owned when `allocator` is set, else Borrowed: valid for the call.
	destroy:   proc(env: rawptr),
	allocator: runtime.Allocator, // the box's allocator; zero for a borrowed closure
}

// A stored closure over a copy of `env`, boxed in memory from `allocator`.
// Takes ownership of `env`: `destroy`, a constant, frees what it owns, once,
// from `closure_destroy`. One that captures nothing is `{call = f}`.
closure_create :: proc {
	closure_create_destroy,
	closure_create_plain,
}

@(require_results)
closure_create_destroy :: proc(
	env: $E,
	call: $P,
	$destroy: proc(env: ^E),
	allocator := context.allocator,
) -> Closure(P) {
	closure := closure_create_plain(env, call, allocator)
	closure.destroy = proc(env: rawptr) {destroy((^E)(env))}
	return closure
}

// `env` owns nothing.
@(require_results)
closure_create_plain :: proc(env: $E, call: $P, allocator := context.allocator) -> Closure(P) {
	boxed := new(E, allocator)
	boxed^ = env
	return {call = call, env = boxed, allocator = allocator}
}

// Runs `destroy` and frees the boxed captures. `c_` is zero before `destroy`
// runs.
closure_destroy :: proc(c_: ^Closure($P)) {
	closure := c_^
	c_^ = {}
	if closure.destroy != nil {
		closure.destroy(closure.env)
	}
	if closure.allocator.procedure != nil {
		free(closure.env, closure.allocator)
	}
}

// A closure shared by reference count; call it as
// `p.closure.call(p.closure.env, ..)`. The last `arc_release` destroys the
// closure. Crosses threads: `call` may run on any thread that holds a
// reference.
Arc_Closure :: struct($P: typeid) {
	using arc: Arc,
	closure:   Closure(P), // Owned.
}

// A closure as `closure_create` makes it, with one strong reference. Returns
// memory from `allocator`; release it with `arc_release`.
arc_closure_create :: proc {
	arc_closure_create_destroy,
	arc_closure_create_plain,
}

@(require_results)
arc_closure_create_destroy :: proc(
	env: $E,
	call: $P,
	$destroy: proc(env: ^E),
	allocator := context.allocator,
) -> ^Arc_Closure(P) {
	return arc_closure_box(closure_create_destroy(env, call, destroy, allocator), allocator)
}

// `env` owns nothing.
@(require_results)
arc_closure_create_plain :: proc(env: $E, call: $P, allocator := context.allocator) -> ^Arc_Closure(P) {
	return arc_closure_box(closure_create_plain(env, call, allocator), allocator)
}

// One that captures nothing.
@(require_results)
arc_closure_from_proc :: proc(call: $P, allocator := context.allocator) -> ^Arc_Closure(P) {
	return arc_closure_box(Closure(P){call = call}, allocator)
}

@(private = "file")
arc_closure_box :: proc(closure: Closure($P), allocator: runtime.Allocator) -> ^Arc_Closure(P) {
	return arc_create(
		Arc_Closure(P){closure = closure},
		proc(self: ^Arc_Closure(P)) {closure_destroy(&self.closure)},
		allocator,
	)
}

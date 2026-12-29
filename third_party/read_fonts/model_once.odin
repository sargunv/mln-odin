package mln_third_party_read_fonts

import "core:sync"

// A cell that its first `once_get_or_init` fills. The zero value is an empty
// cell. Crosses threads: callers on other threads wait while one fills it, and
// all of them then read the same value.
//
// Destroy it with `once_destroy`.
@(private)
Once :: struct($T: typeid) {
	once:  sync.Once,
	value: T, // set once `once` is done; read only after `once_get_or_init`
}

// Returns the cell's value, which `init` makes when the cell is empty. `init`
// runs at most once per cell, even when threads race to fill it; the others
// wait for it. The result is valid until the cell is destroyed.
@(private)
once_get_or_init :: proc {
	once_get_or_init_plain,
	once_get_or_init_data,
}

@(private)
once_get_or_init_plain :: proc(o: ^Once($T), init: proc() -> T) -> ^T {
	return once_get_or_init_data(o, proc(init: proc() -> T) -> T {return init()}, init)
}

@(private)
once_get_or_init_data :: proc(o: ^Once($T), init: proc(data: $D) -> T, data: D) -> ^T {
	Env :: struct {
		o:    ^Once(T),
		init: proc(data: D) -> T,
		data: D,
	}
	env := Env{o, init, data}
	sync.once_do_with_data(&o.once, proc(data: rawptr) {
			env := (^Env)(data)
			env.o.value = env.init(env.data)
		}, &env)
	return &o.value
}

// Destroys the value with `destroy_value` (nil when `T` owns nothing), if the
// cell holds one, and leaves the cell empty.
@(private)
once_destroy :: proc(o: ^Once($T), destroy_value: proc(value: ^T)) {
	if sync.atomic_load_explicit(&o.once.done, .Acquire) && destroy_value != nil {
		destroy_value(&o.value)
	}
	o^ = {}
}

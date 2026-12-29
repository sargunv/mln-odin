#+test
#+private file
package mln_support

import "core:sync"
import "core:testing"
import "core:thread"
import "mln:support/testkit"

Fired :: struct {
	count: ^int,
}

@(test)
port__closure__closures_drop_their_captures_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops := 0
	c := closure_create(Fired{&drops}, proc(env: rawptr, x: int) -> int {return x + 1}, proc(env: ^Fired) {
		env.count^ += 1
	})
	testing.expect_value(t, c.call(c.env, 1), 2)
	testing.expect_value(t, c.call(c.env, 2), 3) // Fn: callable again
	closure_destroy(&c)
	closure_destroy(&c) // zero now
	shared := arc_closure_create(Fired{&drops}, proc(env: rawptr) {}, proc(env: ^Fired) {
		env.count^ += 1
	})
	arc_retain(shared)
	arc_release(shared)
	testing.expect_value(t, drops, 1)
	arc_release(shared)
	testing.expect_value(t, drops, 2)
}

@(test)
port__closure__a_typed_destroy_frees_the_captures_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops := 0
	count :: proc(env: ^Fired) {env.count^ += 1}
	c := closure_create(Fired{&drops}, proc(env: rawptr, x: int) -> int {return x + 1}, count)
	testing.expect_value(t, c.call(c.env, 1), 2)
	closure_destroy(&c)
	closure_destroy(&c) // zero now
	testing.expect_value(t, drops, 1)
	shared := arc_closure_create(&drops, proc(env: rawptr) {}, proc(env: ^^int) {env^^ += 1})
	arc_release(arc_clone(shared))
	testing.expect_value(t, drops, 1)
	arc_release(shared)
	testing.expect_value(t, drops, 2)
	plain := arc_closure_create(&drops, proc(env: rawptr) {(^^int)(env)^^ = 7}, context.allocator)
	plain.closure.call(plain.closure.env)
	arc_release(plain)
	testing.expect_value(t, drops, 7)
}

@(test)
port__closure__a_proc_without_captures_is_a_closure :: proc(t: ^testing.T) {
	testkit.begin(t)
	next :: proc(env: rawptr, x: int) -> int {return x + 1}
	c := Closure(proc(env: rawptr, x: int) -> int) {
		call = next,
	}
	testing.expect_value(t, c.call(c.env, 1), 2)
	closure_destroy(&c)
	testing.expect(t, c.call == nil)
	shared := arc_closure_from_proc(next)
	testing.expect_value(t, shared.closure.call(shared.closure.env, 2), 3)
	arc_release(shared)
}

@(test)
port__closure__borrowed_literal_reads_the_callers_stack :: proc(t: ^testing.T) {
	testkit.begin(t)
	count := 0
	each :: proc(keys: []string, f: Closure(proc(env: rawptr, key: string))) {
		for k in keys {
			f.call(f.env, k)
		}
	}
	each({"a", "b"}, Closure(proc(env: rawptr, key: string)) {
		call = proc(env: rawptr, key: string) {(^int)(env)^ += len(key)},
		env = &count,
	})
	testing.expect_value(t, count, 2)
	borrowed := Closure(proc(env: rawptr)) {
		call = proc(env: rawptr) {},
		env = &count,
	}
	closure_destroy(&borrowed) // frees nothing
	testing.expect(t, borrowed.call == nil)
}

Counter :: struct {
	calls: int, // atomic
}

@(test)
port__closure__arc_closure_is_called_from_many_threads :: proc(t: ^testing.T) {
	testkit.begin(t)
	counter := Counter{}
	shared := arc_closure_create(&counter, proc(env: rawptr, n: int) {
		sync.atomic_add(&(^^Counter)(env)^.calls, n)
	})
	threads: [4]^thread.Thread
	for &th in threads {
		th = thread.create_and_start_with_poly_data(
			arc_clone(shared),
			proc(c_: ^Arc_Closure(proc(env: rawptr, n: int))) {
				for _ in 0 ..< 100 {
					c_.closure.call(c_.closure.env, 1)
				}
				arc_release(c_)
			},
		)
	}
	for th in threads {
		thread.join(th)
		thread.destroy(th)
	}
	testing.expect_value(t, sync.atomic_load(&counter.calls), 400)
	testing.expect_value(t, arc_strong_count(shared), 1)
	arc_release(shared)
}

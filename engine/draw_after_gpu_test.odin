#+test
#+private file
package mln_engine

import "core:slice"
import "core:sync"
import "core:testing"
import "core:thread"

import "mln:support"
import "mln:support/testkit"

// How each piece of work ended, by its name, in order.
Ends :: struct {
	using arc: support.Arc,
	ends:      [dynamic]Ends_End, // Owned.
}

Ends_End :: struct {
	env_name: string, // Borrowed: static.
	end:      Gpu_End,
}

ends_default :: proc() -> ^Ends {
	return support.arc_create(Ends{ends = make([dynamic]Ends_End)}, proc(self: ^Ends) {
		delete(self.ends)
	})
}

// Checks that `ends` holds `expected`, and empties it.
expect_ends :: proc(t: ^testing.T, ends: ^[dynamic]Ends_End, expected: []Ends_End, loc := #caller_location) {
	testing.expectf(t, slice.equal(ends[:], expected), "the ends are %v, not %v", ends^, expected, loc = loc)
	clear(ends)
}

// What `record`'s work captures.
Record_Env :: struct {
	ends: ^Ends, // Strong.
	name: string, // Borrowed: static.
}

// Pushes to `after` work that records its end as `name`'s in `ends`.
record :: proc(after: ^After_Gpu, ends: ^Ends, name: string) {
	after_gpu_push(
		after,
		support.task_make(Record_Env{support.arc_clone(ends), name}, proc(env: ^Record_Env, end: Gpu_End) {
				append(&env.ends.ends, Ends_End{env.name, end})
			}, proc(env: ^Record_Env) {
				support.arc_release(env.ends)
			}),
	)
}

@(test)
draw__after_gpu__tests__work_runs_once_in_order_and_as_lost_once_the_queue_goes :: proc(t: ^testing.T) {
	testkit.begin(t)
	ends := ends_default()
	defer support.arc_release(ends)
	queue := after_gpu_queue_make()
	defer after_gpu_queue_destroy(&queue)
	after := after_gpu_clone(&queue.handle)
	defer after_gpu_destroy(&after)
	record(&after, ends, "first")
	record(&after, ends, "second")
	after_gpu_queue_lose(&queue)
	after_gpu_queue_lose(&queue)
	expect_ends(t, &ends.ends, {{"first", .Lost}, {"second", .Lost}})

	record(&after, ends, "waiting")
	after_gpu_queue_destroy(&queue)
	record(&after, ends, "late")
	expect_ends(t, &ends.ends, {{"waiting", .Lost}, {"late", .Lost}})
}

// `Ends` for work that other threads push. Crosses threads.
Locked_Ends :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	ends:      [dynamic]Ends_End, // guarded by mutex. Owned.
}

// What work that records its end in a `Locked_Ends` captures.
Locked_Record_Env :: struct {
	ends: ^Locked_Ends, // Strong.
	name: string, // Borrowed: static.
}

// Work that records its end as `name`'s in `ends`.
locked_record :: proc(ends: ^Locked_Ends, name: string) -> support.Task(Gpu_End) {
	return support.task_make(
		Locked_Record_Env{support.arc_clone(ends), name},
		proc(env: ^Locked_Record_Env, end: Gpu_End) {
			sync.guard(&env.ends.mutex)
			append(&env.ends.ends, Ends_End{env.name, end})
		},
		proc(env: ^Locked_Record_Env) {
			support.arc_release(env.ends)
		},
	)
}

// Pushes work that records its end as `name`'s in `ends` to `handle`, from
// another thread, which it joins.
push_from_a_thread :: proc(handle: ^Send_After_Gpu, ends: ^Locked_Ends, name: string) {
	Worker :: struct {
		handle: Send_After_Gpu, // Owned.
		ends:   ^Locked_Ends, // Strong.
		name:   string, // Borrowed: static.
	}
	worker := Worker {
		handle = send_after_gpu_clone(handle),
		ends   = support.arc_clone(ends),
		name   = name,
	}
	pushing := thread.create_and_start_with_poly_data(&worker, proc(worker: ^Worker) {
			send_after_gpu_push(&worker.handle, locked_record(worker.ends, worker.name))
			support.arc_release(worker.ends)
			send_after_gpu_destroy(&worker.handle)
		}, init_context = context)
	thread.destroy(pushing)
}

@(test)
draw__after_gpu__tests__send_and_local_pushes_preserve_single_enqueue_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	ends := support.arc_create(Locked_Ends{ends = make([dynamic]Ends_End)}, proc(self: ^Locked_Ends) {
		delete(self.ends)
	})
	defer support.arc_release(ends)
	queue := after_gpu_queue_make()
	defer after_gpu_queue_destroy(&queue)
	after := after_gpu_clone(&queue.handle)
	defer after_gpu_destroy(&after)
	send_handle := after_gpu_send_handle(&after)
	defer send_after_gpu_destroy(&send_handle)

	// 1. Cross-thread push first
	push_from_a_thread(&send_handle, ends, "send-1")

	// 2. Local push second
	after_gpu_push(&after, locked_record(ends, "local-2"))

	// 3. Cross-thread push third
	push_from_a_thread(&send_handle, ends, "send-3")

	// 4. Local push fourth
	after_gpu_push(&after, locked_record(ends, "local-4"))

	after_gpu_queue_destroy(&queue)
	send_after_gpu_push(&send_handle, locked_record(ends, "late-send-5"))
	sync.guard(&ends.mutex)
	expect_ends(
		t,
		&ends.ends,
		{{"send-1", .Lost}, {"local-2", .Lost}, {"send-3", .Lost}, {"local-4", .Lost}, {"late-send-5", .Lost}},
	)
}

// The third way work ends: `after_gpu_queue_finish` waits for the GPU once and
// runs what waits as finished, in order, and without work it doesn't wait.
@(test)
port__draw__after_gpu__finish_waits_for_the_gpu_and_runs_the_work_as_finished :: proc(t: ^testing.T) {
	testkit.begin(t)
	gpu := fake_gpu_default()
	defer fake_gpu_destroy(&gpu)
	ends := ends_default()
	defer support.arc_release(ends)
	queue := after_gpu_queue_make()
	defer after_gpu_queue_destroy(&queue)
	after := &queue.handle
	after_gpu_queue_finish(&queue, &gpu.gpu)
	testing.expect_value(t, gpu.flushes, 0)

	record(after, ends, "first")
	record(after, ends, "second")
	after_gpu_queue_finish(&queue, &gpu.gpu)
	after_gpu_queue_finish(&queue, &gpu.gpu)
	testing.expect_value(t, gpu.flushes, 1)
	expect_ends(t, &ends.ends, {{"first", .Finished}, {"second", .Finished}})
}

// Work that a queue's last work pushes runs too, as lost, and a push from
// another thread that comes once the queue closed runs at once, though that
// thread still holds the queue's state.
@(test)
port__draw__after_gpu__a_queue_that_goes_runs_what_its_work_pushes :: proc(t: ^testing.T) {
	testkit.begin(t)
	ends := ends_default()
	defer support.arc_release(ends)
	queue := after_gpu_queue_make()
	defer after_gpu_queue_destroy(&queue)
	after := after_gpu_clone(&queue.handle)
	defer after_gpu_destroy(&after)
	Pushing_Env :: struct {
		after: ^After_Gpu, // Borrowed: valid until the test ends.
		ends:  ^Ends, // Borrowed: valid until the test ends.
	}
	push_more :: proc(env: ^Pushing_Env, end: Gpu_End) {
		append(&env.ends.ends, Ends_End{"outer", end})
		record(env.after, env.ends, "inner")
	}
	gpu := fake_gpu_default()
	defer fake_gpu_destroy(&gpu)
	after_gpu_push(&after, support.task_make(Pushing_Env{&after, ends}, push_more))
	after_gpu_queue_finish(&queue, &gpu.gpu)
	expect_ends(t, &ends.ends, {{"outer", .Finished}})
	after_gpu_queue_finish(&queue, &gpu.gpu)
	expect_ends(t, &ends.ends, {{"inner", .Finished}})
	after_gpu_push(&after, support.task_make(Pushing_Env{&after, ends}, push_more))
	after_gpu_queue_lose(&queue)
	expect_ends(t, &ends.ends, {{"outer", .Lost}, {"inner", .Lost}})

	held := support.weak_upgrade(after.send)
	testing.expect(t, held != nil)
	defer support.arc_release(held)
	after_gpu_queue_destroy(&queue)
	send_handle := after_gpu_send_handle(&after)
	defer send_after_gpu_destroy(&send_handle)
	late := support.task_make(Record_Env{support.arc_clone(ends), "late"}, proc(env: ^Record_Env, end: Gpu_End) {
		append(&env.ends.ends, Ends_End{env.name, end})
	}, proc(env: ^Record_Env) {
		support.arc_release(env.ends)
	})
	send_after_gpu_push(&send_handle, late)
	expect_ends(t, &ends.ends, {{"late", .Lost}})
}

// A wait for the GPU that fails is logged, and the work runs as finished all
// the same.
@(test)
port__draw__after_gpu__a_failed_wait_is_logged :: proc(t: ^testing.T) {
	testkit.begin(t)
	logs := log_capture_make()
	defer log_capture_destroy(&logs)
	context.logger = logs.logger
	gpu := fake_gpu_default()
	defer fake_gpu_destroy(&gpu)
	ends := ends_default()
	defer support.arc_release(ends)
	queue := after_gpu_queue_make()
	defer after_gpu_queue_destroy(&queue)
	record(&queue.handle, ends, "first")
	gpu.in_pass = true
	after_gpu_queue_finish(&queue, &gpu.gpu)
	gpu.in_pass = false
	expect_ends(t, &ends.ends, {{"first", .Finished}})
	testing.expect_value(t, log_capture_unchecked_count(&logs), 1)
}

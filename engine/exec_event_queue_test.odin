#+test
#+private file
package mln_engine

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"

import "mln:support"
import "mln:support/testkit"

// A waker that counts its runs in `wakes`, which outlives the queue.
counting_waker :: proc(wakes: ^int) -> ^Event_Queue_Waker {
	return support.arc_closure_create(wakes, proc(env: rawptr) {
		sync.atomic_add_explicit((^^int)(env)^, 1, .Seq_Cst)
	})
}

@(test)
exec__event_queue__tests__takes_events_in_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	events := event_queue_make(int, nil)
	defer event_queue_destroy(&events)
	event_queue_push(&events, 1)
	again := event_queue_clone(&events)
	event_queue_push(&again, 2)
	event_queue_destroy(&again)
	taken := event_queue_take(&events)
	defer delete(taken)
	testing.expectf(t, slice.equal(taken[:], []int{1, 2}), "took %v", taken)
	testing.expect(t, event_queue_is_empty(&events))
}

@(test)
exec__event_queue__tests__wakes_once_per_batch :: proc(t: ^testing.T) {
	testkit.begin(t)
	events := event_queue_make(int, nil)
	defer event_queue_destroy(&events)
	wakes := 0
	event_queue_set_waker(&events, counting_waker(&wakes))
	event_queue_push(&events, 1)
	event_queue_push(&events, 2)
	testing.expect_value(t, sync.atomic_load_explicit(&wakes, .Seq_Cst), 1)
	taken := event_queue_take(&events)
	delete(taken)
	event_queue_push(&events, 3)
	testing.expect_value(t, sync.atomic_load_explicit(&wakes, .Seq_Cst), 2)
}

@(test)
exec__event_queue__tests__a_new_waker_runs_for_queued_events :: proc(t: ^testing.T) {
	testkit.begin(t)
	events := event_queue_make(int, nil)
	defer event_queue_destroy(&events)
	event_queue_push(&events, 1)
	wakes := 0
	event_queue_set_waker(&events, counting_waker(&wakes))
	testing.expect_value(t, sync.atomic_load_explicit(&wakes, .Seq_Cst), 1)
}

// An event that counts its drops.
Counted_Event :: struct {
	drops: ^int,
}

counted_event_destroy :: proc(event: ^Counted_Event) {
	event.drops^ += 1
}

@(test)
port__exec__event_queue__the_last_handle_drops_the_events_and_the_waker :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops, waker_drops := 0, 0
	events := event_queue_make(Counted_Event, counted_event_destroy)
	event_queue_push(&events, Counted_Event{&drops})
	taken := event_queue_take(&events)
	delete(taken)
	testing.expect_value(t, drops, 0) // The taker owns what it takes.
	event_queue_push(&events, Counted_Event{&drops})
	waker :: proc(drops: ^int) -> ^Event_Queue_Waker {
		return support.arc_closure_create(drops, proc(env: rawptr) {}, proc(env: ^^int) {
			env^^ += 1
		})
	}
	event_queue_set_waker(&events, waker(&waker_drops))
	event_queue_set_waker(&events, waker(&waker_drops))
	testing.expect_value(t, waker_drops, 1) // The replaced waker.
	again := event_queue_clone(&events)
	event_queue_destroy(&events)
	testing.expect_value(t, drops, 0)
	testing.expect_value(t, waker_drops, 1)
	event_queue_destroy(&again)
	testing.expect_value(t, drops, 1)
	testing.expect_value(t, waker_drops, 2)
}

// `destroy_t` takes no allocator: it frees from the queue's, whatever
// `context.allocator` the thread that lets go of the last handle has.
@(test)
port__exec__event_queue__the_drop_runs_with_the_queues_allocator :: proc(t: ^testing.T) {
	testkit.begin(t)
	allocator := context.allocator
	events := event_queue_make(string, proc(event: ^string) {delete(event^)}, allocator)
	again := event_queue_clone(&events)
	context.allocator = runtime.panic_allocator()
	event_queue_push(&events, strings.clone("a", allocator))
	event_queue_push(&again, strings.clone("b", allocator))
	event_queue_destroy(&events)
	event_queue_destroy(&again)
}

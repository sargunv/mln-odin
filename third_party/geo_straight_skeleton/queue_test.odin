#+test
#+private file
package mln_third_party_geo_straight_skeleton

import "core:testing"

import "mln:support/testkit"

@(test)
port__queue__tests__orders_and_updates :: proc(t: ^testing.T) {
	testkit.begin(t)
	q := event_queue_make()
	defer event_queue_destroy(&q)
	event_queue_set(&q, 3, 5.0)
	event_queue_set(&q, 1, 2.0)
	event_queue_set(&q, 7, 9.0)
	event_queue_set(&q, 2, 1.0)
	event_queue_set(&q, 7, 0.5)
	event_queue_remove(&q, 1)
	event_queue_set(&q, 3, 10.0)
	out := make([dynamic]Event_Queue_Heap)
	defer delete(out)
	for {
		time_, slot := event_queue_pop(&q) or_break
		append(&out, Event_Queue_Heap{time_, slot})
	}
	testing.expect_value(t, len(out), 3)
	if len(out) == 3 {
		testing.expect_value(t, out[0], Event_Queue_Heap{0.5, 7})
		testing.expect_value(t, out[1], Event_Queue_Heap{1.0, 2})
		testing.expect_value(t, out[2], Event_Queue_Heap{10.0, 3})
	}
	event_queue_set(&q, 5, 1.0)
	event_queue_set(&q, 4, 1.0)
	event_queue_set(&q, 1, 1.0)
	time_, slot, ok := event_queue_pop(&q)
	testing.expect(t, ok)
	testing.expect_value(t, Event_Queue_Heap{time_, slot}, Event_Queue_Heap{1.0, 4})
	time_, slot, ok = event_queue_pop(&q)
	testing.expect(t, ok)
	testing.expect_value(t, Event_Queue_Heap{time_, slot}, Event_Queue_Heap{1.0, 1})
}

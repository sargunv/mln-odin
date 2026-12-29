#+test
#+private file
package mln_examples_desktop

import "core:sync"
import "core:testing"
import "core:time"

import mln_style "mln:style"
import "mln:support/testkit"

start_once: sync.Once
// Set once, under `start_once`.
start_tick: time.Tick

// An instant for the tests, the same at each call.
start :: proc() -> time.Tick {
	sync.once_do(&start_once, proc() {start_tick = mln_style.clock_now(nil)})
	return start_tick
}

@(test)
network__tests__an_answer_takes_a_round_trip_and_its_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	link := link_make(100, 8) // 1,000 bytes per second
	sent := start()
	testing.expect_value(t, link_arrival(link, sent, sent, 500), time.tick_add(sent, 600 * time.Millisecond))
}

@(test)
network__tests__answers_in_flight_together_share_the_link :: proc(t: ^testing.T) {
	testkit.begin(t)
	link := link_make(100, 8)
	sent := start()
	first := link_arrival(link, sent, sent, 500)
	testing.expect_value(t, link_arrival(link, sent, first, 500), time.tick_add(sent, 1_100 * time.Millisecond))
	// A request sent after the link is free again waits only for its
	// round trip.
	later := time.tick_add(first, time.Second)
	testing.expect_value(t, link_arrival(link, later, first, 500), time.tick_add(later, 600 * time.Millisecond))
}

@(test)
network__tests__the_command_line_names_each_network :: proc(t: ^testing.T) {
	testkit.begin(t)
	names := [5]string{"online", "fast-4g", "slow-4g", "3g", "offline"}
	for network, i in NETWORK_ALL {
		parsed, err := network_parse(names[i])
		testing.expect_value(t, err, nil)
		testing.expect_value(t, parsed, network)
	}
	_, err := network_parse("5g")
	testing.expect(t, err != nil)
}

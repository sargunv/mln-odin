#+test
#+private file
package mln_engine

import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support/testkit"

@(test)
frame_pacer__controller__tests__pacing_controller_spends_credit_once_then_sleeps :: proc(t: ^testing.T) {
	testkit.begin(t)
	ctrl := Pacing_Controller{}
	testing.expect(t, !pacing_controller_has_credit(ctrl))
	pacing_controller_note_demanded(&ctrl)
	// Follow-up refresh arrives before next update -> enters Credit.
	testing.expect(t, pacing_controller_note_quiet_refresh(&ctrl, true))
	testing.expect(t, pacing_controller_has_credit(ctrl))
	// Next redraw spends the credit immediately.
	pacing_controller_note_demanded(&ctrl)
	testing.expect(t, !pacing_controller_has_credit(ctrl))
	// Another quiet follow-up enters Credit, then final refresh expires to Idle.
	testing.expect(t, pacing_controller_note_quiet_refresh(&ctrl, true))
	testing.expect(t, !pacing_controller_note_quiet_refresh(&ctrl, true))
	testing.expect(t, !pacing_controller_has_credit(ctrl))
}

@(test)
frame_pacer__controller__tests__pacing_controller_clear_credit_preserves_follow_up :: proc(t: ^testing.T) {
	testkit.begin(t)
	ctrl := Pacing_Controller{}
	pacing_controller_note_demanded(&ctrl)
	pacing_controller_clear_credit(&ctrl)
	testing.expect(t, pacing_controller_note_quiet_refresh(&ctrl, true))
	pacing_controller_clear_credit(&ctrl)
	testing.expect(t, !pacing_controller_has_credit(ctrl))
}

// A display that the test refreshes, which a gate borrows.
Fake_Refreshes :: struct {
	refresh_source: Refresh_Source,
	refreshed:      bool, // Cell: single-thread
	requests:       u32, // Cell: single-thread
}

@(rodata)
fake_refreshes_vtable := Refresh_Source_VTable {
	request = fake_refreshes_request,
	take    = fake_refreshes_take,
}

fake_refreshes_request :: proc(self: ^Refresh_Source) {
	display := container_of(self, Fake_Refreshes, "refresh_source")
	display.requests += 1
}

fake_refreshes_take :: proc(self: ^Refresh_Source) -> bool {
	display := container_of(self, Fake_Refreshes, "refresh_source")
	refreshed := display.refreshed
	display.refreshed = false
	return refreshed
}

MS :: time.Millisecond

@(test)
frame_pacer__controller__tests__frame_gate_starts_at_requested_refresh :: proc(t: ^testing.T) {
	testkit.begin(t)
	display := Fake_Refreshes {
		refresh_source = {vtable = &fake_refreshes_vtable},
	}
	start := mln_style.clock_now(nil)
	gate := Frame_Gate {
		refreshes     = &display.refresh_source,
		interval      = 16 * MS,
		next_frame_at = start,
	}
	defer frame_gate_destroy(&gate)
	testing.expect_value(
		t,
		frame_gate_ready(&gate, start),
		Gate_Ready(Gate_Ready_Wait(time.tick_add(start, REFRESH_TIMEOUT))),
	)
	testing.expect_value(t, display.requests, 1)
	testing.expect_value(
		t,
		frame_gate_ready(&gate, time.tick_add(start, 2 * MS)),
		Gate_Ready(Gate_Ready_Wait(time.tick_add(start, REFRESH_TIMEOUT))),
	)
	testing.expect_value(t, display.requests, 1)
	display.refreshed = true
	testing.expect_value(t, frame_gate_ready(&gate, time.tick_add(start, 8 * MS)), Gate_Ready(Gate_Ready_Now{}))
}

@(test)
frame_pacer__controller__tests__frame_gate_discards_stale_refresh_and_handles_timeout :: proc(t: ^testing.T) {
	testkit.begin(t)
	display := Fake_Refreshes {
		refresh_source = {vtable = &fake_refreshes_vtable},
	}
	start := mln_style.clock_now(nil)
	gate := Frame_Gate {
		refreshes     = &display.refresh_source,
		interval      = 16 * MS,
		next_frame_at = start,
	}
	defer frame_gate_destroy(&gate)
	display.refreshed = true
	testing.expect_value(
		t,
		frame_gate_ready(&gate, start),
		Gate_Ready(Gate_Ready_Wait(time.tick_add(start, REFRESH_TIMEOUT))),
	)
	testing.expect_value(
		t,
		frame_gate_ready(&gate, time.tick_add(start, REFRESH_TIMEOUT)),
		Gate_Ready(Gate_Ready_Now{}),
	)
	display.refreshed = true
	later := time.tick_add(start, 10 * REFRESH_TIMEOUT)
	testing.expect_value(
		t,
		frame_gate_ready(&gate, later),
		Gate_Ready(Gate_Ready_Wait(time.tick_add(later, REFRESH_TIMEOUT))),
	)
	testing.expect_value(t, display.requests, 2)
}

@(test)
frame_pacer__controller__tests__frame_gate_without_refreshes_spaces_by_interval :: proc(t: ^testing.T) {
	testkit.begin(t)
	start := mln_style.clock_now(nil)
	gate := Frame_Gate {
		refreshes     = nil,
		interval      = 16 * MS,
		next_frame_at = start,
	}
	defer frame_gate_destroy(&gate)
	testing.expect_value(t, frame_gate_ready(&gate, start), Gate_Ready(Gate_Ready_Now{}))
	testing.expect_value(
		t,
		frame_gate_ready(&gate, time.tick_add(start, 5 * MS)),
		Gate_Ready(Gate_Ready_Wait(time.tick_add(start, 16 * MS))),
	)
	testing.expect_value(t, frame_gate_ready(&gate, time.tick_add(start, 16 * MS)), Gate_Ready(Gate_Ready_Now{}))
}

// Destroying a gate destroys the refresh source it owns, once.
@(test)
port__frame_pacer__controller__a_dropped_gate_drops_the_source_it_owns :: proc(t: ^testing.T) {
	testkit.begin(t)
	Owned_Refreshes :: struct {
		refresh_source: Refresh_Source,
		drops:          int,
	}
	@(static, rodata)
	vtable := Refresh_Source_VTable {
		request = proc(self: ^Refresh_Source) {},
		take = proc(self: ^Refresh_Source) -> bool {return false},
		destroy = proc(self: ^Refresh_Source) {
			container_of(self, Owned_Refreshes, "refresh_source").drops += 1
		},
	}
	display := Owned_Refreshes {
		refresh_source = {vtable = &vtable},
	}
	gate := Frame_Gate {
		refreshes     = &display.refresh_source,
		interval      = 16 * MS,
		next_frame_at = {},
	}
	testing.expect_value(t, display.drops, 0)
	frame_gate_destroy(&gate)
	frame_gate_destroy(&gate)
	testing.expect_value(t, display.drops, 1)
}

// A refresh without a target ends the follow-up, and a clear ends
// it and its credit alike.
@(test)
port__frame_pacer__controller__a_refresh_without_a_target_or_a_clear_ends_the_pacing :: proc(t: ^testing.T) {
	testkit.begin(t)
	ctrl := Pacing_Controller{}
	testing.expect(t, !pacing_controller_note_quiet_refresh(&ctrl, true))
	pacing_controller_note_demanded(&ctrl)
	testing.expect(t, !pacing_controller_note_quiet_refresh(&ctrl, false))
	testing.expect(t, !pacing_controller_note_quiet_refresh(&ctrl, true))
	pacing_controller_note_demanded(&ctrl)
	pacing_controller_clear(&ctrl)
	testing.expect(t, !pacing_controller_note_quiet_refresh(&ctrl, true))
	pacing_controller_note_demanded(&ctrl)
	testing.expect(t, pacing_controller_note_quiet_refresh(&ctrl, true))
	pacing_controller_clear(&ctrl)
	testing.expect(t, !pacing_controller_has_credit(ctrl))
}

// A frame that starts late spaces the next one from when it started.
@(test)
port__frame_pacer__controller__a_late_frame_spaces_the_next :: proc(t: ^testing.T) {
	testkit.begin(t)
	start := mln_style.clock_now(nil)
	gate := Frame_Gate {
		refreshes     = nil,
		interval      = 16 * MS,
		next_frame_at = start,
	}
	defer frame_gate_destroy(&gate)
	late := time.tick_add(start, 100 * MS)
	testing.expect_value(t, frame_gate_ready(&gate, late), Gate_Ready(Gate_Ready_Now{}))
	testing.expect_value(t, frame_gate_ready(&gate, late), Gate_Ready(Gate_Ready_Wait(time.tick_add(late, 16 * MS))))
}

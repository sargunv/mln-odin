package mln_engine

import "core:time"

// Display-vsync pacing state machines built on `Frame_Pacer`.
//
// Two callers share display pacing:
// - `Pacing_Controller` drives callback-based sessions across consecutive
//   display refreshes (`Idle` → `Follow_Up` → `Credit`), keeping one follow-up
//   refresh armed after each paced frame and holding an unused follow-up
//   refresh as a one-refresh credit when host UI and the pacer share a vsync.
// - `Frame_Gate` gates a polling render loop on either a `Refresh_Source`
//   (with a bounded `REFRESH_TIMEOUT` fallback when a display stops
//   refreshing) or a fixed frame interval when no display pacer is available.

// How long `Frame_Gate` waits for a display refresh before starting a frame
// anyway (for example, when a display sleeps and stops delivering vsyncs).
REFRESH_TIMEOUT :: 100 * time.Millisecond

// Where a callback-driven paced session stands across consecutive display
// refreshes.
@(private = "file")
Pacing_Phase :: enum {
	Idle,
	Follow_Up,
	Credit,
}

// Callback-driven display-vsync pacing controller.
//
// After demanding a frame on a refresh, the controller stays in `Follow_Up`
// and asks the pacer for one follow-up refresh. If that refresh arrives
// before the host's next update lands (as when host UI and the pacer share a
// display vsync), the controller holds that refresh's unused slot as `Credit`
// and schedules one final refresh. When the next redraw sees
// `pacing_controller_has_credit`, the caller spends the credit immediately
// with `pacing_controller_note_demanded` instead of waiting for the
// following refresh; if no update arrives before the final refresh, the
// credit expires back to `Idle` and the pacer sleeps.
Pacing_Controller :: struct {
	phase: Pacing_Phase,
}

// Whether the controller currently holds an unspent refresh credit.
@(require_results)
pacing_controller_has_credit :: proc(self: Pacing_Controller) -> bool {
	return self.phase == .Credit
}

// Drops any follow-up or refresh credit so the next update waits for its
// own refresh.
pacing_controller_clear :: proc(self: ^Pacing_Controller) {
	self.phase = .Idle
}

// Drops an unspent refresh credit without cancelling an already-scheduled
// follow-up refresh.
pacing_controller_clear_credit :: proc(self: ^Pacing_Controller) {
	if self.phase == .Credit {
		self.phase = .Idle
	}
}

// Records that a paced demand was successfully queued (either on a display
// refresh or by spending a held credit), moving the controller to
// `Follow_Up` so the caller requests one follow-up refresh.
pacing_controller_note_demanded :: proc(self: ^Pacing_Controller) {
	self.phase = .Follow_Up
}

// Advances the controller when a scheduled display refresh fires while no
// redraw is pending (or no target is attached). Returns `true` when the
// controller moved from `Follow_Up` to `Credit` and the caller should
// request one final follow-up refresh; returns `false` when the pacer may
// sleep (`Idle`).
pacing_controller_note_quiet_refresh :: proc(self: ^Pacing_Controller, has_target: bool) -> bool {
	if self.phase == .Follow_Up && has_target {
		self.phase = .Credit
		return true
	}
	self.phase = .Idle
	return false
}

// Display refresh signaling for `Frame_Gate`, embedded in its implementation.
Refresh_Source :: struct {
	vtable: ^Refresh_Source_VTable,
}

// The methods of `Refresh_Source`.
Refresh_Source_VTable :: struct {
	request: proc(self: ^Refresh_Source),
	take:    proc(self: ^Refresh_Source) -> bool,
	// Frees the source. nil for a source that the gate borrows.
	destroy: proc(self: ^Refresh_Source),
}

// Requests the display's next refresh.
refresh_source_request :: proc(self: ^Refresh_Source) {
	self.vtable.request(self)
}

// Returns whether the display refreshed since the last call, clearing the
// flag.
refresh_source_take :: proc(self: ^Refresh_Source) -> bool {
	return self.vtable.take(self)
}

// Whether a frame due in a polling render loop can start.
Gate_Ready :: union #no_nil {
	Gate_Ready_Now,
	Gate_Ready_Wait,
}
Gate_Ready_Now :: struct {}
// Wait until the display refreshes or this instant arrives.
Gate_Ready_Wait :: distinct time.Tick

// Polling display-vsync / interval gate for a render loop.
//
// With a `Refresh_Source`, starts each due frame on the refresh it requested
// (or after `REFRESH_TIMEOUT` if the display stops refreshing). Without
// one, spaces frames at least `interval` apart.
Frame_Gate :: struct {
	// Owned when its vtable has a `destroy`, else Borrowed: valid while the
	// gate lives. nil for a gate that spaces its frames by `interval`.
	refreshes:     ^Refresh_Source,
	interval:      time.Duration,
	next_frame_at: time.Tick,
	requested:     Maybe(time.Tick),
}

// Frees the gate's refresh source, if it owns one.
frame_gate_destroy :: proc(self: ^Frame_Gate) {
	if self.refreshes != nil && self.refreshes.vtable.destroy != nil {
		self.refreshes.vtable.destroy(self.refreshes)
	}
	self^ = {}
}

// Whether a frame due at `now` can start.
frame_gate_ready :: proc(self: ^Frame_Gate, now: time.Tick) -> Gate_Ready {
	refreshes := self.refreshes
	if refreshes == nil {
		if tick_before(now, self.next_frame_at) {
			return Gate_Ready_Wait(self.next_frame_at)
		}
		self.next_frame_at = time.tick_add(now, self.interval)
		return Gate_Ready_Now{}
	}
	requested, ok := self.requested.?
	if !ok {
		// A refresh that came before the frame asked, for an earlier
		// frame that started without it, is stale.
		refresh_source_take(refreshes)
		refresh_source_request(refreshes)
		requested = now
		self.requested = requested
	}
	late := time.tick_add(requested, REFRESH_TIMEOUT)
	if refresh_source_take(refreshes) || !tick_before(now, late) {
		self.requested = nil
		return Gate_Ready_Now{}
	}
	return Gate_Ready_Wait(late)
}

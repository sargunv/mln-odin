package mln_engine

// The schedule of placements: when the next may run, how far the fade of the
// current one has come, and the engine's half of each placement.

import "base:intrinsics"
import "base:runtime"
import "core:time"
import mln_style "mln:style"
import "mln:support"

// What of a placement's inputs the engine compares: the rest is each
// participant's (`Prepared.changed`).
//
// Free one with `placement_inputs_destroy`.
@(private)
Placement_Inputs :: struct {
	mode:                    Map_Mode,
	view:                    View, // Owned.
	transition:              mln_style.Property_Transition,
	host_transition:         mln_style.Host_Transition_Settings,
	// The map's `Map_Options.fade_duration`.
	fade_duration:           Maybe(time.Duration),
	// Whether what shows fades, or shows at once.
	fades:                   bool,
	cross_source_collisions: bool,
	// The ground the marks stand on, where terrain draws; nil elsewhere. The
	// renderer's ground of the frame, which is a new one once it draws a
	// different surface, so it equals only itself.
	ground:                  ^Terrain_Elevation, // Strong.
}

// Shares the view and the ground. Free it with `placement_inputs_destroy`.
@(private, require_results)
placement_inputs_clone :: proc(self: ^Placement_Inputs) -> Placement_Inputs {
	clone := self^
	clone.view = view_clone(&self.view)
	clone.ground = support.arc_clone(self.ground)
	return clone
}

@(private)
placement_inputs_destroy :: proc(self: ^Placement_Inputs) {
	view_destroy(&self.view)
	support.arc_release(self.ground)
	self^ = {}
}

// Inputs that would place the same. The fade only times placements.
@(private, require_results)
placement_inputs_equal :: proc(a, b: ^Placement_Inputs) -> bool {
	return(
		a.mode == b.mode &&
		view_equal(&a.view, &b.view) &&
		a.transition == b.transition &&
		a.host_transition == b.host_transition &&
		a.cross_source_collisions == b.cross_source_collisions &&
		a.ground == b.ground \
	)
}

// The inputs of placing at `update_parameters`, on `ground` where
// terrain draws (nil elsewhere). Borrows `ground` and takes a reference of its
// own. Free the result with `placement_inputs_destroy`.
@(private, require_results)
placement_inputs_make :: proc(update_parameters: ^Update_Parameters, ground: ^Terrain_Elevation) -> Placement_Inputs {
	style := &update_parameters.style.style
	return Placement_Inputs {
		mode = update_parameters.mode,
		view = view_clone(&update_parameters.view),
		transition = style.transition,
		host_transition = style.host_transition_settings,
		fade_duration = update_parameters.fade_duration,
		fades = update_parameters.fades,
		cross_source_collisions = update_parameters.cross_source_collisions,
		ground = support.arc_clone(ground),
	}
}

// Free it with `placement_controller_destroy`.
@(private)
Placement_Controller :: struct {
	placement: Placement_State, // Owned.
	commits:   u64,
	// What the empty placements come from.
	allocator: runtime.Allocator,
}

@(private)
placement_controller_destroy :: proc(self: ^Placement_Controller) {
	placement_state_destroy(&self.placement)
	self^ = {}
}

// Returns memory from `allocator`; free it with `placement_controller_destroy`.
@(private, require_results)
placement_controller_make :: proc(allocator := context.allocator) -> Placement_Controller {
	return Placement_Controller{placement = placement_state_default(allocator), allocator = allocator}
}

// Commits `placement`, which it takes ownership of.
@(private)
placement_controller_set_placement :: proc(self: ^Placement_Controller, placement: Placement_State) {
	placement_state_destroy(&self.placement)
	self.placement = placement
	self.commits += 1
}

// Whether placing again from `inputs` would change the placement: they
// differ from the placement's own, or what it shows was still fading
// when it was made, which the first placement after the fade ends
// brings to its end. A participant says whether its own inputs
// changed.
@(private, require_results)
placement_controller_is_stale :: proc(self: ^Placement_Controller, inputs: ^Placement_Inputs) -> bool {
	own, ok := &self.placement.inputs.?
	return !ok || !placement_inputs_equal(own, inputs) || !self.placement.settled
}

// Takes the current placement, for the next one to place against,
// leaving the empty placement. The caller owns the result
// (`placement_state_destroy`).
@(private, require_results)
placement_controller_take_placement :: proc(self: ^Placement_Controller) -> Placement_State {
	placement := self.placement
	self.placement = placement_state_default(self.allocator)
	return placement
}

// Commits the empty placement; returns whether a placement of anything
// was discarded.
@(private)
placement_controller_reset :: proc(self: ^Placement_Controller) -> (changed: bool) {
	changed = self.placement.inputs != nil
	if changed {
		placement_state_destroy(&self.placement)
		self.placement = placement_state_default(self.allocator)
	}
	self.commits += 1
	return changed
}

// When the next placement from `inputs` may run: an update period at
// their zoom and fade duration, or `period_override` if it is shorter,
// after this one; nil for at once, as where placements don't fade.
@(private, require_results)
placement_controller_next_placement_at :: proc(
	self: ^Placement_Controller,
	inputs: ^Placement_Inputs,
	period_override: Maybe(time.Duration),
) -> Maybe(time.Tick) {
	if !placement_state_transitions_enabled(&self.placement) {
		return nil
	}
	update_period := placement_state_update_period(&self.placement, f32(view_zoom(&inputs.view)), inputs.fade_duration)
	if period, ok := period_override.?; ok {
		update_period = min(period, update_period)
	}
	commit_time, ok := self.placement.commit_time.?
	if !ok {
		return nil
	}
	// A style or a host can give a period that the tick cannot count. It
	// saturates, so that the next placement stays far off rather than due at
	// once.
	return time.Tick{_nsec = intrinsics.saturating_add(commit_time._nsec, i64(update_period))}
}

// Whether what shows still fades at `now`.
@(private, require_results)
placement_controller_has_transitions :: proc(self: ^Placement_Controller, now: Maybe(time.Tick)) -> bool {
	return(
		placement_state_transitions_enabled(&self.placement) &&
		placement_state_has_transitions(&self.placement, now) \
	)
}

// How long after `since` `now` is: zero if it is before, and
// `max(time.Duration)` without either time, as for a time long ago.
@(private = "file", require_results)
elapsed :: proc(now, since: Maybe(time.Tick)) -> time.Duration {
	now_, has_now := now.?
	since_, has_since := since.?
	if has_now && has_since {
		return max(time.Duration(intrinsics.saturating_sub(now_._nsec, since_._nsec)), 0)
	}
	return max(time.Duration)
}

// `self` divided by `rhs`. Each is `f32` nanoseconds, its seconds and its rest
// converted apart: a conversion in one step can round otherwise.
@(private = "file", require_results)
div_duration_f32 :: proc(self, rhs: time.Duration) -> f32 {
	nanos :: proc(d: time.Duration) -> f32 {
		return f32(d / time.Second) * f32(1_000_000_000) + f32(d % time.Second)
	}
	return nanos(self) / nanos(rhs)
}

// The engine's half of a placement: its collision index, its records,
// and its fade. Continuous mode fades from the placement before; static
// and tile modes show what they place at once, and tile mode places across
// its tile's borders.
//
// A movable value; free it with `placement_state_destroy`.
@(private)
Placement_State :: struct {
	// What the placement places from; nil for the empty placement.
	inputs:                Maybe(Placement_Inputs), // Owned.
	collision_index:       Collision_Index, // Owned.
	transition:            mln_style.Property_Transition,
	host_transition:       mln_style.Host_Transition_Settings,
	// When what shows last began to fade; nil for long ago.
	fade_start_time:       Maybe(time.Tick),
	// The time of the update that placed; nil for long ago.
	commit_time:           Maybe(time.Tick),
	placement_zoom:        f32,
	prev_zoom_out_fade:    f32,
	// The placement this one replaces, which its commit reads and destroys; nil
	// for none.
	prev_placement:        ^Placement_State, // Owned.
	// The collision index of the placement this one replaced, which its
	// commit no longer reads; the next placement reuses its grids.
	spare_collision_index: Maybe(Collision_Index), // Owned.
	// Everything that shows was at the end of its fade when the placement
	// was made.
	settled:               bool,
	// What a tile-mode placement placed, while it collects it. The records'
	// strings come from the array's allocator.
	records:               Maybe([dynamic]Placed_Symbol_Data), // Owned.
	// The shapes the placement tested, while it records them; nil otherwise:
	// the placement alone holds them while it places.
	tested:                ^Shared_Tested_Shapes, // Strong.
	allocator:             runtime.Allocator,
}

// Frees the records, whose strings come from the array's allocator, then the
// array.
@(private = "file")
records_destroy :: proc(records: ^[dynamic]Placed_Symbol_Data) {
	support.destroy_all(records[:], placed_symbol_data_destroy, records.allocator)
	delete(records^)
	records^ = {}
}

// Also frees the placement it replaces.
@(private)
placement_state_destroy :: proc(self: ^Placement_State) {
	if inputs, ok := &self.inputs.?; ok {
		placement_inputs_destroy(inputs)
	}
	collision_index_destroy(&self.collision_index)
	if self.prev_placement != nil {
		placement_state_destroy(self.prev_placement)
		free(self.prev_placement, self.allocator)
	}
	if spare, ok := &self.spare_collision_index.?; ok {
		collision_index_destroy(spare)
	}
	if records, ok := &self.records.?; ok {
		records_destroy(records)
	}
	support.arc_release(self.tested)
	self^ = {}
}

// The initial placement of a `Placement_Controller`. Returns memory from
// `allocator`; free it with `placement_state_destroy`.
@(private, require_results)
placement_state_default :: proc(allocator := context.allocator) -> Placement_State {
	view := view_default(allocator)
	defer view_destroy(&view)
	return placement_state_make(nil, collision_index_make(&view, .Static, allocator), nil, allocator)
}

// Takes ownership of its arguments. Returns memory from `allocator`; free it
// with `placement_state_destroy`.
@(private = "file", require_results)
placement_state_make :: proc(
	inputs: Maybe(Placement_Inputs),
	collision_index: Collision_Index,
	prev_placement: Maybe(Placement_State),
	allocator := context.allocator,
) -> Placement_State {
	inputs := inputs
	placement := Placement_State {
		collision_index = collision_index,
		host_transition = mln_style.HOST_TRANSITION_SETTINGS_DEFAULT,
		allocator       = allocator,
	}
	if own, ok := &inputs.?; ok {
		placement.transition = own.transition
		placement.host_transition = own.host_transition
		placement.placement_zoom = f32(view_zoom(&own.view))
	}
	if prev, ok := prev_placement.?; ok {
		placement.prev_placement = new_clone(prev, allocator)
	}
	placement.inputs = inputs
	return placement
}

// Begins a placement from `inputs`, at `time_point`, the frame's time. In
// continuous mode, `prev_placement` must be provided.
//
// Takes ownership of `inputs` and, whatever the mode, of `prev_placement`.
// Returns memory from `allocator`; free it with `placement_state_destroy`.
@(private, require_results)
placement_state_begin :: proc(
	inputs: Placement_Inputs,
	time_point: Maybe(time.Tick),
	prev_placement: Maybe(Placement_State),
	allocator := context.allocator,
) -> Placement_State {
	inputs, prev_placement := inputs, prev_placement
	switch inputs.mode {
	case .Continuous:
		assert(prev_placement != nil)
	case .Static, .Tile:
		if prev, ok := &prev_placement.?; ok {
			placement_state_destroy(prev)
		}
		prev_placement = nil
	}
	spare_index: Maybe(Collision_Index)
	if prev, ok := &prev_placement.?; ok {
		spare_index = prev.spare_collision_index
		prev.spare_collision_index = nil
	}
	collision_index := collision_index_reusing(&inputs.view, inputs.mode, spare_index, allocator)
	placement := placement_state_make(inputs, collision_index, prev_placement, allocator)
	placement.commit_time = time_point
	return placement
}

// The placement's index, and the ground its marks stand on, where
// terrain draws (nil elsewhere). Borrowed: valid while `self` lives and stays
// where it is.
@(private, require_results)
placement_state_index_and_ground :: proc(
	self: ^Placement_State,
) -> (
	index: ^Collision_Index,
	ground: ^Terrain_Elevation,
) {
	if inputs, ok := &self.inputs.?; ok {
		ground = inputs.ground
	}
	return &self.collision_index, ground
}

// The placement's index, its inputs, its records and the shapes it
// tested, while it places.
@(private, require_results)
placement_state_placing :: proc(self: ^Placement_State) -> Placing {
	placing := Placing {
		index = &self.collision_index,
	}
	placing.inputs, _ = &self.inputs.?
	placing.records, _ = &self.records.?
	if self.tested != nil && support.arc_is_unique(self.tested) {
		placing.tested = &self.tested.tested_shapes
	}
	return placing
}

// How far the fade of the placement this one replaces had come at this
// one's commit: 1 for a still image's.
@(private)
placement_state_commit_fade :: proc(self: ^Placement_State) -> f32 {
	if placement_state_mode(self) != .Continuous {
		return 1.0
	}
	prev := self.prev_placement
	assert(prev != nil, "a continuous placement replaces one")
	if prev == nil {
		return 1.0
	}
	self.prev_zoom_out_fade = placement_state_zoom_out_fade(prev, self.placement_zoom)
	return placement_state_fade(prev, self.commit_time)
}

// Ends the commit of a placement that changed what shows as `placed`
// says: a continuous map's fade starts again where it changed.
@(private)
placement_state_end_commit :: proc(self: ^Placement_State, placed: Placed) {
	if placement_state_mode(self) != .Continuous {
		self.fade_start_time = self.commit_time
		return
	}
	prev := self.prev_placement
	self.prev_placement = nil
	if prev == nil {
		return
	}
	self.fade_start_time = self.commit_time if placed.changed else prev.fade_start_time
	self.settled = placed.settled
	if spare, ok := &self.spare_collision_index.?; ok {
		collision_index_destroy(spare)
	}
	self.spare_collision_index = prev.collision_index
	prev.collision_index = {}
	placement_state_destroy(prev)
	free(prev, self.allocator)
}

@(private = "file", require_results)
placement_state_mode :: proc(self: ^Placement_State) -> Map_Mode {
	if inputs, ok := &self.inputs.?; ok {
		return inputs.mode
	}
	return .Continuous
}

// How far what shows has faded at `now`, from 0 to 1 and past it once
// it is done: always 1 where nothing fades.
@(private, require_results)
placement_state_fade :: proc(self: ^Placement_State, now: Maybe(time.Tick)) -> f32 {
	duration := placement_state_fade_duration(self)
	if placement_state_transitions_enabled(self) && duration > 0 {
		return div_duration_f32(elapsed(now, self.commit_time), duration) + self.prev_zoom_out_fade
	}
	return 1.0
}

@(private = "file", require_results)
placement_state_fade_duration :: proc(self: ^Placement_State) -> time.Duration {
	if inputs, ok := &self.inputs.?; ok {
		if !inputs.fades {
			return 0
		}
		if duration, set := inputs.fade_duration.?; set {
			return duration
		}
	}
	return self.transition.duration.? or_else mln_style.DEFAULT_TRANSITION_DURATION
}

// How much quicker what shows fades, and placements run, while the map
// zooms out from the placement's zoom to `zoom`, where labels come to
// overlap quickly.
@(private = "file", require_results)
placement_state_zoom_out_fade :: proc(self: ^Placement_State, zoom: f32) -> f32 {
	return support.max_num((self.placement_zoom - zoom) / 1.5, 0.0)
}

// How long after this placement the next may run, at `zoom`, for the
// map's fade duration then.
@(private = "file", require_results)
placement_state_update_period :: proc(
	self: ^Placement_State,
	zoom: f32,
	map_fade_duration: Maybe(time.Duration),
) -> time.Duration {
	// The map's fade duration is the period. Without one, even with a
	// transition shorter than the default, placement waits for the
	// default before it runs again. Zooming out by 1.5 levels or more
	// brings the wait down to zero.
	style_duration := self.transition.duration.? or_else mln_style.DEFAULT_TRANSITION_DURATION
	fade_duration := map_fade_duration.? or_else max(style_duration, mln_style.DEFAULT_TRANSITION_DURATION)
	factor := support.max_num(f64(1.0 - placement_state_zoom_out_fade(self, zoom)), 0.0)
	// The factor is from 0 to 1, so the product is a duration.
	period, _ := support.duration_try_from_secs_f64(factor * time.duration_seconds(fade_duration))
	return period
}

// Whether what shows fades between placements: only in continuous
// mode, where the style enables placement transitions.
@(private = "file", require_results)
placement_state_transitions_enabled :: proc(self: ^Placement_State) -> bool {
	return placement_state_mode(self) == .Continuous && self.host_transition.placement_transitions
}

// Whether what shows still fades at `now`.
@(private = "file", require_results)
placement_state_has_transitions :: proc(self: ^Placement_State, now: Maybe(time.Tick)) -> bool {
	return(
		placement_state_transitions_enabled(self) &&
		elapsed(now, self.fade_start_time) < placement_state_fade_duration(self) \
	)
}

// Collects the records of what a tile-mode placement places, or not.
@(private)
placement_state_collect_records :: proc(self: ^Placement_State, enable: bool) {
	if records, ok := &self.records.?; ok {
		records_destroy(records)
	}
	self.records = nil
	if enable && placement_state_mode(self) == .Tile {
		self.records = make([dynamic]Placed_Symbol_Data, self.allocator)
	}
}

// What a tile-mode placement placed, while it collected it. Borrowed: valid
// until the placement changes.
@(private, require_results)
placement_state_records :: proc(self: ^Placement_State) -> []Placed_Symbol_Data {
	if records, ok := &self.records.?; ok {
		return records[:]
	}
	return nil
}

// Records the shapes the placement tests, or not.
@(private)
placement_state_record_tested :: proc(self: ^Placement_State, enable: bool) {
	support.arc_release(self.tested)
	self.tested = shared_tested_shapes_default(self.allocator) if enable else nil
}

// What a placement changes while it places (`placement_state_placing`).
// Stack-built; its pointers are borrowed: valid until the placement moves or
// changes. Nil for none.
@(private)
Placing :: struct {
	index:   ^Collision_Index,
	inputs:  ^Placement_Inputs,
	records: ^[dynamic]Placed_Symbol_Data,
	tested:  ^[dynamic]Tested_Shape,
}

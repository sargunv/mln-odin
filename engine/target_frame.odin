package mln_engine

// Frame demands and the results that they finish with.

// When a demand draws a frame.
Demand_Mode :: enum {
	// Draws a frame when the map changed since the last one, and otherwise
	// finishes with `Frame_Disposition.No_Update`.
	If_Changed,
	// Draws a frame even when nothing changed.
	Force,
	// Draws a frame when the map changed since the last one, and otherwise
	// waits for the map's next update.
	Wait_For_Update,
}

// A demand for one frame.
Frame_Demand :: struct {
	mode:  Demand_Mode,
	// A value of the host's choice that the demand's result carries.
	token: u64,
}

// Who demanded the frame that a `Frame_Result` finishes.
Demand_Origin :: union #no_nil {
	// The host's demand, with its `Frame_Demand.token`.
	u64,
	Demand_Origin_Paced,
	Demand_Origin_Still_Image,
}

// A frame pacer's display-synchronized demand.
Demand_Origin_Paced :: struct {}

// The demand for a still-image request.
Demand_Origin_Still_Image :: struct {}

// How a frame demand finished.
// derive(Debug)
Frame_Disposition :: enum {
	Rendered,
	// The map had nothing new to draw, or a barrier ended the demand.
	No_Update,
	// The session couldn't take the frame, as after a detach or an abandon.
	Target_Not_Ready,
	// A later demand with the same mode replaced this one.
	Superseded,
	// The session failed. Its snapshot says why.
	Failed,
}

// How one frame demand finished.
//
// Compare two with `frame_result_equal`; free one with `frame_result_destroy`.
// Crosses threads.
Frame_Result :: struct {
	disposition:           Frame_Disposition,
	// The demand that the result finishes.
	origin:                Demand_Origin,
	// The map update that a rendered frame shows, or the latest one for a
	// demand that rendered nothing.
	map_update_generation: u64,
	// The session's generation when it rendered the frame: it grows when the
	// session resizes. Zero for a demand that rendered nothing.
	generation:            u64,
	// Counts the session's rendered frames, this one included. Zero for a
	// demand that rendered nothing.
	frame_generation:      u64,
	// Whether the map changes after this frame without new commands: a
	// transition runs, or the symbols wait for a placement, which an update
	// of the map's own draws.
	needs_repaint:         bool,
	// The camera and extent that a rendered frame shows.
	view:                  Maybe(Map_View), // Owned.
	// Whether everything that a rendered frame shows had loaded.
	mode:                  Render_Mode,
	// Where a rendered frame drew the map, and the depth that it wrote.
	transform:             Maybe(Frame_Transform),
}

// Copies the view. Returns memory from `allocator`; free it with
// `frame_result_destroy`.
@(require_results)
frame_result_clone :: proc(self: ^Frame_Result, allocator := context.allocator) -> Frame_Result {
	result := self^
	if view, ok := &self.view.?; ok {
		result.view = map_view_clone(view, allocator)
	}
	return result
}

frame_result_destroy :: proc(self: ^Frame_Result) {
	if view, ok := &self.view.?; ok {
		map_view_destroy(view)
	}
	self^ = {}
}

@(require_results)
frame_result_equal :: proc(a, b: ^Frame_Result) -> bool {
	a_view, a_has_view := &a.view.?
	b_view, b_has_view := &b.view.?
	return(
		a.disposition == b.disposition &&
		a.origin == b.origin &&
		a.map_update_generation == b.map_update_generation &&
		a.generation == b.generation &&
		a.frame_generation == b.frame_generation &&
		a.needs_repaint == b.needs_repaint &&
		a_has_view == b_has_view &&
		(!a_has_view || map_view_equal(a_view, b_view)) &&
		a.mode == b.mode &&
		maybe_transform_equal(a.transform, b.transform) \
	)
}

// `==` on the struct would compare its matrix as memory, where 0 isn't -0, so
// the matrix is compared by itself.
@(private = "file", require_results)
maybe_transform_equal :: proc(a, b: Maybe(Frame_Transform)) -> bool {
	x, has_x := a.?
	y, has_y := b.?
	if !has_x || !has_y {
		return has_x == has_y
	}
	return(
		x.matrix_ == y.matrix_ &&
		x.clip_depth_range == y.clip_depth_range &&
		x.near_distance == y.near_distance &&
		x.far_distance == y.far_distance &&
		x.far_depth == y.far_depth &&
		x.globe == y.globe \
	)
}

// The result of a demand that rendered nothing. It owns nothing.
@(require_results)
frame_result_unrendered :: proc(
	origin: Demand_Origin,
	disposition: Frame_Disposition,
	map_update_generation: u64,
) -> Frame_Result {
	return {disposition = disposition, origin = origin, map_update_generation = map_update_generation, mode = .Partial}
}

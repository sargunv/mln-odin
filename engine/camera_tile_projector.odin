package mln_engine


// Projects the points of one tile through the current projection, the way
// the vertex shaders do it.
//
// Stack-built; never stored.
Tile_Projector :: struct {
	view:    ^View, // Borrowed: valid until the view is destroyed.
	tile_id: Unwrapped_Tile_ID,
	data:    Projection_Data,
}

@(require_results)
tile_projector_make :: proc(view: ^View, tile_id: Unwrapped_Tile_ID) -> Tile_Projector {
	return Tile_Projector{view = view, tile_id = tile_id, data = view_projection_data(view, tile_id)}
}

// Where `point` of the tile, `elevation` meters up, falls on the
// screen, for queries and label placement.
@(require_results)
tile_projector_project :: proc(self: ^Tile_Projector, point: ^[2]f64, elevation: f64) -> Projected_Tile_Point {
	return projection_project_tile_point(view_projection(self.view), &self.data, self.tile_id, point, elevation)
}

// Where the renderer draws the point, for the rendered feature capture.
@(require_results)
tile_projector_project_as_drawn :: proc(
	self: ^Tile_Projector,
	point: ^[2]f64,
	elevation: f64,
) -> Projected_Tile_Point {
	return projection_drawn_tile_point(view_projection(self.view), &self.data, self.tile_id, point, elevation)
}

when ODIN_TEST {
	@(private, require_results)
	tile_projector_map_aligned_scale :: proc(self: ^Tile_Projector) -> f64 {
		return projection_map_aligned_scale(view_projection(self.view), self.view)
	}
}

// The tile units that a pixel of what is aligned with the map spans at
// `tile_anchor`, a point of the tile, over the tile's
// `pixels_to_tile_units`: on the globe, which draws it at the center's
// scale everywhere (`projection_map_aligned_scale`), that scale over
// the cosine of the point's latitude; 1 on Mercator; blended through
// the projection transition.
@(require_results)
tile_projector_map_aligned_scale_at :: proc(self: ^Tile_Projector, tile_anchor: ^[2]f64) -> f64 {
	return projection_map_aligned_scale_at(view_projection(self.view), self.view, tile_anchor, self.tile_id)
}

// Line width and offset in tile units per pixel at `point`, relative to the
// tile's Mercator scale.
@(require_results)
tile_projector_line_scale_at :: proc(self: ^Tile_Projector, point: ^[2]f64) -> f64 {
	return projection_line_scale_at(view_projection(self.view), self.view, point, self.tile_id)
}

// Whether a point at `signed_distance_from_camera` lies past Mercator's
// far clip plane when the horizon is visible.
@(require_results)
tile_projector_is_past_mercator_horizon :: proc(self: ^Tile_Projector, signed_distance_from_camera: f64) -> bool {
	return(
		!view_is_globe(self.view) &&
		view_shows_horizon(self.view) &&
		signed_distance_from_camera > view_far_z(self.view) \
	)
}

// Whether `projected` is behind the camera or past the horizon: behind
// the planet on the globe, or past the view's `far_z` on Mercator when the
// horizon is visible.
@(require_results)
tile_projector_is_behind_camera_or_horizon :: proc(self: ^Tile_Projector, projected: ^Projected_Tile_Point) -> bool {
	return(
		projected.occluded ||
		projected.signed_distance_from_camera <= 0.0 ||
		tile_projector_is_past_mercator_horizon(self, projected.signed_distance_from_camera) \
	)
}

package mln_engine

import "core:math/linalg"
import mln_style "mln:style"
import glam "mln:third_party/glam"

// The default is `PROJECTION_DATA_DEFAULT`, not the zero value.
Projection_Data :: struct {
	main_matrix:           matrix[4, 4]f64,
	tile_mercator_coords:  [4]f64,
	clipping_plane:        [4]f64,
	projection_transition: f64,
	fallback_matrix:       matrix[4, 4]f64,
	// Clip-space Z shift for this drawable's layer, the same one the
	// Mercator matrix carries.
	depth_offset:          f64,
	// The layer's translation in tile units, added on the sphere; the
	// fallback matrix already carries it.
	translate:             [2]f64,
	// The camera on the unit sphere's scale, for the line of sight to points
	// above the surface.
	camera_position:       [3]f64,
	// Tile units from the sphere anchor to the tile center.
	anchor_shift:          [2]f64,
	// On the globe, the origin on the unit sphere for the tile's geometry.
	// Zero on Mercator.
	sphere_anchor:         [3]f64,
	// The sine and cosine of the anchor's longitude, then of its latitude,
	// in the angles of
	// `vertical_perspective_projection_tile_coordinates_to_sphere`.
	sphere_anchor_angles:  [4]f64,
}

// The identity in both matrices, and zero elsewhere.
PROJECTION_DATA_DEFAULT :: Projection_Data {
	main_matrix     = linalg.MATRIX4F64_IDENTITY,
	fallback_matrix = linalg.MATRIX4F64_IDENTITY,
}

// A tile point in clip space, as the vertex shaders would place it.
Projected_Tile_Point :: struct {
	point:                       [2]f64,
	signed_distance_from_camera: f64,
	// Behind the planet's horizon; never true on Mercator.
	occluded:                    bool,
}

// The tile-to-world matrix of a tile, the same on every projection.
@(private, require_results)
mercator_tile_matrix :: proc(tile_id: Unwrapped_Tile_ID, scale: f64) -> matrix[4, 4]f64 {
	tile_scale := u64(1) << tile_id.canonical.z
	s := world_size(scale) / f64(tile_scale)
	x := f64(i64(tile_id.canonical.x) + i64(tile_id.wrap) * i64(tile_scale)) * s
	y := f64(i64(tile_id.canonical.y)) * s
	unit := s / f64(mln_style.EXTENT)
	return glam.d_mat4_mul_mat4(glam.d_mat4_from_translation({x, y, 0.0}), glam.d_mat4_from_scale({unit, unit, 1.0}))
}

// The Mercator extent of a tile, the same on every projection.
@(private, require_results)
mercator_tile_coords :: proc(tile_id: Unwrapped_Tile_ID) -> [4]f64 {
	tile_scale := f64(u64(1) << tile_id.canonical.z)
	return {
		f64(tile_id.canonical.x) / tile_scale,
		f64(tile_id.canonical.y) / tile_scale,
		1.0 / tile_scale / f64(mln_style.EXTENT),
		1.0 / tile_scale / f64(mln_style.EXTENT),
	}
}

// How a `View` places tiles on the screen. Both variants
// project locations onto the same Mercator plane, so the tile-to-world matrix
// is `mercator_tile_matrix` on either.
Projection :: enum {
	Mercator,
	// The globe, also while it hands over to or from Mercator.
	Vertical_Perspective,
}

// The per-tile projection contract, given the Mercator tile-to-clip
// matrix the renderer already computed.
@(require_results)
projection_projection_data :: proc(
	self: Projection,
	view: ^View,
	tile_id: Unwrapped_Tile_ID,
	mercator_matrix: ^matrix[4, 4]f64,
) -> Projection_Data {
	switch self {
	case .Mercator:
		return {
			main_matrix = mercator_matrix^,
			tile_mercator_coords = mercator_tile_coords(tile_id),
			fallback_matrix = mercator_matrix^,
		}
	case .Vertical_Perspective:
		return vertical_perspective_projection_projection_data(view, tile_id, mercator_matrix)
	}
	return {}
}

// The clip-space position of a tile point, `elevation` meters above the
// surface, computed the way the vertex shaders do it.
@(private, require_results)
projection_project_tile_point :: proc(
	self: Projection,
	data: ^Projection_Data,
	tile_id: Unwrapped_Tile_ID,
	point: ^[2]f64,
	elevation: f64,
) -> Projected_Tile_Point {
	switch self {
	case .Mercator:
		pos := glam.d_mat4_mul_vec4(data.main_matrix, {point.x, point.y, elevation, 1.0})
		return {point = pos.xy / pos.w, signed_distance_from_camera = pos.w}
	case .Vertical_Perspective:
		return vertical_perspective_projection_project_tile_point(data, tile_id, point, elevation)
	}
	return {}
}

// Where the vertex shaders draw a tile point: `projection_project_tile_point`,
// except while one projection hands over to another.
@(private, require_results)
projection_drawn_tile_point :: proc(
	self: Projection,
	data: ^Projection_Data,
	tile_id: Unwrapped_Tile_ID,
	point: ^[2]f64,
	elevation: f64,
) -> Projected_Tile_Point {
	switch self {
	case .Mercator:
		return projection_project_tile_point(self, data, tile_id, point, elevation)
	case .Vertical_Perspective:
		return vertical_perspective_projection_drawn_tile_point(data, tile_id, point, elevation)
	}
	return {}
}

// `tile_projector_line_scale_at` for `point` of `tile`.
@(private, require_results)
projection_line_scale_at :: proc(self: Projection, view: ^View, point: ^[2]f64, tile: Unwrapped_Tile_ID) -> f64 {
	switch self {
	case .Mercator:
		return 1.0
	case .Vertical_Perspective:
		return vertical_perspective_projection_line_scale_at(view, point, tile)
	}
	return 0.0
}

// How much smaller the globe draws what is sized in pixels and aligned
// with the map than Mercator draws it at the equator: the cosine of the
// center's latitude, so that it keeps the size it has on Mercator at the
// center, which the globe keeps everywhere; 1 on Mercator. Through the
// projection transition it stays the globe's: the shaders blend the
// globe's geometry, sized at this scale, with Mercator's, so the blend
// keeps the size both have at the center.
@(require_results)
projection_map_aligned_scale :: proc(self: Projection, view: ^View) -> f64 {
	switch self {
	case .Mercator:
		return 1.0
	case .Vertical_Perspective:
		return vertical_perspective_projection_map_aligned_scale(view)
	}
	return 0.0
}

// Ratio of a screen pixel at the map center to one at the same zoom on
// Mercator, blended with Mercator's 1 through the projection transition.
@(require_results)
projection_pixel_scale :: proc(self: Projection, view: ^View) -> f64 {
	switch self {
	case .Mercator:
		return 1.0
	case .Vertical_Perspective:
		return vertical_perspective_projection_pixel_scale(view)
	}
	return 0.0
}

// The tile units that a pixel of what is aligned with the map spans at
// `point` of `tile_id`, over the tile's `pixels_to_tile_units`: on the
// globe, `projection_map_aligned_scale` over the cosine
// of the point's latitude, as Mercator's tile units shrink toward the
// poles; 1 on Mercator; blended with Mercator's 1 through the
// projection transition.
@(private, require_results)
projection_map_aligned_scale_at :: proc(
	self: Projection,
	view: ^View,
	point: ^[2]f64,
	tile_id: Unwrapped_Tile_ID,
) -> f64 {
	switch self {
	case .Mercator:
		return 1.0
	case .Vertical_Perspective:
		return vertical_perspective_projection_map_aligned_scale_at(view, point, tile_id)
	}
	return 0.0
}

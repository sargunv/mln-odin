package mln_ffi_c

import "core:mem"
import "core:slice"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_style "mln:style"
import "mln:support"

// `view.h`: conversions between geographic coordinates and screen points, and
// location properties, in a map's current view or in one view of it.

// Resolves a converter for `view`, or for `map_`'s current published view when
// `view` is null. Free it with `mln_engine.view_converter_destroy`.
//
// `view` is null or points to a readable, size-versioned `mln_map_view`.
@(private = "file")
converter_for :: proc(map_: mln_map, view: ^mln_map_view) -> (converter: mln_engine.View_Converter, err: Error) {
	raw_view: mln_map_view
	if view != nil {
		raw_view = read_sized(view) or_return
	}
	object := map_resolve(map_) or_return
	defer support.arc_release(object)
	checked: mln_engine.Map_View
	defer mln_engine.map_view_destroy(&checked)
	view_: ^mln_engine.Map_View // nil: the map's.
	if view != nil {
		checked = map_view(&raw_view, mln_runtime.map_registry(&object.map_).style) or_return
		view_ = &checked
	}
	resolved, resolve_err := mln_runtime.map_view_converter(&object.map_, view_)
	error_from_error(resolve_err) or_return
	return resolved, nil
}

@(private = "file")
north_orientation :: proc(value: mln_north_orientation) -> (orientation: mln_engine.North_Orientation, err: Error) {
	#partial switch value {
	case .UP:
		return .Upwards, nil
	case .RIGHT:
		return .Rightwards, nil
	case .DOWN:
		return .Downwards, nil
	case .LEFT:
		return .Leftwards, nil
	}
	return {}, error_invalid_argumentf("north_orientation %d is invalid", u32(value))
}

@(private)
camera_projection :: proc(projection: mln_camera_projection) -> (value: mln_engine.Camera_Projection, err: Error) {
	#partial switch projection.kind {
	case .PERSPECTIVE:
		return mln_engine.Camera_Projection_Perspective{}, nil
	case .OBLIQUE:
		// `kind` selects the `oblique` variant.
		offset := projection.data.oblique.height_offset
		if !support.is_finite(offset.x) || !support.is_finite(offset.y) {
			return {}, error_invalid_argument("camera projection height_offset must be finite")
		}
		return mln_engine.camera_projection_oblique(offset.x, offset.y), nil
	}
	return {}, error_invalid_argumentf("camera_projection kind %d is invalid", u32(projection.kind))
}

@(private, require_results)
from_camera_projection :: proc(projection: mln_engine.Camera_Projection) -> mln_camera_projection {
	switch projection in projection {
	case mln_engine.Camera_Projection_Perspective:
		return {kind = .PERSPECTIVE}
	case mln_engine.Camera_Projection_Oblique:
		return {
			kind = .OBLIQUE,
			data = {oblique = {height_offset = {x = projection.height_offset.x, y = projection.height_offset.y}}},
		}
	}
	return {}
}

// Returns memory from `allocator`; free it with
// `mln_style.projection_name_destroy`.
@(private)
read_projection_name :: proc(
	name: ^[MLN_PROJECTION_NAME_CAPACITY]u8,
	field: string,
	allocator := context.allocator,
) -> (
	value: mln_style.Projection_Name,
	err: Error,
) {
	len_, terminated := slice.linear_search(name[:], 0)
	if !terminated {
		return {}, error_invalid_argumentf("%s must be NUL-terminated", field)
	}
	raw := name[:len_]
	if _, valid := support.utf8_validate(raw); !valid {
		return {}, error_invalid_argumentf("%s must be valid UTF-8", field)
	}
	if len_ == 0 {
		return mln_style.PROJECTION_NAME_MERCATOR, nil
	}
	return mln_style.projection_name_from_string(string(raw), allocator), nil
}

@(private = "file", require_results)
write_projection_name :: proc(name: string) -> [MLN_PROJECTION_NAME_CAPACITY]u8 {
	out: [MLN_PROJECTION_NAME_CAPACITY]u8
	copy(out[:MLN_PROJECTION_NAME_CAPACITY - 1], name)
	return out
}

// A caller's projection definition resolved against `registry_` at `zoom`.
// Empty names mean Mercator, so a zeroed definition is Mercator.
//
// Returns memory from `allocator`; free it with
// `mln_engine.view_projection_destroy`.
@(private = "file")
view_projection :: proc(
	definition: ^mln_projection_definition,
	zoom: f64,
	registry_: ^mln_style.Style_Registry,
	allocator := context.allocator,
) -> (
	value: mln_engine.View_Projection,
	err: Error,
) {
	from := read_projection_name(&definition.from, "view.projection.from", context.temp_allocator) or_return
	to, to_err := read_projection_name(&definition.to, "view.projection.to", context.temp_allocator)
	if to_err != nil {
		mln_style.projection_name_destroy(&from)
		return {}, to_err
	}
	def := mln_style.projection_definition_between(from, to, definition.transition)
	defer mln_style.projection_definition_destroy(&def)
	projection, projection_err := mln_engine.view_projection_from_definition(&def, zoom, registry_, allocator)
	error_from_error(projection_err) or_return
	return projection, nil
}

// The view that a caller's `mln_map_view` describes, resolving its
// projection against `registry_`. `mln_engine.map_view_to_state` checks the
// ranges that only a whole view decides.
//
// Returns memory from `allocator`; free it with `mln_engine.map_view_destroy`.
@(private = "file")
map_view :: proc(
	view: ^mln_map_view,
	registry_: ^mln_style.Style_Registry,
	allocator := context.allocator,
) -> (
	value: mln_engine.Map_View,
	err: Error,
) {
	camera := &view.camera
	viewport := &view.viewport
	checked: mln_engine.Map_View
	defer mln_engine.map_view_destroy(&checked)
	checked.projection = view_projection(&view.projection, camera.zoom, registry_, allocator) or_return
	checked.camera = mln_engine.Camera {
		center          = lat_lng(camera.center) or_return,
		center_altitude = camera.center_altitude,
		focus           = focus(camera.focus, "view camera") or_return,
		zoom            = camera.zoom,
		bearing         = camera.bearing,
		pitch           = camera.pitch,
		roll            = camera.roll,
		fov             = camera.field_of_view,
	}
	checked.extent = mln_engine.Logical_Extent {
		size = {width = view.extent.width, height = view.extent.height},
		scale_factor = view.extent.scale_factor,
	}
	checked.viewport = mln_engine.Viewport {
		padding                  = edge_insets(viewport.padding, "view padding") or_return,
		north_orientation        = north_orientation(viewport.north_orientation) or_return,
		frustum_offset           = edge_insets(viewport.frustum_offset, "view frustum offset") or_return,
		center_clamped_to_ground = viewport.center_clamped_to_ground,
		camera_projection        = camera_projection(viewport.camera_projection) or_return,
	}
	value = checked
	checked = {}
	return value, nil
}

// The `mln_map_view` of a map's view.
@(private, require_results)
from_map_view :: proc(view: ^mln_engine.Map_View) -> mln_map_view {
	viewport := &view.viewport
	definition := mln_engine.view_projection_definition(&view.projection, context.temp_allocator)
	defer mln_style.projection_definition_destroy(&definition)
	orientation: mln_north_orientation
	switch viewport.north_orientation {
	case .Upwards:
		orientation = .UP
	case .Rightwards:
		orientation = .RIGHT
	case .Downwards:
		orientation = .DOWN
	case .Leftwards:
		orientation = .LEFT
	}
	return {
		size = size_of(mln_map_view),
		camera = from_camera(view.camera),
		extent = {
			width = view.extent.size.width,
			height = view.extent.size.height,
			scale_factor = view.extent.scale_factor,
		},
		viewport = {
			padding = from_edge_insets(viewport.padding),
			north_orientation = orientation,
			frustum_offset = from_edge_insets(viewport.frustum_offset),
			center_clamped_to_ground = viewport.center_clamped_to_ground,
			camera_projection = from_camera_projection(viewport.camera_projection),
		},
		projection = {
			from = write_projection_name(mln_style.projection_name_as_str(&definition.from)),
			to = write_projection_name(mln_style.projection_name_as_str(&definition.to)),
			transition = definition.transition,
		},
	}
}

// Writes `values` into `out` when non-empty.
//
// When `values` is non-empty, `out` points to room for `len(values)` items.
@(private = "file")
write_all :: proc(values: []$T, out: ^T) {
	if len(values) != 0 {
		mem.copy_non_overlapping(out, raw_data(values), slice.size(values))
	}
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_pixels_for_lat_lngs :: proc(
	map_: mln_map,
	view: ^mln_map_view,
	coordinates: ^mln_lat_lng,
	coordinate_count: uint,
	out_points: ^mln_projected_point,
) -> Error {
	if coordinate_count != 0 && out_points == nil {
		return error_invalid_argument("out_points must not be null when coordinate_count is nonzero")
	}
	coordinates := lat_lngs(coordinates, coordinate_count, context.temp_allocator) or_return
	converter := converter_for(map_, view) or_return
	defer mln_engine.view_converter_destroy(&converter)
	points := make([dynamic]mln_projected_point, 0, len(coordinates), context.temp_allocator)
	for &coordinate in coordinates {
		projected := mln_engine.view_converter_pixel_for_lat_lng(&converter, &coordinate)
		append(
			&points,
			mln_projected_point {
				point = from_screen_point(projected.point),
				camera_distance = projected.camera_distance,
				occluded = projected.occluded,
			},
		)
	}
	// `out_points` has room for as many points as there are coordinates.
	write_all(points[:], out_points)
	return nil
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_lat_lngs_for_pixels :: proc(
	map_: mln_map,
	view: ^mln_map_view,
	points: ^mln_screen_point,
	point_count: uint,
	wrapped: bool,
	out_coordinates: ^mln_lat_lng,
) -> Error {
	if point_count != 0 && out_coordinates == nil {
		return error_invalid_argument("out_coordinates must not be null when point_count is nonzero")
	}
	wrap_mode: mln_style.Wrap_Mode = .Wrapped if wrapped else .Unwrapped
	points := screen_points(points, point_count, context.temp_allocator) or_return
	converter := converter_for(map_, view) or_return
	defer mln_engine.view_converter_destroy(&converter)
	coordinates := make([dynamic]mln_lat_lng, 0, len(points), context.temp_allocator)
	for &point in points {
		coordinate, coordinate_err := mln_engine.view_converter_lat_lng_for_pixel(&converter, &point, wrap_mode)
		error_from_error(coordinate_err) or_return
		append(&coordinates, from_lat_lng(coordinate))
	}
	// `out_coordinates` has room for as many coordinates as there are points.
	write_all(coordinates[:], out_coordinates)
	return nil
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_world_points_for_lat_lngs :: proc(
	map_: mln_map,
	view: ^mln_map_view,
	coordinates: ^mln_lat_lng,
	coordinate_count: uint,
	out_points: ^mln_world_point,
) -> Error {
	if coordinate_count != 0 && out_points == nil {
		return error_invalid_argument("out_points must not be null when coordinate_count is nonzero")
	}
	coordinates := lat_lngs(coordinates, coordinate_count, context.temp_allocator) or_return
	converter := converter_for(map_, view) or_return
	defer mln_engine.view_converter_destroy(&converter)
	points := make([dynamic]mln_world_point, 0, len(coordinates), context.temp_allocator)
	places := mln_engine.view_converter_world_points_for_lat_lngs(&converter, coordinates[:], context.temp_allocator)
	for place in places {
		append(&points, mln_world_point{x = place.x, y = place.y})
	}
	// `out_points` has room for as many points as there are coordinates.
	write_all(points[:], out_points)
	return nil
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_lat_lngs_for_world_points :: proc(
	map_: mln_map,
	view: ^mln_map_view,
	points: ^mln_world_point,
	point_count: uint,
	wrapped: bool,
	out_coordinates: ^mln_lat_lng,
) -> Error {
	if point_count != 0 && points == nil {
		return error_invalid_argument("points must not be null when point_count is nonzero")
	}
	if point_count != 0 && out_coordinates == nil {
		return error_invalid_argument("out_coordinates must not be null when point_count is nonzero")
	}
	wrap_mode: mln_style.Wrap_Mode = .Wrapped if wrapped else .Unwrapped
	raw: []mln_world_point
	if point_count != 0 {
		raw = slice.from_ptr(points, int(point_count))
	}
	world_points := make([dynamic][2]f64, 0, len(raw), context.temp_allocator)
	for point in raw {
		if !support.is_finite(point.x) || !support.is_finite(point.y) {
			return error_invalid_argument("world point coordinates must be finite")
		}
		append(&world_points, [2]f64{point.x, point.y})
	}
	converter := converter_for(map_, view) or_return
	defer mln_engine.view_converter_destroy(&converter)
	places, places_err := mln_engine.view_converter_lat_lngs_for_world_points(
		&converter,
		world_points[:],
		wrap_mode,
		context.temp_allocator,
	)
	error_from_error(places_err) or_return
	coordinates := make([dynamic]mln_lat_lng, 0, len(places), context.temp_allocator)
	for place in places {
		append(&coordinates, from_lat_lng(place))
	}
	// `out_coordinates` has room for as many coordinates as there are points.
	write_all(coordinates[:], out_coordinates)
	return nil
}

@(private, require_results)
from_north_direction :: proc(direction: mln_style.North_Direction) -> mln_north_direction {
	switch direction in direction {
	case mln_style.North_Direction_Unavailable:
		return {kind = .UNAVAILABLE}
	case f64:
		return {kind = .ANGLE, data = {angle_degrees = direction}}
	case mln_style.Pole:
		return {kind = .AT_POLE, data = {pole = .NORTH if direction == .North else .SOUTH}}
	}
	return {}
}

// Reads an optional `mln_lat_lng` pointer, validating it when non-null.
//
// `coordinate` is null or points to a readable `mln_lat_lng`.
@(private = "file")
optional_lat_lng :: proc(coordinate: ^mln_lat_lng) -> (value: Maybe(mln_style.Lat_Lng), err: Error) {
	if coordinate == nil {
		return nil, nil
	}
	return lat_lng(coordinate^)
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_get_location_info :: proc(
	map_: mln_map,
	view: ^mln_map_view,
	coordinate: ^mln_lat_lng,
	fields: mln_view_location_info_fields,
	out_result: ^mln_view_location_info,
) -> Error {
	require_non_null(out_result, "out_result") or_return
	if fields &~ KNOWN_VIEW_LOCATION_INFO_FIELDS != {} {
		return error_invalid_argumentf("unknown location info fields 0x%x", transmute(u32)fields)
	}
	place := optional_lat_lng(coordinate) or_return
	converter := converter_for(map_, view) or_return
	defer mln_engine.view_converter_destroy(&converter)
	coord := place.? or_else mln_engine.view_converter_camera(&converter).center
	// Its `size` isn't written.
	result := mln_view_location_info {
		is_geographic   = mln_engine.view_converter_is_geographic(&converter),
		north_direction = from_north_direction(mln_style.North_Direction_Unavailable{}),
	}
	if .OCCLUDED in fields {
		result.fields += {.OCCLUDED}
		result.occluded = mln_engine.view_converter_is_location_occluded(&converter, &coord)
	}
	if .TERRAIN_ELEVATION in fields {
		if elevation, ok := mln_engine.view_converter_elevation(&converter, &coord); ok {
			result.fields += {.TERRAIN_ELEVATION}
			result.elevation_meters = elevation
		}
	}
	if .METERS_PER_PIXEL in fields {
		result.fields += {.METERS_PER_PIXEL}
		result.meters_per_pixel = mln_engine.view_converter_meters_per_pixel_at(&converter, &coord)
	}
	if .NORTH_DIRECTION in fields {
		result.fields += {.NORTH_DIRECTION}
		result.north_direction = from_north_direction(mln_engine.view_converter_north_direction_at(&converter, &coord))
	}
	return write_sized(out_result, &result)
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_get_bearing_for_heading :: proc(
	map_: mln_map,
	view: ^mln_map_view,
	coordinate: ^mln_lat_lng,
	heading_degrees: f64,
	out_result: ^mln_view_bearing_result,
) -> Error {
	require_non_null(out_result, "out_result") or_return
	if !support.is_finite(heading_degrees) {
		return error_invalid_argument("heading_degrees must be finite")
	}
	place := optional_lat_lng(coordinate) or_return
	converter := converter_for(map_, view) or_return
	defer mln_engine.view_converter_destroy(&converter)
	coord := place.? or_else mln_engine.view_converter_camera(&converter).center
	bearing, has_bearing := mln_engine.view_converter_bearing_for_heading_at(&converter, &coord, heading_degrees)
	// Its `size` isn't written.
	result := mln_view_bearing_result {
		has_bearing = has_bearing,
		bearing     = bearing if has_bearing else 0.0,
	}
	return write_sized(out_result, &result)
}

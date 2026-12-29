package mln_builtins

import "core:slice"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// What placing one bucket's symbols reads of the bucket, its tile and its
// layer.

// A symbol layer's `*-translate` in the tile's units.
@(private, require_results)
translation :: proc(
	tile_id: mln_engine.Unwrapped_Tile_ID,
	translate: ^Symbol_Translate,
	view: ^mln_engine.View,
) -> [2]f32 {
	return mln_engine.render_tile_tile_unit_translation(tile_id, translate.offset, translate.anchor, view)
}

// What a placement decides of a bucket before it places its symbols. A plain
// value.
@(private)
Bucket_Options :: struct {
	// The bucket's symbols skip their fade in.
	just_reloaded:   bool,
	collision_group: mln_engine.Collision_Group,
	// The tile's borders, in tile mode.
	tile_borders:    Maybe(mln_engine.Collision_Boundaries),
	avoid_edges:     Maybe(mln_engine.Collision_Boundaries),
	// The view's pitch factor (`Part_Collision.pitch_factor`).
	pitch_factor:    f32,
	// Whether the placement records the shapes it tests
	// (`Part_Collision.every_circle`).
	records_shapes:  bool,
}

// What placing the symbols of one bucket reads. Stack-built; its pointers are
// borrowed: valid until the placement's hook returns. It points at none of its
// own fields, so it can move, but not while a `Part_Collision` of it lives.
//
// Free it with `placement_context_destroy`.
@(private)
Placement_Context :: struct {
	bucket:            ^Symbol_Bucket,
	state:             ^Symbol_Placement_State,
	data:              ^Bucket_Placement_Data,
	view:              ^mln_engine.View,
	// The bucket's symbols skip their fade in: placement hasn't placed it
	// since its tile showed it.
	just_reloaded:     bool,
	bearing:           f32,
	// Tile units to pixels at the tile's own zoom.
	pixel_ratio:       f32,
	// The scale of the placement's zoom over the tile's.
	scale:             f32,
	text_alignment:    Label_Alignment,
	keep_text_upright: bool,
	tile_projector:    mln_engine.Tile_Projector,
	text_plane:        Label_Plane_Projector,
	// What the bucket's symbols stand on.
	heights:           Symbol_Heights,
	// Labels collide where `*-translate` puts them, line labels' circles
	// included.
	text_translation:  [2]f32,
	icon_translation:  [2]f32,
	// The group the bucket's symbols collide with, and are in.
	collision_group:   mln_engine.Collision_Group,
	// The view's pitch factor (`Part_Collision.pitch_factor`).
	pitch_factor:      f32,
	text_size:         Zoom_Evaluated_Size,
	icon_size:         Zoom_Evaluated_Size,
	text_overlap_mode: mln_engine.Overlap,
	icon_overlap_mode: mln_engine.Overlap,
	// A symbol whose parts always overlap shows even where placement left
	// it out of the grid, as outside it. A part that always overlaps beside
	// one that doesn't waits for placement, as it may hide with it.
	always_show_text:  bool,
	always_show_icon:  bool,
	has_icon_text_fit: bool,
	// The tile's borders, in tile mode.
	tile_borders:      Maybe(mln_engine.Collision_Boundaries),
	// The tile borders the symbols stay inside, in tile mode.
	avoid_edges:       Maybe(mln_engine.Collision_Boundaries),
	// Whether the placement records the shapes it tests.
	records_shapes:    bool,
	// Which symbols pass the part of the layers' filter that reads the
	// camera.
	camera_filter:     Camera_Filter_Pass, // Owned.
}

@(private)
placement_context_destroy :: proc(self: ^Placement_Context) {
	camera_filter_pass_destroy(&self.camera_filter)
	self^ = {}
}

// The context for placing `bucket`, `data`'s bucket, seen from `view`, its
// symbols standing on `ground` where terrain draws, or nil. Borrows its
// arguments. Returns memory from `allocator`; free it with
// `placement_context_destroy`.
@(private, require_results)
placement_context_make :: proc(
	data: ^Bucket_Placement_Data,
	bucket: ^Symbol_Bucket,
	state: ^Symbol_Placement_State,
	view: ^mln_engine.View,
	ground: ^mln_engine.Terrain_Elevation,
	placement_zoom: f32,
	options: Bucket_Options,
	allocator := context.allocator,
) -> Placement_Context {
	tile := &data.tile
	overscaled_id := tile.overscaled_id
	pixels_to_tile_units := mln_engine.unwrapped_tile_id_pixels_to_tile_units(tile.id, 1.0, placement_zoom)
	// In doubles, where the tile's overscaled zoom sits far below.
	scale := f32(support.exp2(f64(placement_zoom - f32(overscaled_id.overscaled_z))))
	pixel_ratio := f32(
		mln_style.TILE_SIZE_D *
		f64(mln_engine.overscaled_tile_id_overscale_factor(overscaled_id)) /
		f64(mln_style.EXTENT),
	)

	layout := &bucket.layout.symbol_layout_properties
	text_alignment := label_alignment_text(layout)
	keep_text_upright := mln_style.evaluated_uniform(&layout.text_keep_upright)
	text_translation := translation(tile.id, &data.text_translate, view)
	icon_translation := translation(tile.id, &data.icon_translate, view)
	tile_projector := mln_engine.Tile_Projector {
		view    = view,
		tile_id = tile.id,
		data    = tile.projection,
	}
	heights := symbol_heights_make(ground, tile.id, layout)

	text_overlap_mode := text_overlap(layout)
	icon_overlap_mode := icon_overlap(layout)
	text_always := text_overlap_mode == .Always
	icon_always := icon_overlap_mode == .Always
	has_icons := symbol_bucket_has_icon_data(bucket) || symbol_bucket_has_sdf_icon_data(bucket)
	return {
		bucket = bucket,
		state = state,
		data = data,
		view = view,
		just_reloaded = options.just_reloaded,
		bearing = f32(-mln_engine.view_bearing_rad(view)),
		pixel_ratio = pixel_ratio,
		scale = scale,
		text_alignment = text_alignment,
		keep_text_upright = keep_text_upright,
		text_plane = label_plane_projector_make(
			&tile_projector,
			heights,
			text_alignment,
			pixels_to_tile_units,
			text_translation,
		),
		heights = heights,
		tile_projector = tile_projector,
		text_translation = text_translation,
		icon_translation = icon_translation,
		collision_group = options.collision_group,
		pitch_factor = options.pitch_factor,
		text_size = symbol_size_binder_evaluate_for_zoom(&bucket.text_size_binder, f64(placement_zoom)),
		icon_size = symbol_size_binder_evaluate_for_zoom(&bucket.icon_size_binder, f64(placement_zoom)),
		text_overlap_mode = text_overlap_mode,
		icon_overlap_mode = icon_overlap_mode,
		always_show_text = text_always &&
		(icon_always || !has_icons || mln_style.evaluated_uniform(&layout.icon_optional)),
		always_show_icon = icon_always &&
		(text_always || !symbol_bucket_has_text_data(bucket) || mln_style.evaluated_uniform(&layout.text_optional)),
		has_icon_text_fit = mln_style.evaluated_uniform(&layout.icon_text_fit) != .None,
		tile_borders = options.tile_borders,
		avoid_edges = options.avoid_edges,
		records_shapes = options.records_shapes,
		camera_filter = camera_filter_pass_make(bucket, data, view, allocator),
	}
}

// How the bucket's text collides. Borrows `self`, which must not move while the
// result is used.
@(private, require_results)
placement_context_text_collision :: proc(self: ^Placement_Context) -> Part_Collision {
	return placement_context_collision(self, &self.text_plane, self.text_translation, self.text_overlap_mode)
}

// How `icon` collides: its box turns and pitches as the icon draws. Borrows
// `self` as `placement_context_text_collision` does.
@(private, require_results)
placement_context_icon_collision :: proc(self: ^Placement_Context, icon: ^Icon_Part) -> Part_Collision {
	collision := placement_context_fitted_icon_collision(self)
	collision.alignment = label_alignment_icon(&self.bucket.layout.symbol_layout_properties, icon.rotation)
	return collision
}

// How an icon fitted to its text collides where it follows the text to
// a variable anchor: its box turns and pitches as the text's. Borrows `self` as
// `placement_context_text_collision` does.
@(private, require_results)
placement_context_fitted_icon_collision :: proc(self: ^Placement_Context) -> Part_Collision {
	// Icons' boxes never follow lines, which alone read the label plane.
	return placement_context_collision(self, &self.text_plane, self.icon_translation, self.icon_overlap_mode)
}

@(private = "file", require_results)
placement_context_collision :: proc(
	self: ^Placement_Context,
	label_plane: ^Label_Plane_Projector,
	translation: [2]f32,
	overlap_mode: mln_engine.Overlap,
) -> Part_Collision {
	avoid_edges, _ := &self.avoid_edges.?
	return {
		tile_projector = &self.tile_projector,
		label_plane = label_plane,
		heights = self.heights,
		translation = translation,
		pixel_ratio = self.pixel_ratio,
		scale = self.scale,
		pitch_factor = self.pitch_factor,
		overlap_mode = overlap_mode,
		alignment = self.text_alignment,
		keep_upright = self.keep_text_upright,
		avoid_edges = avoid_edges,
		collision_group = self.collision_group,
		every_circle = self.records_shapes,
	}
}

// The indices of the bucket's symbols in its sort key range, in the
// order to place them: foreground first where they sort by viewport y.
// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
placement_context_bucket_symbols :: proc(self: ^Placement_Context, allocator := context.allocator) -> []int {
	order := make([dynamic]int, allocator)
	placement_context_bucket_symbols_into(self, &order)
	return order[:]
}

// `placement_context_bucket_symbols`, into `order`, which it clears first.
@(private)
placement_context_bucket_symbols_into :: proc(self: ^Placement_Context, order: ^[dynamic]int) {
	symbols := self.bucket.symbol_instances[:]
	if mln_style.evaluated_uniform(&self.bucket.layout.symbol_layout_properties.symbol_z_order) == .Viewport_Y {
		symbols_by_viewport_y_into(symbols, self.bearing, order)
		slice.reverse(order[:])
		return
	}
	clear(order)
	sort_key_range, _ := &self.data.sort_key_range.?
	indices := symbol_bucket_symbols_in(self.bucket, sort_key_range, len(symbols))
	reserve(order, indices.end - indices.start)
	for index in indices.start ..< indices.end {
		append(order, index)
	}
}

// How far `symbol` is from the camera, along the view, over the map
// center's distance (`mln_style.Evaluation_Context.distance_from_camera`): its
// anchor, where it stands, before `*-translate`.
@(private, require_results)
placement_context_distance_from_camera :: proc(self: ^Placement_Context, symbol: ^Symbol_Instance) -> f64 {
	anchor := symbol.anchor.point
	elevation := symbol_heights_at(&self.heights, anchor, symbol.height_offset)
	point := ([2]f64)(anchor)
	return(
		mln_engine.tile_projector_project(&self.tile_projector, &point, f64(elevation)).signed_distance_from_camera /
		mln_engine.view_camera_to_center_distance(self.view) \
	)
}

// Whether the bucket places its text along lines.
@(private, require_results)
placement_context_along_line :: proc(self: ^Placement_Context) -> bool {
	return mln_style.evaluated_uniform(&self.bucket.layout.symbol_layout_properties.symbol_placement) != .Point
}

package mln_builtins

import "core:math"
import "core:math/linalg"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// How a symbol's text and icon collide: their boxes, and a line label's
// circles, projected into the placement's collision index.

// The overlap of a symbol layer's text: its `text-overlap`, or its
// `text-allow-overlap` when `text-overlap` isn't set.
@(private)
text_overlap :: proc(layout: ^mln_style.Symbol_Layout_Properties(.Possibly_Evaluated)) -> mln_engine.Overlap {
	return overlap(
		mln_style.evaluated_uniform(&layout.text_overlap),
		mln_style.evaluated_uniform(&layout.text_allow_overlap),
	)
}

// The overlap of a symbol layer's icon: its `icon-overlap`, or its
// `icon-allow-overlap` when `icon-overlap` isn't set.
@(private)
icon_overlap :: proc(layout: ^mln_style.Symbol_Layout_Properties(.Possibly_Evaluated)) -> mln_engine.Overlap {
	return overlap(
		mln_style.evaluated_uniform(&layout.icon_overlap),
		mln_style.evaluated_uniform(&layout.icon_allow_overlap),
	)
}

@(private = "file")
overlap :: proc(overlap_: mln_style.Icon_Overlap_Type, allow_overlap: bool) -> mln_engine.Overlap {
	switch overlap_ {
	case .Always:
		return .Always
	case .Cooperative:
		return .Cooperative
	case .Undefined:
		return .Always if allow_overlap else .Never
	case .Never:
		return .Never
	}
	return {}
}

@(private)
Placed_Feature_Result :: struct {
	placed:    bool,
	offscreen: bool,
	// Behind the planet's horizon: hidden even when overlap is allowed.
	occluded:  bool,
	// Where the symbol stands, as the shaders test whether the ground
	// hides it: the point of its tile it draws at (translated), and its
	// height in meters (`mln_engine.Item.stands_at`).
	stands_at: Maybe(Placed_Feature_Result_Stands_At),
}

// A point of a tile, in tile units, and a height, in meters.
@(private)
Placed_Feature_Result_Stands_At :: struct {
	point:  [2]f64,
	height: f64,
}

// How the text or the icons of a bucket's symbols collide.
//
// Stack-built; never stored. A copy borrows the same.
@(private)
Part_Collision :: struct {
	tile_projector:  ^mln_engine.Tile_Projector, // Borrowed: valid while the bucket is placed.
	label_plane:     ^Label_Plane_Projector, // Borrowed: valid while the bucket is placed.
	// What the symbols stand on.
	heights:         Symbol_Heights,
	// `*-translate`, in tile units.
	translation:     [2]f32,
	// Tile units to pixels at the tile's own zoom.
	pixel_ratio:     f32,
	// The scale of the placement's zoom over the tile's.
	scale:           f32,
	// The view's pitch factor: the cosine of its pitch times the camera's
	// distance to the center.
	pitch_factor:    f32,
	overlap_mode:    mln_engine.Overlap,
	alignment:       Label_Alignment,
	keep_upright:    bool,
	// The tile borders the symbols stay inside, in tile mode; else nil.
	avoid_edges:     ^mln_engine.Collision_Boundaries, // Borrowed: valid while the bucket is placed.
	// The group whose shapes alone these collide with.
	collision_group: mln_engine.Collision_Group,
	// Whether a line label that collides projects the rest of its circles
	// too, for the placement's record of the shapes it tested.
	every_circle:    bool,
}

// The run a feature is placed for: the glyphs a line label lays out along
// its line, at `font_size`.
//
// Stack-built; never stored. A copy borrows the same.
@(private)
Label_Run :: struct {
	symbol:          ^Placed_Symbol, // Borrowed: valid while the bucket is placed.
	// The paired vertical run for a `Writing_Mode.Both` line label, drawn when
	// the line is steeper on screen than level; nil without one.
	vertical_symbol: ^Placed_Symbol, // Borrowed: valid while the bucket is placed.
	pools:           ^Placed_Symbol_Pools, // Borrowed: valid while the bucket is placed.
	font_size:       f32,
	// How the label last read; nil where it isn't known.
	previous:        Maybe(Line_Orientation),
}

@(private = "file")
approximate_tile_distance :: proc(
	pitch_factor: f32,
	tile_distance: Tile_Distance,
	last_segment_angle: f32,
	pixels_to_tile_units: f32,
	camera_to_anchor_distance: f32,
	pitch: Alignment,
) -> f32 {
	// This is a quick and dirty solution for choosing which collision circles to
	// use (since collision circles are laid out in tile units). Ideally, I
	// think we should generate collision circles on the fly in viewport
	// coordinates at the time we do collision detection.

	// The incidence stretch is the ratio of how much y space a label takes
	// up on a tile while drawn perpendicular to the viewport to how much
	// it would take up drawn flat on the tile. By the law of sines,
	// camera_to_anchor / sin(ground_angle) = camera_to_center /
	// sin(incidence_angle). An incidence angle of 90° is head on, with
	// sin(incidence_angle) = 1 and no stretch; one of 1° is very oblique,
	// with sin(incidence_angle) ≈ 0 and a lot of stretch. ground_angle =
	// pitch + π/2, so sin(ground_angle) = cos(pitch), and the stretch is
	// 1 / sin(incidence_angle).

	incidence_stretch: f32 = 1.0 if pitch == .Map else camera_to_anchor_distance / pitch_factor
	last_segment_tile := tile_distance.last_segment_viewport_distance * pixels_to_tile_units
	return(
		tile_distance.prev_tile_distance +
		last_segment_tile +
		(incidence_stretch - 1.0) * last_segment_tile * abs(math.sin(last_segment_angle)) \
	)
}

@(private = "file")
bounds :: proc(boundaries: mln_engine.Collision_Boundaries) -> mln_engine.Grid_Aabb {
	return {min = boundaries.xy, max = boundaries.zw}
}

// The tile border checks below are only well defined when the tile boundaries
// are axis-aligned We are relying on it only being used in Map_Mode.Tile, where
// that is always the case
@(private = "file")
is_inside_tile :: proc(
	boundaries: ^mln_engine.Collision_Boundaries,
	tile_boundaries: ^mln_engine.Collision_Boundaries,
) -> bool {
	return(
		boundaries[0] >= tile_boundaries[0] &&
		boundaries[1] >= tile_boundaries[1] &&
		boundaries[2] < tile_boundaries[2] &&
		boundaries[3] < tile_boundaries[3] \
	)
}

@(private)
intersects_tile_edges :: proc(
	index: ^mln_engine.Collision_Index,
	box_: ^Collision_Box,
	shift: [2]f32,
	pos_matrix: ^matrix[4, 4]f64,
	text_pixel_ratio: f32,
	tile_edges: ^mln_engine.Collision_Boundaries,
) -> mln_engine.Intersect_Status {
	boundaries := projected_collision_boundaries(index, pos_matrix, shift, text_pixel_ratio, box_)
	return mln_engine.intersect_tile_edges(&boundaries, tile_edges)
}

// Places `feature`, whose boxes are `boxes`, as `part` collides, and
// writes its projected boxes to `projected_boxes`, which must be empty.
// `shift` is a variable anchor's offset; a line label lays out along `run`.
@(private)
place_feature :: proc(
	index: ^mln_engine.Collision_Index,
	part: ^Part_Collision,
	feature: ^Collision_Feature,
	boxes: []Collision_Box,
	run: ^Label_Run,
	shift: Maybe([2]f32),
	projected_boxes: ^[dynamic]Maybe(mln_engine.Shape),
	line_placer: ^Line_Placer_Scratch,
) -> Placed_Feature_Result {
	assert(len(projected_boxes) == 0)
	if collision_feature_along_line(feature) {
		return place_line_feature(index, part, feature.line_collision, boxes, run, projected_boxes, line_placer)
	}
	if len(boxes) == 0 {
		return {}
	}
	box_ := &boxes[0]
	anchor := box_.anchor + part.translation
	// The symbol stands on the ground under its anchor, which
	// `*-translate` moves on screen only, and a pitched box's corners
	// stand at its anchor's height, as the shaders draw the symbol.
	elevation := symbol_heights_at(&part.heights, box_.anchor, run.symbol.height_offset)
	projected_point := mln_engine.project_anchor(index, part.tile_projector, anchor, elevation)
	behind_camera := projected_point.signed_distance_from_camera <= 0.0
	past_horizon := mln_engine.tile_projector_is_past_mercator_horizon(
		part.tile_projector,
		f64(projected_point.signed_distance_from_camera),
	)
	if (behind_camera || past_horizon) && part.alignment.pitch == .Viewport {
		return {occluded = true}
	}
	stands_at := Placed_Feature_Result_Stands_At {
		point  = ([2]f64)(anchor),
		height = f64(elevation),
	}
	projected_box := mln_engine.project_point_box(
		index,
		part.tile_projector,
		&projected_point,
		&{
			anchor = anchor,
			box_edges = {box_.x1, box_.y1, box_.x2, box_.y2},
			elevation = elevation,
			pitch_with_map = part.alignment.pitch == .Map,
			rotate_with_map = part.alignment.rotation == .Map,
			viewport_scale = part.pixel_ratio,
			map_tile_scale = 1.0 / f64(part.scale),
			apply_perspective_scale = shift == nil,
			shift = shift,
		},
	)
	occluded := projected_box.all_points_occluded
	collision_boundaries := projected_box.boundaries
	collision_bounds := bounds(collision_boundaries)
	projected_collision_box: mln_engine.Shape = collision_bounds
	append(projected_boxes, projected_collision_box)
	if occluded ||
	   projected_point.perspective_ratio < mln_engine.PERSPECTIVE_RATIO_CUTOFF ||
	   (part.avoid_edges != nil && !is_inside_tile(&collision_boundaries, part.avoid_edges)) ||
	   !mln_engine.collision_index_is_inside_grid(index, &collision_bounds) ||
	   mln_engine.collision_index_collides(index, &projected_collision_box, part.overlap_mode, part.collision_group) {
		return {
			offscreen = mln_engine.collision_index_is_offscreen(index, &collision_bounds),
			occluded = occluded,
			stands_at = stands_at,
		}
	}
	return {
		placed = true,
		offscreen = mln_engine.collision_index_is_offscreen(index, &collision_bounds),
		stands_at = stands_at,
	}
}

// Places a line label's collision circles along its line.
@(private = "file")
place_line_feature :: proc(
	index: ^mln_engine.Collision_Index,
	part: ^Part_Collision,
	line_collision: Line_Collision,
	boxes: []Collision_Box,
	run: ^Label_Run,
	projected_boxes: ^[dynamic]Maybe(mln_engine.Shape),
	line_placer: ^Line_Placer_Scratch,
) -> Placed_Feature_Result {
	symbol := run.symbol
	tile_unit_anchor_point := symbol.anchor_point
	// Line labels stand on the ground, never higher.
	elevation := symbol_heights_at(&part.heights, tile_unit_anchor_point, 0.0)
	anchor := mln_engine.project_anchor(index, part.tile_projector, tile_unit_anchor_point, elevation)
	// The shaders test the ground in front of the label's anchor, where it
	// draws, while sampling elevation at the untranslated anchor.
	drawn := tile_unit_anchor_point + part.translation
	viewport_clipped := false
	if part.alignment.pitch == .Viewport {
		drawn_anchor := anchor
		if part.translation != {} {
			drawn_anchor = mln_engine.project_anchor(index, part.tile_projector, drawn, elevation)
		}
		viewport_clipped =
			drawn_anchor.occluded ||
			drawn_anchor.signed_distance_from_camera <= 0.0 ||
			mln_engine.tile_projector_is_past_mercator_horizon(
				part.tile_projector,
				f64(drawn_anchor.signed_distance_from_camera),
			)
	}
	if (part.alignment.pitch == .Map && anchor.occluded) || viewport_clipped {
		return {occluded = true}
	}
	if anchor.perspective_ratio < mln_engine.PERSPECTIVE_RATIO_CUTOFF {
		return {}
	}
	stands_at := Placed_Feature_Result_Stands_At {
		point  = ([2]f64)(drawn),
		height = f64(elevation),
	}
	if along_path, ok := line_collision.(Line_Collision_Along_Path); ok {
		label := Path_Line_Label {
			run       = run,
			anchor    = &anchor,
			radius    = along_path.radius,
			stands_at = stands_at,
		}
		return place_path_line_label(index, part, &label, projected_boxes, line_placer)
	}

	font_size := run.font_size
	if part.alignment.pitch == .Map {
		place := ([2]f64)(tile_unit_anchor_point)
		font_size = run.font_size * f32(mln_engine.tile_projector_map_aligned_scale_at(part.tile_projector, &place))
	}
	placer := Line_Placer {
		label_plane = part.label_plane,
		scratch     = line_placer,
	}
	label := line_placer_begin(&placer, projection_line_label_make(symbol, run.pools), font_size)
	first, last, fits := label_placer_collision_span(&label, symbol.glyph_center_span)

	tile_to_viewport := anchor.perspective_ratio * part.pixel_ratio
	// Translates line geometry to tile units, so it takes the scale but
	// not the perspective ratio.
	pixels_to_tile_units := 1.0 / (part.pixel_ratio * part.scale)
	if !fits {
		// The label doesn't fit on its line.
		resize(projected_boxes, len(boxes))
		return {offscreen = true, stands_at = stands_at}
	}
	reach :: proc(part: ^Part_Collision, glyph: ^Placed_Glyph, pixels_to_tile_units, camera_to_anchor: f32) -> f32 {
		return approximate_tile_distance(
			part.pitch_factor,
			glyph.tile_distance,
			glyph.angle,
			pixels_to_tile_units,
			camera_to_anchor,
			part.alignment.pitch,
		)
	}
	// How far the label reaches along its line from its anchor, back and
	// forth, in tile units.
	behind := reach(part, &first, pixels_to_tile_units, anchor.signed_distance_from_camera)
	ahead := reach(part, &last, pixels_to_tile_units, anchor.signed_distance_from_camera)

	in_grid := false
	entirely_offscreen := true
	collided := false
	previous_center: Maybe([2]f32)
	resize(projected_boxes, len(boxes))
	for &box_, i in boxes {
		if !(-behind <= box_.signed_distance_from_anchor && box_.signed_distance_from_anchor <= ahead) {
			// The label doesn't reach this far.
			previous_center = nil
			continue
		}
		// The circle stands on the label's path, at its height there,
		// as its glyphs are laid out.
		height := label_placer_line_height(&label, box_.signed_distance_from_anchor)
		point := ([2]f64)(box_.anchor + part.translation)
		projected := mln_engine.tile_projector_project(part.tile_projector, &point, f64(height))
		if part.alignment.pitch == .Viewport &&
		   mln_engine.tile_projector_is_behind_camera_or_horizon(part.tile_projector, &projected) {
			previous_center = nil
			continue
		}
		center := mln_engine.collision_index_to_grid(index, projected.point.x, projected.point.y)
		radius := (box_.x2 - box_.x1) / 2.0 * tile_to_viewport
		// Circles closer than √2 radii to the last one placed are skipped,
		// which thins them as much as can be with small gaps, unless it is
		// the last circle the label uses.
		if previous, ok := previous_center.?;
		   ok &&
		   radius * radius * 2.0 > linalg.length2(previous - center) &&
		   i + 1 < len(boxes) &&
		   -behind < boxes[i + 1].signed_distance_from_anchor &&
		   boxes[i + 1].signed_distance_from_anchor < ahead {
			previous_center = nil
			continue
		}
		previous_center = center

		collision_boundaries := mln_engine.Collision_Boundaries {
			center.x - radius,
			center.y - radius,
			center.x + radius,
			center.y + radius,
		}
		collision_bounds := bounds(collision_boundaries)
		circle: mln_engine.Shape = mln_engine.Shape_Circle {
			center = center,
			radius = radius,
		}
		projected_boxes[i] = circle
		entirely_offscreen &= mln_engine.collision_index_is_offscreen(index, &collision_bounds)
		in_grid |= mln_engine.collision_index_is_inside_grid(index, &collision_bounds)

		if !collided &&
		   ((part.avoid_edges != nil && !is_inside_tile(&collision_boundaries, part.avoid_edges)) ||
				   mln_engine.collision_index_collides(index, &circle, part.overlap_mode, part.collision_group)) {
			if !part.every_circle {
				return {}
			}
			collided = true
		}
	}

	if collided {
		return {}
	}
	return {placed = in_grid, offscreen = entirely_offscreen, stands_at = stands_at}
}

// A line label whose collision circles are built along its projected glyph
// path at placement time (off-centre along the line or offset from it).
//
// Stack-built; never stored.
@(private = "file")
Path_Line_Label :: struct {
	run:       ^Label_Run, // Borrowed: valid during the `place_path_line_label` call.
	anchor:    ^mln_engine.Projected_Anchor, // Borrowed: valid during the `place_path_line_label` call.
	// Circle radius in tile units.
	radius:    f32,
	stands_at: Maybe(Placed_Feature_Result_Stands_At),
}

// Places a line label whose span depends on the view's flip or line offset:
// circles of `label.radius` along the path its glyphs draw on, from its
// first glyph to its last, a radius apart and thinned where they lie close
// on screen.
@(private = "file")
place_path_line_label :: proc(
	index: ^mln_engine.Collision_Index,
	part: ^Part_Collision,
	label: ^Path_Line_Label,
	projected_boxes: ^[dynamic]Maybe(mln_engine.Shape),
	line_placer: ^Line_Placer_Scratch,
) -> Placed_Feature_Result {
	run, anchor, tile_radius, stands_at := label.run, label.anchor, label.radius, label.stands_at
	symbol := run.symbol
	camera_to_center := f32(mln_engine.view_camera_to_center_distance(&index.view))
	font_size := drawn_font_size(
		run.font_size,
		part.alignment.pitch,
		anchor.signed_distance_from_camera,
		camera_to_center,
	)
	if part.alignment.pitch == .Map {
		anchor_point := ([2]f64)(symbol.anchor_point)
		font_size *= f32(mln_engine.tile_projector_map_aligned_scale_at(part.tile_projector, &anchor_point))
	}
	placer := Line_Placer {
		label_plane = part.label_plane,
		scratch     = line_placer,
	}
	line := projection_line_label_make(symbol, run.pools)
	line.previous = run.previous
	path := line_placer_begin(&placer, line, font_size)
	active_symbol := symbol
	placement, unplaced := label_placer_orient(&path, part.keep_upright)
	if unplaced == .Use_Vertical {
		vertical := run.vertical_symbol
		if vertical == nil {
			return {offscreen = true, stands_at = stands_at}
		}
		line = projection_line_label_make(vertical, run.pools)
		line.previous = run.previous
		path = line_placer_begin(&placer, line, font_size)
		active_symbol = vertical
		placement, unplaced = label_placer_orient(&path, part.keep_upright)
	}
	if unplaced != .None {
		return {offscreen = true, stands_at = stands_at}
	}
	flip: bool
	switch p in placement {
	case Line_Placement_Empty:
		return {}
	case Line_Placement_Single:
		flip = p.flip
	case Line_Placement_Span:
		flip = p.flip
	}
	offsets := placed_symbol_pools_glyph_offsets(run.pools, active_symbol)
	if len(offsets) == 0 {
		return {}
	}
	first, last := offsets[0], offsets[len(offsets) - 1]
	min_offset, max_offset := last, first
	if first <= last {
		min_offset, max_offset = first, last
	}

	// The perspective ratio scales the glyphs and the circles alike, so a
	// radius in glyph units is the same without it.
	radius_pixels := tile_radius * part.pixel_ratio
	radius := radius_pixels * anchor.perspective_ratio
	spacing := radius_pixels * mln_engine.ONE_EM / run.font_size if run.font_size > 0.0 else 0.0
	// Wide glyphs such as inline images extend past their centers; expand the
	// sampling span to the run's quad extents, inset by a circle radius so the
	// end circles cover the outer edges without spilling past them.
	span_left, span_right := active_symbol.glyph_span[0], active_symbol.glyph_span[1]
	start := support.min_num(min_offset, span_left + spacing)
	end := support.max_num(max_offset, span_right - spacing)
	steps := 0
	if spacing > 0.0 {
		steps = support.saturating_cast(int, support.max_num(support.ceil((end - start) / spacing), 0.0))
	}

	in_grid := false
	entirely_offscreen := true
	collided := false
	previous_center: Maybe([2]f32)
	for step in 0 ..= steps {
		glyph_offset := end if step == steps else start + f32(step) * spacing
		glyph, fits := label_placer_glyph_at(&path, glyph_offset, flip)
		if !fits {
			previous_center = nil
			continue
		}
		clip := label_plane_projector_to_clip_space(part.label_plane, glyph.point, glyph.height)
		center := mln_engine.collision_index_to_grid(index, f64(clip.x), f64(clip.y))
		// Circles closer than √2 radii to the last one placed are skipped,
		// which thins them as much as can be with small gaps, unless it is
		// the last.
		if previous, ok := previous_center.?;
		   ok && radius * radius * 2.0 > linalg.length2(previous - center) && step < steps {
			previous_center = nil
			continue
		}
		previous_center = center
		collision_boundaries := mln_engine.Collision_Boundaries {
			center.x - radius,
			center.y - radius,
			center.x + radius,
			center.y + radius,
		}
		collision_bounds := bounds(collision_boundaries)
		circle: mln_engine.Shape = mln_engine.Shape_Circle {
			center = center,
			radius = radius,
		}
		append(projected_boxes, circle)
		entirely_offscreen &= mln_engine.collision_index_is_offscreen(index, &collision_bounds)
		in_grid |= mln_engine.collision_index_is_inside_grid(index, &collision_bounds)

		if !collided &&
		   ((part.avoid_edges != nil && !is_inside_tile(&collision_boundaries, part.avoid_edges)) ||
				   mln_engine.collision_index_collides(index, &circle, part.overlap_mode, part.collision_group)) {
			if !part.every_circle {
				return {}
			}
			collided = true
		}
	}

	if collided {
		return {}
	}
	return {placed = in_grid, offscreen = entirely_offscreen, stands_at = stands_at}
}

// Inserts `symbol`'s `projected_boxes`, placed with `overlap_`, in
// `index`'s grid of the shapes later shapes collide with, or, where
// `ignore_placement`, in that of those they don't; queries find them by
// the instance id of `ctx`'s bucket, and skip them where the ground in
// front of `stands_at` hides them. Copies `projected_boxes`, and shares the
// names of the bucket.
@(private)
insert_feature :: proc(
	index: ^mln_engine.Collision_Index,
	symbol: ^Symbol_Instance,
	projected_boxes: []Maybe(mln_engine.Shape),
	overlap_: mln_engine.Overlap,
	ignore_placement: bool,
	ctx: ^Placement_Context,
	stands_at: Maybe(Placed_Feature_Result_Stands_At),
) {
	// It borrows the bucket's names, which the index takes references of.
	indexed_feature := mln_engine.Indexed_Subfeature {
		index             = symbol.data_feature_index,
		source_layer_name = ctx.bucket.source_layer_name,
		bucket_leader_id  = ctx.bucket.bucket_leader_id,
		sort_index        = symbol.sort_index,
	}
	item := mln_engine.Item {
		feature          = &indexed_feature,
		record           = ctx.state.bucket_instance_id,
		overlap          = overlap_,
		ignore_placement = ignore_placement,
	}
	if at, ok := stands_at.?; ok {
		item.stands_at = mln_engine.Item_Stands_At {
			point  = at.point,
			height = at.height,
		}
	}
	mln_engine.collision_index_insert(index, projected_boxes, &item, ctx.collision_group)
}

@(private = "file")
projected_collision_boundaries :: proc(
	index: ^mln_engine.Collision_Index,
	pos_matrix: ^matrix[4, 4]f64,
	shift: [2]f32,
	text_pixel_ratio: f32,
	box_: ^Collision_Box,
) -> mln_engine.Collision_Boundaries {
	p := transform(pos_matrix, box_.anchor)
	projected := mln_engine.Projected_Tile_Point {
		point                       = p.xy / p[3],
		signed_distance_from_camera = p[3],
	}
	anchor := mln_engine.to_viewport(index, &projected)
	return projected_collision_boundaries_for_anchor(&anchor, shift, text_pixel_ratio, box_)
}

@(private = "file")
projected_collision_boundaries_for_anchor :: proc(
	projected_point: ^mln_engine.Projected_Anchor,
	shift: [2]f32,
	text_pixel_ratio: f32,
	box_: ^Collision_Box,
) -> mln_engine.Collision_Boundaries {
	tile_to_viewport := text_pixel_ratio * projected_point.perspective_ratio
	edges := [4]f32{box_.x1, box_.y1, box_.x2, box_.y2}
	return (edges + shift.xyxy) * tile_to_viewport + projected_point.point.xyxy
}

@(private = "file")
transform :: proc(pos_matrix: ^matrix[4, 4]f64, point: [2]f32) -> [4]f64 {
	return glam.d_mat4_mul_vec4(pos_matrix^, {f64(point.x), f64(point.y), 0.0, 1.0})
}

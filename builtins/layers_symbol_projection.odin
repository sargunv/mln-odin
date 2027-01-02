package mln_builtins

import "core:math"
import "core:math/linalg"
import "core:slice"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// The label-plane matrices, and the CPU projection that lays line labels'
// glyphs along their lines as the camera sees them. Symbols are not
// instanced: each glyph has four dynamic vertices.

@(private)
tile_skew_matrix :: proc(state: ^mln_engine.View) -> matrix[4, 4]f64 {
	vec_east, vec_south := mln_engine.tile_skew_vectors(state)
	return glam.d_mat4_from_cols(
		{vec_east.x, vec_east.y, 0.0, 0.0},
		{vec_south.x, vec_south.y, 0.0, 0.0},
		{0, 0, 1, 0},
		{0, 0, 0, 1},
	)
}

// A matrix for converting to the label coordinate space, from tile units
// when pitched with the map and from clip space otherwise; the shaders apply
// the tile's projection themselves.
@(private)
label_plane_matrix :: proc(
	alignment: Label_Alignment,
	state: ^mln_engine.View,
	pixels_to_tile_units: f32,
) -> matrix[4, 4]f64 {
	if alignment.pitch == .Map {
		s := f64(1.0 / pixels_to_tile_units)
		scale := glam.d_mat4_from_scale({s, s, 1.0})
		if alignment.rotation == .Map {
			return scale
		}
		skew := tile_skew_matrix(state)
		return glam.d_mat4_mul_mat4(scale, glam.d_mat4_try_inverse(skew) or_else skew)
	}
	size := mln_engine.view_size(state)
	return glam.d_mat4_mul_mat4(
		glam.d_mat4_from_scale({f64(size.width) / 2.0, -(f64(size.height) / 2.0), 1.0}),
		glam.d_mat4_from_translation({1.0, -1.0, 0.0}),
	)
}

// A matrix for converting from the label coordinate space back to tile
// units when pitched with the map, and to GL coordinates otherwise.
@(private)
gl_coord_matrix :: proc(
	alignment: Label_Alignment,
	state: ^mln_engine.View,
	pixels_to_tile_units: f32,
) -> matrix[4, 4]f64 {
	if alignment.pitch == .Map {
		s := f64(pixels_to_tile_units)
		scale := glam.d_mat4_from_scale({s, s, 1.0})
		return scale if alignment.rotation == .Map else glam.d_mat4_mul_mat4(scale, tile_skew_matrix(state))
	}
	size := mln_engine.view_size(state)
	return glam.d_mat4_mul_mat4(
		glam.d_mat4_mul_mat4(
			glam.d_mat4_from_scale({1.0, -1.0, 1.0}),
			glam.d_mat4_from_translation({-1.0, -1.0, 0.0}),
		),
		glam.d_mat4_from_scale({2.0 / f64(size.width), 2.0 / f64(size.height), 1.0}),
	)
}

// `symbol`'s `text-size` or `icon-size` at the zoom `size` was evaluated
// for.
@(private, require_results)
evaluate_size_for_feature :: proc(size: ^Zoom_Evaluated_Size, symbol: ^Placed_Symbol) -> f32 {
	if size_kind_is_feature_constant(size.kind) {
		return size.size
	}
	if size_kind_is_zoom_constant(size.kind) {
		return symbol.lower_size
	}
	return symbol.lower_size + size.size_t * (symbol.upper_size - symbol.lower_size)
}

// The size, in the label plane, that a line label's glyphs of `font_size`
// draw at, its anchor `camera_to_anchor` from the camera: scaled by the
// perspective ratio the shaders scale them by, before the scale of a plane
// pitched with the map.
@(private, require_results)
drawn_font_size :: proc(font_size: f32, pitch: Alignment, camera_to_anchor: f32, camera_to_center: f32) -> f32 {
	distance_ratio := camera_to_anchor / camera_to_center if pitch == .Map else camera_to_center / camera_to_anchor
	return font_size * support.clamp_nan(0.5 + 0.5 * distance_ratio, 0.0, 4.0)
}

// Appends the four vertices of a glyph at `anchor`, turned by `angle`,
// raised to `height` where it is of a label along a line pitched with the
// map.
@(private)
add_dynamic_attributes :: proc(
	anchor: [2]f32,
	angle: f32,
	height: f32,
	vertices: ^[dynamic]Symbol_Dynamic_Layout_Vertex,
) {
	append_copies(vertices, 4, symbol_bucket_dynamic_layout_attributes(anchor, angle, height))
}

// The vertex of a glyph placed where nothing draws.
@(private = "file", rodata)
hidden_vertex := Symbol_Dynamic_Layout_Vertex {
	a1 = {math.NEG_INF_F32, math.NEG_INF_F32, 0.0, 0.0},
}

// Appends the vertices of `glyph_count` glyphs placed where nothing draws.
@(private)
hide_glyphs :: proc(glyph_count: int, vertices: ^[dynamic]Symbol_Dynamic_Layout_Vertex) {
	append_copies(vertices, 4 * glyph_count, hidden_vertex)
}

// Hides the glyphs `quads` of a run, unless its first one is hidden, and
// returns whether that changed anything.
@(private = "file")
hide_quads_if_finite :: proc(quads: [][4]Symbol_Dynamic_Layout_Vertex) -> bool {
	if len(quads) == 0 || !support.is_finite(quads[0][0].a1.x) {
		return false
	}
	slice.fill(quads, hidden_vertex)
	return true
}

// Appends `n` copies of `value` to `list`.
@(private)
append_copies :: proc(list: ^[dynamic]$T, n: int, value: T) {
	start := len(list)
	if start + n > cap(list) {
		non_zero_reserve(list, max(2 * cap(list), start + n))
	}
	non_zero_resize(list, start + n)
	for &item in list[start:] {
		item = value
	}
}

// A point projected for label placement.
@(private)
Projected_Point :: struct {
	point:           [2]f32,
	// The projection's w: positive in front of the camera.
	camera_distance: f32,
	// Behind the globe's horizon; never on Mercator.
	occluded:        bool,
}

@(private)
projected_point_from_projected_tile_point :: proc(projected: mln_engine.Projected_Tile_Point) -> Projected_Point {
	return {
		point = ([2]f32)(projected.point),
		camera_distance = f32(projected.signed_distance_from_camera),
		occluded = projected.occluded,
	}
}

// How high a tile's symbols stand: over terrain, on the ground under their
// anchors, where `symbol-height-anchor` measures their
// `symbol-height-offset` from the ground; else on sea level.
//
// The zero value stands the symbols on sea level.
@(private)
Symbol_Heights :: struct {
	// The ground it points to is borrowed: valid until the frame's terrain is
	// released.
	ground: Maybe(mln_engine.Tile_Ground),
}

// The heights of the symbols of `layout` in `tile`, over `ground` where terrain
// draws, or nil. Borrows `ground`, and `layout` for the call.
@(private)
symbol_heights_make :: proc(
	ground: ^mln_engine.Terrain_Elevation,
	tile: mln_engine.Unwrapped_Tile_ID,
	layout: ^mln_style.Symbol_Layout_Properties(.Possibly_Evaluated),
) -> Symbol_Heights {
	if ground == nil || mln_style.evaluated_uniform(&layout.symbol_height_anchor) != .Ground {
		return {}
	}
	return {ground = mln_engine.Tile_Ground{ground = ground, tile = tile}}
}

// Whether the symbols stand on the ground, rather than on sea level.
@(private, require_results)
symbol_heights_on_ground :: proc(self: ^Symbol_Heights) -> bool {
	return self.ground != nil
}

// The height above sea level, in meters, of a symbol `height_offset`
// meters up from its anchor at `point`, in tile units, before
// `*-translate`: the translation moves a symbol on screen, not over the
// ground.
@(private, require_results)
symbol_heights_at :: proc(self: ^Symbol_Heights, point: [2]f32, height_offset: f32) -> f32 {
	height: f32
	if ground, ok := &self.ground.?; ok {
		height = mln_engine.tile_ground_height(ground, point)
	}
	return height + height_offset
}

// Projects tile points to the label plane a symbol is laid out in, through
// the tile's projection.
//
// Stack-built; never stored. It owns nothing.
@(private)
Label_Plane_Projector :: struct {
	// The view it points to is borrowed: valid until the view is destroyed.
	tile:            mln_engine.Tile_Projector,
	pitch:           Alignment,
	translation:     [2]f32,
	// Tile units to the pitched label plane, and back.
	pitched:         matrix[4, 4]f64,
	pitched_inverse: matrix[4, 4]f64,
	viewport:        [2]f32,
	// What the symbols stand on, and the symbol's `symbol-height-offset`,
	// in meters, above it.
	heights:         Symbol_Heights,
	height_offset:   f32,
}

// A projector of `tile`'s points, moved by `translation` in tile
// units, into the label plane, for symbols that stand at `heights`. It copies
// `tile`.
@(private, require_results)
label_plane_projector_make :: proc(
	tile: ^mln_engine.Tile_Projector,
	heights: Symbol_Heights,
	alignment: Label_Alignment,
	pixels_to_tile_units: f32,
	translation: [2]f32,
) -> Label_Plane_Projector {
	view := tile.view
	size := mln_engine.view_size(view)
	pitched, pitched_inverse := linalg.MATRIX4F64_IDENTITY, linalg.MATRIX4F64_IDENTITY
	if alignment.pitch == .Map {
		pitched = label_plane_matrix(alignment, view, pixels_to_tile_units)
		pitched_inverse = glam.d_mat4_try_inverse(pitched) or_else {}
	}
	return {
		tile = tile^,
		pitch = alignment.pitch,
		translation = translation,
		pitched = pitched,
		pitched_inverse = pitched_inverse,
		viewport = {f32(size.width), f32(size.height)},
		heights = heights,
	}
}

// This projector for a symbol `height_offset` meters up from its
// anchor. The pitched label plane is the same at any height; the
// shaders raise it.
@(private, require_results)
label_plane_projector_raised :: proc(self: ^Label_Plane_Projector, height_offset: f32) -> Label_Plane_Projector {
	projector := self^
	projector.height_offset = height_offset
	return projector
}

// The height above sea level, in meters, that a symbol stands at over
// `tile_point`, before its translation, which moves it on screen only.
@(private, require_results)
label_plane_projector_elevation :: proc(self: ^Label_Plane_Projector, tile_point: [2]f32) -> f32 {
	return symbol_heights_at(&self.heights, tile_point, self.height_offset)
}

// Tile units to the label plane, at the height of the ground under
// `tile_point`: a point of the geometry a label is laid out along.
// Distance and occlusion come from the projection.
@(private, require_results)
label_plane_projector_project :: proc(self: ^Label_Plane_Projector, tile_point: [2]f32) -> Projected_Point {
	return label_plane_projector_project_at(self, tile_point, label_plane_projector_elevation(self, tile_point))
}

// Tile units to the label plane, at `elevation` meters above sea
// level: for a probe of a direction from an anchor, which the shaders
// take at the anchor's height.
@(private, require_results)
label_plane_projector_project_at :: proc(
	self: ^Label_Plane_Projector,
	tile_point: [2]f32,
	elevation: f32,
) -> Projected_Point {
	translated := tile_point + self.translation
	if self.pitch == .Map {
		pos := glam.d_mat4_mul_vec4(self.pitched, {f64(translated.x), f64(translated.y), 0.0, 1.0})
		return {point = ([2]f32)(pos.xy / pos.w), camera_distance = f32(pos.w)}
	}
	translated_f64 := ([2]f64)(translated)
	projected := mln_engine.tile_projector_project(&self.tile, &translated_f64, f64(elevation))
	point := (projected.point * [2]f64{0.5, -0.5} + 0.5) * ([2]f64)(self.viewport)
	projected_point := projected_point_from_projected_tile_point(projected)
	projected_point.point = ([2]f32)(point)
	return projected_point
}

// Label plane to clip space, for a point of a label's path
// `elevation` meters above sea level, which a point in the plane
// pitched with the map needs and one in the viewport's has already.
@(private, require_results)
label_plane_projector_to_clip_space :: proc(
	self: ^Label_Plane_Projector,
	label_plane_point: [2]f32,
	elevation: f32,
) -> [2]f32 {
	if self.pitch == .Map {
		pos := glam.d_mat4_mul_vec4(
			self.pitched_inverse,
			{f64(label_plane_point.x), f64(label_plane_point.y), 0.0, 1.0},
		)
		tile_point := ([2]f64)(([2]f32)(pos.xy / pos.w))
		projected := mln_engine.tile_projector_project(&self.tile, &tile_point, f64(elevation))
		return projected_point_from_projected_tile_point(projected).point
	}
	return [2]f32{1.0, -1.0} * (label_plane_point / self.viewport * 2.0 - 1.0)
}

// Tile units straight to clip space.
@(private, require_results)
label_plane_projector_to_clip_space_from_tile :: proc(
	self: ^Label_Plane_Projector,
	tile_point: [2]f32,
) -> Projected_Point {
	point := ([2]f64)(tile_point)
	elevation := f64(label_plane_projector_elevation(self, tile_point))
	return projected_point_from_projected_tile_point(mln_engine.tile_projector_project(&self.tile, &point, elevation))
}

// How far along its line, from the anchor, a glyph is placed.
@(private)
Tile_Distance :: struct {
	// Along the line in tile units, to the start of the glyph's segment: 0
	// on the anchor's segment.
	prev_tile_distance:             f32,
	// Along the glyph's segment in the label plane, from its start to
	// beside the glyph.
	last_segment_viewport_distance: f32,
}

// A glyph placed on its line in the label plane.
@(private)
Placed_Glyph :: struct {
	point:         [2]f32,
	// The height above sea level, in meters, of the label's path at the
	// glyph (`label_placer_line_height`), which the shaders raise a glyph
	// pitched with the map to.
	height:        f32,
	// The angle of the segment the glyph is on, turned half around for a
	// glyph read against the line's direction.
	angle:         f32,
	tile_distance: Tile_Distance,
}

// A label along a line: a placed symbol's geometry, borrowed from its
// buffer's pools.
//
// Stack-built; never stored.
@(private)
Projection_Line_Label :: struct {
	// In tile units, on the segment from `line[segment]`.
	anchor:         [2]f32,
	segment:        int,
	// How the label last read; nil for a new one, or a still render's.
	previous:       Maybe(Line_Orientation),
	line:           []mln_style.Geometry_Coordinate, // Borrowed: valid until the pools change.
	// Along the line from the anchor to each vertex, in tile units; empty
	// for icons.
	tile_distances: []f32, // Borrowed: valid until the pools change.
	// Each glyph's offset along the line from the anchor, in units of a
	// `ONE_EM` font.
	glyph_offsets:  []f32, // Borrowed: valid until the pools change.
	// `text-offset` or `icon-offset`, in units of a `ONE_EM` font.
	line_offset:    [2]f32,
	writing_modes:  Writing_Mode,
}

// Borrows `pools`, and `symbol` for the call.
@(private, require_results)
projection_line_label_make :: proc(symbol: ^Placed_Symbol, pools: ^Placed_Symbol_Pools) -> Projection_Line_Label {
	return {
		anchor = symbol.anchor_point,
		segment = symbol.segment,
		line = placed_symbol_pools_line(pools, symbol),
		tile_distances = placed_symbol_pools_tile_distances(pools, symbol),
		glyph_offsets = placed_symbol_pools_glyph_offsets(pools, symbol),
		line_offset = symbol.line_offset,
		writing_modes = symbol.writing_modes,
	}
}

// The direction of the segment under the label, in tile coordinates; not `ok`
// past the line's end. Copies of a tile may store a line's vertices in opposite
// orders.
@(private = "file", require_results)
projection_line_label_tangent :: proc(self: ^Projection_Line_Label) -> (tangent: [2]f32, ok: bool) {
	if self.segment + 1 >= len(self.line) {
		return {}, false
	}
	return ([2]f32)(self.line[self.segment + 1]) - ([2]f32)(self.line[self.segment]), true
}

// Whether a label with both writing modes shows its vertical glyphs, on a line
// that rises by `rise` over `run` on screen. It keeps its last mode near the
// diagonal.
@(private = "file", require_results)
projection_line_label_use_vertical :: proc(self: ^Projection_Line_Label, rise: f32, run: f32) -> bool {
	// In axes turned 45°, the difference is the distance across the
	// diagonal and the sum is the distance along it, up to a common scale.
	if previous, ok := self.previous.?; ok && abs(rise - run) <= TAN_MARGIN * (rise + run) {
		return previous.vertical
	}
	return rise > run
}

// Whether a label that runs by `delta` in the clip space of `viewport` reads
// upside down. It keeps its last reading direction near the boundary.
@(private, require_results)
projection_line_label_needs_flip :: proc(self: ^Projection_Line_Label, delta: [2]f32, viewport: [2]f32) -> bool {
	vertical := self.writing_modes == .Vertical
	if previous, ok := self.previous.?; ok {
		screen := delta * viewport
		along, across := screen.x, screen.y
		if vertical {
			along, across = screen.y, screen.x
		}
		if abs(along) <= TAN_MARGIN * abs(across) {
			if tangent, has_tangent := projection_line_label_tangent(self); has_tangent {
				agreement := linalg.dot(previous.direction, tangent)
				if agreement != 0.0 {
					return agreement < 0.0
				}
			}
		}
	}
	return delta.y > 0.0 if vertical else delta.x < 0.0
}

// How a line label lays out along its line, before placing its middle glyphs.
@(private)
Line_Placement :: union #no_nil {
	// No glyphs (`glyph_offsets` is empty).
	Line_Placement_Empty,
	// A single glyph, placed with `flip`.
	Line_Placement_Single,
	// Two or more glyphs, with `first` and `last` placed with `flip`.
	Line_Placement_Span,
}

@(private)
Line_Placement_Empty :: struct {}

@(private)
Line_Placement_Single :: struct {
	glyph: Placed_Glyph,
	flip:  bool,
}

@(private)
Line_Placement_Span :: struct {
	first: Placed_Glyph,
	last:  Placed_Glyph,
	flip:  bool,
}

// Why a line label did not lay out in its current writing mode. `.None`, the
// zero value, is success.
@(private)
Line_Unplaced :: enum {
	None,
	// The line ends before a glyph, or is behind the globe's horizon.
	Not_Enough_Room,
	// The line is steep enough on screen for the label's vertical glyphs
	// instead.
	Use_Vertical,
}

// Why a label's glyphs weren't placed in one attempt. `.None`, the zero value,
// is success.
@(private = "file")
Unplaced :: enum {
	None,
	// The line ends before a glyph.
	Not_Enough_Room,
	// The label reads upside down; flipped, it reads upright.
	Needs_Flipping,
	// The line is steep enough on screen for the label's vertical glyphs
	// instead.
	Use_Vertical,
}

// One non-truncated segment along a line label's walk from its anchor in the
// label plane, and its part of the label's path: the segment's offset line,
// from `start_extension` before `prev` to `end_extension` past `current`,
// each negative where the path stops short of the vertex.
@(private = "file")
Walk_Step :: struct {
	prev:             [2]f32,
	current:          [2]f32,
	prev_vertex:      Maybe(int),
	current_vertex:   Maybe(int),
	// Along the label's path from the anchor to the start of this
	// segment's part of it.
	distance_to_prev: f32,
	// The length of this segment's part of the path.
	path_length:      f32,
	// From `prev` to `current`.
	segment_length:   f32,
	start_extension:  f32,
	end_extension:    f32,
}

// Where the label's path ends: the distance along it from the anchor.
@(private = "file")
walk_step_path_end :: proc(self: ^Walk_Step) -> f32 {
	return self.distance_to_prev + self.path_length
}

// Reusable scratch buffers for `Line_Placer`, kept across labels and frames.
//
// Make it with `line_placer_scratch_default`, and free it with
// `line_placer_scratch_destroy`.
@(private)
Line_Placer_Scratch :: struct {
	projections:    [dynamic]Maybe(Projected_Point), // Owned.
	// The heights of the ground under each vertex of the line, as the walk
	// reaches them; none where the labels don't stand on the ground.
	heights:        [dynamic]Maybe(f32), // Owned.
	forward_steps:  [dynamic]Walk_Step, // Owned.
	backward_steps: [dynamic]Walk_Step, // Owned.
}

// Empty buffers, which grow in memory from `allocator`. Free it with
// `line_placer_scratch_destroy`.
@(private, require_results)
line_placer_scratch_default :: proc(allocator := context.allocator) -> Line_Placer_Scratch {
	return {
		projections = make([dynamic]Maybe(Projected_Point), allocator),
		heights = make([dynamic]Maybe(f32), allocator),
		forward_steps = make([dynamic]Walk_Step, allocator),
		backward_steps = make([dynamic]Walk_Step, allocator),
	}
}

@(private)
line_placer_scratch_destroy :: proc(self: ^Line_Placer_Scratch) {
	delete(self.projections)
	delete(self.heights)
	delete(self.forward_steps)
	delete(self.backward_steps)
	self^ = {}
}

// Places line labels' glyphs in one label plane, keeping a buffer for the
// projections of each label's line.
//
// Stack-built; never stored.
@(private)
Line_Placer :: struct {
	label_plane: ^Label_Plane_Projector, // Borrowed: valid while the placer is in use.
	scratch:     ^Line_Placer_Scratch, // Borrowed: valid while the placer is in use.
}

// Starts placing `label`, its glyphs `font_size` pixels in the label
// plane. The result borrows the placer's scratch buffers: it is valid until the
// next `line_placer_begin`.
@(private)
line_placer_begin :: proc(self: ^Line_Placer, label: Projection_Line_Label, font_size: f32) -> Label_Placer {
	// Leaves `count` nil items.
	reset :: proc(list: ^[dynamic]Maybe($T), count: int) {
		clear(list)
		if count > cap(list) {
			reserve(list, max(count, 2 * cap(list)))
		}
		resize(list, count)
	}
	reset(&self.scratch.projections, len(label.line))
	reset(&self.scratch.heights, len(label.line) if symbol_heights_on_ground(&self.label_plane.heights) else 0)
	clear(&self.scratch.forward_steps)
	clear(&self.scratch.backward_steps)
	font_scale := font_size / mln_engine.ONE_EM
	return {
		label_plane = self.label_plane,
		projections = self.scratch.projections[:],
		heights = self.scratch.heights[:],
		forward_steps = &self.scratch.forward_steps,
		backward_steps = &self.scratch.backward_steps,
		anchor_height = label_plane_projector_elevation(self.label_plane, label.anchor),
		anchor = label_plane_projector_project(self.label_plane, label.anchor).point,
		font_scale = font_scale,
		line_offset = label.line_offset * font_scale,
		label = label,
	}
}

// Places one label's glyphs, projecting each vertex of its line once
// however many glyphs walk past it.
//
// Stack-built; never stored. What it points to is borrowed: valid until the
// next `line_placer_begin` of its placer.
@(private)
Label_Placer :: struct {
	label_plane:    ^Label_Plane_Projector, // Borrowed: as above.
	projections:    []Maybe(Projected_Point), // Borrowed: as above.
	// The heights of the ground under the line's vertices, and its anchor.
	heights:        []Maybe(f32), // Borrowed: as above.
	forward_steps:  ^[dynamic]Walk_Step, // Borrowed: as above.
	backward_steps: ^[dynamic]Walk_Step, // Borrowed: as above.
	anchor_height:  f32,
	// Whether any vertex projected so far is behind the globe's horizon.
	occluded:       bool,
	label:          Projection_Line_Label,
	// The label's anchor in the label plane.
	anchor:         [2]f32,
	font_scale:     f32,
	// The label's offset from its line, in the label plane.
	line_offset:    [2]f32,
}

// The height above sea level of the label's path `tile_distance` tile
// units along its line from its anchor, back along the line where
// negative. The path runs through the anchor and the line's vertices,
// each at the height of the ground under it, straight between them,
// and keeps its last height past the line's ends. The glyphs are laid
// out along it (`label_placer_glyph_at`), and what follows it, as
// collision circles, follows the glyphs.
@(private)
label_placer_line_height :: proc(self: ^Label_Placer, tile_distance: f32) -> f32 {
	if len(self.heights) == 0 {
		// Off the ground, the path is level.
		return self.anchor_height
	}
	forward := tile_distance > 0.0
	distance := abs(tile_distance)
	segment := self.label.segment
	line_len := len(self.label.line)
	prev_distance, prev_height := f32(0.0), self.anchor_height
	step := 1 if forward else -1
	for index := segment + 1 if forward else segment; index >= 0 && index < line_len; index += step {
		height, reached := self.heights[index].?
		if !reached {
			height = label_plane_projector_elevation(self.label_plane, ([2]f32)(self.label.line[index]))
			self.heights[index] = height
		}
		vertex_distance := self.label.tile_distances[index] if index < len(self.label.tile_distances) else 0.0
		if vertex_distance >= distance {
			span := vertex_distance - prev_distance
			t := (distance - prev_distance) / span if span > 0.0 else 0.0
			return prev_height + (height - prev_height) * t
		}
		prev_distance, prev_height = vertex_distance, height
	}
	return prev_height
}

// The glyph `glyph_offset` (in units of a `ONE_EM` font) along the
// label's path from the anchor, or none where the path ends first. A
// flipped label reads against the line's direction.
//
// The path is the line, moved by the label's y offset to its side: each
// segment's offset line, joined to the next where the two meet. Where
// they meet farther from the vertex than either segment is long, as
// where the line turns back on itself, the path jumps from one offset
// line to the next instead.
@(private)
label_placer_glyph_at :: proc(self: ^Label_Placer, glyph_offset: f32, flip: bool) -> (glyph: Placed_Glyph, ok: bool) {
	next_index :: proc(index, line_len: int, forward: bool) -> Maybe(int) {
		next := index + 1 if forward else index - 1
		return next if next >= 0 && next < line_len else nil
	}
	project :: proc(label_plane: ^Label_Plane_Projector, point: [2]f32) -> [2]f32 {
		return label_plane_projector_project(label_plane, point).point
	}
	// The distance along the line to `vertex`, 0 for the anchor.
	tile_distance :: proc(self: ^Label_Placer, vertex: Maybe(int)) -> f32 {
		index, ok := vertex.?
		return self.label.tile_distances[index] if ok && index < len(self.label.tile_distances) else 0.0
	}

	offset := self.font_scale * glyph_offset
	offset = offset - self.line_offset.x if flip else offset + self.line_offset.x
	forward := (offset > 0.0) != flip
	angle_offset := (f32(math.PI) if flip else 0.0) + (0.0 if forward else f32(math.PI))
	distance := abs(offset)
	// The path's distance to the left of the line, as the walk faces.
	side := self.line_offset.y if forward else -self.line_offset.y

	step: Walk_Step
	steps := self.forward_steps if forward else self.backward_steps
	if len(steps) > 0 && walk_step_path_end(&steps[len(steps) - 1]) > distance {
		// The first step that ends past `distance`: the ends ascend, and the
		// last one is past it.
		low, high := 0, len(steps) - 1
		for low < high {
			middle := low + (high - low) / 2
			if walk_step_path_end(&steps[middle]) <= distance {
				low = middle + 1
			} else {
				high = middle
			}
		}
		step = steps[low]
	} else {
		line := self.label.line
		current_tile: [2]f32
		next_vertex: Maybe(int)
		if len(steps) > 0 {
			step = steps[len(steps) - 1]
			index := step.current_vertex.? or_return
			current_tile = ([2]f32)(line[index])
			next_vertex = next_index(index, len(line), forward)
		} else {
			first := self.label.segment + 1 if forward else self.label.segment
			step = {
				prev    = self.anchor,
				current = self.anchor,
			}
			current_tile = self.label.anchor
			next_vertex = first if first < len(line) else nil
		}

		// Once a vertex is behind the camera, its truncated endpoint
		// depends on `distance` and must not be reused for other glyphs.
		cacheable := true
		label_plane := self.label_plane
		for walk_step_path_end(&step) <= distance {
			index := next_vertex.? or_return
			next_vertex = next_index(index, len(line), forward)
			prev_tile := current_tile
			current_tile = ([2]f32)(line[index])
			prev := step.current
			distance_to_prev := walk_step_path_end(&step)
			start_extension := step.end_extension

			projected := project_vertex(label_plane, line, self.projections, index)
			self.occluded |= projected.occluded
			current: [2]f32
			if projected.camera_distance > 0.0 {
				current = projected.point
			} else {
				cacheable = false
				// Behind the camera, the vertex has no projection. A point
				// far enough along the segment for the glyph stands in.
				min_length := support.max_num(distance - distance_to_prev - start_extension, 0.0) + 1.0
				current = project_truncated_segment(prev_tile, current_tile, prev, min_length, project, label_plane)
			}
			segment_length := linalg.distance(prev, current)
			// A truncated segment ends past the glyph, before any join.
			end_extension: f32
			if next, has_next := next_vertex.?; has_next && side != 0.0 && cacheable {
				next_projected := project_vertex(label_plane, line, self.projections, next)
				next_point: [2]f32
				if next_projected.camera_distance > 0.0 {
					next_point = next_projected.point
				} else {
					// The next segment's direction, toward a point that
					// limits the join only by this segment's length.
					next_point = project_truncated_segment(
						current_tile,
						([2]f32)(line[next]),
						current,
						segment_length,
						project,
						label_plane,
					)
				}
				end_extension = join_extension(prev, current, next_point, side)
			}
			step = {
				prev             = prev,
				current          = current,
				prev_vertex      = step.current_vertex,
				current_vertex   = index,
				distance_to_prev = distance_to_prev,
				path_length      = support.max_num(segment_length + start_extension + end_extension, 0.0),
				segment_length   = segment_length,
				start_extension  = start_extension,
				end_extension    = end_extension,
			}
			if cacheable {
				append(steps, step)
			}
		}
	}

	// Along the segment from its start, to beside the glyph.
	along_segment := distance - step.distance_to_prev - step.start_extension
	direction := step.current - step.prev
	t := along_segment / step.segment_length
	point := step.prev + direction * t + glam.vec2_perp(direction) * (side / step.segment_length)
	prev_tile_distance := tile_distance(self, step.prev_vertex)
	// Where the glyph is along the line, at the fraction of its segment
	// it is beside in the label plane, which the path's height follows.
	t = support.clamp_nan(t, 0.0, 1.0)
	along_line := prev_tile_distance + (tile_distance(self, step.current_vertex) - prev_tile_distance) * t
	glyph = {
		point = point,
		height = label_placer_line_height(self, along_line if forward else -along_line),
		angle = angle_offset + support.atan2(direction.y, direction.x),
		tile_distance = {
			prev_tile_distance = prev_tile_distance,
			last_segment_viewport_distance = support.min_num(support.max_num(along_segment, 0.0), step.segment_length),
		},
	}
	return glyph, true
}

// The label's first and last glyphs; `ok` is false where either doesn't
// fit, or the line is behind the globe's horizon.
@(private)
label_placer_first_and_last_glyph :: proc(self: ^Label_Placer, flip: bool) -> (first, last: Placed_Glyph, ok: bool) {
	offsets := self.label.glyph_offsets
	if len(offsets) == 0 {
		return {}, {}, false
	}
	first = label_placer_glyph_at(self, offsets[0], flip) or_return
	last = label_placer_glyph_at(self, offsets[len(offsets) - 1], flip) or_return
	return first, last, !self.occluded
}

// The label placed at its outer ungrouped glyph centers `span`, the first and
// the last, along its line; `ok` is false where either doesn't fit, or the line
// is behind the globe's horizon. The same as
// `label_placer_first_and_last_glyph` for ungrouped runs; for grouped ones,
// such as joined Arabic, it reaches past the shared group anchors.
@(private)
label_placer_collision_span :: proc(self: ^Label_Placer, span: [2]f32) -> (first, last: Placed_Glyph, ok: bool) {
	if len(self.label.glyph_offsets) == 0 {
		return {}, {}, false
	}
	first = label_placer_glyph_at(self, span[0], false) or_return
	last = label_placer_glyph_at(self, span[1], false) or_return
	return first, last, !self.occluded
}

// Places the label's end glyphs in one direction; with `keep_upright` and
// `!flip`, rejects a label that reads upside down or should switch to its
// vertical glyphs.
@(private = "file", require_results)
label_placer_place_ends :: proc(
	self: ^Label_Placer,
	flip: bool,
	keep_upright: bool,
) -> (
	placement: Line_Placement,
	err: Unplaced,
) {
	check_upright := keep_upright && !flip
	offsets := self.label.glyph_offsets
	switch len(offsets) {
	case 0:
		// A label of glyphs that are all 0x0 has no vertices.
		return Line_Placement_Empty{}, .None
	case 1:
		if check_upright {
			label_placer_check_segment_upright(self) or_return
		}
		glyph, placed := label_placer_glyph_at(self, offsets[0], flip)
		if !placed || self.occluded {
			return {}, .Not_Enough_Room
		}
		return Line_Placement_Single{glyph = glyph, flip = flip}, .None
	case:
		first, last, placed := label_placer_first_and_last_glyph(self, flip)
		if !placed {
			return {}, .Not_Enough_Room
		}
		if check_upright {
			if abs(offsets[0] - offsets[len(offsets) - 1]) < 1e-4 {
				label_placer_check_segment_upright(self) or_return
			} else {
				first_clip := label_plane_projector_to_clip_space(self.label_plane, first.point, first.height)
				last_clip := label_plane_projector_to_clip_space(self.label_plane, last.point, last.height)
				label_placer_check_upright(self, first_clip, last_clip) or_return
			}
		}
		return Line_Placement_Span{first = first, last = last, flip = flip}, .None
	}
}

// Decides whether the label lays out unflipped or flipped to stay
// upright, and places its end glyphs. Returns
// `Line_Unplaced.Use_Vertical` when `keep_upright` and a label with
// both writing modes sits on a steep line.
@(private, require_results)
label_placer_orient :: proc(
	self: ^Label_Placer,
	keep_upright: bool,
) -> (
	placement: Line_Placement,
	err: Line_Unplaced,
) {
	unplaced: Unplaced
	placement, unplaced = label_placer_place_ends(self, false, keep_upright)
	switch unplaced {
	case .None:
	case .Needs_Flipping:
		placement, unplaced = label_placer_place_ends(self, true, false)
		if unplaced != .None {
			return placement, .Not_Enough_Room
		}
	case .Use_Vertical:
		return placement, .Use_Vertical
	case .Not_Enough_Room:
		return placement, .Not_Enough_Room
	}
	return placement, .None
}

// Writes the vertices of the label's glyphs into `out`, one quad for each,
// turned to follow the line where `rotate_to_line`, flipping if `keep_upright`
// finds the unflipped label upside down. Returns how the label reads now; nil
// without glyphs.
@(private = "file", require_results)
label_placer_place_glyphs :: proc(
	self: ^Label_Placer,
	keep_upright: bool,
	rotate_to_line: bool,
	out: [][4]Symbol_Dynamic_Layout_Vertex,
) -> (
	orientation: Maybe(Line_Orientation),
	err: Line_Unplaced,
) {
	write :: proc(glyph: Placed_Glyph, rotate_to_line: bool, quad: ^[4]Symbol_Dynamic_Layout_Vertex) {
		angle := glyph.angle if rotate_to_line else 0.0
		quad^ = symbol_bucket_dynamic_layout_attributes(glyph.point, angle, glyph.height)
	}
	placement := label_placer_orient(self, keep_upright) or_return
	flip: bool
	switch placed in placement {
	case Line_Placement_Empty:
		return nil, .None
	case Line_Placement_Single:
		write(placed.glyph, rotate_to_line, &out[0])
		flip = placed.flip
	case Line_Placement_Span:
		write(placed.first, rotate_to_line, &out[0])
		if offsets := self.label.glyph_offsets; len(offsets) >= 2 {
			for offset, i in offsets[1:len(offsets) - 1] {
				// Between two glyphs that fit, every glyph fits; one that
				// rounding puts off the line is hidden.
				hidden := Placed_Glyph {
					point = math.NEG_INF_F32,
				}
				glyph := label_placer_glyph_at(self, offset, placed.flip) or_else hidden
				write(glyph, rotate_to_line, &out[i + 1])
			}
		}
		write(placed.last, rotate_to_line, &out[len(out) - 1])
		flip = placed.flip
	}
	tangent, has_tangent := projection_line_label_tangent(&self.label)
	if !has_tangent {
		return nil, .None
	}
	return Line_Orientation {
			direction = -tangent if flip else tangent,
			vertical = self.label.writing_modes == .Vertical,
		},
		.None
}

// Checks the orientation of a label whose glyphs all stand at one place
// against its segment's direction on screen.
@(private = "file", require_results)
label_placer_check_segment_upright :: proc(self: ^Label_Placer) -> Unplaced {
	to_clip :: proc(label_plane: ^Label_Plane_Projector, p: [2]f32) -> [2]f32 {
		return label_plane_projector_to_clip_space_from_tile(label_plane, p).point
	}
	label_plane := self.label_plane
	anchor := to_clip(label_plane, self.label.anchor)
	if self.label.segment + 1 >= len(self.label.line) {
		return .Not_Enough_Room
	}
	end_tile := ([2]f32)(self.label.line[self.label.segment + 1])
	end := label_plane_projector_to_clip_space_from_tile(label_plane, end_tile)
	// The anchor is in view, but the segment's end may be behind the
	// camera, where any point closer along the segment gives its
	// direction.
	end_point: [2]f32
	if end.camera_distance > 0.0 {
		end_point = end.point
	} else {
		end_point = project_truncated_segment(self.label.anchor, end_tile, anchor, 1.0, to_clip, label_plane)
	}
	return label_placer_check_upright(self, anchor, end_point)
}

// Checks the orientation of the label running from `first` to `last`
// in clip space. A label that has vertical glyphs too uses them where
// the line is steep, keeping its mode near the diagonal. Only the
// horizontal run decides. The two project slightly differently, so deciding
// each for itself could show both or neither.
@(private = "file", require_results)
label_placer_check_upright :: proc(self: ^Label_Placer, first: [2]f32, last: [2]f32) -> Unplaced {
	if self.label.writing_modes == .Both {
		aspect_ratio := self.label_plane.viewport.x / self.label_plane.viewport.y
		rise := abs(last.y - first.y)
		run := abs(last.x - first.x) * aspect_ratio
		if projection_line_label_use_vertical(&self.label, rise, run) {
			return .Use_Vertical
		}
	}
	upside_down := projection_line_label_needs_flip(&self.label, last - first, self.label_plane.viewport)
	return .Needs_Flipping if upside_down else .None
}

// The point `min_length` along the segment from `prev_tile` toward
// `current_tile`, projected by `project`, when `current_tile` has no
// projection: the direction comes from a point one tile unit back from
// `prev_tile`, which projects as `prev`.
@(private = "file")
project_truncated_segment :: proc(
	prev_tile: [2]f32,
	current_tile: [2]f32,
	prev: [2]f32,
	min_length: f32,
	$project: proc(label_plane: ^Label_Plane_Projector, point: [2]f32) -> [2]f32,
	label_plane: ^Label_Plane_Projector,
) -> [2]f32 {
	unit_back := project(label_plane, prev_tile + glam.vec2_normalize_or_zero(prev_tile - current_tile))
	unit_segment := prev - unit_back
	return prev + unit_segment * (min_length / linalg.length(unit_segment))
}

// `line[index]` in the label plane, projected once per label.
@(private = "file")
project_vertex :: proc(
	label_plane: ^Label_Plane_Projector,
	line: []mln_style.Geometry_Coordinate,
	projections: []Maybe(Projected_Point),
	index: int,
) -> Projected_Point {
	if projected, ok := projections[index].?; ok {
		return projected
	}
	projected := label_plane_projector_project(label_plane, ([2]f32)(line[index]))
	projections[index] = projected
	return projected
}

// How far past `current` the line offset `side` to the left of the segment
// from `prev` meets the line offset to the left of the next segment, toward
// `next`: negative where it meets before `current`, on the inside of a turn.
// Zero where they meet farther from `current` than either segment is long,
// or don't meet, where the line turns back on itself.
@(private = "file")
join_extension :: proc(prev: [2]f32, current: [2]f32, next: [2]f32, side: f32) -> f32 {
	incoming, outgoing := current - prev, next - current
	incoming_direction, outgoing_direction :=
		glam.vec2_normalize_or_zero(incoming), glam.vec2_normalize_or_zero(outgoing)
	// `side` times the tangent of half the turn's angle.
	extension :=
		-side *
		linalg.cross(incoming_direction, outgoing_direction) /
		(1.0 + linalg.dot(incoming_direction, outgoing_direction))
	limit := support.min_num(linalg.length(incoming), linalg.length(outgoing))
	return extension if abs(extension) <= limit else 0.0
}

// How line labels align with the map.
@(private)
Line_Label_Alignment :: struct {
	// The rotation is `.Map` where glyphs turn to follow the line, and
	// `.Viewport` where they stay level with the viewport
	// (`text-rotation-alignment: viewport-glyph`).
	glyphs:       Label_Alignment,
	keep_upright: bool,
}

// The last visible run's reading direction in tile coordinates and its writing
// mode.
@(private)
Line_Orientation :: struct {
	direction: [2]f32,
	vertical:  bool,
}

// Tangent of the five-degree margin around each orientation boundary.
@(private = "file")
TAN_MARGIN :: f32(0.087_488_666)

// Orientations by the cross-tile ids of their symbols.
@(private)
Line_Orientations :: map[u32]Line_Orientation

// How the label of the symbol `id` last read; nil where it isn't known.
@(private, require_results)
line_orientations_get :: proc(self: ^Line_Orientations, id: u32) -> Maybe(Line_Orientation) {
	orientation, ok := self[id]
	return orientation if ok else nil
}

// The orientations of line labels that can turn over.
//
// Stack-built; never stored.
@(private)
Line_History :: struct {
	// Each symbol's cross-tile id; 0 for one that doesn't show.
	ids:          []u32, // Borrowed: valid during the `reproject_line_labels` call.
	orientations: ^Line_Orientations, // Borrowed: valid during the `reproject_line_labels` call.
	// Whether the labels are those that own their orientations, and set them.
	leader:       bool,
}

// How a tile's line labels project onto the label plane.
//
// Stack-built; never stored.
@(private)
Line_Label_Projection :: struct {
	projector:   ^mln_engine.Tile_Projector, // Borrowed: valid during the `reproject_line_labels` call.
	heights:     Symbol_Heights,
	size_binder: ^Symbol_Size_Binder, // Borrowed: valid during the `reproject_line_labels` call.
	translation: [2]f32,
	alignment:   Line_Label_Alignment,
	// nil where labels don't keep their orientations.
	history:     Maybe(Line_History),
}

// What `reproject_line_labels` did.
@(private)
Line_Reproject_Result :: struct {
	// Whether a run that follows its line shows on screen.
	any_line_drawn: bool,
	// Whether it wrote any vertex.
	changed:        bool,
}

// Writes the `vertex_count` vertices of each glyph of the line labels
// `symbols` into `vertices`, placed along their lines by `projection`. A symbol
// whose flag in `follows_line` is unset draws at its anchor; one past the flags'
// end follows its line. The leader's labels leave their orientations in the
// projection's history.
//
// With `visible_runs`, the indices of the symbols that aren't hidden, and
// `vertices` already of the same hidden symbols, it writes only those, in place:
// the hidden ones are hidden there already, as is one that was off screen.
//
// Borrows every argument.
@(private)
reproject_line_labels :: proc(
	vertices: ^[dynamic]Symbol_Dynamic_Layout_Vertex,
	vertex_count: int,
	symbols: []Placed_Symbol,
	hidden: []bool,
	visible_runs: Maybe([]u32),
	pools: ^Placed_Symbol_Pools,
	projection: ^Line_Label_Projection,
	scratch: ^Line_Placer_Scratch,
	follows_line: []bool,
) -> (
	result: Line_Reproject_Result,
) {
	tile_projector := projection.projector
	heights := projection.heights
	translation := projection.translation
	alignment := projection.alignment
	history, _ := projection.history.? // The zero value has no ids.
	view := tile_projector.view
	zoom := f32(mln_engine.view_zoom(view))
	sizes := symbol_size_binder_evaluate_for_zoom(projection.size_binder, mln_engine.view_zoom(view))
	viewport := mln_engine.view_size(view)
	camera_to_center := f32(mln_engine.view_camera_to_center_distance(view))
	// Labels whose anchors are more than 256 pixels off screen don't show.
	clip_extent := 256.0 / [2]f64{f64(viewport.width), f64(viewport.height)} * 2.0 + 1.0

	pixels_to_tile_units := mln_engine.unwrapped_tile_id_pixels_to_tile_units(tile_projector.tile_id, 1.0, zoom)
	label_plane := label_plane_projector_make(
		tile_projector,
		heights,
		alignment.glyphs,
		pixels_to_tile_units,
		translation,
	)
	placer := Line_Placer {
		label_plane = &label_plane,
		scratch     = scratch,
	}

	runs, in_place := visible_runs.?
	in_place &&= len(vertices) == vertex_count
	if !in_place {
		clear(vertices)
		append_copies(vertices, vertex_count, hidden_vertex)
		result.changed = true
	}
	quads := slice.reinterpret([][4]Symbol_Dynamic_Layout_Vertex, vertices[:])
	// A label's vertical glyphs come right after its horizontal ones, and
	// show only when those find the line steep.
	show_vertical_run := -1
	count := len(runs) if in_place else len(symbols)
	for i in 0 ..< count {
		index := int(runs[i]) if in_place else i
		if index >= len(symbols) {
			continue
		}
		symbol := &symbols[index]
		run_quads := pool_range_of(symbol.glyph_offsets, quads)
		if index < len(follows_line) && !follows_line[index] {
			if !in_place {
				slice.fill(run_quads, symbol_bucket_dynamic_layout_attributes(symbol.anchor_point, 0.0, 0.0))
			}
			continue
		}
		vertical_shows := show_vertical_run == index
		if (index < len(hidden) && hidden[index]) || (symbol.writing_modes == .Vertical && !vertical_shows) {
			if in_place {
				result.changed |= hide_quads_if_finite(run_quads)
			}
			continue
		}

		tile_anchor := ([2]f64)(symbol.anchor_point)
		elevation := f64(symbol_heights_at(&heights, symbol.anchor_point, 0.0))
		anchor := mln_engine.tile_projector_project(tile_projector, &tile_anchor, elevation)
		viewport_clipped := false
		if alignment.glyphs.pitch == .Viewport {
			drawn := anchor
			if translation != {} {
				translated := ([2]f64)(symbol.anchor_point + translation)
				drawn = mln_engine.tile_projector_project(tile_projector, &translated, elevation)
			}
			viewport_clipped = mln_engine.tile_projector_is_behind_camera_or_horizon(tile_projector, &drawn)
		}
		if (alignment.glyphs.pitch == .Map && anchor.occluded) ||
		   viewport_clipped ||
		   !(abs(anchor.point.x) <= clip_extent.x && abs(anchor.point.y) <= clip_extent.y) {
			if in_place {
				result.changed |= hide_quads_if_finite(run_quads)
			}
			continue
		}

		font_size := drawn_font_size(
			evaluate_size_for_feature(&sizes, symbol),
			alignment.glyphs.pitch,
			f32(anchor.signed_distance_from_camera),
			camera_to_center,
		)
		if alignment.glyphs.pitch == .Map {
			font_size *= f32(mln_engine.tile_projector_map_aligned_scale_at(tile_projector, &tile_anchor))
		}

		line := projection_line_label_make(symbol, pools)
		id := history.ids[index] if index < len(history.ids) else 0
		if id != 0 {
			line.previous = line_orientations_get(history.orientations, id)
		}
		label := line_placer_begin(&placer, line, font_size)
		placed, unplaced := label_placer_place_glyphs(
			&label,
			alignment.keep_upright,
			alignment.glyphs.rotation == .Map,
			run_quads,
		)
		if unplaced != .None {
			if unplaced == .Use_Vertical {
				show_vertical_run = index + 1
			}
			if in_place {
				result.changed |= hide_quads_if_finite(run_quads)
			}
			continue
		}
		if len(run_quads) != 0 {
			result = {
				any_line_drawn = true,
				changed        = true,
			}
		}
		// Only the visible leader owns the orientation. Translated layers
		// sharing this placement must not overwrite it.
		if orientation, ok := placed.?; ok && id != 0 && history.leader {
			history.orientations[id] = orientation
		}
	}
	return result
}

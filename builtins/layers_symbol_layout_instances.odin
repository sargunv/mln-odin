package mln_builtins

import "base:runtime"
import "core:math"
import "core:math/linalg"
import "core:slice"
import "core:unicode/utf8"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// What the symbols of one feature share: its shapes, and how its quads and
// collision boxes are laid out. Stack-built; free what it owns with
// `feature_symbols_destroy`.
@(private = "file")
Feature_Symbols :: struct {
	shaped:                   ^Shaped_Feature, // Borrowed: valid while the feature's symbols are added.
	// The icon fitted to the vertical text; nil without one.
	vertical_icon:            ^mln_engine.Positioned_Icon, // Borrowed: valid while the feature's symbols are added.
	icons:                    ^mln_engine.Image_Positions, // Borrowed: valid while the feature's symbols are added.
	text_placement:           mln_style.Symbol_Placement_Type,
	text_rotation_alignment:  mln_style.Text_Rotation_Alignment_Type,
	text_rotate:              f32,
	icon_rotate:              f32,
	icon_rotation:            Alignment,
	has_icon_text_fit:        bool,
	allow_vertical_placement: bool,
	overscaling:              f32,
	text_box_scale:           f32,
	text_padding:             f32,
	icon_box_scale:           f32,
	icon_padding:             mln_style.Padding,
	height_offset:            f32,
	indexed_feature:          mln_engine.Indexed_Subfeature, // Owned.
	key:                      string, // Borrowed: valid while the feature's symbols are added.
	feature_index:            int,
	data_feature_index:       int,
}

@(private = "file")
feature_symbols_destroy :: proc(self: ^Feature_Symbols) {
	mln_engine.indexed_subfeature_destroy(&self.indexed_feature)
	self^ = {}
}

// The quads of the feature's symbols along `line`, which it takes ownership
// of: a new strong reference, from `allocator`; release it with
// `support.arc_release`.
@(private = "file", require_results)
feature_symbols_quads :: proc(
	self: ^Feature_Symbols,
	line: mln_style.Geometry_Coordinates,
	allocator := context.allocator,
) -> ^Symbol_Quad_Set {
	glyphs :: proc(
		self: ^Feature_Symbols,
		shaping: ^mln_engine.Shaping,
		allocator: runtime.Allocator,
	) -> Symbol_Quads {
		return glyph_quads(
			shaping,
			self.shaped.text_offset,
			self.text_rotate,
			self.text_rotation_alignment,
			self.text_placement,
			self.icons,
			self.allow_vertical_placement,
			allocator,
		)
	}
	icon :: proc(
		self: ^Feature_Symbols,
		icon: ^mln_engine.Positioned_Icon,
		allocator: runtime.Allocator,
	) -> Symbol_Quads {
		return icon_quads(icon, self.shaped.icon_size, self.icon_rotate, self.has_icon_text_fit, allocator)
	}

	text := &self.shaped.text
	quads := Symbol_Quad_Set {
		line        = line,
		single_line = text.single_line,
	}
	if text.single_line {
		if shaping := shaped_text_orientations_any_horizontal(text); shaping != nil {
			quads.horizontal[int(Justification.Right)] = glyphs(self, shaping, allocator)
		}
	} else {
		for justification in JUSTIFICATION_ALL {
			shaping := &text.horizontal[int(justification)]
			if !mln_engine.shaping_is_empty(shaping) {
				quads.horizontal[int(justification)] = glyphs(self, shaping, allocator)
			}
		}
	}
	if !mln_engine.shaping_is_empty(&text.vertical) {
		quads.vertical = glyphs(self, &text.vertical, allocator)
	}
	if shaped_icon, ok := &self.shaped.icon.?; ok {
		quads.icon = icon(self, shaped_icon, allocator)
		if self.vertical_icon != nil {
			quads.vertical_icon = icon(self, self.vertical_icon, allocator)
		}
	}
	return support.arc_create(quads, symbol_quad_set_destroy, allocator)
}

// The feature's symbol at `anchor`, whose collision boxes and key go to
// `pools`. Takes ownership of the reference `quads`. Returns memory from
// `allocator`; free it with `laid_out_symbol_destroy`.
@(private = "file", require_results)
feature_symbols_symbol :: proc(
	self: ^Feature_Symbols,
	anchor: Anchor,
	quads: ^Symbol_Quad_Set,
	pools: ^Symbol_Instance_Pools,
	allocator := context.allocator,
) -> Laid_Out_Symbol {
	// Vertical text turns its boxes a quarter.
	VERTICAL_ROTATION :: f32(90.0)
	text_feature :: proc(
		self: ^Feature_Symbols,
		anchor: ^Anchor,
		quads: ^Symbol_Quad_Set,
		shaping: ^mln_engine.Shaping,
		rotate: f32,
		boxes: ^[dynamic]Collision_Box,
	) -> Collision_Feature {
		along_line: Maybe(Along_Line)
		if self.text_placement != .Point {
			along_line = Along_Line {
				line        = quads.line[:],
				overscaling = self.overscaling,
				offset      = self.shaped.text_offset,
			}
		}
		layout := Box_Layout {
			scale   = self.text_box_scale,
			padding = mln_style.padding_uniform(self.text_padding),
			rotate  = rotate,
		}
		return collision_feature_make_text(anchor, shaping, along_line, &layout, &self.indexed_feature, boxes)
	}
	icon_feature :: proc(
		self: ^Feature_Symbols,
		anchor: ^Anchor,
		icon: ^mln_engine.Positioned_Icon,
		rotate: f32,
		boxes: ^[dynamic]Collision_Box,
	) -> Collision_Feature {
		layout := Box_Layout {
			scale   = self.icon_box_scale,
			padding = self.icon_padding,
			rotate  = rotate,
		}
		return collision_feature_make_icon(anchor, icon, &layout, &self.indexed_feature, boxes)
	}

	anchor := anchor
	boxes := &pools.collision_boxes
	text := &self.shaped.text
	vertical := self.allow_vertical_placement && !mln_engine.shaping_is_empty(&text.vertical)
	text_part: Maybe(Text_Part)
	if symbol_quad_set_has_text(quads) {
		part := Text_Part {
			box_scale = self.text_box_scale,
		}
		part.collision = text_feature(
			self,
			&anchor,
			quads,
			shaped_text_orientations_any(text),
			self.text_rotate,
			boxes,
		)
		if vertical {
			part.vertical_collision = text_feature(
				self,
				&anchor,
				quads,
				&text.vertical,
				self.text_rotate + VERTICAL_ROTATION,
				boxes,
			)
		}
		if variable_anchors, ok := &self.shaped.variable_anchors.?; ok {
			part.variable_anchors = mln_style.variable_anchor_offset_collection_clone(variable_anchors, allocator)
		}
		text_part = part
	}
	icon_part: Maybe(Icon_Part)
	if icon, ok := &self.shaped.icon.?; ok {
		part := Icon_Part {
			sdf      = icon.image.sdf,
			rotation = self.icon_rotation,
		}
		part.collision = icon_feature(self, &anchor, icon, self.icon_rotate, boxes)
		if self.vertical_icon != nil && vertical {
			part.vertical_collision = icon_feature(
				self,
				&anchor,
				self.vertical_icon,
				self.icon_rotate + VERTICAL_ROTATION,
				boxes,
			)
		}
		icon_part = part
	}
	return {
		symbol = {
			anchor = anchor,
			key = pool_range_extend(&pools.keys, transmute([]u8)self.key),
			data_feature_index = self.data_feature_index,
			height_offset = self.height_offset,
			text = text_part,
			icon = icon_part,
		},
		quads = quads,
		feature = self.feature_index,
		text_offset = self.shaped.text_offset,
		icon_offset = self.shaped.icon_offset,
	}
}

// Adds the symbols of `feature`, the layout's feature `feature_index`,
// at each of its anchors. Takes ownership of `shaped`.
@(private)
symbol_layout_add_feature :: proc(
	self: ^Symbol_Layout,
	feature_index: int,
	feature: ^Symbol_Feature,
	shaped: Shaped_Feature,
	icons: ^mln_engine.Image_Positions,
) {
	GLYPH_SIZE :: f32(24.0)
	shaped := shaped
	defer shaped_feature_destroy(&shaped)
	layout := &self.layout.symbol_layout_properties
	cx := feature_context(self.zoom, feature, &self.canonical_id, &self.world)

	// A text size from a high zoom level, the same for every zoom, so
	// that labels keep their anchors as the map zooms.
	high_zoom := feature_context(18.0, feature, &self.canonical_id, &self.world)
	text_max_size := evaluate_size(&self.text_size, &high_zoom, mln_style.SYMBOL_LAYOUT_PROPERTIES_DEFAULT_TEXT_SIZE)
	text_max_box_scale := self.tile_pixel_ratio * text_max_size / GLYPH_SIZE
	symbol_spacing := self.tile_pixel_ratio * support.max_num(mln_style.evaluated_uniform(&layout.symbol_spacing), 1.0)
	text_max_angle := math.to_radians(mln_style.evaluated_uniform(&layout.text_max_angle))
	placement := mln_style.evaluated_uniform(&layout.symbol_placement)
	text_rotation_alignment := mln_style.evaluated_uniform(&layout.text_rotation_alignment)
	text_placement := mln_style.Symbol_Placement_Type.Point if text_rotation_alignment == .Viewport else placement

	icon_text_fit := mln_style.evaluated_uniform(&layout.icon_text_fit)
	has_icon_text_fit := icon_text_fit != .None
	font_scale := shaped.text_size / GLYPH_SIZE
	shaped_icon, has_icon := &shaped.icon.?
	vertical_icon: Maybe(mln_engine.Positioned_Icon)
	defer if icon, ok := &vertical_icon.?; ok {
		mln_engine.positioned_icon_destroy(icon)
	}
	if has_icon && has_icon_text_fit {
		icon_text_fit_padding := mln_style.evaluated_uniform(&layout.icon_text_fit_padding)
		icon_offset, icon_size := shaped.icon_offset, shaped.icon_size
		if self.allow_vertical_placement && !mln_engine.shaping_is_empty(&shaped.text.vertical) {
			vertical := mln_engine.positioned_icon_clone(shaped_icon)
			mln_engine.positioned_icon_fit_to_text(
				&vertical,
				&shaped.text.vertical,
				icon_text_fit,
				icon_text_fit_padding,
				icon_offset,
				font_scale,
				icon_size,
			)
			vertical_icon = vertical
		}
		if text := shaped_text_orientations_any_horizontal(&shaped.text); text != nil {
			mln_engine.positioned_icon_fit_to_text(
				shaped_icon,
				text,
				icon_text_fit,
				icon_text_fit_padding,
				icon_offset,
				font_scale,
				icon_size,
			)
		}
	}

	icon_rotate: f32
	icon_rotation_alignment := mln_style.SYMBOL_LAYOUT_PROPERTIES_DEFAULT_ICON_ROTATION_ALIGNMENT
	icon_padding := mln_style.padding_uniform(0.0)
	if has_icon {
		icon_rotate = mln_style.evaluated_evaluate(&layout.icon_rotate, &cx)
		icon_rotation_alignment = mln_style.evaluated_evaluate(&layout.icon_rotation_alignment, &cx)
		icon_padding = mln_style.padding_mul(
			mln_style.evaluated_evaluate(&layout.icon_padding, &cx),
			self.tile_pixel_ratio,
		)
	}
	text_rotate: f32
	if shaped_text_orientations_any_horizontal(&shaped.text) != nil ||
	   !mln_engine.shaping_is_empty(&shaped.text.vertical) {
		text_rotate = mln_style.evaluated_evaluate(&layout.text_rotate, &cx)
	}
	// The spec raises only point-placed symbols.
	height_offset: f32
	if placement == .Point {
		height_offset = mln_style.evaluated_evaluate(&layout.symbol_height_offset, &cx)
	}

	formatted_text, has_text := &feature.formatted_text.?
	key: string
	if has_text {
		key = utf8.runes_to_string(mln_engine.tagged_string_logical_text(formatted_text))
	}
	defer delete(key)
	vertical, _ := &vertical_icon.?
	symbols := Feature_Symbols {
		shaped = &shaped,
		vertical_icon = vertical,
		icons = icons,
		text_placement = text_placement,
		text_rotation_alignment = text_rotation_alignment,
		text_rotate = text_rotate,
		icon_rotate = icon_rotate,
		icon_rotation = icon_rotation(icon_rotation_alignment, placement),
		has_icon_text_fit = has_icon_text_fit,
		allow_vertical_placement = self.allow_vertical_placement,
		overscaling = self.overscaling,
		text_box_scale = self.tile_pixel_ratio * font_scale,
		text_padding = mln_style.evaluated_uniform(&layout.text_padding) * self.tile_pixel_ratio,
		icon_box_scale = self.tile_pixel_ratio * shaped.icon_size,
		icon_padding = icon_padding,
		height_offset = height_offset,
		indexed_feature = {
			index = feature.index,
			source_layer_name = support.arc_clone(self.source_layer_name),
			bucket_leader_id = support.arc_clone(self.bucket_leader_id),
			sort_index = len(self.symbols),
			overlap_mode = .Never,
		},
		key = key,
		feature_index = feature_index,
		data_feature_index = feature.index,
	}
	defer feature_symbols_destroy(&symbols)

	text_shaping := &shaped.text.vertical
	if mln_engine.shaping_is_empty(text_shaping) {
		text_shaping = shaped_text_orientations_any_horizontal(&shaped.text)
	}
	line_label := Anchors_Line_Label {
		text_width = mln_engine.glyph_bounds_width(&text_shaping.bounds) if text_shaping != nil else 0.0,
		icon_width = mln_engine.glyph_bounds_width(&shaped_icon.bounds) if has_icon else 0.0,
		glyph_size = GLYPH_SIZE,
		box_scale  = text_max_box_scale,
	}

	if cut, ok := self.cut.?; feature.in_ancestor_units && ok {
		if symbol_layout_add_whole_feature(
			self,
			cut,
			&symbols,
			feature,
			placement,
			&line_label,
			symbol_spacing,
			text_max_angle,
			key,
		) {
			return
		}
	}

	EXTENT :: i16(mln_style.EXTENT)
	geometry := &feature.geometry
	switch placement {
	case .Line:
		clipped := clip_lines(geometry, 0, 0, EXTENT, EXTENT)
		defer mln_style.tile_feature_geometry_collection_destroy(&clipped)
		for line in clipped.rings {
			anchors := line_anchors(line[:], &line_label, symbol_spacing, text_max_angle, self.overscaling)
			defer delete(anchors, context.allocator)
			quads := feature_symbols_quads(&symbols, slice.clone_to_dynamic(line[:], self.allocator), self.allocator)
			defer support.arc_release(quads)
			for &anchor in anchors {
				too_close := has_text && symbol_layout_anchor_is_too_close(self, key, symbol_spacing / 2.0, &anchor)
				if !too_close {
					symbol_layout_add_symbol_instance(self, &symbols, feature, anchor, quads)
				}
			}
		}
	case .Line_Center:
		// Each line takes a label at its center, unclipped; a line of
		// one point takes none.
		for line in geometry.rings {
			if len(line) <= 1 {
				continue
			}
			if anchor, ok := center_anchor(line[:], &line_label, text_max_angle); ok {
				symbol_layout_add_alone(self, &symbols, feature, anchor, line[:])
			}
		}
	case .Point:
		switch feature.feature_type {
		case .Polygon:
			polygons := mln_style.classify_rings(geometry)
			defer polygons_destroy(polygons)
			for &polygon in polygons {
				poi := polygon_pole(&polygon) or_continue
				symbol_layout_add_alone(self, &symbols, feature, {point = ([2]f32)(poi)}, polygon.rings[0][:])
			}
		case .Line_String:
			for line in geometry.rings {
				if len(line) > 0 {
					symbol_layout_add_alone(self, &symbols, feature, {point = ([2]f32)(line[0])}, line[:])
				}
			}
		case .Point:
			for points in geometry.rings {
				for point in points {
					symbol_layout_add_alone(self, &symbols, feature, {point = ([2]f32)(point)}, {point})
				}
			}
		case .Unknown:
		}
	}
}

// The pole of `polygon`, one of `mln_style.classify_rings`, to a pixel, in the
// units of its tile; `ok` is false for an empty one.
@(private = "file", require_results)
polygon_pole :: proc(polygon: ^mln_style.Tile_Feature_Geometry_Collection) -> (pole: [2]f64, ok: bool) {
	rings := make([dynamic][dynamic][2]f64, 0, len(polygon.rings))
	defer {
		for ring in rings {
			delete(ring)
		}
		delete(rings)
	}
	for ring in polygon.rings {
		points := make([dynamic][2]f64, 0, len(ring))
		for p in ring {
			append(&points, ([2]f64)(p))
		}
		append(&rings, points)
	}
	return polylabel(rings[:], f64(mln_style.EXTENT) / mln_style.TILE_SIZE_D)
}

// Frees what `mln_style.classify_rings` returned from `context.allocator`.
@(private = "file")
polygons_destroy :: proc(polygons: []mln_style.Tile_Feature_Geometry_Collection) {
	support.destroy_all(polygons[:], mln_style.tile_feature_geometry_collection_destroy)
	delete(polygons, context.allocator)
}

// Adds `symbols`' symbol at `anchor`, which shares its quads along `line` with
// no other. Copies `line`.
@(private = "file")
symbol_layout_add_alone :: proc(
	self: ^Symbol_Layout,
	symbols: ^Feature_Symbols,
	feature: ^Symbol_Feature,
	anchor: Anchor,
	line: []mln_style.Geometry_Coordinate,
) {
	quads := feature_symbols_quads(symbols, slice.clone_to_dynamic(line, self.allocator), self.allocator)
	defer support.arc_release(quads)
	symbol_layout_add_symbol_instance(self, symbols, feature, anchor, quads)
}

// What `symbol_layout_add_whole_feature` places a feature's symbols with.
// Stack-built; never stored.
@(private = "file")
Whole_Feature :: struct {
	cut:            Cut_Transform,
	// Where the tile keeps the symbols, on each axis.
	keep:           support.Range(f32),
	// How much of a line a label takes on either side of it.
	reach:          f32,
	symbols:        ^Feature_Symbols, // Borrowed: valid while the feature's symbols are added.
	feature:        ^Symbol_Feature, // Borrowed: valid while the feature's symbols are added.
	placement:      mln_style.Symbol_Placement_Type,
	symbol_spacing: f32,
	key:            string, // Borrowed: valid while the feature's symbols are added.
}

// `point`, in the ancestor's units, in the tile's, rounded.
@(private = "file", require_results)
whole_feature_to_tile :: proc(self: ^Whole_Feature, point: [2]f32) -> [2]f32 {
	return glam.vec2_round(cut_transform_to_cut(self.cut, point))
}

// Whether the tile keeps a symbol at `point`, in the ancestor's units.
@(private = "file", require_results)
whole_feature_kept :: proc(self: ^Whole_Feature, point: [2]f32) -> bool {
	p, keep := whole_feature_to_tile(self, point), self.keep
	return keep.start <= p.x && p.x < keep.end && keep.start <= p.y && p.y < keep.end
}

// Adds the symbol at the anchor `found` on `line`, unless it repeats a label
// too close to it.
@(private = "file")
whole_feature_add_along :: proc(
	self: ^Whole_Feature,
	layout: ^Symbol_Layout,
	line: []mln_style.Geometry_Coordinate,
	found: Line_Anchor,
) {
	around, anchor := line_around(
		line,
		found.distance,
		self.reach,
		self.reach,
		found.anchor.angle,
		proc(point: [2]f32, self: ^Whole_Feature) -> [2]f32 {
			return cut_transform_to_cut(self.cut, point)
		},
		self,
		layout.allocator,
	)
	// Labels repeated along a line keep apart from others of the
	// same text; a line's center label doesn't.
	too_close :=
		self.placement == .Line &&
		self.feature.formatted_text != nil &&
		symbol_layout_anchor_is_too_close(layout, self.key, self.symbol_spacing / 2.0, &anchor)
	if too_close {
		delete(around)
		return
	}
	quads := feature_symbols_quads(self.symbols, around, layout.allocator)
	defer support.arc_release(quads)
	symbol_layout_add_symbol_instance(layout, self.symbols, self.feature, anchor, quads)
}

// Adds the symbols of a cut tile's `feature`, whose geometry is whole,
// in the ancestor's units, where a layout of the ancestor would place
// them, if they're in the tile: along its lines, at their centers, or
// in its polygons. A label along a line takes the stretch of the line
// around it, in the tile's units. Returns whether the feature was laid
// out so; a feature that keeps its geometry in the tile wasn't.
@(private = "file", require_results)
symbol_layout_add_whole_feature :: proc(
	self: ^Symbol_Layout,
	cut: Cut_Transform,
	symbols: ^Feature_Symbols,
	feature: ^Symbol_Feature,
	placement: mln_style.Symbol_Placement_Type,
	line_label: ^Anchors_Line_Label,
	symbol_spacing: f32,
	text_max_angle: f32,
	key: string,
) -> bool {
	EXTENT :: f32(mln_style.EXTENT)
	scale := f32(cut.scale)
	// In tile mode the tile keeps the symbols that reach into it, which
	// are no further away than a tile.
	margin := EXTENT if self.mode == .Tile else 0.0
	// The ancestor's layout, at this tile's zoom.
	label := line_label^
	label.box_scale = line_label.box_scale / scale
	// The line around a label: twice its length on either side, and its
	// offset along the line, which holds its glyphs and collision circles
	// at any size it draws at nearby, but no more than a tile.
	// The text's size here may be larger than the one that spaces the
	// anchors, which comes from a high zoom.
	text_box_scale := support.max_num(line_label.box_scale, symbols.text_box_scale) / scale
	text_label := line_label^
	text_label.box_scale = text_box_scale
	text_length := anchors_line_label_length(&text_label)
	icon_length := line_label.icon_width * symbols.icon_box_scale / scale
	text_offset := abs(symbols.shaped.text_offset[0]) * text_box_scale
	icon_offset := abs(symbols.shaped.icon_offset[0]) * symbols.icon_box_scale / scale
	reach := support.min_num(
		2.0 * support.max_num(text_length, icon_length) + support.max_num(text_offset, icon_offset),
		EXTENT / scale,
	)
	whole := Whole_Feature {
		cut            = cut,
		keep           = {-margin, EXTENT + margin},
		reach          = reach,
		symbols        = symbols,
		feature        = feature,
		placement      = placement,
		symbol_spacing = symbol_spacing,
		key            = key,
	}
	geometry := &feature.geometry
	switch placement {
	case .Line:
		clipped := clip_lines(geometry, 0, 0, i16(mln_style.EXTENT), i16(mln_style.EXTENT))
		defer mln_style.tile_feature_geometry_collection_destroy(&clipped)
		for line in clipped.rings {
			spacing := symbol_spacing / scale
			overscaling := self.overscaling * scale
			anchors := line_anchors_where(
				line[:],
				&label,
				spacing,
				text_max_angle,
				overscaling,
				proc(point: [2]f32, whole: ^Whole_Feature) -> bool {
					return whole_feature_kept(whole, point)
				},
				&whole,
			)
			defer delete(anchors, context.allocator)
			for found in anchors {
				whole_feature_add_along(&whole, self, line[:], found)
			}
		}
	case .Line_Center:
		for line in geometry.rings {
			if len(line) <= 1 {
				continue
			}
			anchor := center_anchor(line[:], &label, text_max_angle) or_continue
			distance := anchor_line_length(line[:]) / 2.0
			if point, ok := point_along(line[:], distance); ok && whole_feature_kept(&whole, point) {
				whole_feature_add_along(&whole, self, line[:], {anchor, distance})
			}
		}
	case .Point:
		if feature.feature_type != .Polygon {
			return false
		}
		polygons := mln_style.classify_rings(geometry)
		defer polygons_destroy(polygons)
		for &polygon in polygons {
			// To a pixel of the ancestor, in its units, so that the
			// label stays put as the map zooms past it.
			pole := polygon_pole(&polygon) or_continue
			poi := ([2]f32)(pole)
			if whole_feature_kept(&whole, poi) {
				point := whole_feature_to_tile(&whole, poi)
				at := mln_style.Geometry_Coordinate {
					support.saturating_cast(i16, point.x),
					support.saturating_cast(i16, point.y),
				}
				symbol_layout_add_alone(self, symbols, feature, {point = point}, {at})
			}
		}
	}
	return true
}

// Adds `symbols`' symbol at `anchor`. Outside tile mode, only a symbol
// anchored inside the tile is added: its neighbors add the others. Tile
// mode adds them all, so that the tile draws the symbols that reach
// into it and collides with its neighbors' symbols.
//
// Borrows `quads`: the symbol takes a reference of its own.
@(private = "file")
symbol_layout_add_symbol_instance :: proc(
	self: ^Symbol_Layout,
	symbols: ^Feature_Symbols,
	feature: ^Symbol_Feature,
	anchor: Anchor,
	quads: ^Symbol_Quad_Set,
) {
	in_tile :: proc(at: f32) -> bool {
		return 0.0 <= at && at < f32(mln_style.EXTENT)
	}
	if self.mode != .Tile && !(in_tile(anchor.point.x) && in_tile(anchor.point.y)) {
		return
	}
	append(
		&self.symbols,
		feature_symbols_symbol(symbols, anchor, support.arc_clone(quads), &self.symbol_instance_pools, self.allocator),
	)
	if self.sort_features_by_key {
		length := len(self.symbols)
		if n := len(self.sort_key_ranges); n > 0 && self.sort_key_ranges[n - 1].sort_key == feature.sort_key {
			self.sort_key_ranges[n - 1].end = length
		} else {
			append(
				&self.sort_key_ranges,
				Sort_Key_Range{sort_key = feature.sort_key, start = length - 1, end = length},
			)
		}
	}
}

// Whether a label of `text` was added within `repeat_distance` of
// `anchor`; if not, `anchor` counts from now on.
@(private = "file", require_results)
symbol_layout_anchor_is_too_close :: proc(
	self: ^Symbol_Layout,
	text: string,
	repeat_distance: f32,
	anchor: ^Anchor,
) -> bool {
	anchors := mln_style.sorted_map_get_or_insert_with(
		&self.compare_text,
		text,
		proc(self: ^Symbol_Layout) -> [dynamic]Anchor {return make([dynamic]Anchor, self.allocator)},
		self,
	)
	for other in anchors {
		if linalg.distance(anchor.point, other.point) < repeat_distance {
			return true
		}
	}
	append(anchors, anchor^)
	return false
}

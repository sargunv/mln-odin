package mln_builtins

import "core:slice"
import "core:strings"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// Tile mode, where each tile is placed alone: the symbols that cross the
// tile's borders, or its neighbors', place first, so the tiles on either
// side of a border agree on them.

// What a tile placement keeps besides the placement's own state.
@(private)
Tile_Placement_State :: struct {
	// Placing the symbols that cross the borders, before the rest.
	populate_intersections:        bool,
	// The priority of the bucket whose crossing symbols place: lower first.
	current_intersection_priority: int,
}

// A symbol that crosses its tile's borders, or a neighbor's.
@(private = "file")
Intersection :: struct {
	// The index of the symbol's bucket's context among the placement's.
	ctx:          int,
	symbol:       int,
	anchor_point: [2]f32,
	status:       mln_engine.Intersect_Status,
	// Lower places first.
	priority:     int,
}

// A neighbor of a tile: where the tile's symbols are in it, and its
// borders.
@(private = "file")
Neighbor :: struct {
	shift:   [2]f32,
	matrix_: matrix[4, 4]f64 `debug:"matrix"`,
	borders: mln_engine.Collision_Boundaries,
}

// Tile mode's state; nil in other modes. Borrowed: valid while the placement's
// run is.
@(private = "file")
placer_tile_state :: proc(self: ^Placer) -> ^Tile_Placement_State {
	tile, _ := &self.run.tile.?
	return tile
}

// The borders of the tile whose matrix is `matrix_`, in tile mode,
// and those that `bucket`'s symbols stay inside, where it avoids its
// tile's edges or places along lines.
@(private)
placer_tile_borders :: proc(
	self: ^Placer,
	bucket: ^Symbol_Bucket,
	matrix_: ^matrix[4, 4]f64,
) -> (
	borders: Maybe(mln_engine.Collision_Boundaries),
	avoid_edges: Maybe(mln_engine.Collision_Boundaries),
) {
	if self.run.tile == nil {
		return nil, nil
	}
	projected := mln_engine.project_tile_boundaries(self.index, matrix_)
	layout := &bucket.layout.symbol_layout_properties
	avoided :=
		mln_style.evaluated_uniform(&layout.symbol_avoid_edges) ||
		mln_style.evaluated_uniform(&layout.symbol_placement) == .Line
	if avoided {
		avoid_edges = projected
	}
	return projected, avoid_edges
}

// Whether a label at the variable anchor `anchor` of `anchors`, whose
// box is `text_box` moved by `shift`, may show: always outside tile
// mode; in tile mode where it stays inside its tile's borders, or, at
// the first anchor while crossing symbols place, where it crosses them
// unshifted, so a shift larger than the tile's buffer cuts nothing off.
@(private)
placer_can_place_at_variable_anchor :: proc(
	self: ^Placer,
	text_box: ^Collision_Box,
	anchor: mln_style.Symbol_Anchor_Type,
	shift: [2]f32,
	anchors: []mln_style.Symbol_Anchor_Type,
	ctx: ^Placement_Context,
) -> bool {
	tile := placer_tile_state(self)
	borders, ok := &ctx.tile_borders.?
	if tile == nil || !ok {
		return true
	}
	intersects :: proc(
		self: ^Placer,
		text_box: ^Collision_Box,
		shift: [2]f32,
		ctx: ^Placement_Context,
		borders: ^mln_engine.Collision_Boundaries,
	) -> bool {
		matrix_ := &ctx.data.tile.matrix_
		status := intersects_tile_edges(self.index, text_box, shift, matrix_, ctx.pixel_ratio, borders)
		return status.flags != {}
	}
	if tile.populate_intersections {
		if len(anchors) > 0 && anchors[0] == anchor && intersects(self, text_box, {}, ctx, borders) {
			return true
		}
		// The most important labels try the other anchors now; the rest
		// wait for the second round.
		if tile.current_intersection_priority > 0 {
			return false
		}
	}
	return !intersects(self, text_box, shift, ctx, borders)
}

// Whether a symbol crossing the borders that didn't place places again
// with the rest, to try its other variable anchors.
@(private = "file")
placer_should_retry_placement :: proc(self: ^Placer, placement: Joint_Placement, ctx: ^Placement_Context) -> bool {
	tile := placer_tile_state(self)
	return(
		tile != nil &&
		tile.populate_intersections &&
		!joint_placement_placed(placement) &&
		symbol_bucket_has_variable_text_anchors(ctx.bucket) \
	)
}

// Records the data of `symbol`, placed as `placement`, where tile mode
// collects it: for a point symbol that won't be placed again at
// another anchor. The record's strings come from the allocator of the
// placer's records.
@(private)
placer_symbol_placed :: proc(
	self: ^Placer,
	symbol: ^Symbol_Instance,
	ctx: ^Placement_Context,
	placement: Joint_Placement,
) {
	tile, records := placer_tile_state(self), self.records
	if tile == nil ||
	   records == nil ||
	   placement_context_along_line(ctx) ||
	   placer_should_retry_placement(self, placement, ctx) {
		return
	}
	// A point symbol's part has one box.
	first_box :: proc(shapes: []Maybe(mln_engine.Shape)) -> Maybe(mln_engine.Grid_Aabb) {
		assert(len(shapes) <= 1)
		if len(shapes) == 0 {
			return nil
		}
		shape, ok := shapes[0].?
		if !ok {
			return nil
		}
		aabb, is_box := shape.(mln_engine.Grid_Aabb)
		return aabb if is_box else nil
	}
	allocator := records.allocator if records.allocator.procedure != nil else context.allocator
	key := support.string_from_utf8_lossy(symbol_instance_pools_key(&ctx.bucket.symbol_instance_pools, symbol))
	append(
		records,
		mln_engine.Placed_Symbol_Data {
			key = strings.clone(key, allocator),
			text_collision_box = first_box(self.run.text_boxes[:]),
			icon_collision_box = first_box(self.run.icon_boxes[:]),
			text_placed = placement.text,
			icon_placed = placement.icon,
			intersects_tile_border = !placement.skip_fade && tile.populate_intersections,
			viewport_padding = self.index.viewport_padding,
			layer = strings.clone(ctx.bucket.bucket_leader_id.text, allocator),
		},
	)
}

// Tile mode's first round: places the symbols of `buckets`, those of
// `layers` in `store`, that cross the borders, by bucket and then by
// how they cross. The rest place in the second round, with the
// symbols this round placed seen.
@(private)
placer_place_crossing :: proc(
	self: ^Placer,
	layers: []mln_engine.Placing_Layer,
	buckets: []Placed_Bucket,
	bucket_states: ^map[mln_engine.Changed_Buckets_Wrapped]Symbol_Placement_State,
	store: ^mln_engine.Laid_Buckets,
) {
	tile := placer_tile_state(self)
	if tile == nil {
		return
	}
	tile.current_intersection_priority = 0
	tile.populate_intersections = true

	contexts := make([dynamic]Placement_Context)
	defer delete(contexts)
	intersections := make([dynamic]Intersection)
	defer delete(intersections)
	#reverse for layer in layers {
		for &placed in symbol_placement_layer_buckets(buckets, layer.position) {
			bucket := mln_engine.laid_buckets_get(store, Symbol_Bucket, &placed.data.bucket)
			if bucket == nil {
				continue
			}
			state_key := mln_engine.Changed_Buckets_Wrapped {
				bucket = placed.bucket_id,
				wrap   = placed.data.tile.id.wrap,
			}
			state := (&bucket_states[state_key]) or_continue
			ctx := placer_context(self, &placed.data, bucket, state, layer.group)
			found := placer_intersections(self, &ctx, len(contexts))
			defer delete(found, context.allocator)
			if len(found) == 0 {
				placement_context_destroy(&ctx)
				continue
			}
			append(&contexts, ctx)
			append(&intersections, ..found)
		}
	}
	// A stable sort: crossings that tie keep the order the buckets
	// found them in. Those crossing both kinds of border go first, then
	// vertical, then horizontal ones; then those cut off more.
	mln_style.sort_by(intersections[:], proc(a, b: ^Intersection) -> slice.Ordering {
		if order := slice.cmp(a.priority, b.priority); order != .Equal {
			return order
		}
		if order := slice.cmp(transmute(u8)b.status.flags, transmute(u8)a.status.flags); order != .Equal {
			return order
		}
		if order := slice.cmp(b.status.min_section_length, a.status.min_section_length); order != .Equal {
			return order
		}
		if order := support.total_cmp(a.anchor_point.y, b.anchor_point.y); order != .Equal {
			return order
		}
		return support.total_cmp(a.anchor_point.x, b.anchor_point.x)
	})

	seen_cross_tile_ids := self.run.seen_cross_tile_ids
	self.run.seen_cross_tile_ids = {}
	for intersection in intersections {
		if intersection.ctx >= len(contexts) {
			continue
		}
		ctx := &contexts[intersection.ctx]
		if state := placer_tile_state(self); state != nil {
			state.current_intersection_priority = intersection.priority
		}
		if intersection.symbol >= len(ctx.bucket.symbol_instances) {
			continue
		}
		symbol := &ctx.bucket.symbol_instances[intersection.symbol]
		cross_tile_id := symbol_placement_state_cross_tile_id(ctx.state, intersection.symbol)
		if cross_tile_id != 0 && cross_tile_id in seen_cross_tile_ids {
			continue
		}
		placement := placer_place_symbol(self, intersection.symbol, symbol, ctx)
		if !placer_should_retry_placement(self, placement, ctx) && cross_tile_id != 0 {
			seen_cross_tile_ids[cross_tile_id] = {}
		}
	}
	support.destroy_all(contexts[:], placement_context_destroy)
	self.run.seen_cross_tile_ids = seen_cross_tile_ids

	if state := placer_tile_state(self); state != nil {
		state.populate_intersections = false
	}
}

// The point symbols of `ctx`'s bucket, which is the placement's
// context `ctx_index`, that cross its tile's borders or a neighbor's.
// Each bucket of point symbols that may cross takes the next priority.
//
// Returns memory from `allocator`; free it with `delete`.
@(private = "file", require_results)
placer_intersections :: proc(
	self: ^Placer,
	ctx: ^Placement_Context,
	ctx_index: int,
	allocator := context.allocator,
) -> []Intersection {
	result := make([dynamic]Intersection, allocator)
	layout := &ctx.bucket.layout.symbol_layout_properties
	if placement_context_along_line(ctx) || mln_style.evaluated_uniform(&layout.symbol_avoid_edges) {
		return result[:]
	}
	tile := placer_tile_state(self)
	if tile == nil {
		return result[:]
	}
	priority := tile.current_intersection_priority
	tile.current_intersection_priority += 1
	tile_borders, ok := &ctx.tile_borders.?
	if !ok {
		return result[:]
	}
	index := self.index
	canonical := ctx.data.tile.id.canonical
	neighbor :: proc(
		index: ^mln_engine.Collision_Index,
		ctx: ^Placement_Context,
		canonical: mln_style.Canonical_Tile_ID,
		dx, dy: i64,
	) -> Neighbor {
		id := mln_engine.unwrapped_tile_id_make(canonical.z, i64(canonical.x) + dx, i64(canonical.y) + dy)
		matrix_ := mln_engine.view_projection_data(ctx.view, id).fallback_matrix
		return {
			shift = [2]f32{f32(-dx), f32(-dy)} * f32(mln_style.EXTENT),
			matrix_ = matrix_,
			borders = mln_engine.project_tile_boundaries(index, &matrix_),
		}
	}
	crossing := Crossing {
		index        = index,
		ctx          = ctx,
		tile_borders = tile_borders,
		neighbors    = {
			neighbor(index, ctx, canonical, 0, -1),
			neighbor(index, ctx, canonical, 0, 1),
			neighbor(index, ctx, canonical, -1, 0),
			neighbor(index, ctx, canonical, 1, 0),
		},
	}

	symbol_indices := placement_context_bucket_symbols(ctx, allocator)
	defer delete(symbol_indices, allocator)
	for symbol_index in symbol_indices {
		if symbol_index >= len(ctx.bucket.symbol_instances) {
			continue
		}
		symbol := &ctx.bucket.symbol_instances[symbol_index]
		status := crossing_symbol(&crossing, symbol)
		if status.flags != {} {
			append(
				&result,
				Intersection {
					ctx = ctx_index,
					symbol = symbol_index,
					anchor_point = symbol.anchor.point,
					status = status,
					priority = priority,
				},
			)
		}
	}
	return result[:]
}

// What `placer_intersections` tests the bucket's symbols against: the tile's
// borders and index, and the bucket's context. Stack-built; its pointers are
// borrowed: valid during that call.
@(private = "file")
Crossing :: struct {
	index:        ^mln_engine.Collision_Index,
	ctx:          ^Placement_Context,
	tile_borders: ^mln_engine.Collision_Boundaries,
	neighbors:    [4]Neighbor,
}

// How `collision_box`, moved by `shift`, crosses the borders of its tile, or
// else those of the first neighbor it crosses.
@(private = "file")
crossing_box :: proc(self: ^Crossing, collision_box: ^Collision_Box, shift: [2]f32) -> mln_engine.Intersect_Status {
	own := intersects_tile_edges(
		self.index,
		collision_box,
		shift,
		&self.ctx.data.tile.matrix_,
		self.ctx.pixel_ratio,
		self.tile_borders,
	)
	if own.flags != {} {
		return own
	}
	for &neighbor in self.neighbors {
		status := intersects_tile_edges(
			self.index,
			collision_box,
			shift + neighbor.shift,
			&neighbor.matrix_,
			self.ctx.pixel_ratio,
			&neighbor.borders,
		)
		if status.flags != {} {
			return status
		}
	}
	return {}
}

// How the text and the icon of `symbol` cross the borders.
@(private = "file")
crossing_symbol :: proc(self: ^Crossing, symbol: ^Symbol_Instance) -> mln_engine.Intersect_Status {
	ctx := self.ctx
	pools := &ctx.bucket.symbol_instance_pools
	variable_icon := ctx.has_icon_text_fit && ctx.icon_overlap_mode == .Never
	text, has_text := &symbol.text.?
	first_anchor: Maybe(mln_style.Anchor_Offset_Pair)
	if has_text {
		if offsets, ok := &text.variable_anchors.?; ok {
			if pairs := mln_style.variable_anchor_offset_collection_iter(offsets); len(pairs) > 0 {
				anchor := pairs[0].anchor_type
				first_anchor = mln_style.Anchor_Offset_Pair {
					anchor_type = anchor,
					offset      = mln_style.variable_anchor_offset_collection_offset_by_anchor(offsets, anchor),
				}
			}
		}
	}
	// Shifted to the first variable anchor, for the text and for an
	// icon fitted to it.
	first_anchor_shift :: proc(
		ctx: ^Placement_Context,
		first_anchor: Maybe(mln_style.Anchor_Offset_Pair),
		collision_box: ^Collision_Box,
		text_box_scale: f32,
	) -> [2]f32 {
		pair, ok := first_anchor.?
		if !ok {
			return {}
		}
		offset := Variable_Offset {
			offset         = pair.offset,
			width          = collision_box.x2 - collision_box.x1,
			height         = collision_box.y2 - collision_box.y1,
			anchor         = pair.anchor_type,
			text_box_scale = text_box_scale,
		}
		return variable_offset_screen_shift(&offset, ctx.text_alignment, ctx.bearing)
	}
	status: mln_engine.Intersect_Status
	if has_text {
		if boxes := symbol_instance_pools_boxes(pools, &text.collision); len(boxes) > 0 {
			text_box := &boxes[0]
			status = crossing_box(self, text_box, first_anchor_shift(ctx, first_anchor, text_box, text.box_scale))
		}
	}
	if icon, ok := &symbol.icon.?; ok {
		if boxes := symbol_instance_pools_boxes(pools, &icon.collision); len(boxes) > 0 {
			icon_box := &boxes[0]
			text_box_scale := text.box_scale if has_text else 0.0
			icon_shift := [2]f32{}
			if variable_icon {
				icon_shift = first_anchor_shift(ctx, first_anchor, icon_box, text_box_scale)
			}
			icon_status := crossing_box(self, icon_box, icon_shift)
			status.flags |= icon_status.flags
			status.min_section_length = max(status.min_section_length, icon_status.min_section_length)
		}
	}
	return status
}

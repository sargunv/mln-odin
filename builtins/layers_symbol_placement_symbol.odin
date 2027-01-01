package mln_builtins

import "core:slice"
import mln_engine "mln:engine"
import mln_style "mln:style"
import glam "mln:third_party/glam"

// Placing one symbol: its text, at its anchor or the first variable anchor
// where it fits, in either writing mode; its icon; and both together.

// The shift of the label from its anchor, along the label's own axes.
@(private, require_results)
variable_offset_layout_shift :: proc(self: ^Variable_Offset) -> [2]f32 {
	shift := -(mln_engine.anchor_alignment(self.anchor) - 0.5) * [2]f32{self.width, self.height}
	return shift + self.offset * self.text_box_scale
}

// The shift as a viewport offset, for boxes that aren't projected:
// turned with the map where the label turns with it.
@(private, require_results)
variable_offset_screen_shift :: proc(self: ^Variable_Offset, alignment: Label_Alignment, bearing: f32) -> [2]f32 {
	shift := variable_offset_layout_shift(self)
	if alignment.rotation != .Map {
		return shift
	}
	return glam.vec2_rotate(glam.vec2_from_angle(bearing if alignment.pitch == .Map else -bearing), shift)
}

// The shift the label draws at, at `text_size`.
@(private, require_results)
variable_offset_render_shift :: proc(self: ^Variable_Offset, text_size: f32) -> [2]f32 {
	shift := -(mln_engine.anchor_alignment(self.anchor) - 0.5) * [2]f32{self.width, self.height}
	return (shift / self.text_box_scale + self.offset) * text_size
}

// Where a symbol's text went.
@(private = "file")
Placed_Text :: struct {
	result:   Placed_Feature_Result,
	// Placed in the vertical writing mode.
	vertical: bool,
	// The shift of the variable anchor it took.
	shift:    Maybe([2]f32),
}

// A label to place at the first of its variable anchors where it fits.
// Stack-built; its pointers and `anchors` are borrowed: valid while it places.
@(private = "file")
Variable_Label :: struct {
	id:           u32, // Never 0.
	text:         ^Text_Part,
	// The collision feature of the icon fitted to the text, which must fit at
	// the anchor too; nil without one.
	icon_feature: ^Collision_Feature,
	anchors:      []mln_style.Symbol_Anchor_Type,
	run:          ^Label_Run,
}

// The orientation a label placed `vertical` has.
@(private = "file", require_results)
orientation :: proc(vertical: bool) -> mln_style.Text_Writing_Mode_Type {
	return .Vertical if vertical else .Horizontal
}

// Adds the shapes of `boxes` to those the placement tested, in the viewport.
// `self.tested` is not nil.
@(private = "file")
append_tested :: proc(self: ^Placer, boxes: []Maybe(mln_engine.Shape), placed: bool) {
	for box_ in boxes {
		shape := box_.? or_continue
		append(
			self.tested,
			mln_engine.Tested_Shape {
				shape = mln_engine.collision_index_to_viewport(self.index, shape),
				placed = placed,
			},
		)
	}
}

// Places `symbol` (at `symbol_index`), a symbol of `ctx`'s bucket, and records
// where.
@(private)
placer_place_symbol :: proc(
	self: ^Placer,
	symbol_index: int,
	symbol: ^Symbol_Instance,
	ctx: ^Placement_Context,
) -> Joint_Placement {
	id := symbol_placement_state_cross_tile_id(ctx.state, symbol_index)
	if id == 0 {
		return JOINT_PLACEMENT_UNPLACED
	}
	// A tile held to fade out shows none of its symbols, and doesn't
	// keep a tile that replaces it from placing them.
	if ctx.data.tile.hold_for_fade {
		return JOINT_PLACEMENT_UNPLACED
	}
	// A symbol its filter hides in this view takes no room, and fades
	// out as one that doesn't fit does.
	if !camera_filter_pass_passes(&ctx.camera_filter, symbol.data_feature_index, ctx, symbol) {
		self.run.next.placements[id] = JOINT_PLACEMENT_UNPLACED
		return JOINT_PLACEMENT_UNPLACED
	}
	clear(&self.run.text_boxes)
	clear(&self.run.icon_boxes)

	symbol_text, has_text := &symbol.text.?
	symbol_icon, has_icon := &symbol.icon.?
	text: Maybe(Placed_Text)
	if has_text {
		text = placer_place_text(self, id, symbol, symbol_text, ctx)
	}
	icon_result: Placed_Feature_Result
	if has_icon {
		icon_result = placer_place_icon(self, id, symbol_icon, text, ctx)
	}
	placed_text, text_tried := text.? // The zero value is unplaced.
	text_result := placed_text.result
	offscreen := (!text_tried || text_result.offscreen) && (!has_icon || icon_result.offscreen)

	// Each part waits for the other, unless it is optional or missing.
	layout := &ctx.bucket.layout.symbol_layout_properties
	text_needs_icon := symbol_instance_has_icon(symbol) && !mln_style.evaluated_uniform(&layout.icon_optional)
	icon_needs_text := symbol_instance_has_text(symbol) && !mln_style.evaluated_uniform(&layout.text_optional)
	place_text := text_result.placed
	place_icon := icon_result.placed
	if text_needs_icon && icon_needs_text {
		place_text &&= place_icon
		place_icon = place_text
	} else if text_needs_icon {
		place_text &&= place_icon
	} else if icon_needs_text {
		place_icon &&= place_text
	}

	if self.tested != nil {
		append_tested(self, self.run.text_boxes[:], place_text)
		append_tested(self, self.run.icon_boxes[:], place_icon)
	}

	if place_text {
		insert_feature(
			self.index,
			symbol,
			self.run.text_boxes[:],
			ctx.text_overlap_mode,
			mln_style.evaluated_uniform(&layout.text_ignore_placement),
			ctx,
			text_result.stands_at,
		)
	}
	if place_icon {
		insert_feature(
			self.index,
			symbol,
			self.run.icon_boxes[:],
			ctx.icon_overlap_mode,
			mln_style.evaluated_uniform(&layout.icon_ignore_placement),
			ctx,
			icon_result.stands_at,
		)
	}

	// A symbol behind the planet's horizon stays hidden even where it
	// may overlap. A placement from a tile that fades out gives way to
	// this one, from a tile that doesn't.
	placement := Joint_Placement {
		text           = (place_text || ctx.always_show_text) && !text_result.occluded,
		icon           = (place_icon || ctx.always_show_icon) && !icon_result.occluded,
		skip_fade      = offscreen || ctx.just_reloaded,
		text_offscreen = text_result.offscreen,
		icon_offscreen = icon_result.offscreen,
	}
	self.run.next.placements[id] = placement
	placer_symbol_placed(self, symbol, ctx, placement)
	return placement
}

// Places `text`, the text of the symbol `id`; nil where it has no
// horizontal run, or variable anchors it can't take.
@(private = "file", require_results)
placer_place_text :: proc(
	self: ^Placer,
	id: u32,
	symbol: ^Symbol_Instance,
	text: ^Text_Part,
	ctx: ^Placement_Context,
) -> Maybe(Placed_Text) {
	bucket := ctx.bucket
	placed_symbols := bucket.text.placed_symbols[:]
	default_run, has_run := text_runs_default_horizontal(&text.runs)
	if !has_run || default_run >= len(placed_symbols) {
		return nil
	}
	run := &placed_symbols[default_run]
	vertical_symbol: ^Placed_Symbol
	if i, ok := text.runs.vertical.?; ok && int(i) < len(placed_symbols) {
		vertical_symbol = &placed_symbols[i]
	}
	label := Label_Run {
		symbol          = run,
		vertical_symbol = vertical_symbol,
		pools           = &bucket.text.pools,
		font_size       = evaluate_size_for_feature(&ctx.text_size, run),
	}
	if prev, ok := &self.run.prev.?; ok {
		label.previous = line_orientations_get(&prev.text_line_orientations, id)
	}
	env := Place_Text_Env {
		id     = id,
		symbol = symbol,
		text   = text,
		ctx    = ctx,
		label  = &label,
	}
	anchors := text_part_anchors(text)
	placed: Placed_Text
	if len(anchors) == 0 {
		placed = placer_place_in_writing_modes(self, text, ctx, place_text_at_anchor, &env)
	} else if !collision_feature_along_line(&text.collision) &&
	   len(symbol_instance_pools_boxes(&bucket.symbol_instance_pools, &text.collision)) != 0 {
		anchors = placer_anchors_in_order(self, id, anchors, ctx)
		env.anchors = anchors
		placed = placer_place_in_writing_modes(self, text, ctx, place_text_at_variable_anchors, &env)
		// A label that didn't place fades from where it was.
		if prev, has_prev := &self.run.prev.?; has_prev && !placed.result.placed {
			if offset, ok := prev.variable_offsets[id]; ok {
				self.run.next.variable_offsets[id] = offset
			}
		}
	} else {
		return nil
	}
	if bucket.allow_vertical_placement && !placed.result.placed {
		if prev, has_prev := &self.run.prev.?; has_prev {
			if prev_orientation, ok := prev.placed_orientations[id]; ok {
				self.run.next.placed_orientations[id] = prev_orientation
			}
		}
	}
	return placed
}

// The text that `placer_place_text` places. Its pointers are borrowed: valid
// while the text places.
@(private = "file")
Place_Text_Env :: struct {
	id:      u32, // Never 0.
	symbol:  ^Symbol_Instance,
	text:    ^Text_Part,
	ctx:     ^Placement_Context,
	label:   ^Label_Run,
	// The variable anchors in the order to try them.
	anchors: []mln_style.Symbol_Anchor_Type,
}

// Places the text of `placer_place_text` at its symbol's anchor.
@(private = "file")
place_text_at_anchor :: proc(placer: ^Placer, vertical: bool, captures: ^Place_Text_Env) -> Placed_Text {
	id, text, ctx := captures.id, captures.text, captures.ctx
	if vertical && !(ctx.bucket.allow_vertical_placement && text.vertical_collision != nil) {
		return {}
	}
	feature := text_part_collision(text, vertical)
	boxes := symbol_instance_pools_boxes(&ctx.bucket.symbol_instance_pools, feature)
	clear(&placer.run.text_boxes)
	part := placement_context_text_collision(ctx)
	result := place_feature(
		placer.index,
		&part,
		feature,
		boxes,
		captures.label,
		nil,
		&placer.run.text_boxes,
		&placer.run.line_placer,
	)
	if result.placed && id not_in placer.run.next.placed_orientations {
		placer.run.next.placed_orientations[id] = orientation(vertical)
	}
	return {result = result, vertical = vertical}
}

// Places the text of `placer_place_text` at the first of its variable anchors
// where it fits.
@(private = "file")
place_text_at_variable_anchors :: proc(placer: ^Placer, vertical: bool, captures: ^Place_Text_Env) -> Placed_Text {
	text, ctx := captures.text, captures.ctx
	if vertical && !(ctx.bucket.allow_vertical_placement && text.vertical_collision != nil) {
		return {}
	}
	// The box `placer_place_icon` places the icon fitted to the text in.
	icon_feature: ^Collision_Feature
	if icon, ok := &captures.symbol.icon.?; ok && ctx.has_icon_text_fit && ctx.icon_overlap_mode == .Never {
		icon_feature = icon_part_collision(icon, vertical)
	}
	label := Variable_Label {
		id           = captures.id,
		text         = text,
		icon_feature = icon_feature,
		anchors      = captures.anchors,
		run          = captures.label,
	}
	return placer_place_at_variable_anchors(placer, &label, vertical, ctx)
}

// Places text with `place`, which takes whether to place it vertically,
// in each writing mode its bucket places in turn, until it places. `place` gets
// `captures`.
@(private = "file", require_results)
placer_place_in_writing_modes :: proc(
	self: ^Placer,
	text: ^Text_Part,
	ctx: ^Placement_Context,
	place: proc(placer: ^Placer, vertical: bool, captures: ^Place_Text_Env) -> Placed_Text,
	captures: ^Place_Text_Env,
) -> Placed_Text {
	bucket := ctx.bucket
	if !bucket.allow_vertical_placement || !writing_mode_has_vertical(text_runs_writing_modes(&text.runs)) {
		return place(self, false, captures)
	}
	assert(len(bucket.placement_modes) != 0) // A layout that allows vertical text has modes.
	placed: Placed_Text
	for mode in bucket.placement_modes {
		placed = place(self, mode == .Vertical, captures)
		if placed.result.placed {
			return placed
		}
	}
	placed.vertical = false
	return placed
}

// `anchors` in the order to try them: a label placed before tries its
// anchor first, and in a tilted view that one alone. Reorders `anchors` in
// place; the result borrows it.
@(private = "file", require_results)
placer_anchors_in_order :: proc(
	self: ^Placer,
	id: u32,
	anchors: []mln_style.Symbol_Anchor_Type,
	ctx: ^Placement_Context,
) -> []mln_style.Symbol_Anchor_Type {
	prev, has_prev := &self.run.prev.?
	if !has_prev {
		return anchors
	}
	prev_offset, has_offset := prev.variable_offsets[id]
	if !has_offset {
		return anchors
	}
	prev_anchor := prev_offset.anchor
	pos, found := slice.linear_search(anchors, prev_anchor)
	if !found || pos == 0 {
		return anchors
	}
	if mln_engine.view_pitch(ctx.view) != 0.0 {
		anchors[0] = prev_anchor
		return anchors[:1]
	}
	slice.rotate_right(anchors[:pos + 1], 1)
	return anchors
}

// Places `label`'s text, `vertical` or not, at the first of its
// anchors where it fits: first where it overlaps nothing, then where its
// overlap mode lets it overlap.
@(private = "file", require_results)
placer_place_at_variable_anchors :: proc(
	self: ^Placer,
	label: ^Variable_Label,
	vertical: bool,
	ctx: ^Placement_Context,
) -> Placed_Text {
	id, text, icon_feature, anchors, run := label.id, label.text, label.icon_feature, label.anchors, label.run
	pools := &ctx.bucket.symbol_instance_pools
	feature := text_part_collision(text, vertical)
	unplaced := Placed_Text {
		vertical = vertical,
	}
	boxes := symbol_instance_pools_boxes(pools, feature)
	offsets, has_offsets := &text.variable_anchors.?
	if len(boxes) == 0 || !has_offsets {
		return unplaced
	}
	text_box := &boxes[0]
	// The first pass tries each anchor where the text overlaps nothing,
	// and a second, unless it never overlaps, where its mode lets it.
	passes := [2]mln_engine.Overlap{.Never, ctx.text_overlap_mode}
	pass_count := 1 if ctx.text_overlap_mode == .Never else 2
	text_collision := placement_context_text_collision(ctx)
	icon_collision := placement_context_fitted_icon_collision(ctx)
	// An anchor that doesn't fit leaves its result, which says whether
	// the text is hidden behind the planet.
	last: Placed_Feature_Result
	for overlap_mode in passes[:pass_count] {
		for anchor in anchors {
			offset := Variable_Offset {
				offset         = mln_style.variable_anchor_offset_collection_offset_by_anchor(offsets, anchor),
				width          = text_box.x2 - text_box.x1,
				height         = text_box.y2 - text_box.y1,
				anchor         = anchor,
				text_box_scale = text.box_scale,
			}
			shift := variable_offset_layout_shift(&offset)
			screen_shift := variable_offset_screen_shift(&offset, ctx.text_alignment, ctx.bearing)
			clear(&self.run.text_boxes)
			if !placer_can_place_at_variable_anchor(self, text_box, anchor, screen_shift, anchors, ctx) {
				continue
			}
			part := text_collision
			part.overlap_mode = overlap_mode
			result := place_feature(
				self.index,
				&part,
				feature,
				boxes,
				run,
				shift,
				&self.run.text_boxes,
				&self.run.line_placer,
			)
			last = result
			last.placed = false
			if icon_feature != nil {
				icon := place_feature(
					self.index,
					&icon_collision,
					icon_feature,
					symbol_instance_pools_boxes(pools, icon_feature),
					run,
					shift,
					&self.run.icon_boxes,
					&self.run.line_placer,
				)
				clear(&self.run.icon_boxes)
				if !icon.placed {
					continue
				}
			}
			if result.placed {
				if id not_in self.run.next.variable_offsets {
					self.run.next.variable_offsets[id] = offset
				}
				if ctx.bucket.allow_vertical_placement && id not_in self.run.next.placed_orientations {
					self.run.next.placed_orientations[id] = orientation(vertical)
				}
				return {result = result, vertical = vertical, shift = shift}
			}
		}
	}
	unplaced.result = last
	return unplaced
}

// Places `icon` beside `text`, which it follows to its variable anchor
// where it is fitted to it, and to its vertical box where it has one.
@(private = "file", require_results)
placer_place_icon :: proc(
	self: ^Placer,
	id: u32,
	icon: ^Icon_Part,
	text: Maybe(Placed_Text),
	ctx: ^Placement_Context,
) -> Placed_Feature_Result {
	bucket := ctx.bucket
	placed_text, _ := text.? // The zero value is unplaced and horizontal.
	shift: Maybe([2]f32)
	if ctx.has_icon_text_fit && placed_text.result.placed {
		shift = placed_text.shift
	}
	buffer := &bucket.sdf_icon if icon.sdf else &bucket.icon
	if int(icon.run) >= len(buffer.placed_symbols) {
		return {}
	}
	run := &buffer.placed_symbols[icon.run]
	label := Label_Run {
		symbol    = run,
		pools     = &buffer.pools,
		font_size = evaluate_size_for_feature(&ctx.icon_size, run),
	}
	if prev, ok := &self.run.prev.?; ok {
		label.previous = line_orientations_get(&prev.icon_line_orientations, id)
	}
	vertical := placed_text.vertical && icon.vertical_collision != nil
	feature := icon_part_collision(icon, vertical)
	part :=
		placement_context_fitted_icon_collision(ctx) if shift != nil else placement_context_icon_collision(ctx, icon)
	return place_feature(
		self.index,
		&part,
		feature,
		symbol_instance_pools_boxes(&bucket.symbol_instance_pools, feature),
		&label,
		shift,
		&self.run.icon_boxes,
		&self.run.line_placer,
	)
}

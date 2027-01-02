package mln_builtins

import "core:math"
import "core:slice"
import "core:strings"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// A bucket's vertices after a placement: each run's opacity, and where its
// quads draw, for labels that follow lines, take variable anchors or turn
// upright.

// What the current placement shows of the symbols, on the ground its
// symbols stand on, where terrain draws, and what the update lays the
// buckets' positions out from.
//
// Stack-built; never stored.
@(private)
Shown :: struct {
	// Whether labels keep their orientations from frame to frame.
	continuous:  bool,
	symbols:     ^Symbols, // Borrowed: valid during the update.
	// nil without terrain.
	ground:      ^mln_engine.Terrain_Elevation, // Borrowed: valid during the update.
	stamps:      Update_Stamps,
	line_placer: ^Line_Placer_Scratch, // Borrowed: valid during the update.
}

// Tells the updates apart by what a bucket's dynamic positions are laid
// out from, so that an update leaves the positions laid out from the same
// inputs as they are, and the draws don't copy them again.
//
// Free it with `positions_inputs_destroy`.
@(private)
Positions_Inputs :: struct {
	// Counts the changes to what placement shows: the opacity updates,
	// which hide symbols and follow the placements and the cross-tile
	// ids, and the placements dropped.
	placement:   u64,
	// Counts the `(view, ground_id)` pairs the updates had, and holds the
	// last.
	view:        u64,
	last_view:   mln_engine.View, // Owned; nil before the first.
	last_ground: Maybe(u64),
}

@(private)
positions_inputs_destroy :: proc(self: ^Positions_Inputs) {
	mln_engine.view_destroy(&self.last_view)
	self^ = {}
}

// The stamps of an update at `view`, which updates the buckets'
// opacities where `opacities` says, on the terrain surface `ground`
// (by its `id`). Shares `view`.
@(private)
positions_inputs_update :: proc(
	self: ^Positions_Inputs,
	opacities: bool,
	view: ^mln_engine.View,
	ground: Maybe(u64),
) -> Update_Stamps {
	if opacities {
		positions_inputs_forget_placement(self)
	}
	if self.last_view == nil || !mln_engine.view_equal(&self.last_view, view) || self.last_ground != ground {
		self.view += 1
		next := mln_engine.view_clone(view)
		mln_engine.view_destroy(&self.last_view)
		self.last_view = next
		self.last_ground = ground
	}
	return {placement = self.placement, view = self.view}
}

// Notes that what placement shows changed, as when it drops its
// placement.
@(private)
positions_inputs_forget_placement :: proc(self: ^Positions_Inputs) {
	self.placement += 1
}

// What one update lays out positions from (`Positions_Inputs`): what
// placement shows, and the `(view, ground)` revision.
@(private)
Update_Stamps :: struct {
	placement: u64,
	view:      u64,
}

// What a bucket's dynamic positions, the leader's or a layer's own, were laid
// out from. It owns nothing.
@(private)
Positions_Stamp :: struct {
	// What placement showed: the hidden symbols, their orientations, and
	// their variable anchors.
	placement:               u64,
	// The bucket's cross-tile id revision, so reindexing one bucket
	// invalidates its own positions without invalidating other layers.
	cross_tile_ids_revision: u32,
	// `Symbol_Placement_State.hidden_revision`, so that the labels along lines
	// are laid out in place over the placements that hide the same ones.
	hidden_revision:         u32,
	// For positions that follow the camera, such as those of labels along
	// lines or at variable anchors: the view, the tile, whose projection
	// follows from both, and the text's and the icons' translations in tile
	// units.
	view:                    Maybe(Positions_Stamp_View),
}

@(private = "file", require_results)
positions_stamp_equal :: proc(a, b: ^Positions_Stamp) -> bool {
	if a.placement != b.placement ||
	   a.cross_tile_ids_revision != b.cross_tile_ids_revision ||
	   a.hidden_revision != b.hidden_revision {
		return false
	}
	x, x_ok := &a.view.?
	y, y_ok := &b.view.?
	if !x_ok || !y_ok {
		return x_ok == y_ok
	}
	return x.view_version == y.view_version && x.tile == y.tile && x.translations == y.translations
}

// The view that a tile's positions were laid out for.
@(private)
Positions_Stamp_View :: struct {
	view_version: u64,
	tile:         mln_engine.Overscaled_Tile_ID,
	translations: [2][2]f32,
}

// The orientation the symbol `id` (0: none) shows in, where its bucket places
// either.
@(private = "file")
shown_orientation_of :: proc(self: ^Shown, allow_vertical: bool, id: u32) -> Maybe(mln_style.Text_Writing_Mode_Type) {
	if !allow_vertical || id == 0 {
		return nil
	}
	orientation, ok := self.symbols.placed_orientations[id]
	return orientation if ok else nil
}

// Whether the text run `run` of `text`, `vertical` or not, is the one
// its label at a variable anchor shows: of the orientation it was
// placed in, where its bucket places either (`allow_vertical`), and of
// the justification its anchor takes.
@(private = "file")
shown_shows_run :: proc(
	self: ^Shown,
	allow_vertical: bool,
	text: ^Text_Part,
	id: u32,
	run: int,
	orientation: mln_style.Text_Writing_Mode_Type,
) -> bool {
	if allow_vertical && shown_orientation_of(self, allow_vertical, id) != orientation {
		return false
	}
	if id == 0 {
		return false
	}
	offset := self.symbols.variable_offsets[id] or_return
	if orientation == .Vertical {
		return true
	}
	justified, ok := text_runs_get(&text.runs, justification_of_anchor(offset.anchor))
	return !ok || justified == run
}

// Sets the opacities of the bucket's symbols from the placement, and
// their heights where they stand on its ground. Returns which vertex data
// changed, with the order of the triangles, which sorting for the map's
// bearing changes: it sorts only where `resort`, or where nothing sorted them
// yet. A symbol seen in an earlier bucket of the layer hides as a duplicate.
// `any_just_reloaded` says whether any of the layer's buckets is `just_reloaded`.
@(private)
shown_update_bucket_opacities :: proc(
	self: ^Shown,
	bucket: ^Symbol_Bucket,
	state: ^Symbol_Placement_State,
	just_reloaded: bool,
	any_just_reloaded: bool,
	resort: bool,
	view: ^mln_engine.View,
	data: ^Bucket_Placement_Data,
	seen_cross_tile_ids: ^map[u32]struct{},
) -> (
	changes: mln_engine.Bucket_Changes,
) {
	layout := &bucket.layout.symbol_layout_properties
	text_always := text_overlap(layout) == .Always
	icon_always := icon_overlap(layout) == .Always
	has_text := symbol_bucket_has_text_data(bucket)
	has_icons := symbol_bucket_has_icon_data(bucket) || symbol_bucket_has_sdf_icon_data(bucket)

	// A symbol that always overlaps shows before placement reaches it,
	// unless it waits for a part that may not overlap, so it doesn't
	// flicker as its tile loads. One whose filter reads the camera waits
	// for placement to say whether it passes.
	shows_early := just_reloaded && bucket.camera_filter == nil
	default_opacity := joint_opacity_state_make(
		{
			text = shows_early &&
			text_always &&
			(icon_always || !has_icons || mln_style.evaluated_uniform(&layout.icon_optional)),
			icon = shows_early &&
			icon_always &&
			(text_always || !has_text || mln_style.evaluated_uniform(&layout.text_optional)),
			skip_fade = true,
		},
	)
	duplicate_opacity := joint_opacity_state_make({skip_fade = true})
	// Where no bucket of the layer shows a symbol before placement reaches it,
	// one without an opacity hides wherever the layer has it, whether it was seen
	// or not.
	skips_unplaced := !any_just_reloaded && joint_opacity_state_is_hidden(&default_opacity)

	heights := symbol_heights_make(self.ground, data.tile.id, layout)
	on_ground := symbol_heights_on_ground(&heights)
	was_all_hidden: [3]bool
	any_was_empty := false
	for pair, i in ([3]Buffer_And_State{{&bucket.text, &state.text, false}, {&bucket.icon, &state.icon, false}, {&bucket.sdf_icon, &state.sdf_icon, true}}) {
		vertices := mln_engine.geometry_list_len(&pair.buffer.attribute_data)
		elevations := vertices if on_ground else 0
		was_empty := vertices > 0 && len(pair.state.opacity_attribute_data) == 0
		resized := len(pair.state.opacity_attribute_data) != vertices
		changes.sort |= resized
		changes.opacity |= resized || len(pair.state.elevation_attribute_data) != elevations
		resize(&pair.state.opacity_attribute_data, vertices)
		resize(&pair.state.elevation_attribute_data, elevations)
		known := len(pair.state.hidden)
		resize(&pair.state.hidden, len(pair.buffer.placed_symbols))
		// The opacities of new runs are those of hidden ones.
		if was_empty {
			known = 0
			any_was_empty = true
		}
		if known < len(pair.state.hidden) {
			slice.fill(pair.state.hidden[known:], true)
		}
		was_all_hidden[i] = vertices == 0 || was_empty || pair.state.all_hidden
		pair.state.all_hidden = true
	}

	if self.continuous && mln_style.evaluated_uniform(&layout.symbol_placement) != .Point {
		if mln_style.evaluated_uniform(&layout.text_keep_upright) {
			resize(&state.text.line_ids, len(bucket.text.placed_symbols))
		}
		if mln_style.evaluated_uniform(&layout.icon_keep_upright) {
			resize(&state.icon.line_ids, len(bucket.icon.placed_symbols))
			resize(&state.sdf_icon.line_ids, len(bucket.sdf_icon.placed_symbols))
		}
	}

	hidden_changed := false
	for &symbol, index in bucket.symbol_instances {
		id := symbol_placement_state_cross_tile_id(state, index)
		opacity := duplicate_opacity
		if id != 0 {
			shown, has_opacity := self.symbols.opacities[id]
			if (has_opacity || !skips_unplaced) && id not_in seen_cross_tile_ids {
				seen_cross_tile_ids[id] = {}
				opacity = shown if has_opacity else default_opacity
			}
		}
		hidden := joint_opacity_state_is_hidden(&opacity)
		if hidden && !on_ground {
			// The vertices of a hidden run are all the same, so one that was
			// hidden stays as it is.
			if text, ok := &symbol.text.?; ok && !was_all_hidden[0] {
				runs := text_runs_all(&text.runs)
				for run in text_runs_all_next(&runs) {
					hidden_changed |= hide_run(&bucket.text, &state.text, run, heights, &changes)
				}
			}
			if icon, ok := &symbol.icon.?; ok && !was_all_hidden[2 if icon.sdf else 1] {
				bucket_buf, state_buf := &bucket.icon, &state.icon
				if icon.sdf {
					bucket_buf, state_buf = &bucket.sdf_icon, &state.sdf_icon
				}
				runs := icon_part_runs(icon)
				for run in icon_part_runs_next(&runs) {
					hidden_changed |= hide_run(bucket_buf, state_buf, run, heights, &changes)
				}
			}
			continue
		}
		if text, ok := &symbol.text.?; ok {
			vertex := symbol_bucket_opacity_attributes(opacity.text.placed, opacity.text.opacity)
			line_id := id if !mln_engine.opacity_state_is_hidden(opacity.text) else 0
			runs := text_runs_all(&text.runs)
			for run in text_runs_all_next(&runs) {
				if run < len(state.text.line_ids) {
					state.text.line_ids[run] = line_id
				}
				hidden_changed |= set_run_opacity(&bucket.text, &state.text, run, hidden, vertex, heights, &changes)
			}
		}
		if icon, ok := &symbol.icon.?; ok {
			vertex := symbol_bucket_opacity_attributes(opacity.icon.placed, opacity.icon.opacity)
			bucket_buf, state_buf := &bucket.icon, &state.icon
			if icon.sdf {
				bucket_buf, state_buf = &bucket.sdf_icon, &state.sdf_icon
			}
			line_id := id if !mln_engine.opacity_state_is_hidden(opacity.icon) else 0
			runs := icon_part_runs(icon)
			for run in icon_part_runs_next(&runs) {
				if run < len(state_buf.line_ids) {
					state_buf.line_ids[run] = line_id
				}
				hidden_changed |= set_run_opacity(bucket_buf, state_buf, run, hidden, vertex, heights, &changes)
			}
		}
	}
	if mln_style.evaluated_uniform(&layout.symbol_placement) != .Point {
		for buffer in ([3]^Buffer_Placement_State{&state.text, &state.icon, &state.sdf_icon}) {
			clear(&buffer.visible_runs)
			if buffer.all_hidden {
				continue
			}
			for hidden, run in buffer.hidden {
				if !hidden {
					append(&buffer.visible_runs, u32(run))
				}
			}
		}
	}
	if hidden_changed || any_was_empty {
		state.hidden_revision += 1
	}
	if hidden_changed {
		// Reindexing another bucket in the same layer can flip duplicate
		// suppression here without changing this bucket's own revision.
		state.positions_stamp = nil
		mln_style.sorted_map_clear(&state.layer_positions_stamps)
	}
	if resort || state.sorted_angle == max(f32) {
		changes.sort |= symbol_placement_state_sort_features(state, bucket, f32(-mln_engine.view_bearing_rad(view)))
	}
	state.opacities_placement = self.stamps.placement
	return changes
}

// Lays out where the bucket's labels draw, for those that follow their
// lines, take variable anchors or turn upright, of `tile` at the
// layer's text and icon translations, and returns whether that changed
// them: not when they were laid out from the same inputs. With a layer
// ID, lays out that layer's own positions, which it needs only at
// another translation than the leader's. Copies `layer_id`.
@(private)
shown_update_bucket_positions :: proc(
	self: ^Shown,
	bucket: ^Symbol_Bucket,
	state: ^Symbol_Placement_State,
	view: ^mln_engine.View,
	tile: ^mln_engine.Placed_Tile,
	text_translate: ^Symbol_Translate,
	icon_translate: ^Symbol_Translate,
	layer_id: Maybe(string),
) -> bool {
	layout := &bucket.layout.symbol_layout_properties
	along_line := mln_style.evaluated_uniform(&layout.symbol_placement) != .Point
	has_text := symbol_bucket_has_text_data(bucket)
	cpu_variable_anchors :=
		has_text && symbol_bucket_has_variable_text_anchors(bucket) && !uses_gpu_variable_anchors(bucket)
	text_translation := translation(tile.id, text_translate, view)
	icon_translation := translation(tile.id, icon_translate, view)
	follower_id, is_follower := layer_id.?
	if !is_follower {
		state.dynamic_text_translation = text_translation
		state.dynamic_icon_translation = icon_translation
	} else {
		moved :=
			text_translation != state.dynamic_text_translation || icon_translation != state.dynamic_icon_translation
		if (!along_line && !cpu_variable_anchors) ||
		   (!symbol_placement_state_has_layer_dynamic_attribute_data(state, follower_id) && !moved) {
			return false
		}
	}

	// Labels at their anchors that turn upright, and those that the shader
	// shifts to their variable anchors, follow only what placement shows; the
	// others follow the camera too.
	follows_view := along_line || cpu_variable_anchors
	stamp := Positions_Stamp {
		placement               = self.stamps.placement,
		cross_tile_ids_revision = state.cross_tile_ids_revision,
		hidden_revision         = state.hidden_revision,
	}
	if follows_view {
		stamp.view = Positions_Stamp_View {
			view_version = self.stamps.view,
			tile         = tile.overscaled_id,
			translations = {text_translation, icon_translation},
		}
	}
	laid_out_from: ^Positions_Stamp
	if !is_follower {
		laid_out_from, _ = &state.positions_stamp.?
	} else {
		laid_out_from, _ = mln_style.sorted_map_get(&state.layer_positions_stamps, follower_id)
	}
	if laid_out_from != nil && positions_stamp_equal(laid_out_from, &stamp) {
		return false
	}
	same_hidden :=
		laid_out_from != nil &&
		laid_out_from.hidden_revision == stamp.hidden_revision &&
		laid_out_from.cross_tile_ids_revision == stamp.cross_tile_ids_revision
	laid_out := shown_lay_out_positions(
		self,
		bucket,
		state,
		view,
		tile,
		layer_id,
		{text_translation, icon_translation},
		same_hidden,
	)
	if !is_follower {
		state.positions_stamp = stamp
	} else if stamped, ok := mln_style.sorted_map_get(&state.layer_positions_stamps, follower_id); ok {
		stamped^ = stamp
	} else {
		mln_style.sorted_map_insert(
			&state.layer_positions_stamps,
			strings.clone(follower_id, state.layer_positions_stamps.allocator),
			stamp,
		)
	}
	return laid_out
}

// `shown_update_bucket_positions`' layout, at the text's and the icons'
// translations in tile units, in that order. `same_hidden`: the symbols hidden at
// the last layout are, with the same ids.
@(private = "file")
shown_lay_out_positions :: proc(
	self: ^Shown,
	bucket: ^Symbol_Bucket,
	state: ^Symbol_Placement_State,
	view: ^mln_engine.View,
	tile: ^mln_engine.Placed_Tile,
	layer_id: Maybe(string),
	translations: [2][2]f32,
	same_hidden: bool,
) -> bool {
	text_translation, icon_translation := translations[0], translations[1]
	_, is_follower := layer_id.?
	layout := &bucket.layout.symbol_layout_properties
	along_line := mln_style.evaluated_uniform(&layout.symbol_placement) != .Point
	has_text := symbol_bucket_has_text_data(bucket)
	has_variable_anchors := symbol_bucket_has_variable_text_anchors(bucket) && has_text
	tile_projector := mln_engine.Tile_Projector {
		view    = view,
		tile_id = tile.id,
		data    = tile.projection,
	}
	heights := symbol_heights_make(self.ground, tile.id, layout)
	if !along_line {
		if has_variable_anchors && uses_gpu_variable_anchors(bucket) {
			shown_lay_out_gpu_variable_anchors(self, bucket, state, layer_id)
			return true
		}
		if has_variable_anchors {
			shown_lay_out_variable_anchors(
				self,
				bucket,
				state,
				view,
				tile,
				layer_id,
				&tile_projector,
				text_translation,
			)
			return true
		}
		if bucket.allow_vertical_placement && has_text {
			shown_lay_out_orientations(self, bucket, state, layer_id)
			return true
		}
		return false
	}

	laid_out := false
	// The icons that turn with the map follow their lines; the
	// others draw at their anchors.
	alignment := Line_Label_Alignment {
		glyphs       = label_alignment_icon(layout, .Map),
		keep_upright = mln_style.evaluated_uniform(&layout.icon_keep_upright),
	}
	text_state := &state.text
	for pair in ([2]Buffer_And_State{{&bucket.sdf_icon, &state.sdf_icon, true}, {&bucket.icon, &state.icon, false}}) {
		buffer, buf_state := pair.buffer, pair.state
		if len(buffer.map_triangles.segments) == 0 {
			continue
		}
		only_lines := len(buffer.triangles.segments) == 0
		if same_hidden && buf_state.all_hidden && only_lines {
			continue
		}
		// The runs that follow their lines, where not all of them do.
		follows: []bool
		if !only_lines {
			follows = make([]bool, len(buffer.placed_symbols), context.temp_allocator)
			for &symbol in bucket.symbol_instances {
				icon, ok := &symbol.icon.?
				if !ok || icon.sdf != pair.sdf || icon.rotation != .Map {
					continue
				}
				runs := icon_part_runs(icon)
				for run in icon_part_runs_next(&runs) {
					if run < len(follows) {
						follows[run] = true
					}
				}
			}
		}
		visible_runs: Maybe([]u32)
		if same_hidden && len(buf_state.opacity_attribute_data) != 0 {
			visible_runs = buf_state.visible_runs[:]
		}
		history := Line_History {
			ids          = buf_state.line_ids[:],
			orientations = &self.symbols.icon_line_orientations,
			leader       = !is_follower,
		}
		projection := Line_Label_Projection {
			projector   = &tile_projector,
			heights     = heights,
			size_binder = &bucket.icon_size_binder,
			translation = icon_translation,
			alignment   = alignment,
			history     = history if len(buf_state.line_ids) > 0 else nil,
		}
		result := reproject_line_labels(
			buffer_placement_state_positions(buf_state, layer_id),
			mln_engine.geometry_list_len(&buffer.attribute_data),
			buffer.placed_symbols[:],
			buf_state.hidden[:],
			visible_runs,
			&buffer.pools,
			&projection,
			self.line_placer,
			follows,
		)
		buffer_placement_state_set_all_clipped(buf_state, layer_id, !result.any_line_drawn)
		// A buffer of only labels along lines doesn't draw while none of them is
		// on screen (`collect_visible_draws`), so its draws needn't copy them.
		laid_out |= result.changed && (result.any_line_drawn || !only_lines || visible_runs == nil)
	}
	rotation_alignment := mln_style.evaluated_uniform(&layout.text_rotation_alignment)
	if has_text && rotation_alignment != .Viewport && !(same_hidden && text_state.all_hidden) {
		visible_runs: Maybe([]u32)
		if same_hidden && len(text_state.opacity_attribute_data) != 0 {
			visible_runs = text_state.visible_runs[:]
		}
		history := Line_History {
			ids          = text_state.line_ids[:],
			orientations = &self.symbols.text_line_orientations,
			leader       = !is_follower,
		}
		projection := Line_Label_Projection {
			projector = &tile_projector,
			heights = heights,
			size_binder = &bucket.text_size_binder,
			translation = text_translation,
			alignment = {
				glyphs = label_alignment_text(layout),
				keep_upright = mln_style.evaluated_uniform(&layout.text_keep_upright),
			},
			history = history if len(text_state.line_ids) > 0 else nil,
		}
		result := reproject_line_labels(
			buffer_placement_state_positions(text_state, layer_id),
			mln_engine.geometry_list_len(&bucket.text.attribute_data),
			bucket.text.placed_symbols[:],
			text_state.hidden[:],
			visible_runs,
			&bucket.text.pools,
			&projection,
			self.line_placer,
			nil,
		)
		buffer_placement_state_set_all_clipped(text_state, layer_id, !result.any_line_drawn)
		laid_out |= result.changed && (result.any_line_drawn || visible_runs == nil)
	}
	return laid_out
}

// Gives the glyphs of each label the shift per em to the variable anchor it
// took, by which the vertex shader moves them from their projected anchor.
@(private = "file")
shown_lay_out_gpu_variable_anchors :: proc(
	self: ^Shown,
	bucket: ^Symbol_Bucket,
	state: ^Symbol_Placement_State,
	layer_id: Maybe(string),
) {
	allow_vertical := bucket.allow_vertical_placement
	placed_any := false
	positions, hidden := buffer_placement_state_positions_and_hidden(
		&state.text,
		layer_id,
		mln_engine.geometry_list_len(&bucket.text.attribute_data),
	)
	runs := bucket.text.placed_symbols[:]
	for &symbol, index in bucket.symbol_instances {
		text := (&symbol.text.?) or_continue
		id := symbol_placement_state_cross_tile_id(state, index)
		offset: ^Variable_Offset
		if id != 0 {
			offset, _ = &self.symbols.variable_offsets[id]
		}
		text_runs := text_runs_all(&text.runs)
		for run_index, orientation in text_runs_all_next(&text_runs) {
			if run_index >= len(runs) {
				continue
			}
			run := &runs[run_index]
			glyphs := pool_range_len(run.glyph_offsets)
			is_hidden := run_index < len(hidden) && hidden[run_index]
			if offset == nil || is_hidden || !shown_shows_run(self, allow_vertical, text, id, run_index, orientation) {
				hide_glyphs(glyphs, positions)
				continue
			}
			placed_any = true
			shift_per_em := variable_offset_render_shift(offset, 1.0)
			for _ in 0 ..< glyphs {
				add_dynamic_attributes(shift_per_em, run.angle, 0.0, positions)
			}
		}
	}
	if layer_id == nil {
		state.has_variable_placement = placed_any
	}
}

// Moves each label to the variable anchor it took, and an icon fitted
// to it with it.
@(private = "file")
shown_lay_out_variable_anchors :: proc(
	self: ^Shown,
	bucket: ^Symbol_Bucket,
	state: ^Symbol_Placement_State,
	view: ^mln_engine.View,
	tile: ^mln_engine.Placed_Tile,
	layer_id: Maybe(string),
	tile_projector: ^mln_engine.Tile_Projector,
	translation: [2]f32,
) {
	layout := &bucket.layout.symbol_layout_properties
	zoom := f32(mln_engine.view_zoom(view))
	alignment := label_alignment_text(layout)
	fit_icons :=
		mln_style.evaluated_uniform(&layout.icon_text_fit) != .None &&
		(symbol_bucket_has_icon_data(bucket) || symbol_bucket_has_sdf_icon_data(bucket))
	// The shader leaves the translation to us for variable anchors, so
	// the shifted anchor carries it.
	heights := symbol_heights_make(self.ground, tile.id, layout)
	shift := Anchor_Shift {
		bucket         = bucket,
		view           = view,
		tile_projector = tile_projector,
		translation    = translation,
		alignment      = alignment,
		text_size      = symbol_size_binder_evaluate_for_zoom(&bucket.text_size_binder, mln_engine.view_zoom(view)),
		tile_scale     = f32(support.exp2(mln_engine.view_zoom(view) - f64(tile.overscaled_id.overscaled_z))),
		label_plane    = label_plane_projector_make(
			tile_projector,
			heights,
			alignment,
			mln_engine.unwrapped_tile_id_pixels_to_tile_units(tile.id, 1.0, zoom),
			translation,
		),
		east           = {1, 0},
		south          = {0, 1},
	}
	// The shift follows the axes the collision box was projected along,
	// so the label lands in its own box.
	if alignment.pitch == .Map && alignment.rotation == .Viewport {
		east, south := mln_engine.tile_skew_vectors(view)
		shift.east = ([2]f32)(east)
		shift.south = ([2]f32)(south)
	}

	allow_vertical := bucket.allow_vertical_placement
	symbols := bucket.symbol_instances[:]
	// Where each symbol's icon, and the icon fitted to its vertical
	// text, follow its text.
	icon_anchors := make([][2]Maybe([2]f32), len(symbols) if fit_icons else 0, context.temp_allocator)
	placed_any := false
	{
		positions, hidden := buffer_placement_state_positions_and_hidden(
			&state.text,
			layer_id,
			mln_engine.geometry_list_len(&bucket.text.attribute_data),
		)
		runs := bucket.text.placed_symbols[:]
		for &symbol, index in symbols {
			text := (&symbol.text.?) or_continue
			id := symbol_placement_state_cross_tile_id(state, index)
			offset: ^Variable_Offset
			if id != 0 {
				offset, _ = &self.symbols.variable_offsets[id]
			}
			text_runs := text_runs_all(&text.runs)
			for run_index, orientation in text_runs_all_next(&text_runs) {
				if run_index >= len(runs) {
					continue
				}
				run := &runs[run_index]
				glyphs := pool_range_len(run.glyph_offsets)
				is_hidden := run_index < len(hidden) && hidden[run_index]
				if offset == nil ||
				   is_hidden ||
				   !shown_shows_run(self, allow_vertical, text, id, run_index, orientation) {
					hide_glyphs(glyphs, positions)
					continue
				}
				placed_any = true
				anchor, fits := anchor_shift_of(&shift, offset, run)
				if !fits {
					hide_glyphs(glyphs, positions)
					continue
				}
				if index < len(icon_anchors) && icon_anchors[index][int(orientation)] == nil {
					icon_anchors[index][int(orientation)] = anchor
				}
				for _ in 0 ..< glyphs {
					add_dynamic_attributes(anchor, run.angle, 0.0, positions)
				}
			}
		}
	}
	if layer_id == nil {
		state.has_variable_placement = placed_any
	}
	if !(fit_icons && placed_any) {
		return
	}
	for pair in ([2]Buffer_And_State{{&bucket.icon, &state.icon, false}, {&bucket.sdf_icon, &state.sdf_icon, true}}) {
		positions, hidden := buffer_placement_state_positions_and_hidden(
			pair.state,
			layer_id,
			mln_engine.geometry_list_len(&pair.buffer.attribute_data),
		)
		runs := pair.buffer.placed_symbols[:]
		for &symbol, index in symbols {
			icon := (&symbol.icon.?) or_continue
			if icon.sdf != pair.sdf {
				continue
			}
			icon_runs := icon_part_runs(icon)
			for run_index, orientation in icon_part_runs_next(&icon_runs) {
				if run_index >= len(runs) {
					continue
				}
				run := &runs[run_index]
				glyphs := pool_range_len(run.glyph_offsets)
				is_hidden := run_index < len(hidden) && hidden[run_index]
				anchor, ok := icon_anchors[index][int(orientation)].?
				if !ok || is_hidden {
					hide_glyphs(glyphs, positions)
					continue
				}
				for _ in 0 ..< glyphs {
					add_dynamic_attributes(anchor, run.angle, 0.0, positions)
				}
			}
		}
	}
}

// Shows each label in the orientation it was placed in, and an icon
// fitted to it with it.
@(private = "file")
shown_lay_out_orientations :: proc(
	self: ^Shown,
	bucket: ^Symbol_Bucket,
	state: ^Symbol_Placement_State,
	layer_id: Maybe(string),
) {
	layout := &bucket.layout.symbol_layout_properties
	fit_icons := mln_style.evaluated_uniform(&layout.icon_text_fit) != .None
	allow_vertical := bucket.allow_vertical_placement
	// Appends the vertices of the run `run_index` of `placed`: at its anchor
	// where it is of the orientation shown.
	write_run :: proc(
		placed: []Placed_Symbol,
		positions: ^[dynamic]Symbol_Dynamic_Layout_Vertex,
		hidden: []bool,
		shown: Maybe(mln_style.Text_Writing_Mode_Type),
		run_index: int,
		orientation: mln_style.Text_Writing_Mode_Type,
	) {
		if run_index >= len(placed) {
			return
		}
		run := &placed[run_index]
		glyphs := pool_range_len(run.glyph_offsets)
		if (run_index < len(hidden) && hidden[run_index]) || shown != orientation {
			hide_glyphs(glyphs, positions)
			return
		}
		for _ in 0 ..< glyphs {
			add_dynamic_attributes(run.anchor_point, run.angle, 0.0, positions)
		}
	}
	{
		positions, hidden := buffer_placement_state_positions_and_hidden(
			&state.text,
			layer_id,
			mln_engine.geometry_list_len(&bucket.text.attribute_data),
		)
		for &symbol, index in bucket.symbol_instances {
			text := (&symbol.text.?) or_continue
			shown := shown_orientation_of(self, allow_vertical, symbol_placement_state_cross_tile_id(state, index))
			runs := text_runs_all(&text.runs)
			for run, orientation in text_runs_all_next(&runs) {
				write_run(bucket.text.placed_symbols[:], positions, hidden, shown, run, orientation)
			}
		}
	}
	// An icon fitted to its text turns with it.
	if !fit_icons {
		return
	}
	for pair in ([2]Buffer_And_State{{&bucket.icon, &state.icon, false}, {&bucket.sdf_icon, &state.sdf_icon, true}}) {
		positions, hidden := buffer_placement_state_positions_and_hidden(
			pair.state,
			layer_id,
			mln_engine.geometry_list_len(&pair.buffer.attribute_data),
		)
		for &symbol, index in bucket.symbol_instances {
			icon := (&symbol.icon.?) or_continue
			if icon.sdf != pair.sdf {
				continue
			}
			shown := shown_orientation_of(self, allow_vertical, symbol_placement_state_cross_tile_id(state, index))
			runs := icon_part_runs(icon)
			for run, orientation in icon_part_runs_next(&runs) {
				write_run(pair.buffer.placed_symbols[:], positions, hidden, shown, run, orientation)
			}
		}
	}
}

// Hides run `run` of `buffer`'s `state`, unless it is hidden. Otherwise
// `set_run_opacity`.
@(private = "file")
hide_run :: proc(
	buffer: ^Buffer,
	state: ^Buffer_Placement_State,
	run: int,
	heights: Symbol_Heights,
	changes: ^mln_engine.Bucket_Changes,
) -> bool {
	if run < len(state.hidden) && state.hidden[run] {
		return false
	}
	if run < len(state.line_ids) {
		state.line_ids[run] = 0
	}
	return set_run_opacity(buffer, state, run, true, {}, heights, changes)
}

// Sets run `run` of `buffer`'s `state` hidden or not, and its vertices'
// opacity to `vertex` and, where its symbols stand on the ground, their height
// above sea level to that of its anchor standing at `heights`. Notes in
// `changes` whether that changed the vertices, and returns whether the run
// changed visibility, which can also invalidate its positions.
@(private = "file")
set_run_opacity :: proc(
	buffer: ^Buffer,
	state: ^Buffer_Placement_State,
	run: int,
	hidden: bool,
	vertex: Symbol_Opacity_Vertex,
	heights: Symbol_Heights,
	changes: ^mln_engine.Bucket_Changes,
) -> bool {
	heights := heights
	if run >= len(buffer.placed_symbols) {
		return false
	}
	placed := &buffer.placed_symbols[run]
	changed := state.hidden[run] != hidden
	state.hidden[run] = hidden
	if !hidden {
		state.all_hidden = false
	}
	if previous, filled := fill_run(state.opacity_attribute_data[:], placed.glyph_offsets, vertex); filled {
		changes.opacity = true
		// A fade changes the triangles only when it crosses full invisibility.
		changes.sort |= symbol_opacity_vertex_visible(previous) != symbol_opacity_vertex_visible(vertex)
	}
	if symbol_heights_on_ground(&heights) {
		height := symbol_heights_at(&heights, placed.anchor_point, placed.height_offset)
		_, filled := fill_run(state.elevation_attribute_data[:], placed.glyph_offsets, height)
		changes.opacity |= filled
	}
	return changed
}

// Sets the vertices of the run `glyphs` to `value`, and returns their previous
// value, not ok where that changed nothing. Each glyph contributes four vertices
// in buffer order. All vertices of a run carry the same value.
@(private = "file")
fill_run :: proc(vertices: []$T, glyphs: Pool_Range, value: T) -> (previous: T, ok: bool) {
	run := pool_range_of({start = 4 * glyphs.start, len = 4 * glyphs.len}, vertices)
	if len(run) == 0 || run[0] == value {
		return {}, false
	}
	previous = run[0]
	slice.fill(run, value)
	return previous, true
}

// A buffer of a bucket with its placement state, and whether it is the SDF
// icons'. Stack-built; its pointers are borrowed: valid during the loop.
@(private = "file")
Buffer_And_State :: struct {
	buffer: ^Buffer,
	state:  ^Buffer_Placement_State,
	sdf:    bool,
}

// What `shown_lay_out_variable_anchors` shifts the anchors of its symbols with.
// Stack-built; its pointers are borrowed: valid during that call.
@(private = "file")
Anchor_Shift :: struct {
	bucket:         ^Symbol_Bucket,
	view:           ^mln_engine.View,
	tile_projector: ^mln_engine.Tile_Projector,
	translation:    [2]f32,
	alignment:      Label_Alignment,
	text_size:      Zoom_Evaluated_Size,
	// The scale of the view's zoom over the tile's.
	tile_scale:     f32,
	label_plane:    Label_Plane_Projector,
	// The axes a label pitched with the map shifts along.
	east:           [2]f32,
	south:          [2]f32,
}

// The anchor of `run`, in the label plane, shifted by `offset`; `ok` is false where a
// label aligned with the viewport is behind the camera or the horizon.
@(private = "file")
anchor_shift_of :: proc(
	self: ^Anchor_Shift,
	offset: ^Variable_Offset,
	run: ^Placed_Symbol,
) -> (
	shifted_anchor: [2]f32,
	ok: bool,
) {
	label_plane := label_plane_projector_raised(&self.label_plane, run.height_offset)
	tile_anchor := run.anchor_point
	projected: Projected_Point
	if self.alignment.pitch == .Map {
		projected = label_plane_projector_to_clip_space_from_tile(&label_plane, tile_anchor)
	} else {
		projected = label_plane_projector_project(&label_plane, tile_anchor)
	}
	if self.alignment.pitch == .Viewport &&
	   (projected.occluded ||
			   projected.camera_distance <= 0.0 ||
			   mln_engine.tile_projector_is_past_mercator_horizon(
				   self.tile_projector,
				   f64(projected.camera_distance),
			   )) {
		return {}, false
	}
	projected_anchor := projected.point
	perspective_ratio :=
		0.5 + 0.5 * (f32(mln_engine.view_camera_to_center_distance(self.view)) / projected.camera_distance)
	size := evaluate_size_for_feature(&self.text_size, run) * perspective_ratio / mln_engine.ONE_EM
	if self.alignment.pitch == .Map {
		// From pixels to tile units.
		size *= self.bucket.tile_pixel_ratio / self.tile_scale
	}
	shift := variable_offset_render_shift(offset, size)
	if self.alignment.pitch == .Map {
		// Pitched text shifts in tile units before it projects.
		tile_point := ([2]f64)(tile_anchor + self.translation)
		correction := f32(mln_engine.tile_projector_map_aligned_scale_at(self.tile_projector, &tile_point))
		shifted := tile_anchor + (self.east * shift.x + self.south * shift.y) * correction
		return label_plane_projector_project(&label_plane, shifted).point, true
	}
	if self.alignment.rotation == .Map {
		// Viewport labels stay east-west aligned, so the shift
		// follows the projected east, at the anchor's height, as
		// the shaders and the collision box turn it.
		elevation := label_plane_projector_elevation(&label_plane, tile_anchor)
		east := label_plane_projector_project_at(&label_plane, tile_anchor + {1, 0}, elevation).point
		to_east := east - projected_anchor
		angle := support.atan(to_east.y / to_east.x) + (math.PI if to_east.x < 0.0 else 0.0)
		return projected_anchor + glam.vec2_rotate(glam.vec2_from_angle(angle), shift), true
	}
	return projected_anchor + shift, true
}

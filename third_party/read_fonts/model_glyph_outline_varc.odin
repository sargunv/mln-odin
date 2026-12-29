package mln_third_party_read_fonts

// Outlines from variable composites in `VARC`.
//
// A variable composite glyph is a tree of components. Each component is a
// transformed glyph drawn at its own location in the font's variation space,
// and may itself be a composite. The leaves are glyphs from the font's base
// outline source, `glyf` or CFF. They are drawn by the `Outline_Glyphs`
// that produced the composite.
//
// The working memory an `Outline_Varc_Glyph` needs depends on its
// nesting depth and its largest leaf. The tree is walked to measure them the
// first time the size is needed, and the result is kept. Drawing splits that
// memory into typed slices, as the `glyf` loader does, so a composite needs
// no memory beyond that buffer.

import "base:intrinsics"
import "core:slice"
import "core:sync"
import "mln:support"
import font_types "mln:third_party/font_types"

// Provides the data that `outlines_draw` needs from outside the table.
//
// This includes the font's location and the glyphs at the leaves of a
// composite.
//
// An interface: an implementation embeds a `Varc_Context` and finds itself from
// it with `container_of`; callers borrow `^Varc_Context`.
@(private)
Varc_Context :: struct {
	vtable: ^Varc_Context_VTable,
}

@(private)
Varc_Context_VTable :: struct {
	// Returns the normalized variation coordinates of the font's location.
	//
	// A component that resets unspecified axes uses these values.
	coords:            proc(self: ^Varc_Context) -> []font_types.F2_Dot14,
	// Draws `glyph` into `sink` at the normalized coordinates `coords`.
	//
	// The `coords` may differ from the context's own. `ppem` is the size of
	// the composite, or nil for font units. `buf` is working memory of
	// at least `glyph_buffer_size` bytes for the glyph.
	draw_glyph:        proc(
		self: ^Varc_Context,
		glyph: font_types.Glyph_Id,
		coords: []font_types.F2_Dot14,
		ppem: Maybe(f32),
		buf: []u8,
		sink: ^Path_Sink,
	) -> Error,
	// Returns the size in bytes of the working memory needed to draw
	// `glyph`.
	glyph_buffer_size: proc(self: ^Varc_Context, glyph: font_types.Glyph_Id) -> int,
}

// Returns the normalized variation coordinates of the font's location.
//
// A component that resets unspecified axes uses these values. Borrowed:
// valid while the context is.
@(private)
varc_context_coords :: #force_inline proc(self: ^Varc_Context) -> []font_types.F2_Dot14 {
	return self.vtable.coords(self)
}

// Draws `glyph` into `sink` at the normalized coordinates `coords`.
//
// The `coords` may differ from `varc_context_coords`. `ppem` is the size of
// the composite, or nil for font units. `buf` is working memory of
// at least `varc_context_glyph_buffer_size` bytes for the glyph.
@(private)
varc_context_draw_glyph :: #force_inline proc(
	self: ^Varc_Context,
	glyph: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
	ppem: Maybe(f32),
	buf: []u8,
	sink: ^Path_Sink,
) -> Error {
	return self.vtable.draw_glyph(self, glyph, coords, ppem, buf, sink)
}

// Returns the size in bytes of the working memory needed to draw `glyph`.
@(private)
varc_context_glyph_buffer_size :: #force_inline proc(self: ^Varc_Context, glyph: font_types.Glyph_Id) -> int {
	return self.vtable.glyph_buffer_size(self, glyph)
}

// A composite glyph, ready to draw.
//
// The memory a draw needs depends on the whole tree, so the tree is
// measured the first time that is asked for, not when the outline is made.
//
// It owns nothing. Copy one that other threads may be measuring with
// `outline_clone`, which reads its atomics.
@(private)
Outline :: struct {
	glyph:          font_types.Glyph_Id,
	coverage_index: u32,
	measured:       Measured,
}

// A copy that keeps what measuring the tree found.
@(private)
outline_clone :: proc(self: ^Outline) -> Outline {
	return {glyph = self.glyph, coverage_index = self.coverage_index, measured = measured_clone(&self.measured)}
}

// What measuring a composite's tree found, kept in atomics so an outline
// stays cheap to clone and safe to share.
//
// Two threads that measure at once store the same values. The zero value is not
// measured yet. Crosses threads.
@(private)
Measured :: struct {
	// `MEASURED_UNMEASURED` until the tree is measured. Then one of the
	// other states in the low two bits, with the nesting depth above them.
	state: u32, // atomic
	// The size in bytes of the largest leaf, once `state` says so.
	leaf:  int, // atomic
}

@(private)
MEASURED_UNMEASURED :: u32(0)
@(private)
MEASURED_MEASURED :: u32(1)
@(private)
MEASURED_MALFORMED :: u32(2)
@(private)
MEASURED_OVER_LIMIT :: u32(3)
@(private)
MEASURED_STATE_BITS :: u32(2)

// Loads both atomics.
@(private)
measured_clone :: proc(self: ^Measured) -> Measured {
	return {
		state = sync.atomic_load_explicit(&self.state, .Acquire),
		leaf = sync.atomic_load_explicit(&self.leaf, .Relaxed),
	}
}

// Provides access to the variable composite glyphs in a font.
//
// It owns nothing: its tables borrow the font data. A component borrows `varc`,
// so the value must not move while one is read.
@(private)
Outlines :: struct {
	varc:         Varc,
	coverage:     Coverage_Table,
	var_store:    Maybe(Multi_Item_Variation_Store),
	regions:      Maybe(Sparse_Variation_Region_List),
	units_per_em: u16,
	axis_count:   int,
	// The length of the longest axis index list in the table.
	//
	// A list longer than `axis_count` repeats an axis, and the later value
	// wins.
	index_count:  int,
}

// Creates a new set of composite glyphs from `varc`.
//
// `axis_count` is the number of variation axes that components can set.
// A font without `fvar` can still have axes in `gvar` or the CFF2
// variation store.
@(private)
outlines_make :: proc(varc: Varc, units_per_em: u16, axis_count: int) -> (outlines: Outlines, err: Read_Error) {
	varc := varc
	coverage := varc_coverage(&varc) or_return
	var_store: Maybe(Multi_Item_Variation_Store)
	regions: Maybe(Sparse_Variation_Region_List)
	if store, store_err, ok := varc_multi_var_store(&varc); ok {
		if store_err != nil {
			return {}, store_err
		}
		store := store
		var_store = store
		regions = multi_item_variation_store_region_list(&store) or_return
	}
	list_count := 0
	if lists, lists_err, ok := varc_axis_indices_list(&varc); ok {
		if lists_err != nil {
			return {}, lists_err
		}
		lists := lists
		list_count = int(v2_index_count(&lists))
	}
	// An INDEX can declare a huge count without enough offset data.
	// Stop at the first unreadable entry so initialization stays bounded.
	index_count := 0
	for nth in 0 ..< list_count {
		list := varc_axis_indices(&varc, nth) or_return
		index_count = max(index_count, packed_deltas_count_or_compute(&list))
	}
	return {
			varc = varc,
			coverage = coverage,
			var_store = var_store,
			regions = regions,
			units_per_em = units_per_em,
			axis_count = axis_count,
			index_count = index_count,
		},
		nil
}

// Returns true if the table covers `glyph`.
@(private)
outlines_covers :: proc(self: ^Outlines, glyph: font_types.Glyph_Id) -> bool {
	_, ok := coverage_table_get(&self.coverage, glyph)
	return ok
}

// Returns the outline for `glyph`.
//
// Returns `ok = false` if the table does not cover the glyph. The tree is
// read only when the glyph is drawn or its memory size is requested.
@(private)
outlines_outline :: proc(self: ^Outlines, glyph: font_types.Glyph_Id) -> (outline: Outline, ok: bool) {
	coverage_index := coverage_table_get(&self.coverage, glyph) or_return
	return {glyph = glyph, coverage_index = coverage_index}, true
}

// Returns the memory layout for drawing `outline`, measuring its tree
// the first time.
//
// Fails if the glyph data is malformed or the tree passes the recursion
// or edge limits. Every component counts, whatever its condition, so the
// answer is the same at every location.
@(private)
outlines_layout_of :: proc(self: ^Outlines, outline: ^Outline, ctx: ^Varc_Context) -> (layout: Layout, err: Error) {
	measured := &outline.measured
	state := sync.atomic_load_explicit(&measured.state, .Acquire)
	if state == MEASURED_UNMEASURED {
		walk := Walk {
			edges_left = MAX_COMPOSITE_EDGES,
		}
		leaf, measure_err := outlines_measure(self, outline.glyph, outline.coverage_index, ctx, &walk)
		code := MEASURED_MEASURED
		if measure_err != nil {
			code, leaf = MEASURED_MALFORMED, 0
		} else if walk.truncated {
			code, leaf = MEASURED_OVER_LIMIT, 0
		}
		state = code | u32(walk.depth) << MEASURED_STATE_BITS
		sync.atomic_store_explicit(&measured.leaf, leaf, .Relaxed)
		sync.atomic_store_explicit(&measured.state, state, .Release)
	}
	switch state & ((1 << MEASURED_STATE_BITS) - 1) {
	case MEASURED_MEASURED:
		depth := int(state >> MEASURED_STATE_BITS)
		return outlines_layout(self, depth, sync.atomic_load_explicit(&measured.leaf, .Relaxed)), .None
	case MEASURED_OVER_LIMIT:
		return {}, .Limit_Exceeded
	}
	return {}, .Malformed
}

// Returns the size in bytes of the memory for drawing `outline`, or zero
// if it cannot be drawn.
@(private)
outlines_required_memory_size :: proc(self: ^Outlines, outline: ^Outline, ctx: ^Varc_Context) -> int {
	layout, err := outlines_layout_of(self, outline, ctx)
	if err != .None {
		return 0
	}
	return layout_packed_len(&layout) or_else 0
}

// Returns the memory layout for a composite.
//
// `depth` is the nesting depth and `leaf` is the size in bytes of the
// largest leaf.
@(private = "file")
outlines_layout :: proc(self: ^Outlines, depth: int, leaf: int) -> Layout {
	return {
		depth = max(depth, 1),
		axis_count = self.axis_count,
		index_count = self.index_count,
		region_count = outlines_region_count(self),
		leaf = leaf,
	}
}

// Returns the number of variation regions, or zero if the table has no
// variation store.
@(private)
outlines_region_count :: proc(self: ^Outlines) -> int {
	if regions, ok := &self.regions.?; ok {
		return int(sparse_variation_region_list_region_count(regions))
	}
	return 0
}

// Measures the tree under a composite.
//
// Returns the size in bytes of the largest leaf and records the deepest
// nesting in `walk`. Every component is counted regardless of its
// condition, so the result is valid for any location.
@(private)
outlines_measure :: proc(
	self: ^Outlines,
	glyph: font_types.Glyph_Id,
	coverage_index: u32,
	ctx: ^Varc_Context,
	walk: ^Walk,
) -> (
	leaf: int,
	err: Read_Error,
) {
	// The caller filters out a glyph already on the stack, so this one
	// starts no cycle. The limits end the walk, and the outline is then
	// refused.
	if walk.stack.len >= MAX_RECURSION_DEPTH || walk.edges_left == 0 {
		walk.truncated = true
		return 0, nil
	}
	walk.edges_left -= 1
	glyph_stack_push(&walk.stack, glyph)
	walk.depth = max(walk.depth, walk.stack.len)
	record := varc_glyph(&self.varc, int(coverage_index)) or_return
	components := varc_glyph_components(&record)
	for component, component_err in varc_component_iter_next(&components) {
		if component_err != nil {
			return 0, component_err
		}
		component_gid := component.gid
		// A covered component nests, unless it is the glyph itself,
		// which drawing takes from the base, or one already being drawn,
		// which closes a cycle and draws nothing.
		covered_index, covered := coverage_table_get(&self.coverage, component_gid)
		covered = covered && component_gid != glyph
		component_leaf := 0
		if covered && !glyph_stack_contains(&walk.stack, component_gid) {
			component_leaf = outlines_measure(self, component_gid, covered_index, ctx, walk) or_return
		} else if walk.edges_left == 0 {
			// A leaf or a cycle is an edge of the tree too.
			walk.truncated = true
			break
		} else if covered {
			walk.edges_left -= 1
		} else {
			walk.edges_left -= 1
			component_leaf = varc_context_glyph_buffer_size(ctx, component_gid)
		}
		leaf = max(leaf, component_leaf)
	}
	glyph_stack_pop(&walk.stack)
	return leaf, nil
}

// Draws `outline` into `sink` at the location provided by `ctx`.
//
// The glyphs at the leaves are drawn by `ctx`. `ppem` is the size of
// the leaves, or nil for font units. It also scales the component
// offsets. `buf` must hold at least `outlines_required_memory_size` bytes.
@(private)
outlines_draw :: proc(
	self: ^Outlines,
	outline: ^Outline,
	ctx: ^Varc_Context,
	ppem: Maybe(f32),
	buf: []u8,
	sink: ^Path_Sink,
) -> Error {
	layout := outlines_layout_of(self, outline, ctx) or_return
	memory, ok := layout_carve(&layout, buf)
	if !ok {
		return .Insufficient_Memory
	}
	return outlines_draw_tree(self, outline, &layout, ctx, ppem, memory, sink)
}

// Implements `outlines_draw` with memory that is already split
// into slices.
@(private)
outlines_draw_tree :: proc(
	self: ^Outlines,
	outline: ^Outline,
	layout: ^Layout,
	ctx: ^Varc_Context,
	ppem: Maybe(f32),
	memory: Memory,
	sink: ^Path_Sink,
) -> Error {
	memory := memory
	scratch := &memory.scratch
	expand_coords(memory.font_coords, varc_context_coords(ctx))
	root_scalars, level_scalars, ok := split(memory.scalars, layout.region_count)
	if !ok {
		return .Insufficient_Memory
	}
	scalar_cache := scalar_cache_make(root_scalars)
	levels := Levels {
		coords       = memory.coords,
		scalars      = level_scalars,
		axis_count   = layout.axis_count,
		region_count = layout.region_count,
	}
	draw := Draw_Context {
		font_coords = memory.font_coords,
		scale       = linear_scale(ppem, self.units_per_em),
		ppem        = ppem,
		context_    = ctx,
	}
	store, has_store := &self.var_store.?
	regions, has_regions := &self.regions.?
	if has_store && has_regions {
		draw.store_regions = Draw_Context_Store_Regions{store, regions}
	}
	stack: Glyph_Stack
	return outlines_draw_glyph(
		self,
		outline.glyph,
		outline.coverage_index,
		draw.font_coords,
		font_types.matrix_identity(f32),
		&draw,
		&scalar_cache,
		levels,
		memory.leaf,
		sink,
		&stack,
		scratch,
	)
}

// Draws the composite `glyph` at `current_coords`, and what its components
// nest, through `parent_matrix`.
@(private = "file")
outlines_draw_glyph :: proc(
	self: ^Outlines,
	glyph: font_types.Glyph_Id,
	coverage_index: u32,
	current_coords: []font_types.F2_Dot14,
	parent_matrix: font_types.Matrix(f32),
	draw: ^Draw_Context,
	scalar_cache: ^Scalar_Cache,
	levels: Levels,
	leaf: []u8,
	sink: ^Path_Sink,
	stack: ^Glyph_Stack,
	scratch: ^Scratch,
) -> Error {
	// Past a limit the whole glyph fails rather than leaving out what
	// lies beyond it. The memory is sized by a walk that stops at the
	// same limits, so nothing past them has room to draw.
	if stack.len >= MAX_RECURSION_DEPTH || scratch.edges_left == 0 {
		return .Limit_Exceeded
	}
	scratch.edges_left -= 1
	record, record_err := varc_glyph(&self.varc, int(coverage_index))
	error_from_read_error(record_err) or_return
	// This level's run of coordinates and scalars, for components drawn
	// at another location.
	levels := levels
	level, level_ok := levels_next(&levels)
	if !level_ok {
		return .Insufficient_Memory
	}
	glyph_stack_push(stack, glyph)
	store_regions := draw.store_regions
	components := varc_glyph_components(&record)
	for {
		component, component_err := varc_component_iter_next(&components) or_break
		error_from_read_error(component_err) or_return
		met := outlines_component_condition_met(
			self,
			&component,
			current_coords,
			scalar_cache,
			scratch,
			store_regions,
		) or_return
		if !met {
			continue
		}
		component_gid := component.gid
		flags := component.flags
		coords_the_same :=
			!varc_flags_contains(flags, VARC_FLAGS_HAVE_AXES) &&
			!varc_flags_contains(flags, VARC_FLAGS_RESET_UNSPECIFIED_AXES)
		component_coords := current_coords
		if !coords_the_same {
			outlines_component_coords(
				self,
				&component,
				current_coords,
				level.coords,
				scalar_cache,
				scratch,
				draw.font_coords,
				store_regions,
			) or_return
			component_coords = level.coords
		}
		transform := component.transform
		apply_transform_variations(
			&component,
			current_coords,
			&transform,
			scalar_cache,
			scratch,
			store_regions,
		) or_return
		matrix_ := font_types.matrix_mul(
			parent_matrix,
			scale_matrix(decomposed_transform_matrix(&transform), draw.scale),
		)
		if component_gid != glyph {
			if child_index, covered := coverage_table_get(&self.coverage, component_gid); covered {
				if !glyph_stack_contains(stack, component_gid) {
					if coords_the_same {
						// The scalars are for these coordinates, so the
						// child shares them.
						outlines_draw_glyph(
							self,
							component_gid,
							child_index,
							current_coords,
							matrix_,
							draw,
							scalar_cache,
							level.rest,
							leaf,
							sink,
							stack,
							scratch,
						) or_return
					} else {
						child_cache := scalar_cache_make(level.scalars)
						outlines_draw_glyph(
							self,
							component_gid,
							child_index,
							component_coords,
							matrix_,
							draw,
							&child_cache,
							level.rest,
							leaf,
							sink,
							stack,
							scratch,
						) or_return
					}
					continue
				}
				// The component leads back to a glyph being drawn. The
				// cycle draws nothing, but it is an edge of the tree.
				if scratch.edges_left == 0 {
					return .Limit_Exceeded
				}
				scratch.edges_left -= 1
				continue
			}
		}
		// A leaf is an edge of the tree too.
		if scratch.edges_left == 0 {
			return .Limit_Exceeded
		}
		scratch.edges_left -= 1
		transform_sink := path_transform_sink_make(sink, matrix_)
		varc_context_draw_glyph(
			draw.context_,
			component_gid,
			component_coords,
			draw.ppem,
			leaf,
			&transform_sink.path_sink,
		) or_return
	}
	glyph_stack_pop(stack)
	return .None
}

// Writes the coordinates for drawing `component` to `coords`.
//
// `coords` holds one value per axis.
@(private)
outlines_component_coords :: proc(
	self: ^Outlines,
	component: ^Varc_Component,
	current_coords: []font_types.F2_Dot14,
	coords: []font_types.F2_Dot14,
	scalar_cache: ^Scalar_Cache,
	scratch: ^Scratch,
	font_coords: []font_types.F2_Dot14,
	store_regions: Maybe(Draw_Context_Store_Regions),
) -> Error {
	flags := component.flags
	if varc_flags_contains(flags, VARC_FLAGS_RESET_UNSPECIFIED_AXES) {
		expand_coords(coords, font_coords)
	} else {
		expand_coords(coords, current_coords)
	}
	if !varc_flags_contains(flags, VARC_FLAGS_HAVE_AXES) {
		return .None
	}
	axis_indices_index, has_index := component.axis_indices_index.?
	if !has_index {
		return .Malformed
	}
	num_axes, num_axes_err := outlines_axis_indices(self, int(axis_indices_index), scratch.axis_indices)
	error_from_read_error(num_axes_err) or_return
	axis_indices := scratch.axis_indices[:num_axes]
	if num_axes > len(scratch.axis_values) {
		return .Malformed
	}
	values := scratch.axis_values[:num_axes]
	stated := axis_values(component, values)
	values = values[:stated]
	if var_idx, has_var_idx := component.axis_values_var_index.?; has_var_idx {
		if var_idx != NO_VARIATION_INDEX && len(values) != 0 {
			pair, ok := store_regions.?
			if !ok || len(values) > len(scratch.deltas) {
				return .Malformed
			}
			deltas := scratch.deltas[:len(values)]
			error_from_read_error(
				compute_tuple_deltas(pair.store, pair.regions, var_idx, current_coords, scalar_cache, deltas),
			) or_return
			for &value, i in values {
				value += deltas[i]
			}
		}
	}
	for value, i in values {
		axis_index := int(axis_indices[i])
		if axis_index >= len(coords) {
			return .Malformed
		}
		raw := support.saturating_cast(i16, support.clamp_nan(support.round(value), f64(min(i16)), f64(max(i16))))
		coords[axis_index] = font_types.F2_Dot14(raw)
	}
	return .None
}

// Reads the `nth` list of axis indices into `out` and returns the
// number of indices.
@(private = "file")
outlines_axis_indices :: proc(self: ^Outlines, nth: int, out: []u16) -> (count: int, err: Read_Error) {
	packed := varc_axis_indices(&self.varc, nth) or_return
	it := packed_deltas_iter(&packed)
	for value in delta_run_iter_next(&it) {
		// `out` holds the longest list in the table.
		if count >= len(out) {
			return 0, Read_Error_Out_Of_Bounds{}
		}
		index := require_in_bounds(support.try_int_cast(u16, value)) or_return
		out[count] = index
		count += 1
	}
	return count, nil
}

// Returns true if `component` has no condition or its condition holds at
// `coords`.
@(private)
outlines_component_condition_met :: proc(
	self: ^Outlines,
	component: ^Varc_Component,
	coords: []font_types.F2_Dot14,
	scalar_cache: ^Scalar_Cache,
	scratch: ^Scratch,
	store_regions: Maybe(Draw_Context_Store_Regions),
) -> (
	met: bool,
	err: Error,
) {
	condition_index, has_condition := component.condition_index.?
	if !has_condition {
		return true, .None
	}
	condition_list, list_err, ok := varc_condition_list(&self.varc)
	if !ok {
		return false, .Malformed
	}
	error_from_read_error(list_err) or_return
	offsets := condition_list_condition_offsets(&condition_list)
	if int(condition_index) >= len(offsets) {
		return false, .Malformed
	}
	// A null condition is unconditional; it is not a format-0 table.
	if font_types.big_endian_get(offsets[condition_index]) == 0 {
		return true, .None
	}
	conditions := condition_list_conditions(&condition_list)
	condition, condition_err := array_of_offsets_get(&conditions, int(condition_index))
	error_from_read_error(condition_err) or_return
	return eval_condition(&condition, coords, store_regions, scalar_cache, scratch)
}

// Data shared by every glyph in one draw. Built on the stack of
// `outlines_draw_tree`; every pointer and slice in it is Borrowed: valid
// until the draw returns.
@(private = "file")
Draw_Context :: struct {
	font_coords:   []font_types.F2_Dot14,
	// The factor that scales component offsets to the size of the leaves.
	scale:         f32,
	ppem:          Maybe(f32),
	context_:      ^Varc_Context `debug:"context"`,
	store_regions: Maybe(Draw_Context_Store_Regions),
}

// A table's variation store and its regions, which it has together or not at
// all.
@(private)
Draw_Context_Store_Regions :: struct {
	store:   ^Multi_Item_Variation_Store, // Borrowed: valid while the `Outlines` holding it lives.
	regions: ^Sparse_Variation_Region_List, // Borrowed: valid while the `Outlines` holding it lives.
}

// The maximum number of fields that one transform can vary.
//
// Together with the axis count, this bounds the length of a delta tuple.
@(private)
TRANSFORM_FIELD_COUNT :: 9

// The size of a composite's working memory and how it is split.
//
// A single buffer from the caller holds every slice that the walk uses.
// The slices are taken in descending order of alignment so that only the
// first one can need padding. The memory for drawing leaves comes last.
@(private)
Layout :: struct {
	// The nesting depth of the composites, at least one.
	depth:        int,
	axis_count:   int,
	// The length of the longest axis index list, which sizes the axis
	// indices, their values and their deltas.
	index_count:  int,
	region_count: int,
	// The size in bytes of the memory needed by the largest leaf.
	leaf:         int,
}

// Returns the length of the longest delta tuple a component reads.
@(private = "file")
layout_tuple_len :: proc(self: ^Layout) -> int {
	return max(self.index_count, TRANSFORM_FIELD_COUNT)
}

// Returns the size in bytes of the buffer needed for `layout_carve` to
// succeed.
//
// Returns `ok = false` if the table has more regions than memory can hold.
@(private)
layout_packed_len :: proc(self: ^Layout) -> (packed_len: int, ok: bool) {
	checked_add :: proc(a, b: int) -> (int, bool) {
		value, overflowed := intrinsics.overflow_add(a, b)
		return value, !overflowed
	}
	checked_mul :: proc(a, b: int) -> (int, bool) {
		value, overflowed := intrinsics.overflow_mul(a, b)
		return value, !overflowed
	}
	doubles := checked_add(layout_tuple_len(self), self.index_count) or_return
	scalars := checked_mul(self.depth + 1, self.region_count) or_return
	// The font's coordinates, one run per level, and the axis indices.
	halves := checked_mul(self.depth + 1, self.axis_count) or_return
	halves = checked_add(halves, self.index_count) or_return
	total := checked_mul(doubles, size_of(f64)) or_return
	total = checked_add(total, checked_mul(scalars, size_of(f32)) or_return) or_return
	total = checked_add(total, checked_mul(halves, size_of(u16)) or_return) or_return
	total = checked_add(total, self.leaf) or_return
	return checked_add(total, align_of(f64))
}

// Splits `buf` into the slices used by a draw, or returns `ok = false` if it
// is too short.
@(private)
layout_carve :: proc(self: ^Layout, buf: []u8) -> (memory: Memory, ok: bool) {
	deltas, axis_values_: []f64
	scalars: []f32
	font_coords, coords: []font_types.F2_Dot14
	axis_indices: []u16
	rest: []u8
	deltas, rest = take_slice(f64, buf, layout_tuple_len(self)) or_return
	axis_values_, rest = take_slice(f64, rest, self.index_count) or_return
	scalars, rest = take_slice(f32, rest, (self.depth + 1) * self.region_count) or_return
	font_coords, rest = take_slice(font_types.F2_Dot14, rest, self.axis_count) or_return
	coords, rest = take_slice(font_types.F2_Dot14, rest, self.depth * self.axis_count) or_return
	axis_indices, rest = take_slice(u16, rest, self.index_count) or_return
	if len(rest) < self.leaf {
		return {}, false
	}
	return {
			font_coords = font_coords,
			coords = coords,
			scalars = scalars,
			leaf = rest,
			scratch = {
				deltas = deltas,
				axis_values = axis_values_,
				axis_indices = axis_indices,
				edges_left = MAX_COMPOSITE_EDGES,
			},
		},
		true
}

// The working memory for one draw, split by a `Layout`. Every slice is
// Borrowed: valid while the buffer it was carved from is.
@(private)
Memory :: struct {
	// The font's coordinates, one per axis.
	font_coords: []font_types.F2_Dot14,
	// One run of coordinates per level of nesting.
	coords:      []font_types.F2_Dot14,
	// One run of region scalars for the root and one per level.
	scalars:     []f32,
	// The working memory for drawing leaves.
	leaf:        []u8,
	scratch:     Scratch,
}

// Slices that each level uses in turn, and the number of edges left to
// walk. Every slice is Borrowed: valid while the buffer it was carved from
// is.
@(private)
Scratch :: struct {
	deltas:       []f64,
	axis_values:  []f64,
	axis_indices: []u16,
	edges_left:   int,
}

// The unused runs of coordinates and scalars.
//
// There is one of each per level of nesting below the current one. Every slice
// is Borrowed: valid while the buffer it was carved from is.
@(private = "file")
Levels :: struct {
	coords:       []font_types.F2_Dot14,
	scalars:      []f32,
	axis_count:   int,
	region_count: int,
}

// The runs for one level, with the remaining runs for the levels below it.
// Every slice is Borrowed: valid while the buffer it was carved from is.
@(private = "file")
Level :: struct {
	coords:  []font_types.F2_Dot14,
	scalars: []f32,
	rest:    Levels,
}

// Takes the runs for one level, or returns `ok = false` if none are left.
@(private = "file")
levels_next :: proc(self: ^Levels) -> (level: Level, ok: bool) {
	coords, rest_coords := split(self.coords, self.axis_count) or_return
	scalars, rest_scalars := split(self.scalars, self.region_count) or_return
	return {
			coords = coords,
			scalars = scalars,
			rest = {
				coords = rest_coords,
				scalars = rest_scalars,
				axis_count = self.axis_count,
				region_count = self.region_count,
			},
		},
		true
}

// Splits `len_` elements off the front of `slice_`, or returns `ok = false`
// if it is too short.
@(private = "file")
split :: proc(slice_: []$T, len_: int) -> (front: []T, rest: []T, ok: bool) {
	if len_ > len(slice_) {
		return
	}
	return slice_[:len_], slice_[len_:], true
}

// The composites being walked, outermost first, used to detect cycles.
@(private)
Glyph_Stack :: struct {
	ids: [MAX_RECURSION_DEPTH]font_types.Glyph_Id,
	len: int,
}

@(private)
glyph_stack_contains :: proc(self: ^Glyph_Stack, glyph: font_types.Glyph_Id) -> bool {
	return slice.contains(self.ids[:self.len], glyph)
}

// Pushes `glyph`.
//
// Callers keep the depth below the limit, so there is always room.
@(private)
glyph_stack_push :: proc(self: ^Glyph_Stack, glyph: font_types.Glyph_Id) {
	if self.len < len(self.ids) {
		self.ids[self.len] = glyph
		self.len += 1
	}
}

@(private)
glyph_stack_pop :: proc(self: ^Glyph_Stack) {
	self.len = max(self.len - 1, 0)
}

// The state of a sizing walk.
@(private)
Walk :: struct {
	stack:      Glyph_Stack,
	edges_left: int,
	// The deepest nesting seen.
	depth:      int,
	// True if a limit stopped the walk early.
	truncated:  bool,
}

// The scalar for each region at one location, computed on first use.
@(private)
Scalar_Cache :: struct {
	values: []f32, // Borrowed: valid while the memory it was made over is.
}

// Marks a scalar that has not been computed.
//
// Scalars are in `[0, 1]`, so this value is never valid.
@(private)
SCALAR_CACHE_INVALID :: f32(2.0)

// A cache over `values`, one per region, with none computed.
@(private)
scalar_cache_make :: proc(values: []f32) -> Scalar_Cache {
	slice.fill(values, SCALAR_CACHE_INVALID)
	return {values}
}

@(private)
scalar_cache_get :: proc(self: ^Scalar_Cache, index: int) -> f32 {
	return self.values[index] if index < len(self.values) else SCALAR_CACHE_INVALID
}

@(private)
scalar_cache_set :: proc(self: ^Scalar_Cache, index: int, value: f32) {
	if index < len(self.values) {
		self.values[index] = value
	}
}

// Writes the axis values of `component` to `out`, one per axis index.
//
// Returns the number of slots written. If the component has axis values,
// every slot is written and any missing values are set to zero. If it has
// none, this returns zero.
@(private = "file")
axis_values :: proc(component: ^Varc_Component, out: []f64) -> int {
	packed := varc_component_axis_values(component)
	if packed == nil {
		return 0
	}
	slice.zero(out)
	it := packed_deltas_iter(packed)
	for &slot in out {
		value := delta_run_iter_next(&it) or_break
		slot = f64(value)
	}
	return len(out)
}

// Adds to `transform`, the transform of `component`, its deltas at `coords`.
@(private)
apply_transform_variations :: proc(
	component: ^Varc_Component,
	coords: []font_types.F2_Dot14,
	transform: ^Decomposed_Transform,
	scalar_cache: ^Scalar_Cache,
	scratch: ^Scratch,
	store_regions: Maybe(Draw_Context_Store_Regions),
) -> Error {
	var_idx, has_var_idx := component.transform_var_index.?
	if !has_var_idx {
		return .None
	}
	flags := component.flags
	TRANSFORM_MASK ::
		VARC_FLAGS_HAVE_TRANSLATE_X |
		VARC_FLAGS_HAVE_TRANSLATE_Y |
		VARC_FLAGS_HAVE_ROTATION |
		VARC_FLAGS_HAVE_SCALE_X |
		VARC_FLAGS_HAVE_SCALE_Y |
		VARC_FLAGS_HAVE_SKEW_X |
		VARC_FLAGS_HAVE_SKEW_Y |
		VARC_FLAGS_HAVE_TCENTER_X |
		VARC_FLAGS_HAVE_TCENTER_Y
	field_count := int(intrinsics.count_ones(u32(flags) & u32(TRANSFORM_MASK)))
	if field_count == 0 || var_idx == NO_VARIATION_INDEX {
		return .None
	}
	pair, ok := store_regions.?
	if !ok || field_count > len(scratch.deltas) {
		return .Malformed
	}
	deltas := scratch.deltas[:field_count]
	error_from_read_error(
		compute_tuple_deltas(pair.store, pair.regions, var_idx, coords, scalar_cache, deltas),
	) or_return
	// The next delta, or zero past the last.
	next :: proc(deltas: ^[]f64) -> f32 {
		if len(deltas) == 0 {
			return 0.0
		}
		delta := f32(deltas[0])
		deltas^ = deltas[1:]
		return delta
	}
	if varc_flags_contains(flags, VARC_FLAGS_HAVE_TRANSLATE_X) {
		transform.translate_x += next(&deltas)
	}
	if varc_flags_contains(flags, VARC_FLAGS_HAVE_TRANSLATE_Y) {
		transform.translate_y += next(&deltas)
	}
	if varc_flags_contains(flags, VARC_FLAGS_HAVE_ROTATION) {
		transform.rotation += next(&deltas) / 4096.0
	}
	if varc_flags_contains(flags, VARC_FLAGS_HAVE_SCALE_X) {
		transform.scale_x += next(&deltas) / 1024.0
	}
	if varc_flags_contains(flags, VARC_FLAGS_HAVE_SCALE_Y) {
		transform.scale_y += next(&deltas) / 1024.0
	}
	SKEW_OR_CENTER ::
		VARC_FLAGS_HAVE_SKEW_X | VARC_FLAGS_HAVE_SKEW_Y | VARC_FLAGS_HAVE_TCENTER_X | VARC_FLAGS_HAVE_TCENTER_Y
	if varc_flags_intersects(flags, SKEW_OR_CENTER) {
		if varc_flags_contains(flags, VARC_FLAGS_HAVE_SKEW_X) {
			transform.skew_x += next(&deltas) / 4096.0
		}
		if varc_flags_contains(flags, VARC_FLAGS_HAVE_SKEW_Y) {
			transform.skew_y += next(&deltas) / 4096.0
		}
		if varc_flags_contains(flags, VARC_FLAGS_HAVE_TCENTER_X) {
			transform.center_x += next(&deltas)
		}
		if varc_flags_contains(flags, VARC_FLAGS_HAVE_TCENTER_Y) {
			transform.center_y += next(&deltas)
		}
	}
	if !varc_flags_contains(flags, VARC_FLAGS_HAVE_SCALE_Y) {
		transform.scale_y = transform.scale_x
	}
	return .None
}

// Evaluates `condition` at `coords`, with deltas from `store_regions`.
@(private)
eval_condition :: proc(
	condition: ^Condition,
	coords: []font_types.F2_Dot14,
	store_regions: Maybe(Draw_Context_Store_Regions),
	scalar_cache: ^Scalar_Cache,
	scratch: ^Scratch,
) -> (
	value: bool,
	err: Error,
) {
	Env :: struct {
		coords:        []font_types.F2_Dot14,
		store_regions: Maybe(Draw_Context_Store_Regions),
		scalar_cache:  ^Scalar_Cache,
		scratch:       ^Scratch,
	}
	env := Env{coords, store_regions, scalar_cache, scratch}
	return condition_evaluate(condition, coords, proc(index: u32, e: ^Env) -> (delta: f64, err: Error) {
			pair, ok := e.store_regions.?
			if !ok || len(e.scratch.deltas) < 1 {
				return 0, .Malformed
			}
			out := e.scratch.deltas[:1]
			error_from_read_error(
				compute_tuple_deltas(pair.store, pair.regions, index, e.coords, e.scalar_cache, out),
			) or_return
			return out[0], .None
		}, &env)
}

// Returns the factor that scales font units to `ppem`.
@(private = "file")
linear_scale :: proc(ppem: Maybe(f32), units_per_em: u16) -> f32 {
	if size, ok := ppem.?; ok && units_per_em != 0 {
		return size / f32(units_per_em)
	}
	return 1.0
}

// Copies `coords` into `out`, which holds one value per axis.
//
// Axes missing from `coords` are set to their default.
@(private)
expand_coords :: proc(out: []font_types.F2_Dot14, coords: []font_types.F2_Dot14) {
	slice.fill(out, font_types.F2_DOT14_ZERO)
	copy(out, coords)
}

// Sums the deltas at `coords` for the tuple identified by `var_idx` into
// `out`.
//
// The length of `out` is the length of the tuple.
@(private)
compute_tuple_deltas :: proc(
	store: ^Multi_Item_Variation_Store,
	regions: ^Sparse_Variation_Region_List,
	var_idx: u32,
	coords: []font_types.F2_Dot14,
	cache: ^Scalar_Cache,
	out: []f64,
) -> Read_Error {
	// The slice is reused across calls, so it starts at zero rather than at
	// the previous call's values.
	slice.zero(out)
	if len(out) == 0 || var_idx == NO_VARIATION_INDEX {
		return nil
	}
	outer := int(var_idx >> 16)
	inner := int(var_idx & 0xFFFF)
	variation_data := multi_item_variation_store_variation_data(store)
	data := array_of_offsets_get(&variation_data, outer) or_return
	region_indices := multi_item_variation_data_region_indices(&data)
	delta_set := multi_item_variation_data_delta_set(&data, inner) or_return
	deltas := packed_deltas_fetcher(&delta_set)
	region_list := sparse_variation_region_list_regions(regions)
	skip := 0
	for region_index in region_indices {
		region_idx := int(font_types.big_endian_get(region_index))
		scalar := scalar_cache_get(cache, region_idx)
		if scalar >= 2.0 {
			region := array_of_offsets_get(&region_list, region_idx) or_return
			scalar = sparse_variation_region_compute_scalar_f32(&region, coords)
			scalar_cache_set(cache, region_idx, scalar)
		}
		// Regions with a zero scalar are skipped in one seek.
		if scalar == 0.0 {
			skip += len(out)
		} else {
			if skip != 0 {
				packed_delta_fetcher_skip(&deltas, skip) or_return
				skip = 0
			}
			packed_delta_fetcher_add_to_f64_scaled(&deltas, out, f64(scalar)) or_return
		}
	}
	return nil
}

@(private)
scale_matrix :: #force_inline proc(m: font_types.Matrix(f32), s: f32) -> font_types.Matrix(f32) {
	m := m
	m.dx *= s
	m.dy *= s
	return m
}

// A variable composite glyph from a `Font`.
//
// This includes the base outlines used to draw its components.
//
// `Varc_Glyph` is the table's record of it. It owns nothing. Copy one that
// other threads may be measuring with `outline_varc_glyph_clone`.
Outline_Varc_Glyph :: struct {
	outlines: ^Outlines, // Borrowed: valid while the font is.
	outline:  Outline,
	// Draws the leaves from the base source selected by the source order.
	base:     Outline_Glyphs,
}

// A copy that keeps what measuring a composite's tree found.
outline_varc_glyph_clone :: proc(self: ^Outline_Varc_Glyph) -> Outline_Varc_Glyph {
	return {outlines = self.outlines, outline = outline_clone(&self.outline), base = self.base}
}

// Returns the size in bytes of the working memory needed for drawing.
//
// The size depends on the nesting depth, the largest leaf, and the
// table's axes and regions. It is computed the first time it is needed
// and kept. Returns zero for a glyph that cannot be drawn, which a draw
// reports as an error.
outline_varc_glyph_required_memory_size :: proc(self: ^Outline_Varc_Glyph) -> int {
	leaves := leaves_make(self.base, Draw_Options{}, .Fixed)
	return outlines_required_memory_size(self.outlines, &self.outline, &leaves.varc_context)
}

@(private)
outline_varc_glyph_draw :: proc(
	self: ^Outline_Varc_Glyph,
	options: ^Draw_Options,
	precision: Precision,
	buf: []u8,
	sink: ^Path_Sink,
) -> (
	metrics: Drawn_Metrics,
	err: Error,
) {
	leaves := leaves_make(self.base, options^, precision)
	outlines_draw(self.outlines, &self.outline, &leaves.varc_context, options.ppem, buf, sink) or_return
	return DRAWN_METRICS_DEFAULT, .None
}

// Draws the leaves of a composite from the base source.
//
// The leaves use the draw options of the composite. A `Varc_Context`: pass
// `&leaves.varc_context`.
@(private)
Leaves :: struct {
	varc_context: Varc_Context,
	base:         Outline_Glyphs,
	options:      Draw_Options,
	precision:    Precision,
}

@(private)
leaves_make :: proc(base: Outline_Glyphs, options: Draw_Options, precision: Precision) -> Leaves {
	return {
		varc_context = {vtable = &leaves_varc_context_vtable},
		base = base,
		options = options,
		precision = precision,
	}
}

@(private = "file", rodata)
leaves_varc_context_vtable := Varc_Context_VTable {
	coords            = leaves_coords,
	draw_glyph        = leaves_draw_glyph,
	glyph_buffer_size = leaves_glyph_buffer_size,
}

@(private = "file")
leaves_coords :: proc(self: ^Varc_Context) -> []font_types.F2_Dot14 {
	leaves := container_of(self, Leaves, "varc_context")
	return font_normalized_coords(leaves.base.font)
}

@(private = "file")
leaves_draw_glyph :: proc(
	self: ^Varc_Context,
	glyph: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
	ppem: Maybe(f32),
	buf: []u8,
	sink: ^Path_Sink,
) -> Error {
	leaves := container_of(self, Leaves, "varc_context")
	options := leaves.options
	options.ppem = ppem
	return outline_glyphs_draw_base(&leaves.base, glyph, coords, &options, leaves.precision, buf, sink)
}

@(private = "file")
leaves_glyph_buffer_size :: proc(self: ^Varc_Context, glyph: font_types.Glyph_Id) -> int {
	leaves := container_of(self, Leaves, "varc_context")
	return outline_glyphs_base_buffer_size(&leaves.base, glyph)
}

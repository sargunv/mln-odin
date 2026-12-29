package mln_third_party_read_fonts

// The survey that sizes an outline before it is built.

import "core:fmt"
import "core:strings"
import font_types "mln:third_party/font_types"

// What an outline is made of, and how much scratch space building it needs.
//
// Produced by walking the composite tree without reading point data, which
// is cheap enough to do per draw. `outline_plan_buffer_lengths` sizes the
// buffers and `outline_plan_load` fills them.
Outline_Plan :: struct {
	// The glyph this describes.
	glyph:                       font_types.Glyph_Id,
	// The root glyph's `glyf` data, or nil for an empty glyph such as a
	// space.
	//
	// A missing or unreadable glyph is an error from `outline_plan_make`, not
	// nil here.
	glyph_data:                  Maybe(Glyph),
	// Total points in the outline, summed over every simple glyph in the
	// tree, plus the phantom points.
	num_points:                  u32,
	// Total contours, summed over every simple glyph in the tree.
	num_contours:                u32,
	// Largest point count, including phantom points, of any one simple glyph
	// in the tree.
	max_simple_points:           u32,
	// Largest point count, including phantom points, contributed by any one
	// composite glyph in the tree that carries instructions.
	//
	// Zero when no composite is instructed. Only a hinted composite keeps its
	// loaded points in font units, so this is tracked separately from
	// `max_simple_points`.
	max_hinted_composite_points: u32,
	// Deepest the per-component delta stack gets while loading nested
	// composites.
	max_component_delta_stack:   u32,
	// True if any glyph in the tree carries TrueType instructions.
	has_hinting:                 bool,
	// True if any glyph in the tree is flagged as having overlapping contours
	// or components.
	has_overlaps:                bool,
	// True when `gvar` deltas will be applied: the font has a `gvar` table and
	// the context names a location in it.
	//
	// A variable font read at its default instance needs no delta buffers.
	// This is the one field taken from the context rather than the walk.
	applies_variations:          bool,
}

// Writes the plan's fields.
//
// Of the glyph it says only whether there is one.
outline_plan_debug_format :: proc(b: ^strings.Builder, self: ^Outline_Plan) {
	_, has_glyph := self.glyph_data.?
	fmt.sbprintf(
		b,
		"OutlinePlan {{ glyph: GlyphId(%d), is_empty: %v, num_points: %d, num_contours: %d, max_simple_points: %d, max_hinted_composite_points: %d, max_component_delta_stack: %d, has_hinting: %v, has_overlaps: %v, applies_variations: %v }}",
		u32(self.glyph),
		!has_glyph,
		self.num_points,
		self.num_contours,
		self.max_simple_points,
		self.max_hinted_composite_points,
		self.max_component_delta_stack,
		self.has_hinting,
		self.has_overlaps,
		self.applies_variations,
	)
}

// Walks the glyph, and the tree below a composite, collecting what building
// its outline requires.
outline_plan_make :: proc(ctx: ^Outline_Context, glyph: font_types.Glyph_Id) -> (plan: Outline_Plan, err: Error) {
	plan = Outline_Plan {
		glyph              = glyph,
		applies_variations = outline_context_has_gvar(ctx) && len(outline_context_coords(ctx)) != 0,
	}
	found, ok := outline_context_glyph(ctx, glyph)
	if !ok {
		return {}, .Missing_Resource
	}
	glyph_data := loca_glyph_into_glyph(found)
	if data, has_data := &glyph_data.?; has_data {
		components := 0
		outline_plan_walk(&plan, ctx, data, 0, 0, &components) or_return
	}
	// The phantom points belong to the outline as a whole, not to any one
	// glyph in the tree.
	plan.num_points += u32(PHANTOM_POINT_COUNT)
	plan.glyph_data = glyph_data
	return plan, .None
}

// Returns how long each scratch buffer has to be to load at `S`.
outline_plan_buffer_lengths :: proc(
	self: ^Outline_Plan,
	$S: typeid,
) -> Buffer_Lengths where S == Outline_Scale26_Dot6 ||
	S == Outline_Scale_F32 ||
	S == Unscaled {
	applies_variations := self.applies_variations
	return Buffer_Lengths {
		points = self.num_points,
		contours = self.num_contours,
		unscaled = max(self.max_simple_points, self.max_hinted_composite_points) if outline_scale_needs_unscaled(S) else 0,
		deltas = self.max_simple_points if applies_variations else 0,
		iup = self.max_simple_points if applies_variations else 0,
		composite_deltas = self.max_component_delta_stack if applies_variations else 0,
	}
}

// Builds the outline this plan describes.
//
// The buffers must be at least as long as `outline_plan_buffer_lengths`
// says. The location comes from `ctx`. The result borrows `buffers` and
// nothing else. `hinter` is nil for none. `C` and `D` are `S`'s coordinate
// and delta types (see `Buffers`).
outline_plan_load :: proc(
	self: ^Outline_Plan,
	ctx: ^Outline_Context,
	scale: ^$S,
	buffers: Buffers($C, $D),
	hinter: ^Hinter(C),
) -> (
	outline: Outline_Ref(C),
	err: Error,
) where (S == Outline_Scale26_Dot6 && C == font_types.F26_Dot6 && D == font_types.Fixed) ||
	(S == Outline_Scale_F32 && C == f32 && D == f32) ||
	(S == Unscaled && C == i32 && D == font_types.Fixed) {
	return load(self, ctx, scale, buffers, hinter)
}

@(private = "file")
outline_plan_walk :: proc(
	self: ^Outline_Plan,
	ctx: ^Outline_Context,
	glyph: ^Glyph,
	component_depth: u32,
	recurse_depth: int,
	components: ^int,
) -> Error {
	if recurse_depth > MAX_RECURSION_DEPTH {
		return .Limit_Exceeded
	}
	switch &g in glyph {
	case Simple_Glyph:
		point_count := u32(simple_glyph_num_points(&g))
		with_phantom := point_count + u32(PHANTOM_POINT_COUNT)
		self.max_simple_points = max(self.max_simple_points, with_phantom)
		self.num_points += point_count
		if int(self.num_points) > MAX_OUTLINE_POINTS {
			return .Limit_Exceeded
		}
		self.num_contours += u32(len(simple_glyph_end_pts_of_contours(&g)))
		self.has_hinting |= simple_glyph_instruction_length(&g) != 0
		self.has_overlaps |= simple_glyph_has_overlapping_contours(&g)
	case Composite_Glyph:
		component_count, instructions := composite_glyph_count_and_instructions(&g)
		// Each level of the tree contributes its own components plus a set of
		// phantom points to the delta stack.
		level_size := u32(component_count) + u32(PHANTOM_POINT_COUNT)
		point_base := self.num_points
		iter := composite_glyph_component_glyphs_and_flags(&g)
		for component, flags in composite_glyph_component_glyphs_and_flags_next(&iter) {
			self.has_overlaps |= .Overlap_Compound in flags
			found, ok := outline_context_glyph(ctx, component)
			if !ok {
				return .Missing_Resource
			}
			component_glyph := loca_glyph_into_glyph(found).? or_continue
			components^ += 1
			if components^ > MAX_COMPOSITE_EDGES {
				return .Limit_Exceeded
			}
			outline_plan_walk(
				self,
				ctx,
				&component_glyph,
				component_depth + level_size,
				recurse_depth + 1,
				components,
			) or_return
		}
		if len(instructions) != 0 {
			// A hinted composite needs its whole loaded point set kept in font
			// units.
			loaded := self.num_points - point_base + u32(PHANTOM_POINT_COUNT)
			self.max_hinted_composite_points = max(self.max_hinted_composite_points, loaded)
			self.has_hinting = true
		}
		self.max_component_delta_stack = max(self.max_component_delta_stack, component_depth + level_size)
	}
	return .None
}

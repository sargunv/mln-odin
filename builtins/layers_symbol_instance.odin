package mln_builtins

import "core:slice"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// A feature's symbol at one anchor: what layout makes of it, and what its
// bucket keeps for placement.

// The writing modes that a symbol's text, or a run of its quads, shows in.
// The default is `.None`, the zero value.
// derive(Wire)
@(private)
Writing_Mode :: enum {
	None,
	Horizontal,
	Vertical,
	Both,
}

@(private)
writing_mode_make :: proc(horizontal, vertical: bool) -> Writing_Mode {
	switch {
	case horizontal && vertical:
		return .Both
	case horizontal:
		return .Horizontal
	case vertical:
		return .Vertical
	}
	return .None
}

@(private)
writing_mode_has_vertical :: proc(self: Writing_Mode) -> bool {
	return self == .Vertical || self == .Both
}

// The collision boxes and keys of a bucket's symbol instances, which they
// hold ranges of.
//
// Make them with `symbol_instance_pools_default`: the lists of the zero value
// would grow in the `context.allocator` of the push. Free them with
// `symbol_instance_pools_destroy`.
// derive(Wire)
@(private)
Symbol_Instance_Pools :: struct {
	collision_boxes: [dynamic]Collision_Box, // Owned.
	// The symbols' texts in UTF-8.
	keys:            [dynamic]u8 `wire:"with=mln_wire.pod"`, // Owned.
}

// Empty pools, which grow in `allocator`. Free them with
// `symbol_instance_pools_destroy`.
@(private, require_results)
symbol_instance_pools_default :: proc(allocator := context.allocator) -> Symbol_Instance_Pools {
	return {collision_boxes = make([dynamic]Collision_Box, allocator), keys = make([dynamic]u8, allocator)}
}

// Returns memory from `allocator`; free it with
// `symbol_instance_pools_destroy`.
@(private, require_results)
symbol_instance_pools_clone :: proc(
	self: ^Symbol_Instance_Pools,
	allocator := context.allocator,
) -> Symbol_Instance_Pools {
	return {
		collision_boxes = slice.clone_to_dynamic(self.collision_boxes[:], allocator),
		keys = slice.clone_to_dynamic(self.keys[:], allocator),
	}
}

@(private)
symbol_instance_pools_destroy :: proc(self: ^Symbol_Instance_Pools) {
	delete(self.collision_boxes)
	delete(self.keys)
	self^ = {}
}

// Borrowed: valid until the pools change.
@(private)
symbol_instance_pools_boxes :: proc(self: ^Symbol_Instance_Pools, feature: ^Collision_Feature) -> []Collision_Box {
	return pool_range_of(feature.boxes, self.collision_boxes[:])
}

// The symbol's text in UTF-8. Borrowed: valid until the pools change.
@(private)
symbol_instance_pools_key :: proc(self: ^Symbol_Instance_Pools, symbol: ^Symbol_Instance) -> []u8 {
	return pool_range_of(symbol.key, self.keys[:])
}

// The justification of a horizontal text run.
@(private)
Justification :: enum {
	Right,
	Center,
	Left,
}

// The justifications, in the order layout adds their runs.
@(private)
JUSTIFICATION_ALL :: [3]Justification{.Right, .Center, .Left}

// The justification `text-justify: auto` takes at `anchor`.
@(private)
justification_of_anchor :: proc(anchor: mln_style.Symbol_Anchor_Type) -> Justification {
	return justification_of(mln_engine.anchor_justification(anchor)) or_else .Center
}

// `justify`, unless it is `auto`.
@(private)
justification_of :: proc(justify: mln_style.Text_Justify_Type) -> (justification: Justification, ok: bool) {
	switch justify {
	case .Right:
		return .Right, true
	case .Center:
		return .Center, true
	case .Left:
		return .Left, true
	case .Auto:
	}
	return {}, false
}

@(private)
text_justify_type_from_justification :: proc(justification: Justification) -> mln_style.Text_Justify_Type {
	switch justification {
	case .Right:
		return .Right
	case .Center:
		return .Center
	case .Left:
		return .Left
	}
	return {}
}

// A feature's text shaped for each justification it may show at, and
// vertically. Single-line text looks the same at every justification, so
// it has one horizontal shaping.
//
// Free it with `shaped_text_orientations_destroy`.
@(private)
Shaped_Text_Orientations :: struct {
	// By justification (`int(Justification.Right)`).
	horizontal:  [3]mln_engine.Shaping, // Owned.
	vertical:    mln_engine.Shaping, // Owned.
	single_line: bool,
}

@(private)
shaped_text_orientations_destroy :: proc(self: ^Shaped_Text_Orientations) {
	support.destroy_all(self.horizontal[:], mln_engine.shaping_destroy)
	mln_engine.shaping_destroy(&self.vertical)
	self^ = {}
}

// The first horizontal shaping there is; nil for none. The justifications
// share one collision box, so any stands for all. Borrowed: valid while `self`
// lives.
@(private)
shaped_text_orientations_any_horizontal :: proc(self: ^Shaped_Text_Orientations) -> ^mln_engine.Shaping {
	for &shaping in self.horizontal {
		if !mln_engine.shaping_is_empty(&shaping) {
			return &shaping
		}
	}
	return nil
}

// The shaping the text's collision box is made from: a horizontal one,
// else the vertical one. Borrowed: valid while `self` lives.
@(private)
shaped_text_orientations_any :: proc(self: ^Shaped_Text_Orientations) -> ^mln_engine.Shaping {
	horizontal := shaped_text_orientations_any_horizontal(self)
	return horizontal if horizontal != nil else &self.vertical
}

// The quads of a symbol's text and icon, which the symbols at each anchor
// of a line share.
//
// Share it with `support.arc_create(quads, symbol_quad_set_destroy,
// allocator)`. Held by value it has a zero `arc` and is freed with
// `symbol_quad_set_destroy`.
@(private)
Symbol_Quad_Set :: struct {
	using arc:     support.Arc,
	line:          mln_style.Geometry_Coordinates, // Owned.
	single_line:   bool,
	// By justification (`int(Justification.Right)`); single-line text has only
	// right-justified quads.
	horizontal:    [3]Symbol_Quads, // Owned.
	vertical:      Symbol_Quads, // Owned.
	icon:          Maybe(Symbol_Quads), // Owned.
	vertical_icon: Maybe(Symbol_Quads), // Owned.
}

@(private)
symbol_quad_set_destroy :: proc(self: ^Symbol_Quad_Set) {
	delete(self.line)
	for &quads in self.horizontal {
		delete(quads)
		quads = {}
	}
	delete(self.vertical)
	if quads, ok := self.icon.?; ok {
		delete(quads)
	}
	if quads, ok := self.vertical_icon.?; ok {
		delete(quads)
	}
}

@(private)
symbol_quad_set_has_text :: proc(self: ^Symbol_Quad_Set) -> bool {
	return symbol_quad_set_text_writing_modes(self) != .None
}

// The writing modes the text has quads in.
@(private)
symbol_quad_set_text_writing_modes :: proc(self: ^Symbol_Quad_Set) -> Writing_Mode {
	horizontal := false
	for quads in self.horizontal {
		horizontal ||= len(quads) > 0
	}
	vertical := len(self.vertical) > 0
	return writing_mode_make(horizontal, vertical)
}

// A symbol as layout makes it: its bucket's symbol, whose runs the bucket
// sets as it adds the quads, with the index of its feature among the
// layout's. Free it with `laid_out_symbol_destroy`.
@(private)
Laid_Out_Symbol :: struct {
	symbol:      Symbol_Instance, // Owned.
	quads:       ^Symbol_Quad_Set, // Strong.
	feature:     int,
	text_offset: [2]f32,
	icon_offset: [2]f32,
}

@(private)
laid_out_symbol_destroy :: proc(self: ^Laid_Out_Symbol) {
	symbol_instance_destroy(&self.symbol)
	support.arc_release(self.quads)
	self^ = {}
}

// The runs of a symbol's text in its bucket's text buffer: each run is a
// placed symbol, the quads of one justification or of the vertical text.
// derive(Wire)
@(private)
Text_Runs :: struct {
	// By justification (`int(Justification.Right)`). Single-line text has one
	// run for all three.
	horizontal: [3]Maybe(u32),
	vertical:   Maybe(u32),
}

@(private)
text_runs_get :: proc(self: ^Text_Runs, justification: Justification) -> (index: int, ok: bool) {
	run := self.horizontal[int(justification)].? or_return
	return int(run), true
}

// The run a horizontal label shows when no justification was chosen.
@(private)
text_runs_default_horizontal :: proc(self: ^Text_Runs) -> (index: int, ok: bool) {
	for horizontal in self.horizontal {
		run := horizontal.? or_continue
		return int(run), true
	}
	return 0, false
}

// Each distinct horizontal run, in buffer order:
// `it := text_runs_horizontal(&runs); for run in text_runs_horizontal_next(&it)`.
@(private)
text_runs_horizontal :: proc(self: ^Text_Runs) -> Text_Runs_Horizontal_Iter {
	return {runs = self}
}

// The cursor that `text_runs_horizontal` returns.
@(private)
Text_Runs_Horizontal_Iter :: struct {
	runs:  ^Text_Runs, // Borrowed: valid while the caller's runs are.
	// The next of `runs.horizontal`.
	index: int,
}

@(private)
text_runs_horizontal_next :: proc(it: ^Text_Runs_Horizontal_Iter) -> (run: int, ok: bool) {
	next: for it.index < len(it.runs.horizontal) {
		i := it.index
		it.index += 1
		horizontal := it.runs.horizontal[i].? or_continue
		for earlier in it.runs.horizontal[:i] {
			if earlier == horizontal {
				continue next
			}
		}
		return int(horizontal), true
	}
	return
}

// Each distinct run, in buffer order, with its orientation:
// `it := text_runs_all(&runs); for run, orientation in text_runs_all_next(&it)`.
@(private)
text_runs_all :: proc(self: ^Text_Runs) -> Text_Runs_All_Iter {
	return {horizontal = text_runs_horizontal(self), vertical = self.vertical}
}

// The cursor that `text_runs_all` returns.
@(private)
Text_Runs_All_Iter :: struct {
	horizontal: Text_Runs_Horizontal_Iter,
	// The vertical run, until it is returned.
	vertical:   Maybe(u32),
}

@(private)
text_runs_all_next :: proc(
	it: ^Text_Runs_All_Iter,
) -> (
	run: int,
	orientation: mln_style.Text_Writing_Mode_Type,
	ok: bool,
) {
	if horizontal, found := text_runs_horizontal_next(&it.horizontal); found {
		return horizontal, .Horizontal, true
	}
	vertical := it.vertical.? or_return
	it.vertical = nil
	return int(vertical), .Vertical, true
}

@(private)
text_runs_writing_modes :: proc(self: ^Text_Runs) -> Writing_Mode {
	horizontal := false
	for run in self.horizontal {
		horizontal ||= run != nil
	}
	vertical := self.vertical != nil
	return writing_mode_make(horizontal, vertical)
}

// A symbol's text. Free it with `text_part_destroy`.
// derive(Wire)
@(private)
Text_Part :: struct {
	runs:               Text_Runs,
	collision:          Collision_Feature, // Owned.
	vertical_collision: Maybe(Collision_Feature), // Owned.
	box_scale:          f32,
	// The anchors placement tries, with their offsets; empty for a label
	// at a fixed anchor.
	variable_anchors:   Maybe(mln_style.Variable_Anchor_Offset_Collection), // Owned.
}

// Returns memory from `allocator`; free it with `text_part_destroy`.
@(private, require_results)
text_part_clone :: proc(self: ^Text_Part, allocator := context.allocator) -> Text_Part {
	copied := Text_Part {
		runs      = self.runs,
		collision = collision_feature_clone(&self.collision),
		box_scale = self.box_scale,
	}
	if collision, ok := &self.vertical_collision.?; ok {
		copied.vertical_collision = collision_feature_clone(collision)
	}
	if anchors, ok := &self.variable_anchors.?; ok {
		copied.variable_anchors = mln_style.variable_anchor_offset_collection_clone(anchors, allocator)
	}
	return copied
}

@(private)
text_part_destroy :: proc(self: ^Text_Part) {
	collision_feature_destroy(&self.collision)
	if collision, ok := &self.vertical_collision.?; ok {
		collision_feature_destroy(collision)
	}
	if anchors, ok := &self.variable_anchors.?; ok {
		mln_style.variable_anchor_offset_collection_destroy(anchors)
	}
	self^ = {}
}

// The variable anchors in the order to try them. Returns memory from
// `allocator`, temp memory by default.
@(private)
text_part_anchors :: proc(self: ^Text_Part, allocator := context.temp_allocator) -> []mln_style.Symbol_Anchor_Type {
	anchors := make([dynamic]mln_style.Symbol_Anchor_Type, allocator)
	if variable_anchors, ok := &self.variable_anchors.?; ok {
		reserve(&anchors, mln_style.variable_anchor_offset_collection_len(variable_anchors))
		for anchor_offset in mln_style.variable_anchor_offset_collection_into_iter(variable_anchors) {
			append(&anchors, anchor_offset.anchor_type)
		}
	}
	return anchors[:]
}

// The collision feature of `vertical` text. Borrowed: valid while `self`
// lives.
@(private)
text_part_collision :: proc(self: ^Text_Part, vertical: bool) -> ^Collision_Feature {
	if vertical {
		if collision, ok := &self.vertical_collision.?; ok {
			return collision
		}
	}
	return &self.collision
}

// A symbol's icon. Free it with `icon_part_destroy`.
// derive(Wire)
@(private)
Icon_Part :: struct {
	// The icon's run in its bucket's icon or SDF icon buffer.
	run:                u32,
	// The run of the icon fitted to vertical text.
	vertical_run:       Maybe(u32),
	collision:          Collision_Feature, // Owned.
	vertical_collision: Maybe(Collision_Feature), // Owned.
	sdf:                bool,
	// What the icon rotates with (`icon-rotation-alignment`); one that
	// rotates with the map has its triangles in its buffer's
	// `map_triangles`.
	rotation:           Alignment,
}

// Shares the collision features' names. Free it with `icon_part_destroy`.
@(private, require_results)
icon_part_clone :: proc(self: ^Icon_Part) -> Icon_Part {
	copied := Icon_Part {
		run          = self.run,
		vertical_run = self.vertical_run,
		collision    = collision_feature_clone(&self.collision),
		sdf          = self.sdf,
		rotation     = self.rotation,
	}
	if collision, ok := &self.vertical_collision.?; ok {
		copied.vertical_collision = collision_feature_clone(collision)
	}
	return copied
}

@(private)
icon_part_destroy :: proc(self: ^Icon_Part) {
	collision_feature_destroy(&self.collision)
	if collision, ok := &self.vertical_collision.?; ok {
		collision_feature_destroy(collision)
	}
	self^ = {}
}

// Each run, with its orientation:
// `it := icon_part_runs(icon); for run, orientation in icon_part_runs_next(&it)`.
@(private)
icon_part_runs :: proc(self: ^Icon_Part) -> Icon_Part_Runs_Iter {
	return {run = self.run, vertical_run = self.vertical_run}
}

// The cursor that `icon_part_runs` returns: each run, until it is returned.
@(private)
Icon_Part_Runs_Iter :: struct {
	run:          Maybe(u32),
	vertical_run: Maybe(u32),
}

@(private)
icon_part_runs_next :: proc(
	it: ^Icon_Part_Runs_Iter,
) -> (
	run: int,
	orientation: mln_style.Text_Writing_Mode_Type,
	ok: bool,
) {
	if horizontal, has_run := it.run.?; has_run {
		it.run = nil
		return int(horizontal), .Horizontal, true
	}
	vertical := it.vertical_run.? or_return
	it.vertical_run = nil
	return int(vertical), .Vertical, true
}

// The collision feature of the icon beside `vertical` text. Borrowed: valid
// while `self` lives.
@(private)
icon_part_collision :: proc(self: ^Icon_Part, vertical: bool) -> ^Collision_Feature {
	if vertical {
		if collision, ok := &self.vertical_collision.?; ok {
			return collision
		}
	}
	return &self.collision
}

// A feature's symbol at one anchor. Free it with `symbol_instance_destroy`.
// derive(Wire)
@(private)
Symbol_Instance :: struct {
	anchor:             Anchor,
	// The symbol's text, which the cross-tile index matches symbols by, in
	// its bucket's `Symbol_Instance_Pools`.
	key:                Pool_Range,
	// The index of the symbol's feature in its tile's layer data.
	data_feature_index: int,
	// `symbol-height-offset`, in meters above the ground.
	height_offset:      f32,
	// The text, where it has glyphs to draw.
	text:               Maybe(Text_Part), // Owned.
	icon:               Maybe(Icon_Part), // Owned.
}

// Returns memory from `allocator`; free it with `symbol_instance_destroy`.
@(private, require_results)
symbol_instance_clone :: proc(self: ^Symbol_Instance, allocator := context.allocator) -> Symbol_Instance {
	copied := Symbol_Instance {
		anchor             = self.anchor,
		key                = self.key,
		data_feature_index = self.data_feature_index,
		height_offset      = self.height_offset,
	}
	if text, ok := &self.text.?; ok {
		copied.text = text_part_clone(text, allocator)
	}
	if icon, ok := &self.icon.?; ok {
		copied.icon = icon_part_clone(icon)
	}
	return copied
}

@(private)
symbol_instance_destroy :: proc(self: ^Symbol_Instance) {
	if text, ok := &self.text.?; ok {
		text_part_destroy(text)
	}
	if icon, ok := &self.icon.?; ok {
		icon_part_destroy(icon)
	}
	self^ = {}
}

@(private)
symbol_instance_has_text :: proc(self: ^Symbol_Instance) -> bool {
	return self.text != nil
}

@(private)
symbol_instance_has_icon :: proc(self: ^Symbol_Instance) -> bool {
	return self.icon != nil
}

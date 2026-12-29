package mln_third_party_i_overlay

// Builds the graph of the boolean overlay `overlay_rule` of `segments`: their
// fills under `fill_rule`, the links the rule keeps and the nodes joining
// them. The graph borrows the builder's nodes and links. `ends_buffer` is
// scratch.
@(private)
graph_builder_build_boolean_overlay :: proc(
	self: ^Graph_Builder(Shape_Count_Boolean, Overlay_Node),
	fill_rule: Fill_Rule,
	overlay_rule: Overlay_Rule,
	options: Int_Overlay_Options,
	solver: ^Solver,
	segments: []Segment(Shape_Count_Boolean),
	ends_buffer: ^[dynamic]End,
) -> Overlay_Graph {
	graph_builder_build_boolean_fills(self, fill_rule, solver, segments)
	switch overlay_rule {
	case .Subject:
		graph_builder_build_links_by_filter(self, segments, fill_is_subject)
	case .Clip:
		graph_builder_build_links_by_filter(self, segments, fill_is_clip)
	case .Intersect:
		graph_builder_build_links_by_filter(self, segments, fill_is_intersect)
	case .Union:
		graph_builder_build_links_by_filter(self, segments, fill_is_union)
	case .Difference:
		graph_builder_build_links_by_filter(self, segments, fill_is_difference)
	case .Inverse_Difference:
		graph_builder_build_links_by_filter(self, segments, fill_is_inverse_difference)
	case .Xor:
		graph_builder_build_links_by_filter(self, segments, fill_is_xor)
	}
	return graph_builder_boolean_graph(self, options, ends_buffer)
}

@(private = "file")
graph_builder_build_boolean_fills :: proc(
	self: ^Graph_Builder(Shape_Count_Boolean, Overlay_Node),
	fill_rule: Fill_Rule,
	solver: ^Solver,
	segments: []Segment(Shape_Count_Boolean),
) {
	switch fill_rule {
	case .Even_Odd:
		graph_builder_build_fills_with_strategy(self, solver, segments, sweep_even_odd_strategy_add_and_fill)
	case .Non_Zero:
		graph_builder_build_fills_with_strategy(self, solver, segments, sweep_non_zero_strategy_add_and_fill)
	case .Positive:
		graph_builder_build_fills_with_strategy(self, solver, segments, sweep_positive_strategy_add_and_fill)
	case .Negative:
		graph_builder_build_fills_with_strategy(self, solver, segments, sweep_negative_strategy_add_and_fill)
	}
}

@(private = "file")
graph_builder_boolean_graph :: proc(
	self: ^Graph_Builder(Shape_Count_Boolean, Overlay_Node),
	options: Int_Overlay_Options,
	ends_buffer: ^[dynamic]End,
) -> Overlay_Graph {
	graph_builder_build_nodes_and_connect_links(self, ends_buffer)
	return {nodes = self.nodes[:], links = self.links[:], options = options}
}

// A side is filled by a shape whose winding number there is odd.
@(private)
sweep_even_odd_strategy_add_and_fill :: proc(this, bot: Shape_Count_Boolean) -> (Shape_Count_Boolean, Segment_Fill) {
	top := shape_count_boolean_add(bot, this)
	subj_top := 1 & Segment_Fill(top.subj)
	subj_bot := 1 & Segment_Fill(bot.subj)
	clip_top := 1 & Segment_Fill(top.clip)
	clip_bot := 1 & Segment_Fill(bot.clip)

	fill := subj_top | (subj_bot << 1) | (clip_top << 2) | (clip_bot << 3)

	return top, fill
}

// A side is filled by a shape whose winding number there is not zero.
@(private)
sweep_non_zero_strategy_add_and_fill :: proc(this, bot: Shape_Count_Boolean) -> (Shape_Count_Boolean, Segment_Fill) {
	top := shape_count_boolean_add(bot, this)
	subj_top := Segment_Fill(top.subj != 0)
	subj_bot := Segment_Fill(bot.subj != 0)
	clip_top := Segment_Fill(top.clip != 0)
	clip_bot := Segment_Fill(bot.clip != 0)

	fill := subj_top | (subj_bot << 1) | (clip_top << 2) | (clip_bot << 3)

	return top, fill
}

// A side is filled by a shape whose winding number there is positive.
@(private)
sweep_positive_strategy_add_and_fill :: proc(this, bot: Shape_Count_Boolean) -> (Shape_Count_Boolean, Segment_Fill) {
	top := shape_count_boolean_add(bot, this)
	subj_top := Segment_Fill(top.subj > 0)
	subj_bot := Segment_Fill(bot.subj > 0)
	clip_top := Segment_Fill(top.clip > 0)
	clip_bot := Segment_Fill(bot.clip > 0)

	fill := subj_top | (subj_bot << 1) | (clip_top << 2) | (clip_bot << 3)

	return top, fill
}

// A side is filled by a shape whose winding number there is negative.
@(private)
sweep_negative_strategy_add_and_fill :: proc(this, bot: Shape_Count_Boolean) -> (Shape_Count_Boolean, Segment_Fill) {
	top := shape_count_boolean_add(bot, this)
	subj_top := Segment_Fill(top.subj < 0)
	subj_bot := Segment_Fill(bot.subj < 0)
	clip_top := Segment_Fill(top.clip < 0)
	clip_bot := Segment_Fill(bot.clip < 0)

	fill := subj_top | (subj_bot << 1) | (clip_top << 2) | (clip_bot << 3)

	return top, fill
}

// Which fills each overlay rule keeps as a contour edge.

@(private = "file")
fill_is_subject :: proc(fill: Segment_Fill) -> bool {
	subj := fill & SUBJ_BOTH
	return subj == SUBJ_TOP || subj == SUBJ_BOTTOM
}

@(private = "file")
fill_is_clip :: proc(fill: Segment_Fill) -> bool {
	clip := fill & CLIP_BOTH
	return clip == CLIP_TOP || clip == CLIP_BOTTOM
}

@(private = "file")
fill_is_intersect :: proc(fill: Segment_Fill) -> bool {
	top := fill & BOTH_TOP
	bottom := fill & BOTH_BOTTOM

	return (top == BOTH_TOP || bottom == BOTH_BOTTOM) && fill != ALL
}

@(private = "file")
fill_is_union :: proc(fill: Segment_Fill) -> bool {
	top := fill & BOTH_TOP
	bottom := fill & BOTH_BOTTOM
	return (top == 0 || bottom == 0) && fill != 0
}

@(private = "file")
fill_is_difference :: proc(fill: Segment_Fill) -> bool {
	top := fill & BOTH_TOP
	bottom := fill & BOTH_BOTTOM
	is_not_inner_subj := fill != SUBJ_BOTH
	return (top == SUBJ_TOP || bottom == SUBJ_BOTTOM) && is_not_inner_subj
}

@(private = "file")
fill_is_inverse_difference :: proc(fill: Segment_Fill) -> bool {
	top := fill & BOTH_TOP
	bottom := fill & BOTH_BOTTOM
	is_not_inner_clip := fill != CLIP_BOTH
	return (top == CLIP_TOP || bottom == CLIP_BOTTOM) && is_not_inner_clip
}

@(private = "file")
fill_is_xor :: proc(fill: Segment_Fill) -> bool {
	top := fill & BOTH_TOP
	bottom := fill & BOTH_BOTTOM

	is_any_top := top == SUBJ_TOP || top == CLIP_TOP
	is_any_bottom := bottom == SUBJ_BOTTOM || bottom == CLIP_BOTTOM

	// only one of it must be true
	return is_any_top != is_any_bottom
}

// Refills `buffer` with one state per link, `Skipped` for the links the rule
// `overlay_rule` leaves out of the contours and `Unvisited` for the rest.
@(private)
slice_filter_by_overlay_into :: proc(self: []Overlay_Link, overlay_rule: Overlay_Rule, buffer: ^[dynamic]Visit_State) {
	switch overlay_rule {
	case .Subject:
		filter_links_into(self, buffer, fill_is_subject)
	case .Clip:
		filter_links_into(self, buffer, fill_is_clip)
	case .Intersect:
		filter_links_into(self, buffer, fill_is_intersect)
	case .Union:
		filter_links_into(self, buffer, fill_is_union)
	case .Difference:
		filter_links_into(self, buffer, fill_is_difference)
	case .Xor:
		filter_links_into(self, buffer, fill_is_xor)
	case .Inverse_Difference:
		filter_links_into(self, buffer, fill_is_inverse_difference)
	}
}

@(private = "file")
filter_links_into :: proc(
	links: []Overlay_Link,
	buffer: ^[dynamic]Visit_State,
	$keeps: proc(fill: Segment_Fill) -> bool,
) {
	clear(buffer)
	reserve(buffer, len(links))
	for link in links {
		append(buffer, visit_state_make(!keeps(link.fill)))
	}
}

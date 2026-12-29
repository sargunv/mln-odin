package mln_third_party_i_overlay

import "base:intrinsics"

// Builds the graph of a string clip of `segments`: their fills under
// `fill_rule`, the string links `clip_rule` keeps and the nodes joining them.
// The graph borrows the builder's nodes and links. `ends_buffer` is scratch.
@(private)
graph_builder_build_string_clip :: proc(
	self: ^Graph_Builder(Shape_Count_String, [dynamic]int),
	fill_rule: Fill_Rule,
	clip_rule: Clip_Rule,
	solver: ^Solver,
	segments: []Segment(Shape_Count_String),
	ends_buffer: ^[dynamic]End,
) -> String_Graph {
	graph_builder_build_string_fills(self, fill_rule, solver, segments)
	switch {
	case clip_rule.invert && clip_rule.boundary_included:
		graph_builder_build_links_by_filter(self, segments, fill_is_clip_outside_boundary_included)
	case clip_rule.invert:
		graph_builder_build_links_by_filter(self, segments, fill_is_clip_outside_boundary_excluded)
	case clip_rule.boundary_included:
		graph_builder_build_links_by_filter(self, segments, fill_is_clip_inside_boundary_included)
	case:
		graph_builder_build_links_by_filter(self, segments, fill_is_clip_inside_boundary_excluded)
	}
	return graph_builder_string_graph(self, ends_buffer)
}

@(private = "file")
graph_builder_build_string_fills :: proc(
	self: ^Graph_Builder(Shape_Count_String, [dynamic]int),
	fill_rule: Fill_Rule,
	solver: ^Solver,
	segments: []Segment(Shape_Count_String),
) {
	switch fill_rule {
	case .Even_Odd:
		graph_builder_build_fills_with_strategy(self, solver, segments, string_even_odd_strategy_add_and_fill)
	case .Non_Zero:
		graph_builder_build_fills_with_strategy(self, solver, segments, string_non_zero_strategy_add_and_fill)
	case .Positive:
		graph_builder_build_fills_with_strategy(self, solver, segments, string_positive_strategy_add_and_fill)
	case .Negative:
		graph_builder_build_fills_with_strategy(self, solver, segments, string_negative_strategy_add_and_fill)
	}
}

@(private = "file")
graph_builder_string_graph :: proc(
	self: ^Graph_Builder(Shape_Count_String, [dynamic]int),
	ends_buffer: ^[dynamic]End,
) -> String_Graph {
	graph_builder_build_nodes_and_connect_links(self, ends_buffer)
	return {nodes = self.nodes[:], links = self.links[:]}
}

@(private = "file")
string_even_odd_strategy_add_and_fill :: proc(this, bot: Shape_Count_String) -> (Shape_Count_String, Segment_Fill) {
	top := Shape_Count_String {
		subj = bot.subj + this.subj,
	}

	subj_top := 1 & Segment_Fill(top.subj)
	subj_bot := 1 & Segment_Fill(bot.subj)

	fill := subj_top | (subj_bot << 1) | (this.clip << 2)

	return top, fill
}

@(private = "file")
string_non_zero_strategy_add_and_fill :: proc(this, bot: Shape_Count_String) -> (Shape_Count_String, Segment_Fill) {
	top := Shape_Count_String {
		subj = bot.subj + this.subj,
	}

	subj_top := Segment_Fill(top.subj != 0)
	subj_bot := Segment_Fill(bot.subj != 0)

	fill := subj_top | (subj_bot << 1) | (this.clip << 2)

	return top, fill
}

@(private = "file")
string_positive_strategy_add_and_fill :: proc(this, bot: Shape_Count_String) -> (Shape_Count_String, Segment_Fill) {
	top := Shape_Count_String {
		subj = bot.subj + this.subj,
	}

	subj_top := Segment_Fill(top.subj > 0)
	subj_bot := Segment_Fill(bot.subj > 0)

	fill := subj_top | (subj_bot << 1) | (this.clip << 2)

	return top, fill
}

@(private = "file")
string_negative_strategy_add_and_fill :: proc(this, bot: Shape_Count_String) -> (Shape_Count_String, Segment_Fill) {
	top := Shape_Count_String {
		subj = bot.subj + this.subj,
	}

	subj_top := Segment_Fill(top.subj < 0)
	subj_bot := Segment_Fill(bot.subj < 0)

	fill := subj_top | (subj_bot << 1) | (this.clip << 2)

	return top, fill
}

// Which string links each clip rule keeps, by how many sides of the link the
// shape fills.

@(private = "file")
fill_is_clip_outside_boundary_excluded :: proc(fill: Segment_Fill) -> bool {
	return fill & CLIP_BOTH != 0 && intrinsics.count_ones(fill & SUBJ_BOTH) < 2
}

@(private = "file")
fill_is_clip_outside_boundary_included :: proc(fill: Segment_Fill) -> bool {
	return fill & CLIP_BOTH != 0 && intrinsics.count_ones(fill & SUBJ_BOTH) == 0
}

@(private = "file")
fill_is_clip_inside_boundary_included :: proc(fill: Segment_Fill) -> bool {
	return fill & CLIP_BOTH != 0 && intrinsics.count_ones(fill & SUBJ_BOTH) >= 1
}

@(private = "file")
fill_is_clip_inside_boundary_excluded :: proc(fill: Segment_Fill) -> bool {
	return fill & CLIP_BOTH != 0 && intrinsics.count_ones(fill & SUBJ_BOTH) == 2
}

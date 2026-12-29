package mln_tools_bench

import "core:strings"

// The registry of scenarios.

// Every scenario, in the order `list` and `run` show them. Not written after start.
@(private = "file")
tables := [?][]Scenario {
	style_scenarios[:],
	expression_scenarios[:],
	decode_scenarios[:],
	geojson_scenarios[:],
	text_scenarios[:],
	layout_scenarios[:],
	symbols_scenarios[:],
	feature_state_scenarios[:],
	worker_codec_scenarios[:],
	queue_scenarios[:],
	draw_scenarios[:],
	plugin_scenarios[:],
	load_scenarios[:],
	frame_scenarios[:],
	navigate_scenarios[:],
	update_scenarios[:],
	query_scenarios[:],
	tile_server_scenarios[:],
	download_scenarios[:],
}

// A cursor over the tables' scenarios, table by table. It owns nothing.
@(private)
All_Iter :: struct {
	// The table and the scenario in it that come next.
	table: int,
	index: int,
}

// The next scenario, which lives as long as the process.
@(private)
all_next :: proc(it: ^All_Iter) -> (scenario: ^Scenario, ok: bool) {
	for it.table < len(tables) {
		table := tables[it.table]
		if it.index < len(table) {
			scenario = &table[it.index]
			it.index += 1
			return scenario, true
		}
		it.table += 1
		it.index = 0
	}
	return nil, false
}

// The scenario named `name`, or nil.
@(private, require_results)
find :: proc(name: string) -> ^Scenario {
	it: All_Iter
	for scenario in all_next(&it) {
		if scenario.name == name {
			return scenario
		}
	}
	return nil
}

// The scenarios whose names contain one of `filters`, or all for none. Returns
// memory from `allocator`; free it with `delete`.
@(private, require_results)
select :: proc(filters: []string, allocator := context.allocator) -> []^Scenario {
	selected := make([dynamic]^Scenario, allocator)
	it: All_Iter
	for scenario in all_next(&it) {
		matches := len(filters) == 0
		for filter in filters {
			matches ||= strings.contains(scenario.name, filter)
		}
		if matches {
			append(&selected, scenario)
		}
	}
	return selected[:]
}

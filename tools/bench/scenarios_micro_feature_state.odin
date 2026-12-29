package mln_tools_bench

// feature: bench
@(require) import "base:runtime"

import "core:fmt"
import "core:strings"

import mln_engine "mln:engine"
import mln_style "mln:style"
// feature: bench
@(require) import "mln:support"
import serde_json "mln:third_party/serde_json"

// Feature state applied to a laid-out tile: the paint data of the buckets
// whose paint depends on it, evaluated again for each feature that has a
// state, as a tile does when an application sets its features' state.
//
// The buckets are the renderer's, reached through its `bench` entry points
// (engine/bench.odin).

@(private, rodata)
feature_state_scenarios := [?]Scenario {
	{
		name = "micro/feature-state/apply/sparse",
		kind = .Micro,
		question = "What does applying feature state to a sparse tile's roads and buildings cost?",
		run = apply_sparse,
	},
	{
		name = "micro/feature-state/apply/dense",
		kind = .Micro,
		question = "What does applying feature state to a dense tile's roads and buildings cost?",
		run = apply_dense,
	},
}

// The source layers whose features get a state.
@(private = "file")
SELECTED :: [2]string{"transportation", "building"}

// The sparse street tile (`SPARSE`) laid out by Liberty, whose colors of
// roads and buildings an application has made depend on a `selected`
// feature state, as one that highlights what the user picks does. Every
// road and building of the tile gets a state, every other one selected,
// and the tile applies it: each bucket of a road or building layer whose
// color depends on it evaluates the color again for each feature, and
// writes it into the feature's vertices. The runs alternate between that
// state and its opposite, so that each one changes every feature.
@(private = "file")
apply_sparse :: proc(bench: ^Bench) {
	apply(bench, SPARSE)
}

// `apply_sparse` for the dense tile (`DENSE`).
@(private = "file")
apply_dense :: proc(bench: ^Bench) {
	apply(bench, DENSE)
}

@(private = "file")
apply :: proc(bench: ^Bench, tile: Street_Tile) {
	when mln_engine.FEATURE_BENCH {
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		Env :: struct {
			layout:   Street_Layout, // Owned.
			laid_out: mln_engine.Laid_Out, // Owned.
			states:   ^mln_engine.Layer_Feature_States, // Borrowed: valid for the measured part.
		}
		env: Env
		{
			style := selectable(&fixtures)
			defer mln_style.style_destroy(&style)
			env.layout = street_layout_make(
				&fixtures,
				&style,
				proc(type_name: string) -> bool {return true},
				tile.id.z,
				tile.id.x,
				tile.id.y,
			)
		}
		defer street_layout_destroy(&env.layout)
		env.laid_out = street_layout_run(&env.layout)
		defer mln_engine.laid_out_destroy(&env.laid_out)
		state_pair: [2]mln_engine.Layer_Feature_States
		for &of_first, first in state_pair {
			data := street_layout_data(&env.layout)
			defer mln_engine.tile_tile_data_destroy(&data)
			of_first = states(&data, first)
		}
		defer for &of_first in state_pair {
			mln_engine.layer_feature_states_destroy(&of_first)
		}
		some := false
		for _, layer_states in state_pair[0] {
			some ||= len(layer_states) > 0
		}
		ensure(some, "the tile has roads and buildings")

		for repeat in 0 ..< tile.repeats {
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
			env.states = &state_pair[repeat % 2]
			bench_measure(bench, proc(captures: ^Env) {
					mln_engine.tile_layout_set_feature_state(&captures.layout.job, &captures.laid_out, captures.states)
				}, &env)
		}
		bench_per(bench, "tile", tile.repeats)
	}
}

// Liberty as a map holds it once loaded, with the colors of its road and
// building layers chosen by a `selected` feature state: red where it's
// true, the layer's own color otherwise. A layer whose color changes with
// zoom keeps it, since a zoom curve can't depend on feature state.
//
// Returns memory from `allocator`; free it with `mln_style.style_destroy`.
@(private = "file", require_results)
selectable :: proc(fixtures: ^Fixtures, allocator := context.allocator) -> mln_style.Style {
	context.allocator = allocator // what the JSON below is made from
	style := micro_style_value(fixtures, .Street)
	defer serde_json.value_destroy(&style)
	selectable_ := 0
	for &layer in micro_layers(&style) {
		source_layer, _ := serde_json.value_index(layer, "source-layer").(string)
		selected_layer := false
		for name in SELECTED {
			selected_layer ||= name == source_layer
		}
		if !selected_layer {
			continue
		}
		property: string
		type, _ := serde_json.value_index(layer, "type").(string)
		switch type {
		case "line":
			property = "line-color"
		case "fill":
			property = "fill-color"
		case "fill-extrusion":
			property = "fill-extrusion-color"
		case:
			continue
		}
		paint := serde_json.value_member(&layer, "paint")
		if paint == nil {
			continue
		}
		color := serde_json.value_index(paint^, property).(string) or_continue
		selected := serde_json.json_array("boolean", serde_json.json_array("feature-state", "selected"), false)
		// Copies `color`, which it replaces.
		micro_set(paint, property, serde_json.json_array("case", selected, "#e04040", color))
		selectable_ += 1
	}
	ensure(selectable_ > 0, "Liberty colors its roads and buildings")
	json_ := serde_json.to_string(style)
	defer delete(json_)
	return with_sprite(fixtures, micro_parse_style(json_, "the style parses"))
}

// A state for each road and building of `data`, every other one selected,
// starting from the `first`th.
//
// Returns memory from `allocator`: the map, and its keys and values, which the
// caller frees.
@(private = "file", require_results)
states :: proc(
	data: ^mln_engine.Tile_Tile_Data,
	first: int,
	allocator := context.allocator,
) -> mln_engine.Layer_Feature_States {
	found := make(mln_engine.Layer_Feature_States, allocator)
	for name in SELECTED {
		layer, ok, err := mln_engine.tile_tile_data_layer(data, name, allocator)
		fmt.ensuref(err == nil, "a tile that decodes: %v", err)
		if !ok {
			continue
		}
		defer mln_engine.tile_layer_destroy(&layer)
		layer_states := make(mln_engine.Feature_States, allocator)
		for index_ in 0 ..< mln_engine.tile_layer_len(&layer) {
			feature, feature_err := mln_engine.tile_layer_feature(&layer, index_, allocator)
			fmt.ensuref(feature_err == nil, "a feature that decodes: %v", feature_err)
			defer mln_engine.tile_data_feature_destroy(&feature)
			identifier := mln_style.geometry_tile_feature_id(&feature.geometry_tile_feature, allocator)
			defer mln_style.identifier_destroy(&identifier, allocator)
			id := mln_engine.feature_id_to_string(&identifier, allocator) or_continue
			state := mln_style.value_object_make(allocator)
			mln_style.sorted_map_insert(
				&state,
				strings.clone("selected", allocator),
				mln_style.Feature_Value((index_ + first) % 2 == 0),
			)
			// The map keeps the key of an id seen before.
			if old, seen := &layer_states[id]; seen {
				delete(id, allocator)
				mln_style.sorted_map_destroy(old)
				old^ = state
			} else {
				layer_states[id] = state
			}
		}
		found[strings.clone(name, allocator)] = layer_states
	}
	return found
}

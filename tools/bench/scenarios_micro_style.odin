package mln_tools_bench

import "base:runtime"

import "core:fmt"
import "core:strings"

import mln_style "mln:style"
import "mln:support"

// The style: its document parsed into a `mln_style.Style`, and edits made to a
// style and compared, as a renderer compares them, with the version before.

@(private, rodata)
style_scenarios := [?]Scenario {
	{
		name = "micro/style/parse/small",
		kind = .Micro,
		question = "What does parsing a style document of 110 layers cost?",
		run = parse_small,
	},
	{
		name = "micro/style/parse/large",
		kind = .Micro,
		question = "What does parsing a style document of 440 layers cost?",
		run = parse_large,
	},
	{
		name = "micro/style/edit/small",
		kind = .Micro,
		question = "What do an application's edits to a style of 110 layers cost, each compared with the version before?",
		run = edit_small,
	},
	{
		name = "micro/style/edit/large",
		kind = .Micro,
		question = "What do an application's edits to a style of 440 layers cost, each compared with the version before?",
		run = edit_large,
	},
}

// The copies of Liberty's 110 layers in the large style.
@(private = "file")
LARGE :: int(4)

// The times the document is parsed, so that a run parses enough to count
// closely.
@(private = "file")
PARSES :: u64(20)

// Liberty, as a map's style loader parses it: the document's JSON, its
// sources, every layer with its filter and property values, the sprite and
// glyph URLs.
@(private = "file")
parse_small :: proc(bench: ^Bench) {
	parse(bench, 1)
}

// `parse_small` with Liberty's layers four times over, a style of many
// layers.
@(private = "file")
parse_large :: proc(bench: ^Bench) {
	parse(bench, LARGE)
}

@(private = "file")
parse :: proc(bench: ^Bench, copies: int) {
	fixtures := fixtures_open(bench)
	defer fixtures_destroy(&fixtures)
	Env :: struct {
		json:     string,
		registry: ^mln_style.Style_Registry,
	}
	env := Env {
		json = liberty(&fixtures, copies),
	}
	defer delete(env.json)
	env.registry = registry()
	defer support.arc_release(env.registry)
	for _ in 0 ..< PARSES {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		style := bench_measure(bench, proc(captures: ^Env) -> mln_style.Style {
				style, err := mln_style.style_from_json(captures.registry, black_box(captures.json))
				micro_expect(err, "Liberty parses")
				return style
			}, &env)
		black_box(&style)
		mln_style.style_destroy(&style)
	}
	bench_per(bench, "parse", PARSES)
}

// The layers edited.
@(private = "file")
EDITED :: int(20)

// The edits an application makes to a running map's style, to every fifth
// of Liberty's layers: setting a paint property, hiding and showing the
// layer, setting its filter (but the background's, which has none), moving
// it, and adding a layer below it and removing that again. After each, the
// edited version is compared with the one before (`mln_style.style_diff_between`),
// as the renderer finds what to redo.
@(private = "file")
edit_small :: proc(bench: ^Bench) {
	edit(bench, 1)
}

// `edit_small` on Liberty with its layers four times over: the same
// edits to a style of many layers.
@(private = "file")
edit_large :: proc(bench: ^Bench) {
	edit(bench, LARGE)
}

// The style that the edits change, and how many there were.
@(private = "file")
Steps :: struct {
	bench: ^Bench, // Borrowed: valid while `edit` runs.
	style: mln_style.Style, // Owned.
	edits: u64,
}

// The names and values that the changes of one layer use. Borrowed, all of it:
// valid until the next layer's.
@(private = "file")
Change :: struct {
	id, kind, color, filter, below, added, layer: string,
}

// Makes `change` as a measured part, and compares the style with the version
// before.
@(private = "file")
step :: proc(self: ^Steps, make_change: proc(style: ^mln_style.Style, change: ^Change), change: ^Change) {
	Env :: struct {
		style:       ^mln_style.Style,
		change:      ^Change,
		make_change: proc(style: ^mln_style.Style, change: ^Change),
	}
	env := Env{&self.style, change, make_change}
	bench_measure(self.bench, proc(captures: ^Env) {
			before := mln_style.style_clone(captures.style)
			defer mln_style.style_destroy(&before)
			captures.make_change(captures.style, captures.change)
			diff := mln_style.style_diff_between(&before, captures.style)
			black_box(&diff)
			mln_style.style_diff_destroy(&diff)
		}, &env)
	self.edits += 1
}

@(private = "file")
edit :: proc(bench: ^Bench, copies: int) {
	fixtures := fixtures_open(bench)
	defer fixtures_destroy(&fixtures)
	steps := Steps {
		bench = bench,
		style = parse_liberty(&fixtures, copies),
	}
	defer mln_style.style_destroy(&steps.style)
	Original :: struct {
		id:   string, // Owned.
		kind: string, // Its type's name. Owned.
	}
	original := make([dynamic]Original)
	defer {
		for layer in original {
			delete(layer.id)
			delete(layer.kind)
		}
		delete(original)
	}
	{
		style := parse_liberty(&fixtures, 1)
		defer mln_style.style_destroy(&style)
		it := mln_style.style_layers(&style)
		for layer in mln_style.style_layers_next(&it) {
			append(
				&original,
				Original{strings.clone(mln_style.layer_id(layer)), strings.clone(mln_style.layer_info(layer).name)},
			)
		}
	}
	stride := len(original) / EDITED

	for edited in 0 ..< EDITED {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		index_ := edited * stride
		change := Change {
			id    = original[index_].id,
			kind  = original[index_].kind,
			color = fmt.tprintf(`"#%06x"`, index_ * 0x02_04_06),
		}
		step(&steps, proc(style: ^mln_style.Style, edit: ^Change) {
				micro_expect(
					mln_style.style_set_layer_property_json(style, edit.id, color_property(edit.kind), edit.color),
					"a color",
				)
			}, &change)
		step(&steps, proc(style: ^mln_style.Style, edit: ^Change) {
				micro_expect(
					mln_style.style_set_layer_property_json(style, edit.id, "visibility", `"none"`),
					"a visibility",
				)
			}, &change)
		step(&steps, proc(style: ^mln_style.Style, edit: ^Change) {
				micro_expect(
					mln_style.style_set_layer_property_json(style, edit.id, "visibility", `"visible"`),
					"a visibility",
				)
			}, &change)
		if change.kind != "background" {
			change.filter = fmt.tprintf(`["!=", ["get", "class"], "class-%d"]`, index_)
			step(&steps, proc(style: ^mln_style.Style, edit: ^Change) {
					micro_expect(
						mln_style.style_set_layer_property_json(style, edit.id, "filter", edit.filter),
						"a filter",
					)
				}, &change)
		}
		// Up two places.
		change.below = original[index_ + 3].id
		step(&steps, proc(style: ^mln_style.Style, edit: ^Change) {
				micro_expect(mln_style.style_move_layer(style, edit.id, edit.below), "a move")
			}, &change)
		change.added = fmt.tprintf("added-%d", index_)
		change.layer = strings.concatenate(
			{
				`{"id": "`,
				change.added,
				`", "type": "line", "source": "openmaptiles", "source-layer": "transportation",`,
				"\n                ",
				`"filter": ["==", ["get", "class"], "primary"], "paint": {"line-color": "#e04040", "line-width": 3}}`,
			},
			context.temp_allocator,
		)
		step(&steps, proc(style: ^mln_style.Style, edit: ^Change) {
				micro_expect(mln_style.style_add_layer_json(style, edit.layer, edit.id), "a new layer")
			}, &change)
		step(&steps, proc(style: ^mln_style.Style, edit: ^Change) {
				removal := mln_style.Edit_Remove_Layer(strings.clone(edit.added, style.allocator))
				micro_expect(mln_style.style_apply(style, removal), "a removal")
			}, &change)
	}
	bench_per(bench, "edit", steps.edits)
}

// The paint property that holds the color of a layer of type `kind`, one that
// Liberty has a layer of.
@(private = "file", require_results)
color_property :: proc(kind: string) -> string {
	switch kind {
	case "background":
		return "background-color"
	case "fill":
		return "fill-color"
	case "fill-extrusion":
		return "fill-extrusion-color"
	case "line":
		return "line-color"
	case "symbol":
		return "text-color"
	}
	fmt.panicf("Liberty has no %s layer", kind)
}

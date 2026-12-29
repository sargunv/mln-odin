package mln_tools_bench_snapshot

// The Liberty style, changed only as far as it takes to read the snapshot.

import "core:slice"
import "core:strings"

import serde_json "mln:third_party/serde_json"

// Adds a copy of `s` in its place, unless the sorted `set` has it.
@(private)
string_set_insert :: proc(set: ^[dynamic]string, s: string) {
	i, found := slice.binary_search(set[:], s)
	if found {
		return
	}
	inject_at(set, i, strings.clone(s))
}

// The array `value[key]`; nil when it is none. Borrows `value`.
@(private)
array_at :: proc(value: serde_json.Value, key: string) -> (array: serde_json.Array, ok: bool) {
	return serde_json.value_index(value, key).(serde_json.Array)
}

// The member `key` of `value`, for changing it in place; nil when there is none
// or it is no `T`.
@(private)
member_of :: proc(value: ^serde_json.Value, key: string, $T: typeid) -> ^T {
	member := serde_json.value_member(value, key)
	if member == nil {
		return nil
	}
	typed, _ := &member.(T)
	return typed
}

// The source whose tiles the snapshot holds.
@(private)
VECTOR_SOURCE :: "openmaptiles"

// Points the style at the snapshot's files, through `asset://` URLs that a
// map's asset directory resolves: the vector source at the street tiles,
// which a scenario swaps for another tile set; the sprite at `sprite_path`;
// the glyphs under `glyphs/`. Removes every other source and the layers
// that draw them, and returns a note on each removal.
//
// The error text lives in temp memory.
@(private)
localize :: proc(style: ^serde_json.Value, sprite_path: string) -> (notes: []string, err: Maybe(string)) {
	style_sources := member_of(style, "sources", serde_json.Object)
	if style_sources == nil {
		return nil, "the style has no sources"
	}
	// The other sources, moved out of the style.
	removed := make([dynamic]serde_json.Member)
	kept := 0
	for member in style_sources {
		if member.key == VECTOR_SOURCE {
			style_sources[kept] = member
			kept += 1
		} else {
			append(&removed, member)
		}
	}
	resize(style_sources, kept)
	vector := serde_json.object_member(style_sources, VECTOR_SOURCE)
	if vector == nil {
		return nil, "the style has no openmaptiles source"
	}
	vector^ = serde_json.json_object({"type", "vector"}, {"url", "pmtiles://asset://tiles/street.pmtiles"})
	object_set(&style.(serde_json.Object), "sprite", strings.concatenate({"asset://", sprite_path}))
	object_set(&style.(serde_json.Object), "glyphs", "asset://glyphs/{fontstack}/{range}.pbf")

	layers := member_of(style, "layers", serde_json.Array)
	if layers == nil {
		return nil, "the style has no layers"
	}
	list := make([dynamic]string)
	for source in removed {
		ids := make([dynamic]string)
		kept_layers := 0
		for &layer in layers {
			if !serde_json.value_equal(serde_json.value_index(layer, "source"), source.key) {
				layers[kept_layers] = layer
				kept_layers += 1
				continue
			}
			if id, ok := serde_json.value_as_str(serde_json.value_index(layer, "id")); ok {
				append(&ids, strings.concatenate({"`", id, "`"}))
			}
		}
		resize(layers, kept_layers)
		kind := serde_json.value_as_str(serde_json.value_index(source.value, "type")) or_else "unknown"
		tiles := serde_json.value_index(source.value, "tiles")
		url := serde_json.value_get_index(tiles, 0) or_else serde_json.value_index(source.value, "url")
		url_text := serde_json.value_as_str(url) or_else "no URL"
		ids_text := strings.join(ids[:], ", ")
		reason := ""
		if kind == "raster" {
			reason = ", and the renderer decides when to rebuild a raster tile's drawables by wall-clock timestamps, so a frame with raster layers could do different work from run to run"
		}
		append(
			&list,
			strings.concatenate(
				{
					"Removed the ",
					kind,
					" source `",
					source.key,
					"` (",
					url_text,
					") and the layers that draw it (",
					ids_text,
					"): the snapshot holds vector tiles only",
					reason,
					".",
				},
			),
		)
	}
	return list[:], nil
}

// Sets the member `key`, in its place where the object has it, else as the
// last.
@(private)
object_set :: proc(object: ^serde_json.Object, key: string, value: serde_json.Value) {
	_, _ = serde_json.object_insert(object, strings.clone(key), value)
}

// The font stacks of the style's symbol layers, each as a map requests its
// glyphs: the fonts' names joined by commas. Sorted, each stack once. The error
// text lives in temp memory.
@(private)
font_stacks :: proc(style: ^serde_json.Value) -> (stacks: []string, err: Maybe(string)) {
	layers, ok := array_at(style^, "layers")
	if !ok {
		return nil, "the style has no layers"
	}
	list := make([dynamic]string)
	for layer in layers {
		font := serde_json.value_get(serde_json.value_index(layer, "layout"), "text-font") or_continue
		font_names, is_list := font.(serde_json.Array)
		names := make([dynamic]string, 0, len(font_names))
		for name in font_names {
			append(&names, serde_json.value_as_str(name) or_break)
		}
		if !is_list || len(names) < len(font_names) {
			b := strings.builder_make(context.temp_allocator)
			strings.write_string(&b, "layer ")
			serde_json.value_format(&b, serde_json.value_index(layer, "id"))
			strings.write_string(&b, "'s text-font isn't a list of names")
			return nil, strings.to_string(b)
		}
		string_set_insert(&list, strings.join(names[:], ","))
	}
	return list[:], nil
}

// The feature properties that the style's labels read (`["get", name]` in a
// `text-field`). Sorted, each name once.
@(private)
label_properties :: proc(style: ^serde_json.Value) -> []string {
	walk :: proc(value: serde_json.Value, properties: ^[dynamic]string) {
		items, _ := value.(serde_json.Array)
		if len(items) >= 2 && serde_json.value_equal(items[0], "get") {
			if name, ok := serde_json.value_as_str(items[1]); ok {
				string_set_insert(properties, name)
			}
		}
		for item in items {
			walk(item, properties)
		}
	}
	properties := make([dynamic]string)
	layers, _ := array_at(style^, "layers")
	for layer in layers {
		if field, ok := serde_json.value_get(serde_json.value_index(layer, "layout"), "text-field"); ok {
			walk(field, &properties)
		}
	}
	return properties[:]
}

// The source layers the style draws from its vector source. Sorted, each name
// once.
@(private)
source_layers :: proc(style: ^serde_json.Value) -> []string {
	names := make([dynamic]string)
	layers, _ := array_at(style^, "layers")
	for layer in layers {
		if !serde_json.value_equal(serde_json.value_index(layer, "source"), VECTOR_SOURCE) {
			continue
		}
		if name, ok := serde_json.value_as_str(serde_json.value_index(layer, "source-layer")); ok {
			string_set_insert(&names, name)
		}
	}
	return names[:]
}

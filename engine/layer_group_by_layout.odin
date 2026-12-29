package mln_engine

import "base:runtime"
import "core:strings"
import mln_style "mln:style"
import "mln:support"

// Groups keep the order their first layer appears in. Groups are
// independent (one bucket each); only the feature index's sort indices, used
// by queries, follow the group order. Filters key the groups by their
// expressions, so layers with equal filters share a bucket whether or not
// they share the filter.

// Compare two with `layout_group_key_equal`; free one with
// `layout_group_key_destroy`.
@(private)
Layout_Group_Key :: struct {
	// Compared first, by value.
	type_info:         mln_style.Layer_Type_Info, // Its name is borrowed: valid while `style` lives.
	source:            string, // Owned.
	source_layer:      string, // Owned.
	min_zoom:          f64,
	max_zoom:          f64,
	visibility:        mln_style.Visibility_Type,

	// Compared by pointer, then by expression.
	filter_expression: ^mln_style.Shared_Expr, // Strong. May be nil.

	// Feature-transform chain attached to this layer, if any.
	transforms:        ^support.Shared_Slice(Attached_Transform), // Strong. May be nil.

	// For the comparison of layouts.
	style:             ^mln_style.Erased_Layer_Style, // Strong.

	// A hash of the fields above but the style: keys that are equal hash
	// alike.
	hash:              u64,
	allocator:         runtime.Allocator, // `source`'s and `source_layer`'s.
}

@(private)
layout_group_key_destroy :: proc(self: ^Layout_Group_Key) {
	delete(self.source, self.allocator)
	delete(self.source_layer, self.allocator)
	support.arc_release(self.filter_expression)
	support.arc_release(self.transforms)
	mln_style.erased_layer_style_release(self.style)
	self^ = {}
}

// Whether the layers share a bucket: the same layer type, zoom range,
// visibility, sources, filter expression and transforms, and styles whose
// layouts don't differ either way.
@(private, require_results)
layout_group_key_equal :: proc(self, other: ^Layout_Group_Key) -> bool {
	// The cheap comparisons come first.
	if self.type_info.name != other.type_info.name {
		return false
	}
	if self.min_zoom != other.min_zoom {
		return false
	}
	if self.max_zoom != other.max_zoom {
		return false
	}
	if self.visibility != other.visibility {
		return false
	}

	if self.source != other.source {
		return false
	}
	if self.source_layer != other.source_layer {
		return false
	}

	if self.filter_expression != other.filter_expression {
		if self.filter_expression == nil || other.filter_expression == nil {
			return false
		}
		if !mln_style.expr_equal(&self.filter_expression.expr, &other.filter_expression.expr) {
			return false
		}
	}

	if !attached_transforms_equal(self.transforms, other.transforms) {
		return false
	}

	// A layout difference can hold one way only, as a change that lays
	// a layer out again; layers share a layout only where it holds
	// neither way.
	return(
		!mln_style.erased_layer_style_layout_difference(self.style, other.style) &&
		!mln_style.erased_layer_style_layout_difference(other.style, self.style) \
	)
}

// The key of a layer with `style` in a source with `transforms`. Borrows both:
// the key takes references of its own. Returns memory from `allocator`; free it
// with `layout_group_key_destroy`.
@(private, require_results)
create_group_key :: proc(
	style: ^mln_style.Erased_Layer_Style,
	transforms: ^Source_Transforms,
	allocator := context.allocator,
) -> Layout_Group_Key {
	// 0.0 == -0.0.
	zoom_bits :: proc(zoom: f64) -> u64 {
		return 0 if zoom == 0.0 else transmute(u64)zoom
	}
	base := mln_style.erased_layer_style_base(style)
	layer_transforms := support.arc_clone(source_transforms_for_layer(transforms, base.id))
	state := support.hasher_make()
	support.hasher_write_string(&state, mln_style.erased_layer_style_type_name(style))
	support.hasher_write_string(&state, base.source)
	support.hasher_write_string(&state, base.source_layer)
	support.hasher_write_u64(&state, zoom_bits(base.min_zoom))
	support.hasher_write_u64(&state, zoom_bits(base.max_zoom))
	support.hasher_write_u8(&state, u8(base.visibility))
	support.hasher_write_u64(&state, mln_style.filter_expression_hash(&base.filter))
	if layer_transforms != nil {
		support.hasher_write_u64(&state, 1)
		support.hasher_write_u64(&state, u64(len(layer_transforms.items)))
		for &item in layer_transforms.items {
			attached_transform_hash(&item, &state)
		}
	} else {
		support.hasher_write_u64(&state, 0)
	}
	return {
		type_info = mln_style.erased_layer_style_info(style),
		source = strings.clone(base.source, allocator),
		source_layer = strings.clone(base.source_layer, allocator),
		min_zoom = base.min_zoom,
		max_zoom = base.max_zoom,
		visibility = base.visibility,
		filter_expression = support.arc_clone(base.filter.expression),
		transforms = layer_transforms,
		style = mln_style.erased_layer_style_retain(style),
		hash = support.hasher_finish(&state),
		allocator = allocator,
	}
}

// A group's layers, which share a bucket.
//
// It is a strong handle, whose items are strong references: share it with
// `support.arc_clone` and release it with `support.arc_release`.
@(private)
Layer_Group :: ^support.Shared_Slice(^Erased_Evaluated_Layer)

// A group's key and its layers.
@(private)
Group_Map_Group :: struct {
	key:    Layout_Group_Key, // Owned.
	layers: [dynamic]^Erased_Evaluated_Layer, // Owned; each Strong.
}

// The groups with their keys, in first-appearance order. Free it with
// `group_map_destroy`.
@(private)
Group_Map :: [dynamic]Group_Map_Group

@(private)
group_map_destroy :: proc(self: ^Group_Map) {
	for &group in self {
		layout_group_key_destroy(&group.key)
		for layer in group.layers {
			erased_evaluated_layer_release(layer)
		}
		delete(group.layers)
	}
	delete(self^)
	self^ = nil
}

// Groups `layers` by their layout keys (including any attached feature
// transforms). A layer joins the first group, in group order, whose key equals
// its own; only groups whose keys hash alike are compared. Borrows its
// arguments: the groups take references of their own. Returns memory from
// `allocator`; free it with `group_map_destroy`.
@(private, require_results)
group_layers_with_transforms :: proc(
	layers: []^Erased_Evaluated_Layer,
	transforms: ^Source_Transforms,
	allocator := context.allocator,
) -> Group_Map {
	group_map := make(Group_Map, 0, len(layers), allocator)
	// The first group with each key hash, and for each group the next
	// group with its key's hash.
	first := make(map[u64]int, map_slots(len(layers)), allocator)
	defer delete(first)
	next := make([dynamic]Maybe(int), 0, len(layers), allocator)
	defer delete(next)

	for layer in layers {
		style := erased_evaluated_layer_shared_style(layer)
		key := create_group_key(style, transforms, allocator)
		mln_style.erased_layer_style_release(style)
		candidate, has_candidate := first[key.hash]
		last: Maybe(int)
		for has_candidate && !layout_group_key_equal(&key, &group_map[candidate].key) {
			last = candidate
			candidate, has_candidate = next[candidate].?
		}
		if has_candidate {
			append(&group_map[candidate].layers, erased_evaluated_layer_retain(layer))
			layout_group_key_destroy(&key)
		} else {
			index := len(group_map)
			if at, ok := last.?; ok {
				next[at] = index
			} else {
				first[key.hash] = index
			}
			append(&next, nil)
			group := make([dynamic]^Erased_Evaluated_Layer, 0, 1, allocator)
			append(&group, erased_evaluated_layer_retain(layer))
			append(&group_map, Group_Map_Group{key = key, layers = group})
		}
	}
	return group_map
}

// The slots of a map that takes `count` entries without growing: Odin fills
// three quarters of a map's, and counts slots where it makes or reserves one.
@(private, require_results)
map_slots :: proc "contextless" (count: int) -> int {
	return support.div_ceil(count * 4, 3)
}

// The allocator that `m` was made with, which its keys come from too;
// `context.allocator` for a map that nothing made.
@(private, require_results)
map_allocator :: proc(m: map[$K]$V) -> runtime.Allocator {
	allocator := (transmute(runtime.Raw_Map)m).allocator
	return allocator if allocator.procedure != nil else context.allocator
}

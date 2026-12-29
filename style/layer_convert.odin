package mln_style

import "core:fmt"
import "mln:support"

// An error whose message is formatted as `fmt.tprintf` does, in temp memory.
@(private)
@(require_results)
convertible_error_makef :: proc(format: string, args: ..any) -> Convertible_Error {
	return {message = fmt.tprintf(format, ..args), allocator = context.temp_allocator}
}

// Sets the property `member` of `layer` from the member of the object
// `value` of that name, if it has one. On failure returns false and says why
// in `error`.
@(private = "file")
set_object_member :: proc(layer: ^Layer, value: ^Convertible, member: string, error: ^Convertible_Error) -> bool {
	member_value, ok := convertible_object_member(value, member)
	if !ok {
		return true
	}
	if member_error, failed := layer_set_property(layer, member, &member_value, nil).?; failed {
		convertible_error_set(error, member_error.message)
		return false
	}
	return true
}

// What converting a layer does with a layout or paint property that it can't
// set: the layer doesn't take the property, or the value doesn't fit it.
@(private)
Invalid_Property :: enum {
	// The conversion fails with the property's error.
	Fail,
	// The conversion warns with the property's error and leaves the property
	// unset, as a style load does.
	Skip,
}

// What the loop over a layer's members stops with for the
// `error` of a property the layer can't set.
@(private = "file")
invalid_property :: proc(error: Convertible_Error, invalid: Invalid_Property) -> Maybe(Convertible_Error) {
	switch invalid {
	case .Fail:
		return error
	case .Skip:
		support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "Layer property is invalid", {"error", error.message})
	}
	return nil
}

// Sets each member of the object `properties` (the layer's `layout` or
// `paint`) as a property of `layer`. Returns why it fails, nil for success
// (its message in temp memory).
@(private = "file")
set_properties :: proc(
	layer: ^Layer,
	properties: ^Convertible,
	scope: Property_Scope,
	invalid: Invalid_Property,
) -> Maybe(Convertible_Error) {
	members := convertible_members(properties)
	for name, value in convertible_members_next(&members) {
		if error, failed := layer_set_property(layer, name, value, scope).?; failed {
			invalid_property(error, invalid) or_return
		}
	}
	return nil
}

// Sets the members of the layer's style JSON `value`'s `paint`, if it has
// one, as paint properties of `layer`. Returns why it fails, nil for success
// (its message in temp memory).
@(private)
set_paint_properties :: proc(
	layer: ^Layer,
	value: ^Convertible,
	invalid: Invalid_Property,
) -> Maybe(Convertible_Error) {
	paint_value, ok := convertible_object_member(value, "paint")
	if !ok {
		return nil
	}
	if !convertible_is_object(&paint_value) {
		return convertible_error_makef("layer '%s': paint must be an object", layer_id(layer))
	}
	return set_properties(layer, &paint_value, .Paint, invalid)
}

// Converts a [layer](https://maplibre.org/maplibre-style-spec/layers/) of
// one of `registry`'s types, whose expressions parse against its functions.
// Fails on the first error, including a layout or paint property that the
// layer can't set: then `ok` is false and `error` says why. Returns memory
// from `allocator`; free it with `layer_destroy`.
convert_layer :: proc(
	registry: ^Style_Registry,
	value: ^Convertible,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	layer: Layer,
	ok: bool,
) {
	return convert_layer_with(registry, value, error, .Fail, allocator)
}

// `convert_layer`, doing what `invalid` says with a layout or paint property
// the layer can't set.
@(private)
convert_layer_with :: proc(
	registry: ^Style_Registry,
	value: ^Convertible,
	error: ^Convertible_Error,
	invalid: Invalid_Property,
	allocator := context.allocator,
) -> (
	layer: Layer,
	ok: bool,
) {
	if !convertible_is_object(value) {
		convertible_error_set(error, "layer must be an object")
		return {}, false
	}

	id_value, has_id := convertible_object_member(value, "id")
	if !has_id {
		convertible_error_set(error, "layer must have an id")
		return {}, false
	}

	id, id_is_string := convertible_to_string(&id_value, context.temp_allocator)
	if !id_is_string {
		convertible_error_set(error, "layer id must be a string")
		return {}, false
	}

	type_value, has_type := convertible_object_member(value, "type")
	if !has_type {
		convertible_error_set(error, "layer must have a type")
		return {}, false
	}

	kind, kind_is_string := convertible_to_string(&type_value, context.temp_allocator)
	if !kind_is_string {
		convertible_error_set(error, "layer type must be a string")
		return {}, false
	}

	created := style_registry_create_layer(registry, kind, id, value, error, allocator) or_return
	defer if !ok {
		layer_destroy(&created)
	}

	set_object_member(&created, value, "minzoom", error) or_return
	set_object_member(&created, value, "maxzoom", error) or_return
	set_object_member(&created, value, "filter", error) or_return
	if layer_info(&created).source != .None {
		set_object_member(&created, value, "source-layer", error) or_return
	}

	if layout_value, has_layout := convertible_object_member(value, "layout"); has_layout {
		if !convertible_is_object(&layout_value) {
			convertible_error_set(error, fmt.tprintf("layer '%s': layout must be an object", id))
			return {}, false
		}
		if layout_error, failed := set_properties(&created, &layout_value, .Layout, invalid).?; failed {
			convertible_error_set(error, layout_error.message)
			return {}, false
		}
	}

	if paint_error, failed := set_paint_properties(&created, value, invalid).?; failed {
		convertible_error_set(error, paint_error.message)
		return {}, false
	}

	if member_error, failed := set_members(registry, &created, value, invalid).?; failed {
		convertible_error_set(error, member_error.message)
		return {}, false
	}

	return created, true
}

// Sets the extension members of `layer` from the members of its style JSON
// `value` whose names are those of extension members. Returns why it fails,
// nil for success (its message in temp memory).
@(private = "file")
set_members :: proc(
	registry: ^Style_Registry,
	layer: ^Layer,
	value: ^Convertible,
	invalid: Invalid_Property,
) -> Maybe(Convertible_Error) {
	members := convertible_members(value)
	for name, member in convertible_members_next(&members) {
		if !is_extension_member(name) {
			continue
		}
		// `layer_set_member` takes a value from the style data's allocator.
		member_value, member_err := style_registry_member_value(
			registry,
			.Layer,
			name,
			member,
			layer.style.owner.allocator,
		)
		member_error, failed := &member_err.?
		if !failed {
			layer_set_member(layer, name, member_value)
			continue
		}
		defer convertible_error_destroy(member_error)
		error := convertible_error_makef("layer '%s': %s", layer_id(layer), member_error.message)
		invalid_property(error, invalid) or_return
	}
	return nil
}

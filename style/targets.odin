package mln_style

import "base:runtime"
import "core:fmt"
import "core:strings"
import "mln:support"

// Experimental shared render targets and layer destinations.

// A shared attachment, optionally capped in texels per logical pixel.
//
// Free it with `target_destroy`.
Target :: struct {
	id:             string, // Owned.
	high_precision: bool,
	max_scale:      Maybe(f32),
	allocator:      runtime.Allocator, // frees `id`
}

target_destroy :: proc(t: ^Target) {
	delete(t.id, t.allocator)
	t^ = {}
}

@(require_results)
target_equal :: proc(a, b: ^Target) -> bool {
	return a.id == b.id && a.high_precision == b.high_precision && a.max_scale == b.max_scale
}

// The render target a layer draws into: its id. Not written after start.
destination := member_layer(
	string,
	"org.maplibre.mlnrs:destination-target",
	proc(value: ^Convertible, _: ^Functions) -> (parsed: string, err: Maybe(Convertible_Error)) {
		return name(value)
	},
	proc(value: ^string) {
		delete(value^)
		value^ = ""
	},
)

// The style's shared render targets. Not written after start.
targets := member_root(
	[dynamic]Target,
	"org.maplibre.mlnrs:targets",
	proc(value: ^Convertible, _: ^Functions) -> (parsed: [dynamic]Target, err: Maybe(Convertible_Error)) {
		if !convertible_is_array(value) {
			return nil, refusal("expected an array of targets")
		}
		targets := make([dynamic]Target, 0, convertible_array_length(value))
		for i in 0 ..< convertible_array_length(value) {
			member := convertible_array_member(value, i)
			target, target_err := parse_target(&member, targets[:])
			if e, failed := target_err.?; failed {
				targets_destroy(&targets)
				return nil, refusal("[%d]: %s", i, e.message)
			}
			append(&targets, target)
		}
		return targets, nil
	},
	targets_destroy,
)

// Frees the value of `targets`.
@(private = "file")
targets_destroy :: proc(value: ^[dynamic]Target) {
	support.destroy_all(value[:], target_destroy)
	delete(value^)
	value^ = nil
}

// The error of a value that is refused, formatted as `fmt.tprintf` does; its
// text lives in temp memory.
@(private = "file")
refusal :: proc(format: string, args: ..any) -> Maybe(Convertible_Error) {
	return convertible_error_make(fmt.tprintf(format, ..args), context.temp_allocator)
}

// These names belong to core even when experimental style features are
// disabled. The member, or nil; a package-level member, with no refcount.
@(require_results)
targets_member :: proc(place: Place, name: string) -> ^Erased_Member {
	switch {
	case place == .Root && name == targets.name:
		return &targets.erased_member
	case place == .Layer && name == destination.name:
		return &destination.erased_member
	}
	return nil
}

// A target's id. Returns memory from `allocator`; free it with `delete`. The
// error's text lives in temp memory.
@(private = "file")
name :: proc(value: ^Convertible, allocator := context.allocator) -> (id: string, err: Maybe(Convertible_Error)) {
	ok: bool
	if id, ok = convertible_to_string(value, allocator); !ok {
		return "", refusal("expected a target's id")
	}
	return id, nil
}

// One target of the list, after the `previous` ones. Returns memory from the
// context allocator; free it with `target_destroy`. The error's text lives
// in temp memory.
@(private = "file")
parse_target :: proc(value: ^Convertible, previous: []Target) -> (target: Target, err: Maybe(Convertible_Error)) {
	if !convertible_is_object(value) {
		return {}, refusal("expected a target")
	}
	members := convertible_members(value)
	for key in convertible_members_next(&members) {
		switch key {
		case "id", "precision", "max-scale":
		case:
			return {}, refusal("no member \"%s\"", key)
		}
	}
	id_member, has_id := convertible_object_member(value, "id")
	if !has_id {
		return {}, refusal("expected an id")
	}
	id := name(&id_member, context.temp_allocator) or_return
	for earlier in previous {
		if earlier.id == id {
			return {}, refusal("a second target \"%s\"", id)
		}
	}
	high_precision := false
	if v, ok := convertible_object_member(value, "precision"); ok && !convertible_is_undefined(&v) {
		precision, _ := convertible_to_string(&v, context.temp_allocator)
		switch precision {
		case "standard":
			high_precision = false
		case "high":
			high_precision = true
		case:
			return {}, refusal("expected a precision of \"standard\" or \"high\"")
		}
	}
	max_scale: Maybe(f32)
	if v, ok := convertible_object_member(value, "max-scale"); ok && !convertible_is_undefined(&v) {
		n, is_number := convertible_to_number(&v)
		if !is_number || !support.is_finite(n) || n < 0.125 {
			return {}, refusal("expected a max-scale number of at least 0.125")
		}
		max_scale = n
	}
	return Target {
			id = strings.clone(id),
			high_precision = high_precision,
			max_scale = max_scale,
			allocator = context.allocator,
		},
		nil
}

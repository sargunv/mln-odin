package mln_engine

import "base:runtime"
import "core:strings"
import mln_style "mln:style"
import "mln:support"

// The feature state that a map keeps for its sources' features.

// The state of one feature: keys and their values.
Feature_State :: mln_style.Value_Object

// The features whose state to set, read or remove.
//
// A selector owns its strings and ID, from one allocator, which
// `feature_state_selector_clone` and `feature_state_selector_destroy` take.
Feature_State_Selector :: struct {
	source_id:       string, // Owned.
	// The source layer, for a vector source. nil, like an empty string,
	// names no source layer.
	source_layer_id: Maybe(string), // Owned.
	// The feature. Setting and reading state need it. Without it, a removal
	// removes the state of every feature in the source layer.
	//
	// The map compares IDs as text, so a number names the same feature as
	// the string of its shortest decimal form: 7, 7.0 and "7" name one
	// feature.
	feature_id:      Maybe(mln_style.Identifier), // Owned.
	// The one key that a removal removes. It needs `feature_id`. nil,
	// like an empty string, removes every key.
	state_key:       Maybe(string), // Owned.
}

// Returns memory from `allocator`; free it with
// `feature_state_selector_destroy`.
@(require_results)
feature_state_selector_clone :: proc(
	self: ^Feature_State_Selector,
	allocator := context.allocator,
) -> Feature_State_Selector {
	clone := Feature_State_Selector {
		source_id       = strings.clone(self.source_id, allocator),
		source_layer_id = maybe_string_clone(self.source_layer_id, allocator),
		state_key       = maybe_string_clone(self.state_key, allocator),
	}
	if id, ok := &self.feature_id.?; ok {
		clone.feature_id = mln_style.identifier_clone(id, allocator)
	}
	return clone
}

// `allocator` is the one that the strings and the ID came from.
feature_state_selector_destroy :: proc(self: ^Feature_State_Selector, allocator := context.allocator) {
	delete(self.source_id, allocator)
	maybe_string_destroy(self.source_layer_id, allocator)
	if id, ok := &self.feature_id.?; ok {
		mln_style.identifier_destroy(id, allocator)
	}
	maybe_string_destroy(self.state_key, allocator)
	self^ = {}
}

@(require_results)
feature_state_selector_equal :: proc(a, b: ^Feature_State_Selector) -> bool {
	a_id, a_has_id := &a.feature_id.?
	b_id, b_has_id := &b.feature_id.?
	return(
		a.source_id == b.source_id &&
		a.source_layer_id == b.source_layer_id &&
		a_has_id == b_has_id &&
		(!a_has_id || mln_style.identifier_equal(a_id, b_id)) &&
		a.state_key == b.state_key \
	)
}

// Selects the feature `feature_id` of the source `source_id`.
//
// Copies `source_id` and takes ownership of `feature_id`, which is from
// `allocator`. Free the selector with `feature_state_selector_destroy`.
@(require_results)
feature_state_selector_feature :: proc(
	source_id: string,
	feature_id: mln_style.Identifier,
	allocator := context.allocator,
) -> Feature_State_Selector {
	return {source_id = strings.clone(source_id, allocator), feature_id = feature_id}
}

// `self` with a copy of `source_layer_id`. Takes ownership of `self`, whose
// memory is from `allocator`, and returns it.
@(require_results)
feature_state_selector_with_source_layer :: proc(
	self: Feature_State_Selector,
	source_layer_id: string,
	allocator := context.allocator,
) -> Feature_State_Selector {
	selector := self
	maybe_string_destroy(selector.source_layer_id, allocator)
	selector.source_layer_id = strings.clone(source_layer_id, allocator)
	return selector
}

// `self` with a copy of `state_key`. Takes ownership of `self`, whose memory
// is from `allocator`, and returns it.
@(require_results)
feature_state_selector_with_state_key :: proc(
	self: Feature_State_Selector,
	state_key: string,
	allocator := context.allocator,
) -> Feature_State_Selector {
	selector := self
	maybe_string_destroy(selector.state_key, allocator)
	selector.state_key = strings.clone(state_key, allocator)
	return selector
}

// The selector's keys in the store, checked: `needs_feature` for a set
// or a read. Returns memory from `allocator`; free it with
// `selector_key_destroy`. The error lives in temp memory.
feature_state_selector_key :: proc(
	self: ^Feature_State_Selector,
	needs_feature: bool,
	allocator := context.allocator,
) -> (
	key: Selector_Key,
	err: mln_style.Error,
) {
	if self.source_id == "" {
		return {}, mln_style.error_invalid_argument("feature state source_id must not be empty")
	}
	feature_id: Maybe(string)
	if id, has_id := &self.feature_id.?; has_id {
		#partial switch value in id {
		case mln_style.Identifier_Null:
			return {}, mln_style.error_invalid_argument("feature state feature_id must not be null")
		case f64:
			if !support.is_finite(value) {
				return {}, mln_style.error_invalid_argument("feature_id double_value must be finite")
			}
		}
		if text, ok := feature_id_to_string(id, allocator); ok {
			feature_id = text
		}
	}
	state_key := self.state_key.? or_else ""
	if feature_id == nil {
		if needs_feature {
			return {}, mln_style.error_invalid_argument("feature state selector requires feature_id")
		}
		if state_key != "" {
			return {}, mln_style.error_invalid_argument("feature state selector state_key requires feature_id")
		}
	}
	key = {
		source_id       = strings.clone(self.source_id, allocator),
		source_layer_id = strings.clone(self.source_layer_id.? or_else "", allocator),
		feature_id      = feature_id,
	}
	if state_key != "" {
		key.state_key = strings.clone(state_key, allocator)
	}
	return key, nil
}

// A checked selector: the empty source layer stands for none.
//
// A key owns its strings, from one allocator, which `selector_key_clone` and
// `selector_key_destroy` take.
Selector_Key :: struct {
	source_id:       string, // Owned.
	source_layer_id: string, // Owned.
	feature_id:      Maybe(string), // Owned.
	state_key:       Maybe(string), // Owned.
}

// Returns memory from `allocator`; free it with `selector_key_destroy`.
@(require_results)
selector_key_clone :: proc(self: ^Selector_Key, allocator := context.allocator) -> Selector_Key {
	return {
		source_id = strings.clone(self.source_id, allocator),
		source_layer_id = strings.clone(self.source_layer_id, allocator),
		feature_id = maybe_string_clone(self.feature_id, allocator),
		state_key = maybe_string_clone(self.state_key, allocator),
	}
}

// `allocator` is the one that the strings came from.
selector_key_destroy :: proc(self: ^Selector_Key, allocator := context.allocator) {
	delete(self.source_id, allocator)
	delete(self.source_layer_id, allocator)
	maybe_string_destroy(self.feature_id, allocator)
	maybe_string_destroy(self.state_key, allocator)
	self^ = {}
}

// Returns memory from `allocator`; free it with `maybe_string_destroy`.
@(private)
@(require_results)
maybe_string_clone :: proc(self: Maybe(string), allocator: runtime.Allocator) -> Maybe(string) {
	text, ok := self.?
	return strings.clone(text, allocator) if ok else nil
}

// Frees the string, if there is one, which came from `allocator`.
@(private)
maybe_string_destroy :: proc(self: Maybe(string), allocator: runtime.Allocator) {
	if text, ok := self.?; ok {
		delete(text, allocator)
	}
}

#+test
#+private file
package mln_engine

import "core:math"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support/testkit"

// Free it with `mln_style.identifier_destroy`, or give it to a selector.
text :: proc(id: string) -> mln_style.Identifier {
	return mln_style.Identifier(strings.clone(id))
}

// Takes ownership of `id`. An error fails the test `t`. Free the result with
// `delete`.
feature_text :: proc(t: ^testing.T, id: mln_style.Identifier, loc := #caller_location) -> string {
	selector := feature_state_selector_feature("points", id)
	defer feature_state_selector_destroy(&selector)
	key, err := feature_state_selector_key(&selector, true)
	defer selector_key_destroy(&key)
	testing.expect(t, err == nil, loc = loc)
	feature_id, ok := key.feature_id.?
	testing.expect(t, ok, loc = loc)
	return strings.clone(feature_id)
}

@(test)
map__feature_state_api__tests__numbers_name_the_feature_of_their_text :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Takes ownership of `id`.
	expect_feature_text :: proc(t: ^testing.T, expected: string, id: mln_style.Identifier, loc := #caller_location) {
		actual := feature_text(t, id, loc)
		defer delete(actual)
		testing.expect_value(t, actual, expected, loc)
	}

	for id in ([4]mln_style.Identifier{u64(7), i64(7), f64(7.0), text("7")}) {
		expect_feature_text(t, "7", id)
	}
	expect_feature_text(t, "-3", i64(-3))
	expect_feature_text(t, "0.1", f64(0.1))
	expect_feature_text(t, "1e21", f64(1e21))
	// The empty source layer and state key are none.
	selector := feature_state_selector_feature("points", text("a"))
	selector = feature_state_selector_with_source_layer(selector, "")
	selector = feature_state_selector_with_state_key(selector, "")
	defer feature_state_selector_destroy(&selector)
	key, err := feature_state_selector_key(&selector, false)
	defer selector_key_destroy(&key)
	testing.expect(t, err == nil)
	testing.expect_value(t, key.source_layer_id, "")
	testing.expect(t, key.state_key == nil)
}

@(test)
map__feature_state_api__tests__selectors_check_what_each_use_needs :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Expects that the selector has no key, with the message `expected`. Takes
	// ownership of `selector`.
	expect_message :: proc(
		t: ^testing.T,
		expected: string,
		selector: Feature_State_Selector,
		needs_feature: bool,
		loc := #caller_location,
	) {
		selector := selector
		defer feature_state_selector_destroy(&selector)
		key, err := feature_state_selector_key(&selector, needs_feature)
		defer selector_key_destroy(&key)
		if !testing.expect(t, err != nil, loc = loc) {
			return
		}
		testing.expect_value(t, err.message, expected, loc)
	}

	feature := feature_state_selector_feature("points", text("a"))
	defer feature_state_selector_destroy(&feature)

	sourceless := feature_state_selector_clone(&feature)
	delete(sourceless.source_id)
	sourceless.source_id = ""
	expect_message(t, "feature state source_id must not be empty", sourceless, false)

	without_feature :: proc(feature: ^Feature_State_Selector) -> Feature_State_Selector {
		selector := feature_state_selector_clone(feature)
		if id, ok := &selector.feature_id.?; ok {
			mln_style.identifier_destroy(id)
		}
		selector.feature_id = nil
		return selector
	}

	source := without_feature(&feature)
	defer feature_state_selector_destroy(&source)
	expect_message(t, "feature state selector requires feature_id", feature_state_selector_clone(&source), true)
	expect_message(
		t,
		"feature state selector state_key requires feature_id",
		feature_state_selector_with_state_key(feature_state_selector_clone(&source), "k"),
		false,
	)
	keyless := feature_state_selector_with_state_key(without_feature(&feature), "")
	defer feature_state_selector_destroy(&keyless)
	key, err := feature_state_selector_key(&keyless, false)
	defer selector_key_destroy(&key)
	testing.expect(t, err == nil)
	expect_message(
		t,
		"feature_id double_value must be finite",
		feature_state_selector_feature("points", f64(math.nan_f64())),
		true,
	)
}

// An ID that is null, or a number that isn't finite, names no
// feature.
@(test)
port__map__feature_state_api__an_id_names_a_feature :: proc(t: ^testing.T) {
	testkit.begin(t)
	ids := [3]mln_style.Identifier{mln_style.Identifier_Null{}, math.INF_F64, -math.INF_F64}
	for id, i in ids {
		selector := feature_state_selector_feature("points", id)
		defer feature_state_selector_destroy(&selector)
		key, err := feature_state_selector_key(&selector, false)
		defer selector_key_destroy(&key)
		message := "feature_id double_value must be finite" if i > 0 else "feature state feature_id must not be null"
		if testing.expect(t, err != nil) {
			testing.expect_value(t, err.message, message)
		}
	}
}

// A clone of a selector equals it, and one of another field doesn't; a key's
// clone owns its strings.
@(test)
port__map__feature_state_api__clones_are_equal_until_a_field_differs :: proc(t: ^testing.T) {
	testkit.begin(t)
	full :: proc(source, layer, id, state_key: string) -> Feature_State_Selector {
		selector := feature_state_selector_feature(source, text(id))
		selector = feature_state_selector_with_source_layer(selector, layer)
		return feature_state_selector_with_state_key(selector, state_key)
	}
	selector := full("s", "l", "i", "k")
	defer feature_state_selector_destroy(&selector)
	clone := feature_state_selector_clone(&selector)
	defer feature_state_selector_destroy(&clone)
	testing.expect(t, feature_state_selector_equal(&selector, &clone))
	others := [5]Feature_State_Selector {
		full("x", "l", "i", "k"),
		full("s", "x", "i", "k"),
		full("s", "l", "x", "k"),
		full("s", "l", "i", "x"),
		feature_state_selector_feature("s", text("i")),
	}
	for &other, i in others {
		testing.expectf(t, !feature_state_selector_equal(&selector, &other), "%d", i)
		feature_state_selector_destroy(&other)
	}

	key, err := feature_state_selector_key(&selector, true)
	testing.expect(t, err == nil)
	copied := selector_key_clone(&key)
	defer selector_key_destroy(&copied)
	selector_key_destroy(&key)
	testing.expect_value(t, copied.source_id, "s")
	testing.expect_value(t, copied.source_layer_id, "l")
	testing.expect_value(t, copied.feature_id, Maybe(string)("i"))
	testing.expect_value(t, copied.state_key, Maybe(string)("k"))
}

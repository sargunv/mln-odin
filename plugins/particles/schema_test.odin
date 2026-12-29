#+test
#+private file
package mln_plugins_particles

import "core:strings"
import "core:testing"
import mln_plugin "mln:plugin_sdk"
import "mln:support/testkit"

@(test)
schema__tests__property_table_slots_and_transitions_match_schema :: proc(t: ^testing.T) {
	testkit.begin(t)
	properties := overlay_properties[:]
	testing.expect_value(t, len(properties), 16)
	testing.expect_value(t, properties[SLOT_DENSITY].name, "particle-density")
	testing.expect_value(t, properties[SLOT_COLOR].name, "particle-color")
	testing.expect_value(t, properties[SLOT_OPACITY].name, "particle-opacity")
	testing.expect_value(t, properties[SLOT_LAYER_BLEND].name, "particle-layer-blend")
	testing.expect_value(t, properties[SLOT_SIZE].name, "particle-size")
	testing.expect_value(t, properties[SLOT_BLUR].name, "particle-blur")
	testing.expect_value(t, properties[SLOT_IMAGE].name, "particle-image")
	testing.expect_value(t, properties[SLOT_DIRECTION].name, "particle-direction")
	testing.expect_value(t, properties[SLOT_ELEVATION].name, "particle-elevation")
	testing.expect_value(t, properties[SLOT_SPREAD].name, "particle-spread")
	testing.expect_value(t, properties[SLOT_SPEED].name, "particle-speed")
	testing.expect_value(t, properties[SLOT_STRETCH].name, "particle-stretch")
	testing.expect_value(t, properties[SLOT_TURBULENCE].name, "particle-turbulence")
	testing.expect_value(t, properties[SLOT_SPIN].name, "particle-spin")
	testing.expect_value(t, properties[SLOT_SEED].name, "particle-seed")
	testing.expect_value(t, properties[SLOT_TIME].name, "particle-time")

	for prop in properties {
		testing.expectf(
			t,
			strings.has_prefix(prop.name, "particle-"),
			"property '%s' must use particle-* prefix",
			prop.name,
		)
		non_transitioning: bool
		switch prop.name {
		case "particle-layer-blend", "particle-image", "particle-seed", "particle-time":
			non_transitioning = true
		}
		testing.expectf(t, prop.transitions == !non_transitioning, "unexpected transition flag for '%s'", prop.name)
	}
}

@(test)
schema__tests__layer_blend_indices_cover_all_variants :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, len(LAYER_BLEND_VARIANTS), 17)
	testing.expect_value(t, layer_blend_from_index(0), mln_plugin.Layer_Blend.Normal)
	testing.expect_value(t, layer_blend_from_index(1), mln_plugin.Layer_Blend.Multiply)
	testing.expect_value(t, layer_blend_from_index(2), mln_plugin.Layer_Blend.Screen)
	testing.expect_value(t, layer_blend_from_index(16), mln_plugin.Layer_Blend.Plus_Lighter)
	testing.expect_value(t, layer_blend_from_index(99), mln_plugin.Layer_Blend.Normal)
}

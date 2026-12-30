#+test
package mln_ffi_c

import "core:fmt"
import "core:math"
import "core:mem"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_style "mln:style"
import "mln:support/testkit"

// The helpers here take no `t`: a failed assert ends the test with its message.

@(private, require_results)
tests_options :: proc(scale_factor: f64) -> mln_map_create_options {
	return mln_map_create_options {
		size = size_of(mln_map_create_options),
		initial_extent = {width = 64, height = 32, scale_factor = scale_factor},
	}
}

@(private, require_results)
create_map :: proc(runtime_: mln_runtime_, options: ^mln_map_create_options, loc := #caller_location) -> mln_map {
	waiter := waiter_make()
	map_: mln_map
	accepted := _export_mln_runtime_create_map(runtime_, options, &map_, &waiter.descriptor, nil)
	fmt.assertf(accepted == .OK, "mln_runtime_create_map returned %v", accepted, loc = loc)
	created := waiter_status(waiter, loc)
	fmt.assertf(created == .OK, "the map's creation completed with %v", created, loc = loc)
	return map_
}

@(private)
release_map :: proc(map_: mln_map, loc := #caller_location) {
	waiter := waiter_make()
	accepted := _export_mln_map_release(map_, &waiter.descriptor, nil)
	fmt.assertf(accepted == .OK, "mln_map_release returned %v", accepted, loc = loc)
	released := waiter_status(waiter, loc)
	fmt.assertf(released == .OK, "the map's release completed with %v", released, loc = loc)
}

// Borrows `text`.
@(private, require_results)
view :: proc(text: string) -> mln_buffer_view {
	return mln_buffer_view{data = raw_data(text), size = uint(len(text))}
}

// A style document of `json_`, for `mln_map_set_style()`. Borrows `json_`.
@(private, require_results)
style_text :: proc(json_: string) -> mln_json_document {
	return mln_json_document{size = size_of(mln_json_document), kind = .TEXT, data = {text = view(json_)}}
}

// Each terrain option is read only with its bit, and otherwise takes
// the map's default.
@(test)
map__tests__terrain_options_take_the_defaults_without_their_bits :: proc(t: ^testing.T) {
	testkit.begin(t)
	read :: proc(t: ^testing.T, options: mln_map_create_options) -> mln_engine.Terrain_Options {
		options := options
		value, err := map_options(&options)
		defer mln_engine.map_options_destroy(&value.map_)
		testing.expect(t, err == nil, "the options are valid")
		return value.map_.terrain
	}
	garbage := tests_options(1.0)
	garbage.terrain_skirt_length = mln_terrain_skirt_length(9)
	garbage.terrain_drape_memory_limit = 1
	testing.expect_value(t, read(t, garbage), mln_engine.TERRAIN_OPTIONS_DEFAULT)
	set := tests_options(1.0)
	set.fields = {.TERRAIN_SKIRT_LENGTH, .TERRAIN_DRAPE_MEMORY_LIMIT}
	set.terrain_skirt_length = .NONE
	set.terrain_drape_memory_limit = 1 << 20
	expected := mln_engine.Terrain_Options {
		skirt_length       = .None,
		drape_memory_limit = u64(1 << 20),
	}
	testing.expect_value(t, read(t, set), expected)
}

// The text language is a BCP 47 tag, or none when it's empty.
@(test)
map__tests__the_text_language_is_a_language_tag :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The caller frees the options' value.
	read :: proc(language: string) -> (value: mln_runtime.Map_Options, err: Error) {
		options := tests_options(1.0)
		options.text_language = view(language)
		return map_options(&options)
	}
	Case :: struct {
		language: string,
		expected: Maybe(string),
	}
	for c_ in ([?]Case{{"", nil}, {"sr", "sr"}, {"zh-Hant-TW", "zh-Hant-TW"}}) {
		value, err := read(c_.language)
		defer mln_engine.map_options_destroy(&value.map_)
		testing.expectf(t, err == nil, "%q", c_.language)
		testing.expectf(t, value.map_.text_language == c_.expected, "%q", c_.language)
	}
	for language in ([?]string{"en_US.UTF-8", "sr-", "-sr", "sr Latn", "toolongsubtag"}) {
		value, err := read(language)
		defer mln_engine.map_options_destroy(&value.map_)
		if !testing.expect(t, err != nil, language) {
			continue
		}
		testing.expectf(t, error_status(err) == .INVALID_ARGUMENT, "%q", language)
	}
}

// System fonts and local ideographs are on unless their bit is set
// with the setting off.
@(test)
map__tests__font_settings_are_on_unless_the_options_turn_them_off :: proc(t: ^testing.T) {
	testkit.begin(t)
	Setting :: struct {
		bit:     mln_map_create_option_field,
		enable:  proc(options: ^mln_map_create_options),
		setting: proc(options: ^mln_runtime.Map_Options) -> bool,
	}
	settings := [2]Setting {
		{
			.SYSTEM_FONTS_ENABLED,
			proc(options: ^mln_map_create_options) {options.system_fonts_enabled = true},
			proc(options: ^mln_runtime.Map_Options) -> bool {return options.map_.system_fonts},
		},
		{
			.LOCAL_IDEOGRAPHS_ENABLED,
			proc(options: ^mln_map_create_options) {options.local_ideographs_enabled = true},
			proc(options: ^mln_runtime.Map_Options) -> bool {return options.map_.local_ideographs},
		},
	}
	read :: proc(
		t: ^testing.T,
		options: mln_map_create_options,
		setting: proc(options: ^mln_runtime.Map_Options) -> bool,
	) -> bool {
		options := options
		value, err := map_options(&options)
		defer mln_engine.map_options_destroy(&value.map_)
		testing.expect(t, err == nil, "the options are valid")
		return setting(&value)
	}
	for s in settings {
		testing.expectf(t, read(t, tests_options(1.0), s.setting), "%v", s.bit)
		off := tests_options(1.0)
		off.fields = {s.bit}
		testing.expectf(t, !read(t, off, s.setting), "%v", s.bit)
		s.enable(&off)
		testing.expectf(t, read(t, off, s.setting), "%v", s.bit)
	}
}

@(private = "file", require_results)
settings_options :: proc(fields: mln_map_option_fields) -> mln_map_options {
	return mln_map_options{size = size_of(mln_map_options), fields = fields}
}

@(test)
map__tests__map_options_check_only_the_settings_they_set :: proc(t: ^testing.T) {
	testkit.begin(t)
	unread := settings_options({})
	unread.event_mask = transmute(mln_runtime_event_flags)max(u64)
	unread.notches.zoom.notch_count = max(uint)
	unread.detents.pitch.width = -1.0
	unread.detents.pitch.strength = 1.0
	unread.detents.bearing.snap_tolerance = -1.0
	unread.momentum.pan.model = mln_momentum_model(99)
	unread.transition_easing.x1 = 2.0
	unread.clear_color = {
		r = math.nan_f32(),
		g = 2.0,
		b = -1.0,
		a = 2.0,
	}
	unread.padding.top = -1.0
	unread.padding_keep = mln_padding_keep(99)
	unread.camera_projection = mln_camera_projection {
		kind = .OBLIQUE,
		data = {oblique = {height_offset = {x = math.nan_f64(), y = 0.0}}},
	}
	{
		settings, err := map_settings(&unread)
		defer mln_engine.map_map_settings_destroy(&settings.map_)
		testing.expect(t, err == nil, "the unread members are not checked")
		defaults: mln_runtime.Map_Settings
		testing.expect(t, mln_engine.map_map_settings_equal(&settings.map_, &defaults.map_), "the default settings")
		testing.expect_value(t, settings.event_mask, defaults.event_mask)
	}

	Case :: struct {
		fields:   mln_map_option_fields,
		edit:     proc(o: ^mln_map_options),
		expected: string,
	}
	cases := [15]Case {
		{{.PADDING}, proc(o: ^mln_map_options) {o.padding.left = math.nan_f64()}, "padding values must be finite"},
		{{.PADDING_KEEP}, proc(o: ^mln_map_options) {o.padding_keep = mln_padding_keep(9)}, "padding_keep is invalid"},
		{{.NOTCHES}, proc(o: ^mln_map_options) {o.notches.zoom.notch_count = max(uint)}, "too many notches"},
		{{.NOTCHES}, proc(o: ^mln_map_options) {o.notches.bearing.notch_count = 1}, "positive spacing"},
		{{.DETENTS}, proc(o: ^mln_map_options) {
				o.detents.pitch.spacing = 90.0
				o.detents.pitch.width = 10.0
				o.detents.pitch.strength = 1.1
			}, "strength"},
		{{.MOMENTUM}, proc(o: ^mln_map_options) {o.momentum.pan.model = mln_momentum_model(99)}, "invalid model"},
		{{.MOMENTUM}, proc(o: ^mln_map_options) {
				o.momentum.pan.model = .FRICTION
				o.momentum.pan.data.friction = {
					half_life_ms = -1.0,
					stop_speed   = 10.0,
				}
				o.momentum.pan.max_speed = 1000.0
				o.momentum.pan.max_distance = math.INF_F64
			}, "half_life_ms"},
		{{.DETENTS}, proc(o: ^mln_map_options) {
				o.detents.bearing.spacing = 360.0
				o.detents.bearing.snap_tolerance = -1.0
			}, "snap tolerance"},
		{
			{.EVENT_MASK},
			proc(o: ^mln_map_options) {o.event_mask = transmute(mln_runtime_event_flags)u64(1 << 31)},
			"event mask contains unknown bits",
		},
		{{.TRANSITION_EASING}, proc(o: ^mln_map_options) {o.transition_easing.x2 = 1.5}, "transition_easing"},
		{{.CLEAR_COLOR}, proc(o: ^mln_map_options) {o.clear_color.a = 1.5}, "clear_color"},
		{{.CAMERA_PROJECTION}, proc(o: ^mln_map_options) {
				o.camera_projection = mln_camera_projection {
					kind = .OBLIQUE,
					data = {oblique = {height_offset = {x = math.nan_f64(), y = 0.0}}},
				}
			}, "height_offset must be finite"},
		{{.PREFETCH_ZOOM_DELTA}, proc(o: ^mln_map_options) {o.prefetch_zoom_delta = 256}, "at most 255"},
		{
			{.NORTH_ORIENTATION},
			proc(o: ^mln_map_options) {o.north_orientation = mln_north_orientation(9)},
			"is invalid",
		},
		{transmute(mln_map_option_fields)u32(1 << 31), proc(_: ^mln_map_options) {}, "unknown bits"},
	}
	for c_ in cases {
		options := settings_options(c_.fields)
		c_.edit(&options)
		settings, err := map_settings(&options)
		defer mln_engine.map_map_settings_destroy(&settings.map_)
		if !testing.expectf(t, err != nil, "the options are accepted: %s", c_.expected) {
			continue
		}
		testing.expect(t, strings.contains(err.message, c_.expected), err.message)
	}

	{
		transitions := settings_options({.TRANSITION_EASING, .ENABLE_PLACEMENT_TRANSITIONS})
		transitions.transition_easing = {
			x1 = 0.0,
			y1 = 0.0,
			x2 = 0.25,
			y2 = 1.0,
		}
		settings, err := map_settings(&transitions)
		defer mln_engine.map_map_settings_destroy(&settings.map_)
		testing.expect(t, err == nil, "the transitions are valid")
		easing, eased := settings.map_.transition_easing.?
		testing.expect(t, eased, "the easing is set")
		testing.expect_value(t, easing.control_points, [4]f64{0.0, 0.0, 0.25, 1.0})
		testing.expect_value(t, settings.map_.placement_transitions, Maybe(bool)(false))
	}

	{
		padding := settings_options({.PADDING, .PADDING_KEEP})
		padding.padding = {
			top    = 0.0,
			left   = 0.0,
			bottom = 300.0,
			right  = 0.0,
		}
		padding.padding_keep = .PICTURE
		settings, err := map_settings(&padding)
		defer mln_engine.map_map_settings_destroy(&settings.map_)
		testing.expect(t, err == nil, "the padding is valid")
		viewport := settings.map_.viewport
		testing.expect_value(
			t,
			viewport.padding,
			Maybe(mln_engine.Edge_Insets)(mln_engine.Edge_Insets{top = 0.0, left = 0.0, bottom = 300.0, right = 0.0}),
		)
		testing.expect_value(t, viewport.padding_keep, mln_engine.Padding_Keep.Picture)
	}

	{
		clear := settings_options({.CLEAR_COLOR})
		clear.clear_color = {
			r = 0.25,
			g = 0.5,
			b = 0.75,
			a = 1.0,
		}
		settings, err := map_settings(&clear)
		defer mln_engine.map_map_settings_destroy(&settings.map_)
		testing.expect(t, err == nil, "the color is valid")
		testing.expect_value(
			t,
			settings.map_.clear_color,
			Maybe(mln_style.Color)(mln_style.color_rgba(0.25, 0.5, 0.75, 1.0)),
		)
	}

	{
		msaa := settings_options({.ANTIALIASING_SAMPLE_COUNT})
		msaa.antialiasing_sample_count = 4
		settings, err := map_settings(&msaa)
		defer mln_engine.map_map_settings_destroy(&settings.map_)
		testing.expect(t, err == nil, "the count is valid")
		testing.expect_value(t, settings.map_.antialiasing_sample_count, Maybe(u32)(4))
	}
}

@(test)
map__tests__antialiasing_sample_count_create_option_defaults_to_one_and_clamps_zero :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_count :: proc(
		t: ^testing.T,
		fields: mln_map_create_option_fields,
		sample_count, expected: u32,
		loc := #caller_location,
	) {
		options := tests_options(1.0)
		options.fields = fields
		options.antialiasing_sample_count = sample_count
		value, err := map_options(&options)
		defer mln_engine.map_options_destroy(&value.map_)
		testing.expect_value(t, refusal_text(err), "", loc)
		testing.expect_value(t, value.map_.antialiasing_sample_count, expected, loc)
	}
	expect_count(t, {}, 8, 1)
	expect_count(t, {.ANTIALIASING_SAMPLE_COUNT}, 0, 1)
	expect_count(t, {.ANTIALIASING_SAMPLE_COUNT}, 4, 4)
}

// `MLN_MOMENTUM_MODEL_NONE` ignores `data`, `min_speed`, `max_speed`, and
// `max_distance`, even when the caller leaves them uninitialized.
@(test)
map__tests__disabled_axis_momentum_does_not_read_inactive_fields :: proc(t: ^testing.T) {
	testkit.begin(t)
	raw: mln_map_options
	// Every byte holds what no check of `data`, `min_speed`, `max_speed` or
	// `max_distance` accepts: small negative numbers.
	mem.set(&raw, 0xAA, size_of(raw))
	raw.size = size_of(mln_map_options)
	raw.fields = {.MOMENTUM}
	raw.momentum.pan.model = .NONE
	raw.momentum.zoom.model = .NONE
	raw.momentum.bearing.model = .NONE
	raw.momentum.pitch.model = .NONE
	settings, err := map_settings(&raw)
	defer mln_engine.map_map_settings_destroy(&settings.map_)
	testing.expect(t, err == nil, "the inactive members are not read")
	momentum, set := settings.map_.camera.momentum.?
	testing.expect(t, set, "the momentum is set")
	testing.expect(t, momentum == mln_engine.CAMERA_MOMENTUM_NONE, "no axis glides")
}

// The message of a refused call, or "" when it was accepted.
@(private = "file", require_results)
refusal_text :: proc(err: Error) -> string {
	return "" if err == nil else err.message
}

// Each check of the create options refuses the call, and reads a member only
// with its bit.
@(test)
port__map__create_options_are_checked_one_by_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		change:  proc(options: ^mln_map_create_options),
		message: string,
	}
	EXTENT :: "initial extent dimensions and scale factor must be positive"
	cases := [?]Case {
		{proc(o: ^mln_map_create_options) {o.map_mode = .TILE}, ""},
		{
			proc(o: ^mln_map_create_options) {o.fields = transmute(mln_map_create_option_fields)u32(1 << 31)},
			"mln_map_create_options.fields has unknown bits 0x80000000",
		},
		{proc(o: ^mln_map_create_options) {
				o.fields = {.EVENT_MASK}
				o.event_mask = transmute(mln_runtime_event_flags)u64(1 << 63)
			}, "mln_map_create_options.event_mask contains unknown bits"},
		{proc(o: ^mln_map_create_options) {o.event_mask = transmute(mln_runtime_event_flags)u64(1 << 63)}, ""},
		{proc(o: ^mln_map_create_options) {o.initial_extent.width = 0}, EXTENT},
		{proc(o: ^mln_map_create_options) {o.initial_extent.height = 0}, EXTENT},
		{proc(o: ^mln_map_create_options) {o.initial_extent.scale_factor = 0}, EXTENT},
		{proc(o: ^mln_map_create_options) {o.initial_extent.scale_factor = -1}, EXTENT},
		{proc(o: ^mln_map_create_options) {o.initial_extent.scale_factor = math.nan_f64()}, EXTENT},
		{proc(o: ^mln_map_create_options) {o.initial_extent.scale_factor = math.inf_f64(1)}, EXTENT},
		{proc(o: ^mln_map_create_options) {o.map_mode = mln_map_mode(3)}, "map_mode 3 is out of range"},
		{proc(o: ^mln_map_create_options) {
				o.fields = {.TERRAIN_SKIRT_LENGTH}
				o.terrain_skirt_length = mln_terrain_skirt_length(9)
			}, "terrain_skirt_length 9 is out of range"},
		{
			proc(o: ^mln_map_create_options) {o.fallback_font_faces = view("{}")},
			"mln_map_create_options.fallback_font_faces is invalid: fallback font faces must be an array",
		},
		{
			proc(o: ^mln_map_create_options) {o.text_language = view("en_US.UTF-8")},
			`mln_map_create_options.text_language "en_US.UTF-8" isn't a BCP 47 language tag`,
		},
	}
	for c_, i in cases {
		options := tests_options(1.0)
		c_.change(&options)
		value, err := map_options(&options)
		defer mln_engine.map_options_destroy(&value.map_)
		testing.expectf(t, refusal_text(err) == c_.message, "case %d: %q", i, refusal_text(err))
		if err != nil {
			testing.expect_value(t, error_status(err), mln_status.INVALID_ARGUMENT)
		}
	}
}

// What the options set reaches the runtime layer, and the rest are defaults.
@(test)
port__map__create_options_carry_their_settings :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		options := tests_options(1.5)
		value, err := map_options(&options)
		defer mln_engine.map_options_destroy(&value.map_)
		testing.expect_value(t, refusal_text(err), "")
		testing.expect_value(t, value.event_mask, mln_runtime.EVENT_MASK_ALL)
		testing.expect_value(t, value.map_.map_mode, mln_engine.Map_Mode.Continuous)
		testing.expect_value(t, value.map_.size, {64, 32})
		testing.expect_value(t, value.map_.scale_factor, 1.5)
		testing.expect_value(t, value.map_.fallback_font_faces, nil)
		testing.expect_value(t, value.map_.text_language, nil)
		testing.expect(t, value.map_.tile_cache_enabled, "the tile cache is on by default")
	}
	{
		options := tests_options(1.0)
		options.map_mode = .STATIC
		options.fields = {.EVENT_MASK, .TILE_CACHE_ENABLED}
		options.fallback_font_faces = view("[]")
		value, err := map_options(&options)
		defer mln_engine.map_options_destroy(&value.map_)
		testing.expect_value(t, refusal_text(err), "")
		testing.expect_value(t, transmute(u64)value.event_mask, 0)
		testing.expect_value(t, value.map_.map_mode, mln_engine.Map_Mode.Static)
		testing.expect_value(t, value.map_.fallback_font_faces, Maybe(string)("[]"))
		testing.expect(t, !value.map_.tile_cache_enabled, "the options turn the tile cache off")
	}
	{
		options := tests_options(1.0)
		options.map_mode = .TILE
		value, err := map_options(&options)
		defer mln_engine.map_options_destroy(&value.map_)
		testing.expect_value(t, refusal_text(err), "")
		testing.expect_value(t, value.map_.map_mode, mln_engine.Map_Mode.Tile)
	}
}

// A document is a URL, copied, or text, borrowed, and never empty.
@(test)
port__map__a_json_document_is_a_url_or_text :: proc(t: ^testing.T) {
	testkit.begin(t)
	refused :: proc(document: ^mln_json_document) -> string {
		value, err := json_document(document, "style")
		defer json_document_destroy(&value)
		return refusal_text(err)
	}
	testing.expect_value(t, refused(nil), "style must not be null")
	document := style_text("{}")
	document.kind = mln_json_document_kind(3)
	testing.expect_value(t, refused(&document), "style kind is invalid")
	document = style_text("")
	testing.expect_value(t, refused(&document), "style text must not be empty")
	document.kind = .URL
	testing.expect_value(t, refused(&document), "style URL must not be empty")

	document = style_text("{}")
	text, text_err := json_document(&document, "style")
	defer json_document_destroy(&text)
	testing.expect_value(t, refusal_text(text_err), "")
	borrowed, is_text := text.(mln_buffer_view)
	testing.expect(t, is_text && borrowed == document.data.text, "the text is borrowed")

	document = style_text("")
	document.kind = .URL
	document.data.url = view("asset://style.json")
	url, url_err := json_document(&document, "style")
	defer json_document_destroy(&url)
	testing.expect_value(t, refusal_text(url_err), "")
	copied, is_url := url.(string)
	testing.expect(t, is_url && copied == "asset://style.json", "the document is the URL")
	testing.expect(t, raw_data(copied) != document.data.url.data, "the URL is a copy")
}

// The calls check their selector and their state before their map, and leave a
// refused call's completion alone.
@(test)
port__map__feature_state_calls_check_their_arguments_before_the_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	NULL_MAP :: "mln_map handle must not be null"
	Case :: struct {
		change:  proc(selector: ^mln_feature_state_selector),
		message: string,
	}
	NULL_TEXT :: mln_buffer_view {
		size = 1,
	}
	cases := [?]Case {
		{proc(s: ^mln_feature_state_selector) {}, NULL_MAP},
		{proc(s: ^mln_feature_state_selector) {s.source_id = {}}, NULL_MAP},
		{
			proc(s: ^mln_feature_state_selector) {s.fields = transmute(mln_feature_state_selector_fields)u32(1 << 31)},
			"feature state selector has unknown fields",
		},
		{proc(s: ^mln_feature_state_selector) {s.source_id = NULL_TEXT}, "feature state source_id must not be null"},
		{
			proc(s: ^mln_feature_state_selector) {s.source_layer_id = NULL_TEXT},
			"feature state source_layer_id must not be null",
		},
		{proc(s: ^mln_feature_state_selector) {s.state_key = NULL_TEXT}, "feature state state_key must not be null"},
		// Without its bit, no check reads the ID.
		{proc(s: ^mln_feature_state_selector) {s.feature_id.type = mln_feature_id_type(9)}, NULL_MAP},
		{proc(s: ^mln_feature_state_selector) {
				s.fields = {.FEATURE_ID}
				s.feature_id.type = mln_feature_id_type(9)
			}, "feature_id has an unknown type"},
		{proc(s: ^mln_feature_state_selector) {
				s.fields = {.FEATURE_ID}
				s.feature_id.type = .STRING
				s.feature_id.data.string_value = NULL_TEXT
			}, "feature_id string_value must not be null"},
		{proc(s: ^mln_feature_state_selector) {
				s.fields = {.FEATURE_ID}
				s.feature_id.type = .INT
				s.feature_id.data.int_value = -1
			}, NULL_MAP},
	}
	for c_, i in cases {
		selector := sized(mln_feature_state_selector)
		selector.source_id = view("source")
		c_.change(&selector)
		waiter := waiter_make()
		defer waiter_unused(waiter)
		set := refusal_text(mln_map_set_feature_state(0, &selector, view("{}"), &waiter.descriptor))
		testing.expectf(t, set == c_.message, "set, case %d: %q", i, set)
		get := refusal_text(mln_map_get_feature_state(0, &selector, &waiter.descriptor))
		testing.expectf(t, get == c_.message, "get, case %d: %q", i, get)
		removed := refusal_text(mln_map_remove_feature_state(0, &selector, &waiter.descriptor))
		testing.expectf(t, removed == c_.message, "remove, case %d: %q", i, removed)
	}

	waiter := waiter_make()
	defer waiter_unused(waiter)
	null := refusal_text(mln_map_set_feature_state(0, nil, view("{}"), &waiter.descriptor))
	testing.expect_value(t, null, "feature state selector must not be null")
	selector := sized(mln_feature_state_selector)
	selector.source_id = view("source")
	State :: struct {
		json, prefix: string,
	}
	states := [?]State {
		{"", "feature state must not be empty"},
		{"{", "feature state isn't valid JSON: "},
		{"[]", "feature state must be a JSON object"},
		{`{"a":{"b":[1,"c",null]},"d":true}`, NULL_MAP},
	}
	for state in states {
		text := refusal_text(mln_map_set_feature_state(0, &selector, view(state.json), &waiter.descriptor))
		testing.expectf(t, strings.has_prefix(text, state.prefix), "%q: %q", state.json, text)
	}
}

@(test)
port__map__invalidated_functions_are_named :: proc(t: ^testing.T) {
	testkit.begin(t)
	waiter := waiter_make()
	defer waiter_unused(waiter)
	refused :: proc(waiter: ^Waiter, names: ^mln_buffer_view, count: uint) -> string {
		return refusal_text(mln_map_invalidate_expression_functions(0, names, count, &waiter.descriptor))
	}
	names := [2]mln_buffer_view{view("name"), view("")}
	null := refused(&waiter, nil, 1)
	testing.expect_value(t, null, "function_names must not be null when function_count is nonzero")
	testing.expect_value(t, refused(&waiter, &names[0], 2), "function_names must not contain an empty name")
	testing.expect_value(t, refused(&waiter, &names[0], 1), "mln_map handle must not be null")
	// No names stand for every function.
	testing.expect_value(t, refused(&waiter, nil, 0), "mln_map handle must not be null")
}

@(test)
port__render_session__a_demand_is_checked_before_its_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		flags:   u32,
		token:   u64,
		message: string,
	}
	FORCE :: 1 << u32(mln_frame_demand_flag.FORCE)
	WAIT :: 1 << u32(mln_frame_demand_flag.WAIT_FOR_UPDATE)
	NULL_MAP :: "mln_map handle must not be null"
	cases := [?]Case {
		{0, 0, NULL_MAP},
		{FORCE, 7, NULL_MAP},
		{WAIT, 7, NULL_MAP},
		{FORCE | WAIT, 7, "a frame demand that waits for a map update cannot force"},
		{1 << 31, 7, "mln_frame_demand.flags has unknown bits 0x80000000"},
		{0, STILL_IMAGE_TOKEN, "the token is reserved for still images"},
		{0, PACED_TOKEN, "the token is reserved for paced frames"},
	}
	for c_ in cases {
		demand := sized(mln_frame_demand)
		demand.flags = transmute(mln_frame_demand_flags)c_.flags
		demand.token = c_.token
		text := refusal_text(mln_map_demand_frame(0, &demand))
		testing.expectf(t, text == c_.message, "0x%x, %d: %q", c_.flags, c_.token, text)
	}
}

// A rendered frame's result carries every member, its matrix by columns.
@(test)
port__render_session__a_frame_result_carries_the_frame :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := mln_engine.Frame_Transform {
		clip_depth_range = .Negative_One_To_One,
		near_distance    = 1,
		far_distance     = 2,
		far_depth        = 0.5,
		globe            = true,
	}
	for row in 0 ..< 4 {
		for column in 0 ..< 4 {
			transform.matrix_[row, column] = f64(10 * row + column)
		}
	}
	result := mln_engine.Frame_Result {
		disposition           = .Rendered,
		origin                = u64(9),
		map_update_generation = 4,
		generation            = 5,
		frame_generation      = 6,
		needs_repaint         = true,
		mode                  = .Full,
		transform             = transform,
	}
	converted := frame_result(&result)
	testing.expect_value(t, converted.size, u32(size_of(mln_render_frame_result)))
	testing.expect_value(t, converted.map_update_generation, 4)
	testing.expect_value(t, converted.generation, 5)
	testing.expect_value(t, converted.frame_generation, 6)
	testing.expect(t, converted.needs_repaint, "the map changes after the frame")
	testing.expect_value(t, converted.mode, mln_render_mode.FULL)
	expected := mln_frame_transform {
		matrix_ = {x = {0, 10, 20, 30}, y = {1, 11, 21, 31}, z = {2, 12, 22, 32}, w = {3, 13, 23, 33}},
		clip_depth_range = .NEGATIVE_ONE_TO_ONE,
		near_distance = 1,
		far_distance = 2,
		far_depth = 0.5,
		globe = true,
	}
	testing.expect_value(t, converted.frame_transform, expected)

	Case :: struct {
		from: mln_engine.Frame_Disposition,
		to:   mln_render_result,
	}
	cases := [?]Case {
		{.Rendered, .RENDERED},
		{.No_Update, .NO_UPDATE},
		{.Target_Not_Ready, .TARGET_NOT_READY},
		{.Superseded, .SUPERSEDED},
		{.Failed, .FAILED},
	}
	for c_ in cases {
		result.disposition = c_.from
		testing.expect_value(t, frame_result(&result).disposition, c_.to)
	}
}

@(test)
port__render_session__an_abandon_result_counts_what_it_kept :: proc(t: ^testing.T) {
	testkit.begin(t)
	clean, kept := abandon_result(0), abandon_result(3)
	testing.expect_value(t, clean.size, u32(size_of(mln_render_abandon_result)))
	testing.expect_value(t, clean.disposition, mln_render_abandon_disposition.CLEAN)
	testing.expect_value(t, clean.quarantined_resource_count, 0)
	testing.expect_value(t, kept.disposition, mln_render_abandon_disposition.QUARANTINED)
	testing.expect_value(t, kept.quarantined_resource_count, 3)
}

#+test
#+private file
package mln_style

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import "mln:sys/platform"
import serde_json "mln:third_party/serde_json"

// The fixtures' directory, `testdata/style_parser` of crates/core/style. Temp
// memory.
fixtures_dir :: proc() -> string {
	return testkit.crate_file("crates/core/style", "testdata/style_parser")
}

// The name of every `<name>.info.json` in the fixture directory. Temp
// memory.
fixture_names :: proc() -> []string {
	infos, err := os.read_all_directory_by_path(fixtures_dir(), context.temp_allocator)
	if err != nil {
		fmt.panicf("%s: %s", fixtures_dir(), os.error_string(err))
	}
	names := make([dynamic]string, context.temp_allocator)
	for info in infos {
		if strings.has_suffix(info.name, ".info.json") {
			append(&names, strings.trim_suffix(info.name, ".info.json"))
		}
	}
	slice.sort(names[:])
	return names[:]
}

// The level of a fixture's severity.
fixture_level :: proc(severity: string) -> support.Level {
	switch severity {
	case "ERROR":
		return .Error
	case "WARNING":
		return .Warn
	case "INFO":
		return .Info
	case:
		fmt.panicf("unknown severity %s", severity)
	}
}

// The target of this crate's records of a fixture's event: `ParseStyle` is
// `mln_style::parse_style`. Temp memory.
fixture_target :: proc(event: string) -> string {
	target := strings.builder_make(context.temp_allocator)
	strings.write_string(&target, "mln_style::")
	i := 0
	for c in event {
		if c >= 'A' && c <= 'Z' && i > 0 {
			strings.write_byte(&target, '_')
		}
		strings.write_rune(&target, c >= 'A' && c <= 'Z' ? c + ('a' - 'A') : c)
		i += 1
	}
	return strings.to_string(target)
}

// Reads the fixture file `name` (`<base>.<extension>`) of `fixtures_dir`. A
// file it can't read ends the test. Temp memory.
read_fixture :: proc(name: string) -> string {
	path := strings.concatenate({fixtures_dir(), "/", name}, context.temp_allocator)
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		fmt.panicf("%s: %s", path, os.error_string(err))
	}
	return string(data)
}

// Parses the fixture `name` and checks the records it logs against its
// `.info.json`. Returns the failure, if any, in temp memory.
parse_style_fixture :: proc(name: string) -> Maybe(string) {
	log := log_capture_make()
	defer log_capture_destroy(&log)
	context.logger = log.logger

	info_doc, info_err := serde_json.from_str(
		read_fixture(strings.concatenate({name, ".info.json"}, context.temp_allocator)),
		context.temp_allocator,
	)
	if info_err != nil {
		panic("the fixture's info.json must parse")
	}
	style_json := read_fixture(strings.concatenate({name, ".style.json"}, context.temp_allocator))

	registry := style_registry_with_builtins()
	parser := parser_make(registry)
	support.arc_release(registry)
	defer parser_destroy(&parser)
	// A map logs a style that fails to parse, and the fixtures expect that record.
	if error := parser_parse(&parser, style_json); error != nil {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "Failed to parse style: ")
		error_format(&b, error)
		support.log_event(.Error, LOG_TARGET_PARSE_STYLE, "Style is invalid", {"error", strings.to_string(b)})
	}

	for member in info_doc.(serde_json.Object) {
		property_name, value := member.key, member.value
		if js_log, ok := serde_json.value_get(value, "log"); ok {
			for js_value in js_log.(serde_json.Array) {
				js_entry := js_value.(serde_json.Array)
				count := int(js_entry[0].(u64))
				level := fixture_level(js_entry[1].(string))
				target := fixture_target(js_entry[2].(string))
				msg := js_entry[3].(string)
				// The fixtures name the parser's error text, which the log carries as a field.
				observed :=
					log_capture_count(&log, level, target, fixture_line(msg)) +
					log_capture_count_error(&log, level, target, msg)
				if count != observed {
					return fmt.tprintf(
						"%s/%s: Message: %s: expected %d, got %d",
						name,
						property_name,
						msg,
						count,
						observed,
					)
				}
			}
		}
		unchecked := log_capture_unchecked(&log, context.temp_allocator)
		if len(unchecked) != 0 {
			return fmt.tprintf("Unchecked Log Messages (%s/%s): %v", name, property_name, unchecked)
		}
	}
	return nil
}

// A fixture's message as the log renders it: the layer a text-font warning
// names is a field. Temp memory.
fixture_line :: proc(msg: string) -> string {
	TAIL :: " has an invalid value for text-font and will not render text. Output values must be contained as literals within the expression."
	if strings.has_prefix(msg, "Layer '") {
		rest := strings.trim_prefix(msg, "Layer '")
		if quote := strings.index_byte(rest, '\''); quote >= 0 {
			layer_id, tail := rest[:quote], rest[quote + 1:]
			if tail == TAIL {
				return fmt.tprintf("Layer%s layer_id=%s", TAIL, layer_id)
			}
		}
	}
	return strings.clone(msg, context.temp_allocator)
}

// Each fixture logs the warnings and errors its `.info.json` lists, and no
// others.
@(test)
style__parse__tests__each_fixture_logs_what_it_expects :: proc(t: ^testing.T) {
	testkit.begin(t)
	names := fixture_names()
	testing.expect(t, len(names) != 0)
	failures := make([dynamic]string, context.temp_allocator)
	for name in names {
		if failure, failed := parse_style_fixture(name).?; failed {
			append(&failures, failure)
		}
	}
	testing.expectf(t, len(failures) == 0, "%s", strings.join(failures[:], "\n", context.temp_allocator))
}

// `sprite` is one URL, whose ID is `default`, or an array of IDs and URLs.
@(test)
style__parse__tests__sprite_is_a_url_or_an_array_of_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	Pair :: struct {
		id:  string,
		url: string,
	}
	default := Pair{"default", "https://example.com/default/markers"}
	hiking := Pair{"hiking", "https://example.com/hiking/markers"}
	Case :: struct {
		sprite:   string,
		expected: []Pair,
	}
	cases := [?]Case {
		{`"https://example.com/default/markers"`, {default}},
		{"[]", {}},
		{`[{"id": "default", "url": "https://example.com/default/markers"}]`, {default}},
		{
			`[{"id": "default", "url": "https://example.com/default/markers"},
                {"id": "hiking", "url": "https://example.com/hiking/markers"}]`,
			{default, hiking},
		},
	}
	for c in cases {
		registry := style_registry_with_builtins()
		parser := parser_make(registry)
		support.arc_release(registry)
		defer parser_destroy(&parser)
		err := parser_parse(&parser, fmt.tprintf(`{{"version": 8, "sprite": %s}}`, c.sprite))
		if !testing.expectf(t, err == nil, "%s", c.sprite) {
			continue
		}
		sprites := make([dynamic]Pair, context.temp_allocator)
		for sprite in parser.sprites {
			append(&sprites, Pair{sprite.id, sprite.source.(string) or_else ""})
		}
		testing.expectf(t, slice.equal(c.expected, sprites[:]), "%s", c.sprite)
	}
}

@(test)
style__parse__tests__only_font_sprites_require_experimental_style :: proc(t: ^testing.T) {
	testkit.begin(t)
	json_ := `{"version":8,"sprite":[
        {"id":"bad","org.maplibre.mlnrs:type":false,"url":"invalid"},
        {"id":"icons","org.maplibre.mlnrs:type":"test","url":"{name}"},
        {"id":"map","url":"sheet"},
        {"id":"routes","org.maplibre.mlnrs:type":"font","org.maplibre.mlnrs:font":"Signs",
         "org.maplibre.mlnrs:assets":{"express":"A12"}}
    ]}`
	registry := style_registry_with_builtins()
	standard := parser_make(registry)
	support.arc_release(registry)
	defer parser_destroy(&standard)
	testing.expect(t, parser_parse(&standard, json_) == nil)
	if !testing.expect_value(t, len(standard.sprites), 2) {
		return
	}
	collection, is_collection := standard.sprites[0].source.(^Sprite_Collection)
	testing.expect(t, is_collection && collection.kind == "test" && collection.template == "{name}")
	testing.expect(t, sprite_equal(&standard.sprites[1], &Sprite{id = "map", source = "sheet"}))

	experimental_registry := style_registry_experimental_builtins()
	experimental := parser_make(experimental_registry)
	support.arc_release(experimental_registry)
	defer parser_destroy(&experimental)
	testing.expect(t, parser_parse(&experimental, json_) == nil)
	if !testing.expect_value(t, len(experimental.sprites), 3) {
		return
	}
	for &sprite, i in standard.sprites {
		testing.expect(t, sprite_equal(&experimental.sprites[i], &sprite))
	}
	font, _ := experimental.sprites[2].source.(^Sprite_Font)
	testing.expect(t, font != nil && len(font.assets) == 1 && font.assets["express"] == "A12")
}

@(test)
style__parse__tests__font_sprite_assets_are_optional_for_direct_text_shaping :: proc(t: ^testing.T) {
	testkit.begin(t)
	registry := style_registry_experimental_builtins()
	parser := parser_make(registry)
	support.arc_release(registry)
	defer parser_destroy(&parser)
	err := parser_parse(
		&parser,
		`{"version":8,"sprite":[
        {"id":"shields","org.maplibre.mlnrs:type":"font","org.maplibre.mlnrs:font":"AmericanaShields"},
        {"id":"empty","org.maplibre.mlnrs:type":"font","org.maplibre.mlnrs:font":"Signs","org.maplibre.mlnrs:assets":{}},
        {"id":"bad_assets","org.maplibre.mlnrs:type":"font","org.maplibre.mlnrs:font":"Signs","org.maplibre.mlnrs:assets":[]}
    ]}`,
	)
	testing.expect(t, err == nil)
	if !testing.expect_value(t, len(parser.sprites), 1) {
		return
	}
	font, _ := parser.sprites[0].source.(^Sprite_Font)
	testing.expect(t, font != nil && font.family == "AmericanaShields" && len(font.assets) == 0)
	testing.expect(t, sprite_font_is_valid_text("shield|US:I|90"))
	testing.expect(t, !sprite_font_is_valid_text(""))
	testing.expect(t, !sprite_font_is_valid_text("line1\nline2"))
	testing.expect(t, !sprite_font_is_valid_text(strings.repeat("a", 257, context.temp_allocator)))
}

@(test)
style__parse__tests__resource_urls_include_only_registered_sprite_plugin_assets :: proc(t: ^testing.T) {
	testkit.begin(t)
	json_ := `{"version":8,"sprite":[
        {
            "id":"known",
            "org.maplibre.mlnrs:type":"svg",
            "url":"https://example.org/icons/{name}.svg",
            "org.maplibre.mlnrs:assets":{
                "park":{"url":"https://example.org/tree.svg"},
                "inline":{"inline":"<svg/>"}
            }
        },
        {
            "id":"unknown",
            "org.maplibre.mlnrs:type":"unregistered",
            "org.maplibre.mlnrs:assets":{
                "other":{"url":"https://example.org/ignored.bin"}
            }
        }
    ]}`

	builtins := style_registry_builtins()
	style_registry_add_sprite_type(&builtins, "svg")
	registries := [?]^Style_Registry {
		style_registry_with_builtins(),
		support.arc_create(builtins, style_registry_destroy),
	}
	expected := [?][]string{{}, {"https://example.org/tree.svg"}}
	for registry, i in registries {
		parser := parser_make(registry)
		support.arc_release(registry)
		defer parser_destroy(&parser)
		testing.expect(t, parser_parse(&parser, json_) == nil)
		urls := parser_resource_urls(&parser)
		defer sorted_set_destroy(&urls)
		testing.expect(t, slice.equal(sorted_set_iter(&urls), expected[i]))
	}
}

@(test)
style__parse__tests__plugin_sprite_assets_are_validated_individually :: proc(t: ^testing.T) {
	testkit.begin(t)
	log := log_capture_make()
	defer log_capture_destroy(&log)
	context.logger = log.logger
	registry := style_registry_with_builtins()
	parser := parser_make(registry)
	support.arc_release(registry)
	defer parser_destroy(&parser)
	err := parser_parse(
		&parser,
		`{"version":8,"sprite":[
        {
            "id":"mixed",
            "org.maplibre.mlnrs:type":"svg",
            "org.maplibre.mlnrs:assets":{
                "good":{"url":"https://example.org/good.svg","scale":2},
                "empty_url":{"url":""},
                "bad_url":{"url":42},
                "not_object":"nope",
                "":{"url":"https://example.org/unnamed.svg"}
            }
        },
        {
            "id":"template_survives",
            "org.maplibre.mlnrs:type":"svg",
            "url":"https://example.org/{name}.svg",
            "org.maplibre.mlnrs:assets":{"broken":123}
        },
        {
            "id":"all_bad",
            "org.maplibre.mlnrs:type":"svg",
            "org.maplibre.mlnrs:assets":{"broken":{"url":""}}
        },
        {
            "id":"bad_template",
            "org.maplibre.mlnrs:type":"svg",
            "url":"https://example.org/no-placeholder.svg",
            "org.maplibre.mlnrs:assets":{"good":{"url":"https://example.org/good.svg"}}
        },
        {
            "id":"bad_assets_field",
            "org.maplibre.mlnrs:type":"svg",
            "url":"https://example.org/{name}.svg",
            "org.maplibre.mlnrs:assets":[]
        }
    ]}`,
	)
	testing.expect(t, err == nil)
	if !testing.expect_value(t, len(parser.sprites), 2) {
		return
	}
	testing.expect(t, parser.sprites[0].id == "mixed" && parser.sprites[1].id == "template_survives")

	mixed, _ := parser.sprites[0].source.(^Sprite_Collection)
	if !testing.expect(t, mixed != nil) {
		return
	}
	testing.expect(t, mixed.template == nil)
	testing.expect_value(t, len(mixed.assets), 1)
	good := mixed.assets["good"]
	testing.expect_value(t, good.url, "https://example.org/good.svg")
	testing.expect_value(t, good.options, `{"scale":2}`)

	survives, _ := parser.sprites[1].source.(^Sprite_Collection)
	if !testing.expect(t, survives != nil) {
		return
	}
	testing.expect_value(t, survives.template, "https://example.org/{name}.svg")
	testing.expect_value(t, len(survives.assets), 0)

	warned := false
	for message in log_capture_messages(&log, context.temp_allocator) {
		warned ||= strings.contains(message.msg, "Invalid sprite asset")
	}
	testing.expect(t, warned)
}

@(test)
style__parse__tests__plugin_sprite_collection_options_apply_to_templates_and_merge_into_assets :: proc(t: ^testing.T) {
	testkit.begin(t)
	registry := style_registry_experimental_builtins()
	parser := parser_make(registry)
	support.arc_release(registry)
	defer parser_destroy(&parser)
	err := parser_parse(
		&parser,
		`{"version":8,"sprite":[
        {
            "id":"flags",
            "org.maplibre.mlnrs:type":"svg",
            "url":"https://example.org/{name}.svg",
            "org.maplibre.mlnrs:options":{"size":36,"theme":"light"},
            "org.maplibre.mlnrs:assets":{
                "inherited":{"url":"https://example.org/a.svg"},
                "overridden":{"inline":"<svg/>","size":64},
                "cleared":{"inline":"<svg/>","size":null}
            }
        },
        {
            "id":"non_object_options",
            "org.maplibre.mlnrs:type":"svg",
            "url":"https://example.org/{name}.svg",
            "org.maplibre.mlnrs:options":[1,2]
        },
        {
            "id":"url_in_options",
            "org.maplibre.mlnrs:type":"svg",
            "url":"https://example.org/{name}.svg",
            "org.maplibre.mlnrs:options":{"url":"https://example.org/nope.svg"}
        },
        {
            "id":"font_with_options",
            "org.maplibre.mlnrs:type":"font",
            "org.maplibre.mlnrs:font":"Signs",
            "org.maplibre.mlnrs:options":{"size":24}
        }
    ]}`,
	)
	testing.expect(t, err == nil)
	if !testing.expect_value(t, len(parser.sprites), 1) {
		return
	}
	flags, _ := parser.sprites[0].source.(^Sprite_Collection)
	if !testing.expect(t, flags != nil) {
		return
	}
	testing.expect_value(t, flags.template, "https://example.org/{name}.svg")
	testing.expect_value(t, flags.template_options, `{"size":36,"theme":"light"}`)
	testing.expect_value(t, flags.assets["inherited"].options, `{"size":36,"theme":"light"}`)
	testing.expect_value(t, flags.assets["overridden"].options, `{"size":64,"theme":"light","inline":"<svg/>"}`)
	testing.expect_value(t, flags.assets["cleared"].options, `{"size":null,"theme":"light","inline":"<svg/>"}`)
}

// The font stacks of `stacks`. Returns memory from `context.allocator`; free
// it with `sorted_set_destroy`.
font_stacks :: proc(stacks: [][]string) -> Sorted_Set(Layer_Font_Stack) {
	items := make([dynamic]Layer_Font_Stack, context.temp_allocator)
	for stack in stacks {
		fonts := make(Layer_Font_Stack)
		for font in stack {
			append(&fonts, strings.clone(font))
		}
		append(&items, fonts)
	}
	return sorted_set_from_slice(items[:], destroy_font_stack, cmp_font_stack)
}

// Frees a font stack that `font_stacks` made.
destroy_font_stack :: proc(stack: ^Layer_Font_Stack) {
	for font in stack {
		delete(font, stack.allocator)
	}
	delete(stack^)
	stack^ = nil
}

// Orders by the fonts in order, then by the length.
cmp_font_stack :: proc(a, b: Layer_Font_Stack) -> slice.Ordering {
	for i in 0 ..< min(len(a), len(b)) {
		if order := slice.cmp(a[i], b[i]); order != .Equal {
			return order
		}
	}
	return slice.cmp(len(a), len(b))
}

// The font stacks are every stack a symbol layer with text can name.
@(test)
style__parse__tests__font_stacks_are_every_stack_a_label_can_use :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		registry := style_registry_with_builtins()
		parser := parser_make(registry)
		support.arc_release(registry)
		defer parser_destroy(&parser)
		_ = parser_parse(&parser, read_fixture("font_stacks.json"))
		expected := font_stacks({{"a"}, {"a", "b"}, {"a", "b", "c"}})
		defer sorted_set_destroy(&expected)
		actual := parser_font_stacks(&parser)
		defer sorted_set_destroy(&actual)
		testing.expect(t, sorted_set_equal(&expected, &actual))
	}

	arial_helvetica := font_stacks({{"Arial"}, {"Helvetica"}})
	defer sorted_set_destroy(&arial_helvetica)
	none := font_stacks({})
	defer sorted_set_destroy(&none)
	Case :: struct {
		layout:   string,
		expected: ^Sorted_Set(Layer_Font_Stack),
	}
	cases := [?]Case {
		{`{"text-font": ["a"]}`, &none},
		{
			`{"text-field": "a", "text-font": ["case", ["==", "a", ["string", ["get", "text-font"]]],
                ["literal", ["Arial"]], ["literal", ["Helvetica"]]]}`,
			&arial_helvetica,
		},
		{
			`{"text-field": "a", "text-font": ["match", ["get", "text-font"], "a",
                ["literal", ["Arial"]], ["literal", ["Helvetica"]]]}`,
			&arial_helvetica,
		},
		{
			`{"text-field": "a", "text-font": ["array", "string", ["step", ["get", "text-font"],
                ["literal", ["Arial"]], 0, ["literal", ["Helvetica"]]]]}`,
			&arial_helvetica,
		},
		// A stack read from the feature names no fonts to load.
		{`{"text-field": "a", "text-font": ["array", "string", ["get", "text-font"]]}`, &none},
	}
	for c in cases {
		registry := style_registry_with_builtins()
		parser := parser_make(registry)
		support.arc_release(registry)
		defer parser_destroy(&parser)
		_ = parser_parse(
			&parser,
			fmt.tprintf(
				`{{"version": 8, "layers": [{{"id": "symbol", "type": "symbol", "source": "vector", "layout": %s}}]}}`,
				c.layout,
			),
		)
		actual := parser_font_stacks(&parser)
		defer sorted_set_destroy(&actual)
		testing.expectf(t, sorted_set_equal(c.expected, &actual), "%s", c.layout)
	}
}

// A `unicode-range` with a multibyte character where a range's `U+` goes is
// invalid, not a panic, and the face keeps its valid ranges.
@(test)
style__parse__tests__a_unicode_range_with_a_multibyte_character_is_invalid :: proc(t: ^testing.T) {
	testkit.begin(t)
	registry := style_registry_with_builtins()
	parser := parser_make(registry)
	support.arc_release(registry)
	defer parser_destroy(&parser)
	err := parser_parse(
		&parser,
		`{
        "version": 8,
        "font-faces": {
            "Face": [{ "url": "face.ttf", "unicode-range": ["Ué0-FF", "U+0-FF"] }]
        }
    }`,
	)
	if !testing.expect(t, err == nil) {
		return
	}
	if !testing.expect(t, parser.font_faces != nil) {
		return
	}
	faces := parser.font_faces.font_faces
	testing.expect_value(t, len(faces), 1)
	testing.expect(t, slice.equal(faces[0].ranges[:], []Font_Face_Range{{0, 0xFF}}))
}

@(test)
style__parse__tests__fallback_font_faces_need_a_url_and_valid_ranges :: proc(t: ^testing.T) {
	testkit.begin(t)
	faces, err := parse_fallback_font_faces(
		`[{"url": "a.ttf", "unicode-range": ["U+1000-109F", "U+A9E0-A9FF"]}, {"url": "b.ttf"}]`,
	)
	defer {
		support.destroy_list(&faces, font_face_destroy)
	}
	if !testing.expect(t, err == nil) {
		return
	}
	testing.expect_value(t, len(faces), 2)
	testing.expect_value(t, faces[0].name, "")
	testing.expect_value(t, faces[0].url, "a.ttf")
	testing.expect(t, slice.equal(faces[0].ranges[:], []Font_Face_Range{{0x1000, 0x109F}, {0xA9E0, 0xA9FF}}))
	testing.expect(t, slice.equal(faces[1].ranges[:], []Font_Face_Range{{0, 0x0010_FFFF}}))

	for json in ([]string{"{}", "[1]", `[{"unicode-range": ["U+0-FF"]}]`, `[{"url": "a.ttf", "unicode-range": ["U+XYZ-FF"]}]`}) {
		bad, bad_err := parse_fallback_font_faces(json)
		testing.expectf(t, bad_err != nil, "%s", json)
		support.destroy_list(&bad, font_face_destroy)
	}
}

@(test)
style__parse__tests__font_options_require_the_experimental_registry_and_prefix :: proc(t: ^testing.T) {
	testkit.begin(t)
	JSON :: `{
		"version": 8,
		"font-faces": {
			"Light": [{"url": "a.ttf", "org.maplibre.mlnrs:base-palette": "light"}],
			"Dark": [{"url": "a.ttf", "org.maplibre.mlnrs:base-palette": "dark",
				"org.maplibre.mlnrs:font-feature-settings": {
					"zero": 1, "cv01": 2, "liga": 0, "bad": 1, "a\tbz": 1, "frac": -1, "tnum": 0.5, "smcp": 4294967296
				},
				"org.maplibre.mlnrs:font-variation-settings": {
					"wght": 550, "slnt": -7.5, "FILL": 1, "longer": 1, "a\tbz": 1, "GRAD": "2", "opsz": 1e50
				},
				"org.maplibre.mlnrs:override-colors": {"2": "#00ff00", "65535": "#ffaa00", "01": "red", "+3": "blue", "0": "rgba(255, 0, 0, 0.5)"}}],
			"Index": [{"url": "a.ttf", "org.maplibre.mlnrs:base-palette": 3}],
			"Plain": [{"url": "a.ttf", "font-variation-settings": {"wght": 700}, "font-feature-settings": {"zero": 1},
				"base-palette": 1, "override-colors": {"0": "red"}}],
			"Invalid": {"url": "a.ttf"}
		}
	}`

	Expected :: struct {
		name:       string,
		palette:    Font_Palette,
		overrides:  []Palette_Override,
		features:   []Font_Feature,
		variations: []Font_Variation,
	}
	check :: proc(t: ^testing.T, registry: ^Style_Registry, expected: []Expected, loc := #caller_location) {
		parser := parser_make(registry)
		support.arc_release(registry)
		defer parser_destroy(&parser)
		if !testing.expect(t, parser_parse(&parser, JSON) == nil, loc = loc) {
			return
		}
		faces := parser.font_faces.font_faces[:]
		testing.expect_value(t, len(faces), len(expected), loc = loc)
		for want in expected {
			found := false
			for &face in faces {
				if face.name == want.name {
					found = true
					testing.expect_value(t, face.palette, want.palette, loc = loc)
					testing.expectf(
						t,
						slice.equal(face.palette_overrides[:], want.overrides),
						"%s: %v",
						face.name,
						face.palette_overrides,
						loc = loc,
					)
					testing.expectf(
						t,
						slice.equal(face.features[:], want.features),
						"%s: %v",
						face.name,
						face.features,
						loc = loc,
					)
					testing.expectf(
						t,
						slice.equal(face.variations[:], want.variations),
						"%s: %v",
						face.name,
						face.variations,
						loc = loc,
					)
				}
			}
			testing.expectf(t, found, "no face %s", want.name, loc = loc)
		}
	}
	check(t, style_registry_with_builtins(), {{name = "Light"}, {name = "Dark"}, {name = "Index"}, {name = "Plain"}})
	check(
		t,
		style_registry_experimental_builtins(),
		{
			{name = "Light", palette = {kind = .Light}},
			{
				name = "Dark",
				palette = {kind = .Dark},
				overrides = {{0, {255, 0, 0, 128}}, {2, {0, 255, 0, 255}}},
				features = {
					{tag = {'c', 'v', '0', '1'}, value = 2},
					{tag = {'l', 'i', 'g', 'a'}, value = 0},
					{tag = {'z', 'e', 'r', 'o'}, value = 1},
				},
				variations = {
					{tag = {'F', 'I', 'L', 'L'}, value = 1},
					{tag = {'s', 'l', 'n', 't'}, value = -7.5},
					{tag = {'w', 'g', 'h', 't'}, value = 550},
				},
			},
			{name = "Index", palette = {kind = .Index, index = 3}},
			{name = "Plain"},
		},
	)
}

// The error `parser_parse` gives for `depth` nested empty arrays, as text.
// Temp memory.
parse_nested :: proc(t: ^testing.T, depth: int) -> string {
	json := strings.concatenate(
		{strings.repeat("[", depth, context.temp_allocator), strings.repeat("]", depth, context.temp_allocator)},
		context.temp_allocator,
	)
	registry := style_registry_with_builtins()
	parser := parser_make(registry)
	support.arc_release(registry)
	defer parser_destroy(&parser)
	err := parser_parse(&parser, json)
	if !testing.expectf(t, err != nil, "depth %d parsed", depth) {
		return ""
	}
	b := strings.builder_make(context.temp_allocator)
	error_format(&b, err)
	return strings.to_string(b)
}

// A document nested past 127 levels is refused, however deep, without
// overflowing the stack.
@(test)
style__parse__tests__nesting_past_the_depth_limit_is_refused :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, parse_nested(t, 127), "style must be an object")
	testing.expect_value(t, parse_nested(t, 128), "recursion limit exceeded at line 1 column 128")
	// Deep enough to overflow the stack if the parser recursed through it all.
	testing.expect(t, strings.has_prefix(parse_nested(t, 1_000_000), "recursion limit exceeded"))
}

// `wrap` with its `X` replaced by itself `depth` times, around `base`. Temp
// memory.
nest :: proc(wrap: string, base: string, depth: int) -> string {
	inner := base
	for _ in 0 ..< depth {
		inner, _ = strings.replace_all(wrap, "X", inner, context.temp_allocator)
	}
	return inner
}

// A style whose circle layer's filter and radius nest `depth` levels deep.
// Temp memory.
nested_style :: proc(depth: int) -> string {
	filter := nest(`["all", X, ["==", ["get", "a"], 1]]`, `["==", ["get", "a"], 1]`, depth)
	radius := nest(`["interpolate", ["linear"], ["get", "a"], 0, X, 1, 0]`, `["number", ["get", "a"]]`, depth)
	return fmt.tprintf(
		`{{"version": 8, "sources": {{"s": {{"type": "vector", "tiles": ["http://example.com/{{z}}/{{x}}/{{y}}"]}}}},
                "layers": [{{"id": "c", "type": "circle", "source": "s", "source-layer": "l",
                             "filter": %s, "paint": {{"circle-radius": %s}}}}]}}`,
		filter,
		radius,
	)
}

// Whether serde_json reads `nested_style(depth)`.
fits :: proc(depth: int) -> bool {
	_, err := serde_json.from_str(nested_style(depth), context.temp_allocator)
	return err == nil
}

// What the 1 MiB thread of `deepest_admitted_style_parses_on_a_1_mib_stack`
// reads and reports.
Deep_Parse :: struct {
	ctx:         runtime.Context,
	json:        string,
	parsed:      bool,
	layer_count: int,
}

// The JSON depth limit is what bounds how deeply expressions and filters
// nest, so the deepest style it admits parses on a 1 MiB stack, the browser
// build's default. "interpolate" uses the most stack per level.
@(test)
style__parse__tests__deepest_admitted_style_parses_on_a_1_mib_stack :: proc(t: ^testing.T) {
	testkit.begin(t)
	depth := -1
	for d in 0 ..< 200 {
		if !fits(d) {
			break
		}
		depth = d
	}
	if !testing.expect(t, depth >= 0) {
		return
	}
	testing.expectf(t, depth >= 120, "%d", depth)

	run :: proc "c" (arg: rawptr) -> rawptr {
		deep := (^Deep_Parse)(arg)
		context = deep.ctx
		registry := style_registry_with_builtins()
		parser := parser_make(registry)
		support.arc_release(registry)
		defer parser_destroy(&parser)
		deep.parsed = parser_parse(&parser, deep.json) == nil
		deep.layer_count = len(parser.layers)
		return nil
	}
	deep := Deep_Parse {
		ctx  = context,
		json = nested_style(depth),
	}
	thread, started := platform.thread_start(1024 * 1024, run, &deep)
	testing.expect_value(t, started, platform.NO_ERROR)
	testing.expect_value(t, platform.thread_join(thread), platform.NO_ERROR)
	testing.expect(t, deep.parsed)
	testing.expect_value(t, deep.layer_count, 1)
}

// A layout or paint property that a layer can't set is skipped with a
// warning; the layer keeps its other properties. That holds for a layer that
// refers to another with `ref` too.
@(test)
style__parse__tests__invalid_properties_are_skipped :: proc(t: ^testing.T) {
	testkit.begin(t)
	log := log_capture_make()
	defer log_capture_destroy(&log)
	context.logger = log.logger
	registry := style_registry_with_builtins()
	parser := parser_make(registry)
	support.arc_release(registry)
	defer parser_destroy(&parser)
	err := parser_parse(
		&parser,
		`{
        "version": 8,
        "sources": {"s": {"type": "geojson", "data": {"type": "FeatureCollection", "features": []}}},
        "layers": [
            {"id": "a", "type": "circle", "source": "s",
             "layout": {"visibility": "maybe", "circle-sort-key": 1},
             "paint": {"circle-color": "not a color", "circle-foo": 1, "circle-radius": 5}},
            {"id": "b", "ref": "a", "paint": {"circle-opacity": "opaque", "circle-radius": 7}}
        ]
    }`,
	)
	if !testing.expect(t, err == nil) {
		return
	}

	ids := make([dynamic]string, context.temp_allocator)
	for &layer in parser.layers {
		append(&ids, layer_id(&layer))
	}
	testing.expect(t, slice.equal(ids[:], []string{"a", "b"}))
	if len(parser.layers) != 2 {
		return
	}
	// `(property.kind(), property.value())` of the property `name` of the
	// layer at `index`: whether it is `kind` and, when `value` is given,
	// equals it.
	property_is :: proc(parser_: ^Parser, index: int, name: string, kind: Kind, value: Maybe(f64)) -> bool {
		property := layer_property(&parser_.layers[index], name)
		defer style_property_destroy(&property)
		if property.kind != kind {
			return false
		}
		if expected, ok := value.?; ok {
			expected_value := Feature_Value(expected)
			return feature_value_equal(&property.value, &expected_value)
		}
		return true
	}
	testing.expect(t, property_is(&parser, 0, "circle-radius", .Constant, 5.0))
	testing.expect(t, property_is(&parser, 0, "circle-sort-key", .Constant, 1.0))
	testing.expect(t, property_is(&parser, 0, "circle-color", .Undefined, nil))
	testing.expect(t, property_is(&parser, 0, "visibility", .Undefined, nil))
	testing.expect(t, property_is(&parser, 1, "circle-radius", .Constant, 7.0))
	testing.expect(t, property_is(&parser, 1, "circle-opacity", .Undefined, nil))

	messages := log_capture_messages(&log, context.temp_allocator)
	warnings := make([dynamic]string, context.temp_allocator)
	for message in messages {
		append(&warnings, message.msg)
	}
	slice.sort(warnings[:])
	testing.expect(
		t,
		slice.equal(
			warnings[:],
			[]string {
				"Layer property is invalid error=layer 'a' doesn't support property 'circle-foo'",
				"Layer property is invalid error=value must be a number",
				"Layer property is invalid error=value must be a valid color",
				"Layer property is invalid error=value must be a valid enumeration value",
			},
		),
	)
}

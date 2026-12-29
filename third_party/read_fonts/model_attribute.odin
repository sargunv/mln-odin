package mln_third_party_read_fonts

// The width, style and weight of a font.
//
// `font_default_attributes` returns the attributes of the default instance.
// `attributes_from_variations` and the named instance constructors return the
// attributes at other locations. They take the same user space values as
// `Instance_Builder`.

import font_types "mln:third_party/font_types"

// The width, style and weight of a font at one location. `ATTRIBUTES_DEFAULT`,
// not the zero value, is the default.
Attributes :: struct {
	// How wide the design is relative to its normal width.
	width:  Width,
	// Whether the design is upright, italic or oblique.
	style:  Style,
	// How heavy the design is.
	weight: Weight,
}

ATTRIBUTES_DEFAULT :: Attributes {
	width  = WIDTH_NORMAL,
	style  = Style_Normal{},
	weight = WEIGHT_NORMAL,
}

// Returns the attributes at the location given by `variations`, in user
// space.
//
// Each attribute starts from the font's default attributes. Values for
// the `wdth`, `ital`, `slnt` and `wght` axes override them. Variations
// are applied the same way as when building an instance. A variation
// for an axis the font does not have is ignored, the last value for an
// axis is used, and each value is clamped to the range of its axis.
attributes_from_variations :: proc(font: ^Font, variations: []Variation) -> Attributes {
	attributes := font_default_attributes(font)
	axes := font_axes(font)
	if axes_is_empty(axes) {
		return attributes
	}
	width, italic, slant, weight: Maybe(f32)
	for variation in variations {
		slot: ^Maybe(f32)
		switch variation.tag {
		case WDTH:
			slot = &width
		case ITAL:
			slot = &italic
		case SLNT:
			slot = &slant
		case WGHT:
			slot = &weight
		case:
			continue
		}
		// As in `axes_filter`, a value applies to every axis with the
		// tag, each clamped to its own range; the last such axis wins.
		it := axes_iter(axes)
		for axis in axes_iter_next(&it) {
			axis := axis
			if axis_tag(&axis) == variation.tag {
				slot^ = axis_clamp(&axis, variation.value)
			}
		}
	}
	if value, ok := width.?; ok {
		attributes.width = Width(value / 100.0)
	}
	attributes.style = style_at(attributes.style, italic, slant)
	if value, ok := weight.?; ok {
		attributes.weight = Weight(value)
	}
	return attributes
}

// Returns the attributes of the named instance at `index`.
//
// Returns the font's default attributes if there is no such instance.
attributes_from_named_instance :: proc(font: ^Font, index: u32) -> Attributes {
	return attributes_from_named_instance_with_overrides(font, index, {})
}

// Returns the attributes of the named instance at `index`, with
// `overrides` applied after the instance's own values.
//
// If there is no such instance, only the overrides apply.
attributes_from_named_instance_with_overrides :: proc(font: ^Font, index: u32, overrides: []Variation) -> Attributes {
	instances := font_named_instances(font)
	variations := make([dynamic]Variation, context.temp_allocator)
	if instance, ok := named_instances_get(&instances, index); ok {
		it := named_instance_variations(&instance)
		for variation in named_instance_variations_next(&it) {
			append(&variations, variation)
		}
	}
	append(&variations, ..overrides)
	return attributes_from_variations(font, variations[:])
}

// Returns the attributes of the default instance of `font`.
//
// An SFNT font defines them in its tables. A Type 1 or standalone CFF
// font has only a weight name and an italic angle, which are read the
// same way as FreeType reads them. These fonts define no width.
@(private)
attributes_from_font :: proc(font: ^Font) -> Attributes {
	kind := font_kind(font)
	switch &k in kind {
	case Kind_Sfnt:
		return attributes_from_sfnt(font_tables(font))
	case ^Type1_Font:
		return attributes_from_postscript(k.weight, f32(k.italic_angle))
	case Kind_Cff:
		if metadata, ok := cff_font_metadata(&k.font); ok {
			return attributes_from_postscript(metadata.weight, font_types.fixed_to_f32(metadata.italic_angle))
		}
		return ATTRIBUTES_DEFAULT
	}
	return {}
}

// Returns the attributes defined by a PostScript font's `Weight` name
// and `ItalicAngle`.
//
// A nonzero italic angle means italic, matching how FreeType sets its
// italic flag.
// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/type1/t1objs.c#L462>
@(private = "file")
attributes_from_postscript :: proc(weight: Maybe(string), italic_angle: f32) -> Attributes {
	attributes := ATTRIBUTES_DEFAULT
	if italic_angle != 0.0 {
		attributes.style = Style_Italic{}
	}
	if name, ok := weight.?; ok {
		attributes.weight = weight_from_name(name)
	}
	return attributes
}

// Reads the attributes of the default instance from the font's tables.
//
// These come from OS/2, with the `post` italic angle for an oblique style. If
// there is no OS/2 table, they come from `head`.
@(private = "file")
attributes_from_sfnt :: proc(tables: ^Tables) -> Attributes {
	if os2, os2_err := table_provider_os2(tables); os2_err == nil {
		post, post_err := table_provider_post(tables)
		return attributes_from_os2_post(&os2, &post if post_err == nil else nil)
	}
	if head, err := table_provider_head(tables); err == nil {
		return attributes_from_head(&head)
	}
	return ATTRIBUTES_DEFAULT
}

// `post` is nil when the font has no readable `post` table.
@(private = "file")
attributes_from_os2_post :: proc(os2: ^Os2, post: ^Post) -> Attributes {
	width := width_from_width_class(os2_us_width_class(os2))
	// Bits 0 and 9 of fsSelection mark italic and oblique.
	// <https://learn.microsoft.com/en-us/typography/opentype/spec/os2#fsselection>
	fs_selection := os2_fs_selection(os2)
	style: Style
	if .Italic in fs_selection {
		style = Style_Italic{}
	} else if .Oblique in fs_selection {
		angle: Maybe(f32)
		if post != nil {
			angle = font_types.fixed_to_f32(post_italic_angle(post))
		}
		style = Style_Oblique{angle}
	} else {
		style = Style_Normal{}
	}
	// usWeightClass is specified from 1 to 1000, but a variable font can
	// state a value outside it, so it is not clamped.
	// <https://learn.microsoft.com/en-us/typography/opentype/spec/os2#usweightclass>
	weight := Weight(os2_us_weight_class(os2))
	return {width = width, style = style, weight = weight}
}

@(private = "file")
attributes_from_head :: proc(head: ^Head) -> Attributes {
	mac_style := head_mac_style(head)
	style: Style
	if .Italic in mac_style {
		style = Style_Italic{}
	}
	weight := WEIGHT_BOLD if .Bold in mac_style else WEIGHT_NORMAL
	return {width = WIDTH_NORMAL, style = style, weight = weight}
}

@(private = "file")
WDTH :: font_types.Tag{'w', 'd', 't', 'h'}
@(private = "file")
ITAL :: font_types.Tag{'i', 't', 'a', 'l'}
@(private = "file")
SLNT :: font_types.Tag{'s', 'l', 'n', 't'}
@(private = "file")
WGHT :: font_types.Tag{'w', 'g', 'h', 't'}

// Returns the style at a location with the given `italic` and `slant`
// values, starting from the font's `default` style.
//
// An `ital` value of 0.5 or more is italic, and a smaller value is not
// italic. A nonzero `slnt` value is oblique by that angle unless the style
// is italic. A `slnt` value of zero is not oblique.
@(private)
style_at :: proc(default: Style, italic: Maybe(f32), slant: Maybe(f32)) -> Style {
	is_italic :: proc(style: Style) -> bool {
		_, ok := style.(Style_Italic)
		return ok
	}
	style := default
	if value, ok := italic.?; ok {
		if value >= 0.5 {
			style = Style_Italic{}
		} else if is_italic(style) {
			style = Style_Normal{}
		}
	}
	if is_italic(style) {
		return style
	}
	if value, ok := slant.?; ok {
		if value != 0.0 {
			style = Style_Oblique{value}
		} else if _, is_oblique := style.(Style_Oblique); is_oblique {
			style = Style_Normal{}
		}
	}
	return style
}

// How wide a design is relative to its normal width, typically from 0.5 to 2.0.
//
// In variable fonts, this can be controlled with the `wdth` axis, which
// expresses the width as a percentage.
//
// See <https://fonts.google.com/knowledge/glossary/width>
//
// The default is `WIDTH_NORMAL`, not the zero value.
Width :: distinct f32

// Width that is 50% of normal.
WIDTH_ULTRA_CONDENSED :: Width(0.5)

// Width that is 62.5% of normal.
WIDTH_EXTRA_CONDENSED :: Width(0.625)

// Width that is 75% of normal.
WIDTH_CONDENSED :: Width(0.75)

// Width that is 87.5% of normal.
WIDTH_SEMI_CONDENSED :: Width(0.875)

// Width that is 100% of normal.
WIDTH_NORMAL :: Width(1.0)

// Width that is 112.5% of normal.
WIDTH_SEMI_EXPANDED :: Width(1.125)

// Width that is 125% of normal.
WIDTH_EXPANDED :: Width(1.25)

// Width that is 150% of normal.
WIDTH_EXTRA_EXPANDED :: Width(1.5)

// Width that is 200% of normal.
WIDTH_ULTRA_EXPANDED :: Width(2.0)

// Creates a width from the
// [usWidthClass](https://learn.microsoft.com/en-us/typography/opentype/spec/os2#uswidthclass)
// field of the OS/2 table.
@(private = "file")
width_from_width_class :: proc(width_class: u16) -> Width {
	// The specified range is 1 to 9, and Skia clamps values outside it.
	// <https://skia.googlesource.com/skia/+/21b7538fe0757d8cda31598bc9e5a6d0b4b54629/include/core/SkFontStyle.h#52>
	switch width_class {
	case 0 ..= 1:
		return WIDTH_ULTRA_CONDENSED
	case 2:
		return WIDTH_EXTRA_CONDENSED
	case 3:
		return WIDTH_CONDENSED
	case 4:
		return WIDTH_SEMI_CONDENSED
	case 5:
		return WIDTH_NORMAL
	case 6:
		return WIDTH_SEMI_EXPANDED
	case 7:
		return WIDTH_EXPANDED
	case 8:
		return WIDTH_EXTRA_EXPANDED
	case:
		return WIDTH_ULTRA_EXPANDED
	}
}

// Returns the width as a percentage, which is the value used by the
// `wdth` axis.
width_percentage :: proc(self: Width) -> f32 {
	return f32(self) * 100.0
}

// Whether a design is upright, italic or oblique.
//
// In variable fonts, this can be controlled with the `ital` and `slnt` axes for
// italic and oblique styles.
//
// See <https://fonts.google.com/knowledge/glossary/style>
Style :: union #no_nil {
	// An upright or "roman" style.
	Style_Normal,
	// Generally a slanted style, originally based on semi-cursive forms.
	// This often has a different structure from the normal style.
	Style_Italic,
	// Oblique (or slanted) style with an optional angle in degrees,
	// counter-clockwise from the vertical.
	Style_Oblique,
}

Style_Normal :: struct {}
Style_Italic :: struct {}
Style_Oblique :: struct {
	angle: Maybe(f32),
}

// How heavy a design is, typically from 1.0 to 1000.0.
//
// In variable fonts, this can be controlled with the `wght` axis.
//
// See <https://fonts.google.com/knowledge/glossary/weight>
//
// The default is `WEIGHT_NORMAL`, not the zero value.
Weight :: distinct f32

// Weight value of 100.
WEIGHT_THIN :: Weight(100.0)

// Weight value of 200.
WEIGHT_EXTRA_LIGHT :: Weight(200.0)

// Weight value of 300.
WEIGHT_LIGHT :: Weight(300.0)

// Weight value of 350.
WEIGHT_SEMI_LIGHT :: Weight(350.0)

// Weight value of 400.
WEIGHT_NORMAL :: Weight(400.0)

// Weight value of 500.
WEIGHT_MEDIUM :: Weight(500.0)

// Weight value of 600.
WEIGHT_SEMI_BOLD :: Weight(600.0)

// Weight value of 700.
WEIGHT_BOLD :: Weight(700.0)

// Weight value of 800.
WEIGHT_EXTRA_BOLD :: Weight(800.0)

// Weight value of 900.
WEIGHT_BLACK :: Weight(900.0)

// Weight value of 950.
WEIGHT_EXTRA_BLACK :: Weight(950.0)

// The names `weight_from_name` knows.
@(private = "file")
Weight_Name :: struct {
	name:   string,
	weight: Weight,
}

@(private = "file", rodata)
weight_names := [?]Weight_Name {
	{"thin", WEIGHT_THIN},
	{"hairline", WEIGHT_THIN},
	{"extralight", WEIGHT_EXTRA_LIGHT},
	{"ultralight", WEIGHT_EXTRA_LIGHT},
	{"light", WEIGHT_LIGHT},
	{"semilight", WEIGHT_SEMI_LIGHT},
	{"demilight", WEIGHT_SEMI_LIGHT},
	{"book", WEIGHT_NORMAL},
	{"regular", WEIGHT_NORMAL},
	{"normal", WEIGHT_NORMAL},
	{"roman", WEIGHT_NORMAL},
	{"medium", WEIGHT_MEDIUM},
	{"semibold", WEIGHT_SEMI_BOLD},
	{"demibold", WEIGHT_SEMI_BOLD},
	{"demi", WEIGHT_SEMI_BOLD},
	{"bold", WEIGHT_BOLD},
	{"extrabold", WEIGHT_EXTRA_BOLD},
	{"ultrabold", WEIGHT_EXTRA_BOLD},
	{"black", WEIGHT_BLACK},
	{"heavy", WEIGHT_BLACK},
	{"extrablack", WEIGHT_EXTRA_BLACK},
	{"ultrablack", WEIGHT_EXTRA_BLACK},
}

// Returns the weight for a PostScript `Weight` name, such as "Bold" or
// "SemiBold".
//
// Names are matched without regard to case, spaces, hyphens or
// underscores. An unknown name returns the normal weight.
@(private)
weight_from_name :: proc(name: string) -> Weight {
	// Whether `name`, without spaces, hyphens and underscores and in lower
	// case, is `known`.
	matches :: proc(name, known: string) -> bool {
		matched := 0
		for i in 0 ..< len(name) {
			byte_ := name[i]
			if byte_ == ' ' || byte_ == '-' || byte_ == '_' {
				continue
			}
			if byte_ >= 'A' && byte_ <= 'Z' {
				byte_ += 'a' - 'A'
			}
			if matched >= len(known) || known[matched] != byte_ {
				return false
			}
			matched += 1
		}
		return matched == len(known)
	}
	for entry in weight_names {
		if matches(name, entry.name) {
			return entry.weight
		}
	}
	return WEIGHT_NORMAL
}

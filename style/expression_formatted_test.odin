#+test
#+private file
package mln_style

import "core:strings"
import "core:testing"
import "mln:support/testkit"

@(test)
expression__formatted__tests__formatted_text_is_empty_without_text_or_an_image :: proc(t: ^testing.T) {
	testkit.begin(t)
	text :: proc(text: string) -> Formatted_Section {
		return Formatted_Section{text = strings.clone(text), font_scale = nil, font_stack = nil, text_color = nil}
	}
	image :: proc(name: string) -> Formatted_Section {
		return Formatted_Section{image = expression_image_make(name)}
	}
	sections :: proc(items: ..Formatted_Section) -> [dynamic]Formatted_Section {
		s := make([dynamic]Formatted_Section, 0, len(items))
		append(&s, ..items)
		return s
	}
	// (sections, empty)
	cases := [?]struct {
		sections: [dynamic]Formatted_Section,
		empty:    bool,
	} {
		{sections(), true},
		{sections(text("")), true},
		{sections(text(""), text(""), text("")), true},
		{sections(text(""), Formatted_Section{image = Expression_Image{}}, text("")), true},
		{sections(text(""), text("Formatted"), text("")), false},
		{sections(text(""), image("Image")), false},
	}
	for &c in cases {
		cloned := make([dynamic]Formatted_Section, 0, len(c.sections))
		for &s in c.sections {
			append(&cloned, formatted_section_clone(&s))
		}
		formatted := Formatted {
			sections = cloned,
		}
		testing.expectf(t, formatted_is_empty(&formatted) == c.empty, "%v", c.sections)
		formatted_destroy(&formatted)
	}
	for &c in cases {
		whole := Formatted {
			sections = c.sections,
		}
		formatted_destroy(&whole)
	}
}

// Every field of every section counts.
@(test)
port__expression__formatted__sections_that_differ_in_a_field_are_unequal :: proc(t: ^testing.T) {
	testkit.begin(t)
	whole :: proc() -> Formatted_Section {
		names := make(Formatted_Font_Stack)
		append(&names, strings.clone("a"), strings.clone("b"))
		section := Formatted_Section {
			text       = strings.clone("text"),
			font_scale = 1.5,
			font_stack = names,
			text_color = Color{0.0, 0.0, 0.0, 1.0},
		}
		section.image = expression_image_make("image")
		section.vertical_align = .Center
		return section
	}
	one :: proc(section: Formatted_Section) -> Formatted {
		sections := make([dynamic]Formatted_Section)
		append(&sections, section)
		return Formatted{sections = sections}
	}
	want := one(whole())
	defer formatted_destroy(&want)
	for i in 0 ..< 11 {
		section := whole()
		switch i {
		case 0:
			delete(section.text)
			section.text = strings.clone("texts")
		case 1:
			image, _ := &section.image.?
			image.available = true
		case 2:
			image, _ := &section.image.?
			expression_image_destroy(image)
			section.image = nil
		case 3:
			section.font_scale = 1.25
		case 4:
			section.font_scale = nil
		case 5:
			names, _ := &section.font_stack.?
			delete(names[1])
			names[1] = strings.clone("c")
		case 6:
			names, _ := &section.font_stack.?
			delete(pop(names))
		case 7:
			section.text_color = Color{0.0, 0.5, 0.0, 1.0}
		case 8:
			section.vertical_align = .Top
		case 9:
			section.vertical_align = nil
		}
		got := one(section)
		defer formatted_destroy(&got)
		testing.expectf(t, formatted_equal(&got, &want) == (i == 10), "%d", i)
		copied := formatted_clone(&got)
		defer formatted_destroy(&copied)
		testing.expectf(t, formatted_equal(&copied, &got), "%d", i)
	}
	none := Formatted{}
	testing.expect(t, !formatted_equal(&none, &want) && !formatted_equal(&want, &none))
}

// A plain string converts to one section of its text, or to an image of its
// name; nothing else does.
@(test)
port__expression__formatted__only_a_string_converts_to_text_or_an_image :: proc(t: ^testing.T) {
	testkit.begin(t)
	text := Feature_Value("a label")
	c := convertible_from_t(&text)
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	formatted, formatted_ok := convert_formatted(&c, &error)
	defer formatted_destroy(&formatted)
	testing.expect(t, formatted_ok && len(formatted.sections) == 1)
	want := Formatted_Section {
		text       = "a label",
		font_scale = nil,
		font_stack = nil,
		text_color = nil,
	}
	testing.expect(t, formatted_section_equal(&formatted.sections[0], &want))
	image, image_ok := convert_image(&c, &error)
	defer expression_image_destroy(&image)
	testing.expect(t, image_ok && image.image_id == "a label" && !image.available)
	testing.expect_value(t, error.message, "")

	number := Feature_Value(f64(1))
	n := convertible_from_t(&number)
	_, formatted_ok = convert_formatted(&n, &error)
	testing.expect(t, !formatted_ok)
	testing.expect_value(t, error.message, "value must be a string")
	image_error: Convertible_Error
	defer convertible_error_destroy(&image_error)
	_, image_ok = convert_image(&n, &image_error)
	testing.expect(t, !image_ok)
	testing.expect_value(t, image_error.message, "value must be a string")
}

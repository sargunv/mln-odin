#+test
#+private file
package mln_style

import "core:strings"
import "core:testing"
import "mln:support/testkit"

face :: proc(name: string, ranges: ..Font_Face_Range) -> Font_Face {
	out := Font_Face {
		name   = strings.clone(name),
		url    = strings.clone("url"),
		ranges = make([dynamic]Font_Face_Range),
	}
	append(&out.ranges, ..ranges)
	return out
}

@(test)
port__font_face__a_list_covers_what_any_face_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	latin := face("Latin", {'a', 'z'}, {'A', 'Z'})
	copy_ := font_face_clone(&latin)
	testing.expect(t, font_face_equal(&latin, &copy_))
	font_face_destroy(&copy_)
	font_face_destroy(&copy_)
	testing.expect(t, !font_face_equal(&latin, &copy_))
	coverage := font_face_font_coverage(&latin)
	testing.expect(t, font_coverage_covers(&coverage, 'z') && !font_coverage_covers(&coverage, 'क'))

	faces: Font_Faces
	defer delete(faces)
	append(&faces, latin, face("Devanagari", {0x900, 0x97f}))
	defer for &f in faces {
		font_face_destroy(&f)
	}
	list := dynamic_font_coverage(&faces)
	testing.expect(t, font_coverage_covers(&list, 'A') && font_coverage_covers(&list, 'क'))
	testing.expect(t, !font_coverage_covers(&list, '1'))
}

@(test)
port__font_face__equal_faces_have_equal_names_urls_and_ranges :: proc(t: ^testing.T) {
	testkit.begin(t)
	latin := face("Latin", {'a', 'z'})
	defer font_face_destroy(&latin)
	other_name := face("Greek", {'a', 'z'})
	defer font_face_destroy(&other_name)
	other_ranges := face("Latin", {'a', 'y'})
	defer font_face_destroy(&other_ranges)
	other_url := latin
	other_url.url = "other"
	for other in ([]^Font_Face{&other_name, &other_ranges, &other_url}) {
		testing.expect(t, !font_face_equal(&latin, other))
	}
}

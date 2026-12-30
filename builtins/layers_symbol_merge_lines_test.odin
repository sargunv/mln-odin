#+test
#+private file
package mln_builtins

import "core:slice"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// A line feature of `geometry`, which it takes ownership of, labeled `text`.
// Free it with `symbol_feature_destroy`.
labeled :: proc(geometry: mln_style.Tile_Feature_Geometry_Collection, text: string) -> Symbol_Feature {
	feature := symbol_feature_make(.Line_String, geometry)
	options := mln_engine.section_options_make(1.0, make(mln_engine.Font_Stack), mln_engine.Glyph_Font_Font_PBF, nil)
	chars := slice.clone_to_dynamic(utf8.string_to_runes(text, context.temp_allocator))
	feature.formatted_text = mln_engine.tagged_string_make(chars, options)
	return feature
}

destroy_features :: proc(features: ^[dynamic]Symbol_Feature) {
	support.destroy_all(features[:], symbol_feature_destroy)
	delete(features^)
}

Line :: [][2]i16

Input :: struct {
	line: Line,
	text: string,
}

@(test)
layers__symbol__merge_lines__tests__lines_with_the_same_text_join_where_one_ends_and_another_starts__case_1_only_lines_of_the_same_text :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	lines_with_the_same_text_join_where_one_ends_and_another_starts(
		t,
		{
			{{{0, 0}, {1, 0}, {2, 0}}, "a"},
			{{{4, 0}, {5, 0}, {6, 0}}, "b"},
			{{{8, 0}, {9, 0}}, "a"},
			{{{2, 0}, {3, 0}, {4, 0}}, "a"},
			{{{6, 0}, {7, 0}, {8, 0}}, "a"},
			{{{5, 0}, {6, 0}}, "a"},
		},
		{
			{{0, 0}, {1, 0}, {2, 0}, {3, 0}, {4, 0}},
			{{4, 0}, {5, 0}, {6, 0}},
			{{5, 0}, {6, 0}, {7, 0}, {8, 0}, {9, 0}},
			{},
			{},
			{},
		},
	)
}

@(test)
layers__symbol__merge_lines__tests__lines_with_the_same_text_join_where_one_ends_and_another_starts__case_2_a_line_joining_two_others_at_both_its_ends :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	lines_with_the_same_text_join_where_one_ends_and_another_starts(
		t,
		{{{{0, 0}, {1, 0}, {2, 0}}, "a"}, {{{4, 0}, {5, 0}, {6, 0}}, "a"}, {{{2, 0}, {3, 0}, {4, 0}}, "a"}},
		{{{0, 0}, {1, 0}, {2, 0}, {3, 0}, {4, 0}, {5, 0}, {6, 0}}, {}, {}},
	)
}

@(test)
layers__symbol__merge_lines__tests__lines_with_the_same_text_join_where_one_ends_and_another_starts__case_3_lines_closing_a_circle :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	lines_with_the_same_text_join_where_one_ends_and_another_starts(
		t,
		{{{{0, 0}, {1, 0}, {2, 0}}, "a"}, {{{2, 0}, {3, 0}, {4, 0}}, "a"}, {{{4, 0}, {0, 0}}, "a"}},
		{{{0, 0}, {1, 0}, {2, 0}, {3, 0}, {4, 0}, {0, 0}}, {}, {}},
	)
}

@(test)
layers__symbol__merge_lines__tests__lines_with_the_same_text_join_where_one_ends_and_another_starts__case_4_an_empty_line :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	lines_with_the_same_text_join_where_one_ends_and_another_starts(t, {{{}, "a"}}, {{}})
}

lines_with_the_same_text_join_where_one_ends_and_another_starts :: proc(
	t: ^testing.T,
	input: []Input,
	expected: []Line,
) {
	features := make([dynamic]Symbol_Feature, 0, len(input))
	defer destroy_features(&features)
	for feature in input {
		append(&features, labeled(collection({feature.line}), feature.text))
	}
	holders := merge_lines(features[:])
	defer delete(holders, context.allocator)
	testing.expect_value(t, len(features), len(expected))
	for &feature, i in features {
		if i >= len(expected) {
			break
		}
		merged := &feature.geometry
		want := collection({expected[i]})
		defer mln_style.tile_feature_geometry_collection_destroy(&want)
		testing.expectf(
			t,
			mln_style.tile_feature_geometry_collection_equal(merged, &want),
			"feature %d: %v != %v",
			i,
			merged.rings,
			want.rings,
		)
	}
}

@(test)
layers__symbol__merge_lines__tests__lines_with_the_same_text_in_different_languages_stay_separate :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	features := make([dynamic]Symbol_Feature)
	defer destroy_features(&features)
	append(&features, labeled(collection({{{0, 0}, {1, 0}}}), "骨"))
	append(&features, labeled(collection({{{1, 0}, {2, 0}}}), "骨"))
	features[0].text_language = strings.clone("ja")
	features[1].text_language = strings.clone("zh-Hans")
	holders := merge_lines(features[:])
	defer delete(holders, context.allocator)
	testing.expectf(t, slice.equal(holders, []int{0, 1}), "%v", holders)
}

@(test)
layers__symbol__merge_lines__tests__a_feature_without_lines_is_left_alone :: proc(t: ^testing.T) {
	testkit.begin(t)
	features := make([dynamic]Symbol_Feature)
	defer destroy_features(&features)
	append(&features, labeled(mln_style.tile_feature_geometry_collection_make(), "a"))
	holders := merge_lines(features[:])
	defer delete(holders, context.allocator)
	empty: mln_style.Tile_Feature_Geometry_Collection
	testing.expect(t, mln_style.tile_feature_geometry_collection_equal(&features[0].geometry, &empty))
}

@(test)
layers__symbol__merge_lines__tests__a_line_joined_through_features_beyond_the_tile_stays_with_the_tiles_feature :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// The first is in the tile; the last joins it to the second, so
	// that the second would hold the joined line.
	features := make([dynamic]Symbol_Feature)
	defer destroy_features(&features)
	append(&features, labeled(collection({{{5000, 100}, {1000, 100}}}), "a"))
	joining := make([dynamic]Symbol_Feature)
	append(&joining, labeled(collection({{{6000, 100}, {5500, 100}}}), "a"))
	append(&joining, labeled(collection({{{5500, 100}, {5000, 100}}}), "a"))
	merge_joined_lines(&features, joining)
	if !testing.expect_value(t, len(features), 1) {
		return
	}
	rings := features[0].geometry.rings
	if !testing.expect(t, len(rings) > 0) {
		return
	}
	testing.expectf(
		t,
		slice.equal(rings[0][:], []mln_style.Geometry_Coordinate{{6000, 100}, {5500, 100}, {5000, 100}, {1000, 100}}),
		"%v",
		rings[0],
	)
}

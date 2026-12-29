#+test
#+private file
package mln_third_party_unicode_segmentation

import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

expect_clusters :: proc(t: ^testing.T, text: string, clusters: []string, loc := #caller_location) {
	it := graphemes(text)
	n := 0
	for cluster in graphemes_next(&it) {
		testing.expectf(
			t,
			n < len(clusters) && cluster == clusters[n],
			"the cluster %d of %q is %q",
			n,
			text,
			cluster,
			loc = loc,
		)
		n += 1
	}
	testing.expectf(t, n == len(clusters), "%q has %d clusters, not %d", text, n, len(clusters), loc = loc)
}

// Checks the texts of a file whose lines write each one's clusters in code points:
// `0061 0301 | 0062`.
expect_golden_clusters :: proc(t: ^testing.T, name: string, count: int) {
	data, ok := testkit.read_package_file(t, name)
	if !ok {
		return
	}
	defer delete(data)
	rows := 0
	rest := string(data)
	for line in strings.split_lines_iterator(&rest) {
		if line == "" || line[0] == '#' {
			continue
		}
		free_all(context.temp_allocator)
		rows += 1
		text := strings.builder_make(context.temp_allocator)
		ends := make([dynamic]int, context.temp_allocator)
		for word in strings.fields(line, context.temp_allocator) {
			if word == "|" {
				append(&ends, strings.builder_len(text))
				continue
			}
			code_point, ok_code_point := strconv.parse_uint(word, 16)
			testing.expectf(t, ok_code_point, "%s: the word %q", name, word)
			strings.write_rune(&text, rune(code_point))
		}
		append(&ends, strings.builder_len(text))
		clusters := make([]string, len(ends), context.temp_allocator)
		start := 0
		for end, i in ends {
			clusters[i] = strings.to_string(text)[start:end]
			start = end
		}
		expect_clusters(t, strings.to_string(text), clusters)
	}
	testing.expect_value(t, rows, count)
}

// The texts of Unicode's GraphemeBreakTest.txt, and those that the crate adds.
@(test)
port__tests__test_graphemes :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_golden_clusters(t, "testdata/grapheme_break_test.txt", 862)
	expect_clusters(t, "", {})
	expect_clusters(t, "a\u0310e\u0301o\u0308\u0332\r\n", {"a\u0310", "e\u0301", "o\u0308\u0332", "\r\n"})
	expect_clusters(t, "\n\r\n\r", {"\n", "\r\n", "\r"})
}

@(test)
port__grapheme__random_texts_have_the_recorded_clusters :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_golden_clusters(t, "testdata/random.txt", 3000)
}

// Two ASCII characters are split without a look at their categories. Wherever a
// neighbor isn't ASCII, that must not split a cluster.
@(test)
port__tests__test_graphemes_ascii_fast_path :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_clusters(t, "ab\r\ncd\r\n", {"a", "b", "\r\n", "c", "d", "\r\n"})
	expect_clusters(t, "\r\r\n\n\r", {"\r", "\r\n", "\n", "\r"})
	expect_clusters(t, "a\u0301bc", {"a\u0301", "b", "c"})
	expect_clusters(t, "ab\u200dcd", {"a", "b\u200d", "c", "d"})
	expect_clusters(t, "xy\u200d\U0001F600z", {"x", "y\u200d", "\U0001F600", "z"})
	expect_clusters(t, "ab\U0001F3FBc", {"a", "b\U0001F3FB", "c"})
	expect_clusters(t, "a\u094d\u0915b", {"a\u094d\u0915", "b"})
	expect_clusters(
		t,
		"ab\U0001F1FA\U0001F1F8\U0001F1FAcd",
		{"a", "b", "\U0001F1FA\U0001F1F8", "\U0001F1FA", "c", "d"},
	)
	expect_clusters(t, "\u0600ab\u0903c", {"\u0600a", "b\u0903", "c"})
	expect_clusters(t, "a\u0301b\r\n", {"a\u0301", "b", "\r\n"})
}

@(test)
port__grapheme__test_ascii_fast_path_matches_cursor :: proc(t: ^testing.T) {
	testkit.begin(t)
	for a in u8(0) ..< 0x80 {
		for b in u8(0) ..< 0x80 {
			bytes := [2]u8{a, b}
			text := string(bytes[:])
			if a == '\r' && b == '\n' {
				expect_clusters(t, text, {text})
			} else {
				expect_clusters(t, text, {text[:1], text[1:]})
			}
		}
	}
}

@(test)
port__tests__test_grapheme_cursor_incb_consonant_chunked :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A linker joins the consonant after it.
	expect_clusters(t, "\u094d\u0915", {"\u094d\u0915"})
	expect_clusters(t, "\u094d\u093c\u0915", {"\u094d\u093c\u0915"})
	expect_clusters(t, "\u1cf5\u0995", {"\u1cf5\u0995"})
	expect_clusters(t, "\u1cf6\u09aa", {"\u1cf6\u09aa"})
	expect_clusters(t, "\U00011a3a\U00011a0b", {"\U00011a3a\U00011a0b"})
	// Another mark doesn't.
	expect_clusters(t, "\u0903\u0915", {"\u0903", "\u0915"})
	expect_clusters(t, "\u094d\u200c\u0915", {"\u094d\u200c", "\u0915"})
}

@(test)
port__grapheme__test_grapheme_cursor_emoji :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_clusters(t, "\U0001F352\U0001F951", {"\U0001F352", "\U0001F951"})
	expect_clusters(t, "\U0001F352\u200d\U0001F951", {"\U0001F352\u200d\U0001F951"})
	expect_clusters(t, "\U0001F469\u200d\U0001F52C", {"\U0001F469\u200d\U0001F52C"})
	// Two ZWJ join nothing.
	expect_clusters(t, "\U0001F352\u200d\u200d\U0001F951", {"\U0001F352\u200d\u200d", "\U0001F951"})
}

@(test)
port__grapheme__test_incb_extend_excludes_linkers :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, !is_incb_linker(0x200c))
	for ch in ([]rune{0x94d, 0x1cf5, 0x1cf6, 0x11a3a}) {
		testing.expectf(t, is_incb_linker(ch), "U+%04X", u32(ch))
	}
}

// The lookup finds the range of every character.
@(test)
port__grapheme__every_character_has_the_category_of_its_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	next: rune
	for range in grapheme_category_ranges {
		for ch in next ..< range.first {
			testing.expectf(t, grapheme_category(ch) == .Any, "U+%04X", u32(ch))
		}
		for ch in range.first ..= range.last {
			testing.expectf(t, grapheme_category(ch) == range.category, "U+%04X", u32(ch))
		}
		next = range.last + 1
	}
	for ch in next ..= 0x10ffff {
		testing.expectf(t, grapheme_category(ch) == .Any, "U+%04X", u32(ch))
	}
}

// Bytes that aren't UTF-8 end the iteration no sooner than others do.
@(test)
port__grapheme__text_that_is_not_utf8_is_kept :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_clusters(t, "\xff\xfea\xcc", {"\xff", "\xfe", "a", "\xcc"})
}

#+test
#+private file
package mln_gfx

import "core:testing"
import "mln:support/testkit"

// Each case: the source, its defines, and the lines kept.
@(test)
webgpu__wgsl_preprocessor__tests__blocks_keep_their_lines_by_the_defines :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		source: string,
		keys:   []string,
		kept:   string,
	}
	cases := []Case {
		{"", {}, ""},
		{"a\nb", {}, "a\nb\n"},
		{"a\n#ifdef A\nb\n#endif\nc\n", {"A"}, "a\nb\nc\n"},
		{"a\n#ifdef A\nb\n#endif\nc\n", {}, "a\nc\n"},
		{"a\n#ifndef A\nb\n#endif\nc\n", {}, "a\nb\nc\n"},
		{"a\n#ifndef A\nb\n#endif\nc\n", {"A"}, "a\nc\n"},
		{"#ifdef A\na\n#else\nnot_a\n#endif\n", {"A"}, "a\n"},
		{"#ifdef A\na\n#else\nnot_a\n#endif\n", {}, "not_a\n"},
		// A second `#else` ends the block's kept lines.
		{"#ifdef A\na\n#else\nnot_a\n#else\nagain\n#endif\n", {}, "not_a\n"},
		{"#ifdef A\na\n#ifdef B\nb\n#else\nnot_b\n#endif\na2\n#endif\nc\n", {"A", "B"}, "a\nb\na2\nc\n"},
		{"#ifdef A\na\n#ifdef B\nb\n#else\nnot_b\n#endif\na2\n#endif\nc\n", {"A"}, "a\nnot_b\na2\nc\n"},
		// An inner `#else` stays dropped inside a dropped block.
		{"#ifdef A\na\n#ifdef B\nb\n#else\nnot_b\n#endif\na2\n#endif\nc\n", {"B"}, "c\n"},
		// White space around the `#`, the directive and its argument.
		{"  #  ifdef\tA  \na\n\t#endif\n", {"A"}, "a\n"},
		// Only the first word names the define.
		{"#ifdef A B\na\n#endif\n", {"A"}, "a\n"},
		// A directive is a whole word, and only at the start of a line.
		{"#ifdefA\n// #ifdef A\n#endif\n", {}, "#ifdefA\n// #ifdef A\n"},
		// An `#else` or `#endif` outside a block is dropped.
		{"a\n#endif\n#else\nb\n", {}, "a\nb\n"},
	}
	for c in cases {
		defines := make([]Define_Value, len(c.keys), context.temp_allocator)
		for key, i in c.keys {
			defines[i] = {
				name = key,
			}
		}
		kept := wgsl_preprocess(c.source, defines, context.temp_allocator)
		testing.expectf(t, kept == c.kept, "%q with %v: %q, not %q", c.source, c.keys, kept, c.kept)
	}
}

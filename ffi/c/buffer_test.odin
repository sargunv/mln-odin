#+test
#+private file
package mln_ffi_c

import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

view :: proc(text: string) -> mln_buffer_view {
	return mln_buffer_view{data = raw_data(text), size = uint(len(text))}
}

@(test)
buffer__tests__views_become_bytes_and_text :: proc(t: ^testing.T) {
	testkit.begin(t)
	got, err := buffer_text(view("places"), "json")
	testing.expect(t, err == nil)
	testing.expect_value(t, got, "places")
	got, err = buffer_text(mln_buffer_view{data = nil, size = 0}, "json")
	testing.expect(t, err == nil)
	testing.expect_value(t, got, "")
	_, null := bytes_(mln_buffer_view{data = nil, size = 3}, "data")
	if !testing.expect(t, null != nil) {
		return
	}
	testing.expect_value(t, null.message, "data is null with a nonzero size")
	_, invalid := buffer_text(view("\xff"), "json")
	if !testing.expect(t, invalid != nil) {
		return
	}
	testing.expect(t, strings.has_prefix(invalid.message, "json is not valid UTF-8"), invalid.message)
	_, nul := buffer_text(view("before\x00after"), "url")
	if !testing.expect(t, nul != nil) {
		return
	}
	testing.expect_value(t, nul.message, "url must not contain embedded NUL")
	raw, raw_err := bytes_(view("a\x00b"), "data")
	testing.expect(t, raw_err == nil)
	testing.expect_value(t, string(raw), "a\x00b")
}

@(test)
buffer__tests__lent_text_is_terminated :: proc(t: ^testing.T) {
	testkit.begin(t)
	for text in ([?]string{"", "message"}) {
		lent := lent_text_make(text)
		defer lent_text_destroy(&lent)
		lent_view := lent_text_view(&lent)
		if !testing.expect(t, lent_view.data != nil) {
			return
		}
		testing.expect_value(t, lent_view.size, uint(len(text)))
		// The view's bytes and the terminator after them are live.
		terminated := slice.from_ptr((^u8)(lent_view.data), int(lent_view.size) + 1)
		testing.expect_value(t, string(terminated[:len(text)]), text)
		testing.expect_value(t, terminated[len(text)], 0)
	}
	default_: Lent_Text
	empty := lent_text_view(&default_)
	testing.expect(t, empty.data != nil)
	testing.expect_value(t, empty.size, 0)
}

@(test)
buffer__tests__text_out_reports_its_full_length :: proc(t: ^testing.T) {
	testkit.begin(t)
	out: [8]u8
	for &b in out {
		b = 'x'
	}
	length: uint
	testing.expect(t, write_text("toolong!", &out[0], len(out), &length, "out", "out_length") == nil)
	testing.expect_value(t, length, 8)
	testing.expect_value(t, out[0], 'x')

	testing.expect(t, write_text("fits", &out[0], len(out), &length, "out", "out_length") == nil)
	testing.expect_value(t, length, 4)
	testing.expect_value(t, string(out[:5]), "fits\x00")

	testing.expect(t, write_text("measure", nil, 0, &length, "out", "out_length") == nil)
	testing.expect_value(t, length, 7)
	testing.expect(t, write_text("x", nil, 4, &length, "out", "out_length") != nil)
	testing.expect(t, write_text("x", &out[0], 4, nil, "out", "out_length") != nil)
}

@(test)
buffer__tests__strided_reports_the_item_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	items := [?]u64{1, 2, 3}
	strided := strided_make(items[:])
	testing.expect_value(t, strided.count, 3)
	testing.expect_value(t, strided.stride, 8)
	empty := strided_make([]u64{})
	testing.expect(t, empty.items == nil)
	testing.expect_value(t, empty.count, 0)
	testing.expect_value(t, empty.stride, 0)
}

// A text's view stays valid when the text moves, and a clone has a view of its
// own.
@(test)
port__buffer__lent_text_keeps_its_view :: proc(t: ^testing.T) {
	testkit.begin(t)
	lent := lent_text_make("moved")
	lent_view := lent_text_view(&lent)
	moved := lent
	lent = {}
	defer lent_text_destroy(&moved)
	testing.expect(t, lent_text_view(&moved) == lent_view)
	clone := lent_text_clone(&moved)
	defer lent_text_destroy(&clone)
	testing.expect(t, lent_text_equal(&clone, &moved))
	testing.expect(t, lent_text_view(&clone).data != lent_view.data)
	testing.expect(t, !lent_text_equal(&clone, &lent))
	lent_text_destroy(&lent)
	testing.expect_value(t, empty_text_view.size, 0)
}

#+test
#+private file
package mln_wire

import "core:testing"
import "mln:support"
import "mln:support/testkit"

// The kind of a shared string.
Text :: struct {}

text_write :: proc(value: ^support.Shared_String, w: ^Writer) {
	write_str(w, support.shared_string_text(value))
}

text_read :: proc(r: ^Reader) -> (value: ^support.Shared_String, ok: bool) {
	text := read_str(r) or_return
	return support.shared_string_create(text), true
}

@(rodata)
text_type := Kind_Type(Text, support.Shared_String) {
	write = text_write,
	read  = text_read,
}

Text_Table :: Table(Text, support.Shared_String)

encode :: proc(table: ^Text_Table, value: ^support.Shared_String) -> []u8 {
	parts := [?]any{table^}
	w := writer_make()
	w.context_ = parts[:]
	write(&text_type, value, &w)
	bytes_, err := writer_finish(w)
	if err != nil {
		panic("the test's value couldn't be written")
	}
	erased_table_commit(&table.erased_table)
	return bytes_[:]
}

// A strong reference to the value read, or nil.
decode :: proc(table: ^Text_Table, bytes_: []u8) -> ^support.Shared_String {
	parts := [?]any{table^}
	r := Reader {
		bytes    = bytes_,
		context_ = parts[:],
	}
	value, _ := read(&text_type, &r)
	return value
}

// A value crosses in full once, then by key, both ways; the side it
// comes from reads its own value back.
@(test)
shared__tests__values_cross_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	origin := table_make(Text, support.Shared_String, .Origin)
	defer table_destroy(&origin)
	copies := table_make(Text, support.Shared_String, .Copies)
	defer table_destroy(&copies)
	value := support.shared_string_create("a value long enough to tell apart from a key")
	defer support.arc_release(value)

	first := encode(&origin, value)
	defer delete(first, context.allocator)
	second := encode(&origin, value)
	defer delete(second, context.allocator)
	testing.expect(t, len(first) > len(support.shared_string_text(value)) && len(second) < 4)
	copy_ := decode(&copies, first)
	defer support.arc_release(copy_)
	testing.expect(t, copy_ != nil)
	testing.expect_value(t, support.shared_string_text(copy_), support.shared_string_text(value))
	again := decode(&copies, second)
	testing.expect(t, again != nil && again == copy_)
	support.arc_release(again)

	back := encode(&copies, copy_)
	defer delete(back, context.allocator)
	testing.expect_value(t, string(back), string(second))
	own_again := decode(&origin, back)
	testing.expect(t, own_again != nil && own_again == value)
	support.arc_release(own_again)

	// A value of the copies' side's own crosses in full.
	own := support.shared_string_create("own")
	defer support.arc_release(own)
	own_bytes := encode(&copies, own)
	own_read := decode(&origin, own_bytes)
	delete(own_bytes, context.allocator)
	testing.expect(t, own_read != nil)
	testing.expect_value(t, support.shared_string_text(own_read), "own")
	support.arc_release(own_read)

	// Without the table in the context, a value crosses in full.
	w := writer_make()
	write(&text_type, value, &w)
	full, err := writer_finish(w)
	defer delete(full)
	testing.expect(t, err == nil)
	r := Reader {
		bytes = full[:],
	}
	full_read, _ := read(&text_type, &r)
	testing.expect(t, full_read != nil)
	testing.expect_value(t, support.shared_string_text(full_read), support.shared_string_text(value))
	support.arc_release(full_read)
}

// The copies forget what died at the origin, and a message that wasn't
// sent defines nothing.
@(test)
shared__tests__the_copies_forget_dead_values_and_an_unsent_message_defines_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	origin := table_make(Text, support.Shared_String, .Origin)
	defer table_destroy(&origin)
	copies := table_make(Text, support.Shared_String, .Copies)
	defer table_destroy(&copies)
	value := support.shared_string_create("value")
	reference: []u8
	{
		definition := encode(&origin, value)
		copy_ := decode(&copies, definition)
		testing.expect(t, copy_ != nil)
		support.arc_release(copy_)
		delete(definition, context.allocator)
		reference = encode(&origin, value)
	}
	defer delete(reference, context.allocator)
	support.arc_release(value)
	dead := erased_table_forget_dead(&origin.erased_table)
	defer delete(dead, context.allocator)
	testing.expect_value(t, len(dead), 1)
	if len(dead) == 1 {
		testing.expect_value(t, dead[0], 0)
	}
	erased_table_forget(&copies.erased_table, dead)
	gone := decode(&copies, reference)
	testing.expect(t, gone == nil)
	support.arc_release(gone)

	unsent := support.shared_string_create("unsent")
	defer support.arc_release(unsent)
	origin_parts := [?]any{origin}
	unsent_writer := writer_make()
	unsent_writer.context_ = origin_parts[:]
	write(&text_type, unsent, &unsent_writer)
	writer_destroy(&unsent_writer)
	erased_table_rollback(&origin.erased_table)
	sent := encode(&origin, unsent)
	defer delete(sent, context.allocator)
	crossed := decode(&copies, sent)
	testing.expect(t, crossed != nil)
	testing.expect_value(t, support.shared_string_text(crossed), "unsent")
	support.arc_release(crossed)
}

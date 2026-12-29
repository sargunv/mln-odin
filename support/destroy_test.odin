#+test
#+private file
package mln_support

import "base:runtime"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

Item :: struct {
	name: string, // Owned.
	log:  ^strings.Builder, // Borrowed: valid until the test ends.
}

item_destroy :: proc(self: ^Item) {
	strings.write_string(self.log, self.name)
	delete(self.name)
	self^ = {}
}

string_destroy :: proc(self: ^string, allocator := context.allocator) {
	delete(self^, allocator)
	self^ = ""
}

@(test)
port__destroy__a_list_destroys_its_items_in_order_and_is_zero :: proc(t: ^testing.T) {
	testkit.begin(t)
	log := strings.builder_make(context.temp_allocator)
	items := make([dynamic]Item)
	append(&items, Item{strings.clone("a"), &log}, Item{strings.clone("b"), &log})
	destroy_all(items[:], item_destroy)
	testing.expect_value(t, strings.to_string(log), "ab")
	testing.expect(t, len(items) == 2 && items[0] == {} && items[1] == {})
	clear(&items)
	append(&items, Item{strings.clone("c"), &log})
	destroy_list(&items, item_destroy)
	testing.expect_value(t, strings.to_string(log), "abc")
	testing.expect(t, raw_data(items) == nil && len(items) == 0)
	destroy_list(&items, item_destroy) // the zero list
}

@(test)
port__destroy__items_go_back_to_the_allocator_that_is_named :: proc(t: ^testing.T) {
	testkit.begin(t)
	own := context.allocator
	names := make([dynamic]string)
	append(&names, strings.clone("a"), strings.clone("b"))
	context.allocator = runtime.panic_allocator()
	destroy_all(names[:], string_destroy, own)
	testing.expect(t, names[0] == "" && names[1] == "")
	names[0] = strings.clone("c", own)
	destroy_list(&names, string_destroy, own)
	testing.expect(t, raw_data(names) == nil)
	name := strings.clone("d", own)
	destroy_with(&name, proc(name: ^string) {delete(name^)}, own)
}

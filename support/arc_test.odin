#+test
#+private file
package mln_support

import "base:runtime"
import "core:sync"
import "core:testing"
import "core:thread"
import "mln:support/testkit"

Node :: struct {
	using arc: Arc,
	value:     int,
	label:     string, // Owned.
	drops:     ^int, // Borrowed: valid until the test ends; counted by node_destroy
}

node_destroy :: proc(n: ^Node) {
	delete(n.label, n.allocator)
	if n.drops != nil {
		sync.atomic_add(n.drops, 1)
	}
}

node_clone :: proc(src: ^Node) -> ^Node {
	return arc_create(
		Node{value = src.value, label = clone_string(src.label), drops = src.drops},
		node_destroy,
		src.allocator,
	)
}

clone_string :: proc(s: string) -> string {
	b := make([]u8, len(s))
	copy(b, s)
	return string(b)
}

new_node :: proc(value: int, drops: ^int = nil) -> ^Node {
	return arc_create(Node{value = value, label = clone_string("n"), drops = drops}, node_destroy)
}

@(test)
port__arc__last_release_drops_once_and_weak_keeps_only_the_block :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops := 0
	a := new_node(1, &drops)
	b := arc_clone(a)
	testing.expect(t, a == b)
	testing.expect_value(t, arc_strong_count(a), 2)
	w := arc_downgrade(a)
	arc_release(a)
	testing.expect_value(t, drops, 0)
	arc_release(b)
	testing.expect_value(t, drops, 1)
	testing.expect(t, weak_upgrade(w) == nil)
	weak_release(&w) // frees the block
	weak_release(&w) // empty now
	arc_release(nil)
	testing.expect_value(t, drops, 1)
}

@(test)
port__arc__make_mut_copies_only_when_shared :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := new_node(1)
	same := arc_make_unique(&a, node_clone)
	testing.expect(t, same == a) // unique: edited in place, identity kept
	b := arc_clone(a)
	edited := arc_make_unique(&a, node_clone)
	edited.value = 2
	testing.expect(t, a != b)
	testing.expect_value(t, b.value, 1)
	testing.expect_value(t, a.value, 2)
	testing.expect_value(t, arc_strong_count(b), 1)
	arc_release(a)
	arc_release(b)
}

@(test)
port__arc__make_mut_disassociates_weak_references :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops := 0
	a := new_node(1, &drops)
	w := arc_downgrade(a)
	defer weak_release(&w)
	old := a
	fresh := arc_make_unique(&a, node_clone) // one strong reference, but a Weak: copied
	testing.expect(t, fresh != old)
	testing.expect_value(t, drops, 1) // the old value went with its last strong reference
	testing.expect(t, weak_upgrade(w) == nil)
	arc_release(a)
	testing.expect_value(t, drops, 2)
}

@(test)
port__arc__is_unique_counts_strong_and_weak_references :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := new_node(1)
	testing.expect(t, arc_is_unique(a))
	b := arc_clone(a)
	testing.expect(t, !arc_is_unique(a))
	arc_release(b)
	testing.expect(t, arc_is_unique(a))
	w := arc_downgrade(a)
	testing.expect(t, !arc_is_unique(a))
	w2 := weak_clone(w)
	weak_release(&w)
	testing.expect(t, !arc_is_unique(a))
	weak_release(&w2)
	testing.expect(t, arc_is_unique(a))
	arc_release(a)
}

@(test)
port__arc__try_unwrap_takes_the_value_only_when_unique :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops := 0
	a := new_node(7, &drops)
	b := arc_clone(a)
	_, ok := arc_try_take(a)
	testing.expect(t, !ok)
	testing.expect_value(t, arc_strong_count(b), 2) // a failed unwrap leaves the reference
	arc_release(b)
	w := arc_downgrade(a)
	value: Node
	value, ok = arc_try_take(a)
	testing.expect(t, ok)
	testing.expect_value(t, value.value, 7)
	testing.expect_value(t, value.label, "n")
	testing.expect_value(t, drops, 0) // taken, not dropped
	testing.expect(t, weak_upgrade(w) == nil)
	weak_release(&w)
	delete(value.label)
}

@(test)
port__arc__empty_weak_never_upgrades :: proc(t: ^testing.T) {
	testkit.begin(t)
	w: Weak(Node)
	testing.expect(t, weak_upgrade(w) == nil)
	c := weak_clone(w)
	testing.expect(t, c == w)
	weak_release(&c)
	a := new_node(1)
	w1 := arc_downgrade(a)
	w2 := weak_clone(w1)
	testing.expect(t, w1 == w2) // Weak::ptr_eq
	up := weak_upgrade(w2)
	testing.expect(t, up == a)
	testing.expect_value(t, arc_strong_count(a), 2)
	arc_release(up)
	weak_release(&w1)
	weak_release(&w2)
	arc_release(a)
}

// An interface struct: the reference count is in what implements it, which
// `owner` points at.
Source :: struct {
	owner:  ^Arc,
	vtable: rawptr,
}

Database_Source :: struct {
	using arc: Arc,
	source:    Source,
	hits:      int,
}

@(test)
port__arc__weak_and_clone_work_through_a_trait_interface :: proc(t: ^testing.T) {
	testkit.begin(t)
	impl := arc_create(Database_Source{hits = 3})
	impl.source.owner = impl
	s := &impl.source
	s2 := arc_clone(s)
	testing.expect(t, s2 == s)
	testing.expect_value(t, arc_strong_count(impl), 2)
	w := arc_downgrade(s)
	arc_release(s2.owner)
	up := weak_upgrade(w)
	testing.expect(t, up == s)
	testing.expect_value(t, container_of(up, Database_Source, "source").hits, 3)
	arc_release(up.owner)
	arc_release(impl)
	testing.expect(t, weak_upgrade(w) == nil)
	weak_release(&w)
}

Shared :: struct {
	node: ^Node,
	weak: Weak(Node),
}

@(test)
port__arc__counts_stay_exact_across_threads :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops := 0
	shared := Shared {
		node = new_node(1, &drops),
	}
	shared.weak = arc_downgrade(shared.node)
	threads: [4]^thread.Thread
	for &th in threads {
		th = thread.create_and_start_with_poly_data(&shared, proc(s: ^Shared) {
			for _ in 0 ..< 2000 {
				p := arc_clone(s.node)
				w := arc_downgrade(p)
				_ = arc_is_unique(p)
				if up := weak_upgrade(s.weak); up != nil {
					arc_release(up)
				}
				weak_release(&w)
				arc_release(p)
			}
		})
	}
	for th in threads {
		thread.join(th)
		thread.destroy(th)
	}
	testing.expect_value(t, arc_strong_count(shared.node), 1)
	testing.expect(t, arc_is_unique(shared.node) == false) // shared.weak is still out
	weak_release(&shared.weak)
	testing.expect(t, arc_is_unique(shared.node))
	arc_release(shared.node)
	testing.expect_value(t, drops, 1)
}

Slots :: struct {
	using arc: Arc,
	values:    [4]int, // each written by one holder
	sum:       ^int, // Borrowed: valid until the test ends; written by slots_destroy
}

slots_destroy :: proc(s: ^Slots) {
	for value in s.values {
		s.sum^ += value
	}
}

// Whichever thread releases the last reference drops the value and frees the
// block after all that the others wrote to it before they released theirs.
@(test)
port__arc__the_last_release_sees_what_the_other_holders_wrote :: proc(t: ^testing.T) {
	testkit.begin(t)
	Holder :: struct {
		slots: ^Slots, // Strong.
		index: int,
	}
	sum := 0
	slots := arc_create(Slots{sum = &sum}, slots_destroy)
	holders: [4]Holder
	threads: [4]^thread.Thread
	for &holder, i in holders {
		holder = {arc_clone(slots), i}
	}
	arc_release(slots)
	for &th, i in threads {
		th = thread.create_and_start_with_poly_data(&holders[i], proc(holder: ^Holder) {
			holder.slots.values[holder.index] = 1 << uint(holder.index)
			arc_release(holder.slots)
		})
	}
	for th in threads {
		thread.join(th)
		thread.destroy(th)
	}
	testing.expect_value(t, sum, 0b1111)
}

// `arc_create` picks its member by the destroy proc: one that takes an allocator gets the block's, and a value that owns
// nothing has none.
@(test)
port__arc__a_destroy_that_takes_an_allocator_gets_the_blocks :: proc(t: ^testing.T) {
	testkit.begin(t)
	Text :: struct {
		using arc: Arc,
		text:      string, // Owned.
		freed:     ^runtime.Allocator, // Borrowed: valid until the test ends.
	}
	text_destroy :: proc(self: ^Text, allocator := context.allocator) {
		delete(self.text, allocator)
		self.freed^ = allocator
	}
	own := context.allocator
	freed: runtime.Allocator
	shared := arc_create(Text{text = clone_string("owned"), freed = &freed}, text_destroy, own)
	{
		context.allocator = runtime.panic_allocator()
		arc_release(shared)
	}
	testing.expect(t, freed == own)
	plain := arc_create(Text{text = "borrowed"}, own)
	testing.expect(t, plain.text == "borrowed" && plain.allocator == own)
	arc_release(plain)
}

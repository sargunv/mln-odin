package mln_wire

// Reference-counted values that cross once, then by key.
//
// The map side and a worker instance exchange many messages that refer to
// the same values: every tile's layout job has its source's style, its
// layers and their expressions, and every layout the worker sends back has
// buckets whose binders hold those expressions again. A kind (`Kind_Type`)
// names such a value type, and the fields that hold one opt in with a
// `wire:"with=.."` proc pair of the kind's package that calls `write` and
// `read`. Each side keeps a `Table` of each kind it shares, and while a message
// is written or read with a kind's table in its context, a value is written as
// follows:
//
// - On the side the value comes from (`Role.Origin`), the first time as
//   a definition under a new key, then as the key. That side keeps the key
//   while the value lives (a weak reference), so the other side can refer
//   to the value by it too, and lists the keys of the values that died
//   (`erased_table_forget_dead`) for the other side to drop.
// - On the side that gets it (`Role.Copies`), the definition makes the
//   value and keeps it under its key until it is forgotten. Sending that
//   value back writes its key, and the origin reads its own value again.
//   A value of this side's own is written in full.
//
// Without its kind's table in the context, a value is written in full.
//
// For the packages that define kinds (style, engine):
//
// - A kind is one `@(rodata)` table `Kind_Type(K, V)`. `K` is an empty struct
//   that tells two kinds of one value type apart. `V` is the value: a struct
//   that embeds `using arc: support.Arc`, or an interface struct whose `owner`
//   is its implementation's header. Two `^V` are the same value when they are
//   equal.
// - The origin keys a value by its address and keeps a weak reference to it.
//   The weak reference keeps the value's block, so no other value takes its
//   address until the entry goes; the origin still checks that the weak
//   reference upgrades to the same value before it reuses a key. A key given
//   while a message was written is the other side's only once the message is
//   sent: commit it (`erased_table_commit`), or take it back
//   (`erased_table_rollback`).
// - A side keeps its tables together as `^Erased_Table`s, and gives each
//   `Table` as a part of the context that it writes and reads in.

import "base:intrinsics"
import "base:runtime"
import "mln:support"

// A type of value that crosses once, then by key, and how it is written
// in full. `K` tells kinds apart, `V` is the value.
Kind_Type :: struct($K, $V: typeid) {
	// Writes the value in full. Borrows it.
	write: proc(value: ^V, w: ^Writer),
	// Reads what `write` wrote: a strong reference.
	read:  proc(r: ^Reader) -> (value: ^V, ok: bool),
}

// A value the side it comes from gave a key, and that key.
@(private = "file")
Keyed :: struct($T: typeid) {
	weak: support.Weak(T), // Weak.
	key:  u64,
}

// The keys the side a kind's values come from gave them.
@(private = "file")
Origin :: struct($T: typeid) {
	by_address:  map[uintptr]Keyed(T), // Owned: each entry's weak reference.
	by_key:      map[u64]support.Weak(T), // Owned: each weak reference.
	// The keys of values that died and whose address a new value took
	// before `forget_dead` saw them.
	dead:        [dynamic]u64, // Owned.
	// The keys given since the last `commit`, which `rollback` takes back.
	uncommitted: [dynamic]Origin_Uncommitted(T), // Owned: each replaced entry's weak reference.
	next:        u64,
}

// An address that got a key since the last `commit`, and the entry the key
// replaced.
@(private = "file")
Origin_Uncommitted :: struct($T: typeid) {
	address:  uintptr,
	replaced: Maybe(Keyed(T)),
}

// The values the other side defined, by key.
@(private = "file")
Copies :: struct($T: typeid) {
	by_key: map[u64]^T, // Strong: each value.
	keys:   map[uintptr]u64, // Owned.
}

@(private = "file")
origin_destroy :: proc(o: ^Origin($T)) {
	for _, &keyed in o.by_address {
		support.weak_release(&keyed.weak)
	}
	delete(o.by_address)
	for _, &weak in o.by_key {
		support.weak_release(&weak)
	}
	delete(o.by_key)
	delete(o.dead)
	for &uncommitted in o.uncommitted {
		if replaced, ok := &uncommitted.replaced.?; ok {
			support.weak_release(&replaced.weak)
		}
	}
	delete(o.uncommitted)
	o^ = {}
}

@(private = "file")
copies_destroy :: proc(c_: ^Copies($T)) {
	for _, value in c_.by_key {
		release(value)
	}
	delete(c_.by_key)
	delete(c_.keys)
	c_^ = {}
}

// Releases one strong reference. nil is allowed.
@(private = "file")
release :: proc(value: ^$V) {
	if value == nil {
		return
	}
	when intrinsics.type_has_field(V, "arc") {
		support.arc_release(&value.arc)
	} else {
		support.arc_release(value.owner)
	}
}

// The value's key, and whether it is new (the other side doesn't have
// the value yet).
@(private = "file")
origin_key :: proc(o: ^Origin($T), value: ^T) -> (key: u64, is_new: bool) {
	address := uintptr(value)
	if keyed, found := o.by_address[address]; found {
		known := support.weak_upgrade(keyed.weak)
		same := known != nil && known == value
		release(known)
		if same {
			return keyed.key, false
		}
	}
	key = o.next
	o.next += 1
	replaced: Maybe(Keyed(T))
	if previous, found := o.by_address[address]; found {
		replaced = previous
	}
	o.by_address[address] = Keyed(T){support.arc_downgrade(value), key}
	if previous, found := o.by_key[key]; found {
		support.weak_release(&previous)
	}
	o.by_key[key] = support.arc_downgrade(value)
	append(&o.uncommitted, Origin_Uncommitted(T){address, replaced})
	return key, true
}

@(private = "file")
origin_commit :: proc(o: ^Origin($T)) {
	for &uncommitted in o.uncommitted {
		if replaced, ok := &uncommitted.replaced.?; ok {
			append(&o.dead, replaced.key)
			support.weak_release(&replaced.weak)
		}
	}
	clear(&o.uncommitted)
}

@(private = "file")
origin_rollback :: proc(o: ^Origin($T)) {
	#reverse for &uncommitted in o.uncommitted {
		address := uncommitted.address
		if removed, found := o.by_address[address]; found {
			delete_key(&o.by_address, address)
			if weak, has_key := o.by_key[removed.key]; has_key {
				delete_key(&o.by_key, removed.key)
				support.weak_release(&weak)
			}
			support.weak_release(&removed.weak)
		}
		if replaced, ok := uncommitted.replaced.?; ok {
			if previous, found := o.by_address[address]; found {
				support.weak_release(&previous.weak)
			}
			o.by_address[address] = replaced
		}
	}
	clear(&o.uncommitted)
}

// The keys of the values that died, sorted, in memory from `allocator`.
@(private = "file")
origin_forget_dead :: proc(o: ^Origin($T), allocator := context.allocator) -> []u64 {
	forget := make([dynamic]u64, 0, len(o.dead), allocator)
	append(&forget, ..o.dead[:])
	clear(&o.dead)
	// A map can't lose entries while it is iterated.
	dead_addresses := make([dynamic]uintptr, 0, 0, context.temp_allocator)
	for address, keyed in o.by_address {
		alive := keyed.weak.header != nil && support.arc_strong_count(keyed.weak.header) > 0
		if !alive {
			append(&forget, keyed.key)
			append(&dead_addresses, address)
		}
	}
	for address in dead_addresses {
		keyed := o.by_address[address]
		delete_key(&o.by_address, address)
		support.weak_release(&keyed.weak)
	}
	for key in forget {
		if weak, found := o.by_key[key]; found {
			delete_key(&o.by_key, key)
			support.weak_release(&weak)
		}
	}
	support.sort_unstable(forget[:])
	return forget[:]
}

// Which side of a kind's values a table is.
Role :: enum {
	// The side the values come from.
	Origin,
	// The side that gets them.
	Copies,
}

// One side's table of the values of kind `K` (whose values are `V`s). A
// message written or read with it in its context refers to them by key. Holds
// weak references (origin) or strong ones (copies); free it with
// `table_destroy`. Crosses threads: one thread uses it at a time. It may move:
// its interface finds it by its own address.
Table :: struct($K, $V: typeid) {
	erased_table: Erased_Table,
	side:         Side(V), // Owned.
	allocator:    runtime.Allocator,
}

@(private = "file")
Side :: union($T: typeid) #no_nil {
	Origin(T),
	Copies(T),
}

@(private = "file")
side_destroy :: proc(s: ^Side($T)) {
	switch &side in s {
	case Origin(T):
		origin_destroy(&side)
	case Copies(T):
		copies_destroy(&side)
	}
}

table_destroy :: proc(t: ^Table($K, $V)) {
	side_destroy(&t.side)
	t^ = {}
}

// A table for the side `role`, its maps from `allocator`.
@(require_results)
table_make :: proc($K, $V: typeid, role: Role, allocator := context.allocator) -> Table(K, V) {
	t := Table(K, V) {
		erased_table = {vtable = table_erased_table_vtable(K, V)},
		allocator = allocator,
	}
	switch role {
	case .Origin:
		t.side = Origin(V) {
			by_address  = make(map[uintptr]Keyed(V), allocator),
			by_key      = make(map[u64]support.Weak(V), allocator),
			dead        = make([dynamic]u64, allocator),
			uncommitted = make([dynamic]Origin_Uncommitted(V), allocator),
		}
	case .Copies:
		t.side = Copies(V) {
			by_key = make(map[u64]^V, allocator),
			keys   = make(map[uintptr]u64, allocator),
		}
	}
	return t
}

// How `value` is written, giving it a key if it is new.
@(private = "file")
table_how :: proc(t: ^Table($K, $V), value: ^V) -> How {
	switch &side in t.side {
	case Origin(V):
		key, is_new := origin_key(&side, value)
		if is_new {
			return How_Define(key)
		}
		return How_Ref(key)
	case Copies(V):
		if key, found := side.keys[uintptr(value)]; found {
			return How_Ref(key)
		}
	}
	return How_Inline{}
}

// Keeps a value the other side defined under `key` (a strong reference of
// its own).
@(private = "file")
table_define :: proc(t: ^Table($K, $V), key: u64, value: ^V) {
	copies, ok := &t.side.(Copies(V))
	if !ok {
		return
	}
	copies.keys[uintptr(value)] = key
	previous := copies.by_key[key]
	copies.by_key[key] = support.arc_clone(value)
	release(previous)
}

// The value either side knows by `key`: a strong reference, or nil.
@(private = "file")
table_by_key :: proc(t: ^Table($K, $V), key: u64) -> ^V {
	switch &side in t.side {
	case Origin(V):
		if weak, found := side.by_key[key]; found {
			return support.weak_upgrade(weak)
		}
	case Copies(V):
		if value, found := side.by_key[key]; found {
			return support.arc_clone(value)
		}
	}
	return nil
}

// A `Table` of any kind, as a side keeps its tables together: its field
// `erased_table`.
Erased_Table :: struct {
	vtable: ^Erased_Table_VTable,
}

Erased_Table_VTable :: struct {
	commit:      proc(t: ^Erased_Table),
	rollback:    proc(t: ^Erased_Table),
	forget_dead: proc(t: ^Erased_Table, allocator: runtime.Allocator) -> []u64,
	forget:      proc(t: ^Erased_Table, keys: []u64),
}

// Keeps the keys given since the last `commit` or `rollback`: the
// message that gave them was sent.
erased_table_commit :: proc(t: ^Erased_Table) {
	t.vtable.commit(t)
}

// Takes back the keys given since the last `commit` or `rollback`, so
// that a message that wasn't sent defines nothing.
erased_table_rollback :: proc(t: ^Erased_Table) {
	t.vtable.rollback(t)
}

// The keys of the values that died on the origin side, for the other
// side to forget. Returns memory from `allocator`.
@(require_results)
erased_table_forget_dead :: proc(t: ^Erased_Table, allocator := context.allocator) -> []u64 {
	return t.vtable.forget_dead(t, allocator)
}

// Drops the copies of the values the origin lists as dead.
erased_table_forget :: proc(t: ^Erased_Table, keys: []u64) {
	t.vtable.forget(t, keys)
}

@(private = "file")
table_erased_table_vtable :: proc($K, $V: typeid) -> ^Erased_Table_VTable {
	@(static, rodata)
	vtable := Erased_Table_VTable {
		commit = proc(t: ^Erased_Table) {
			t := container_of(t, Table(K, V), "erased_table")
			if origin, ok := &t.side.(Origin(V)); ok {
				origin_commit(origin)
			}
		},
		rollback = proc(t: ^Erased_Table) {
			t := container_of(t, Table(K, V), "erased_table")
			if origin, ok := &t.side.(Origin(V)); ok {
				origin_rollback(origin)
			}
		},
		forget_dead = proc(t: ^Erased_Table, allocator: runtime.Allocator) -> []u64 {
			t := container_of(t, Table(K, V), "erased_table")
			if origin, ok := &t.side.(Origin(V)); ok {
				return origin_forget_dead(origin, allocator)
			}
			return nil
		},
		forget = proc(t: ^Erased_Table, keys: []u64) {
			t := container_of(t, Table(K, V), "erased_table")
			copies, ok := &t.side.(Copies(V))
			if !ok {
				return
			}
			for key in keys {
				if value, found := copies.by_key[key]; found {
					delete_key(&copies.by_key, key)
					delete_key(&copies.keys, uintptr(value))
					release(value)
				}
			}
		},
	}
	return &vtable
}

// How a value is written, as the variant index it is written with.
@(private = "file")
How :: union #no_nil {
	How_Define,
	How_Ref,
	How_Inline,
}

// The first time from the origin: the key, and the value in full.
@(private = "file")
How_Define :: distinct u64

// The key either side knows the value by.
@(private = "file")
How_Ref :: distinct u64

// The value in full, without a key.
@(private = "file")
How_Inline :: struct {}

// Writes a value of the kind `kind`.
write :: proc(kind: ^Kind_Type($K, $V), value: ^V, w: ^Writer) {
	how: How = How_Inline{}
	if table, ok := context_part(w.context_, Table(K, V)); ok {
		how = table_how(table, value)
	}
	switch key in how {
	case How_Define:
		writer_push(w, 0)
		write_varint(w, u64(key))
		kind.write(value, w)
	case How_Ref:
		writer_push(w, 1)
		write_varint(w, u64(key))
	case How_Inline:
		writer_push(w, 2)
		kind.write(value, w)
	}
}

// Reads what `write` wrote: a strong reference.
read :: proc(kind: ^Kind_Type($K, $V), r: ^Reader) -> (value: ^V, ok: bool) {
	switch reader_byte(r) or_return {
	case 0:
		key := reader_varint(r) or_return
		value = kind.read(r) or_return
		if table, found := context_part(r.context_, Table(K, V)); found {
			table_define(table, key, value)
		}
		return value, true
	case 1:
		key := reader_varint(r) or_return
		if table, found := context_part(r.context_, Table(K, V)); found {
			value = table_by_key(table, key)
		}
		if value == nil {
			reader_fail(r, "a value by a key this side doesn't know")
			return nil, false
		}
		return value, true
	case 2:
		return kind.read(r)
	case:
		reader_fail_tag(r)
		return
	}
}

// Writes a value of the kind `kind` that may be nil.
write_option :: proc(kind: ^Kind_Type($K, $V), value: ^V, w: ^Writer) {
	if value == nil {
		writer_push(w, 0)
	} else {
		writer_push(w, 1)
		write(kind, value, w)
	}
}

// Reads what `write_option` wrote: a strong reference, or nil.
read_option :: proc(kind: ^Kind_Type($K, $V), r: ^Reader) -> (value: ^V, ok: bool) {
	switch reader_byte(r) or_return {
	case 0:
		return nil, true
	case 1:
		return read(kind, r)
	case:
		reader_fail(r, "invalid option")
		return
	}
}

// `write` and `read`, for a proc pair that a field names.
by_key_write :: proc(kind: ^Kind_Type($K, $V), value: ^V, w: ^Writer) {
	write(kind, value, w)
}

by_key_read :: proc(kind: ^Kind_Type($K, $V), r: ^Reader) -> (value: ^V, ok: bool) {
	return read(kind, r)
}

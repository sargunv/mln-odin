package mln_third_party_serde_json

// Frees the members of `object`, whose keys and values came from `allocator`,
// and the object itself.
object_destroy :: proc(object: ^Object, allocator := context.allocator) {
	for &m in object {
		delete(m.key, allocator)
		value_destroy(&m.value, allocator)
	}
	delete(object^)
	object^ = nil
}

// The value of `object`'s member `key`; of members with that key (only a
// `Document` has those), the last. Result borrows `object`.
object_get :: proc(object: Object, key: string) -> (value: Value, ok: bool) {
	#reverse for m in object {
		if m.key == key {
			return m.value, true
		}
	}
	return nil, false
}

// The value of `object`'s member `key`, for changing it in place, or nil.
// Result borrows `object` until it changes.
object_member :: proc(object: ^Object, key: string) -> ^Value {
	#reverse for &m in object {
		if m.key == key {
			return &m.value
		}
	}
	return nil
}

// Whether `object` has a member `key`.
object_contains_key :: proc(object: Object, key: string) -> bool {
	_, ok := object_get(object, key)
	return ok
}

@(private = "file")
object_index_of :: proc(object: Object, key: string) -> int {
	for m, i in object {
		if m.key == key {
			return i
		}
	}
	return -1
}

// Sets `object`'s member `key` to `value`: a new key goes last, and a key the
// object has keeps its position. Takes ownership of `key` and `value`, which
// come from the object's allocator; a key the object has is freed. Returns
// the value it replaced, which the caller now owns (free it with
// `value_destroy`).
object_insert :: proc(object: ^Object, key: string, value: Value) -> (old: Value, replaced: bool) {
	if i := object_index_of(object^, key); i >= 0 {
		old = object[i].value
		object[i].value = value
		delete(key, object.allocator)
		return old, true
	}
	append(object, Member{key, value})
	return nil, false
}

// `object_swap_remove`, which changes the order of the members.
object_remove :: proc(object: ^Object, key: string) -> (value: Value, ok: bool) {
	return object_swap_remove(object, key)
}

// Removes `object`'s member `key` by moving the last member into its place.
// Frees the member's key. Returns its value, which the caller now owns.
object_swap_remove :: proc(object: ^Object, key: string) -> (value: Value, ok: bool) {
	i := object_index_of(object^, key)
	if i < 0 {
		return nil, false
	}
	m := object[i]
	unordered_remove(object, i)
	delete(m.key, object.allocator)
	return m.value, true
}

// Removes `object`'s member `key`, keeping the order of the others. Frees the
// member's key. Returns its value, which the caller now owns.
object_shift_remove :: proc(object: ^Object, key: string) -> (value: Value, ok: bool) {
	i := object_index_of(object^, key)
	if i < 0 {
		return nil, false
	}
	m := object[i]
	ordered_remove(object, i)
	delete(m.key, object.allocator)
	return m.value, true
}

// The value of `object`'s member `key`, adding it with `value` last when the
// object has none. Takes ownership of `key` and `value`, which come from the
// object's allocator; both are freed when the object has the key. Result
// borrows `object` until it changes.
object_entry_or_insert :: proc(object: ^Object, key: string, value: Value) -> ^Value {
	if i := object_index_of(object^, key); i >= 0 {
		delete(key, object.allocator)
		value := value
		value_destroy(&value, object.allocator)
		return &object[i].value
	}
	append(object, Member{key, value})
	return &object[len(object) - 1].value
}

// Inserts each of `other`'s members in order, as `object_insert` does, freeing
// the values they replace. Takes ownership of `other`, whose members come from
// `object`'s allocator, and leaves it empty.
object_extend :: proc(object: ^Object, other: ^Object) {
	for m in other {
		if old, replaced := object_insert(object, m.key, m.value); replaced {
			value_destroy(&old, object.allocator)
		}
	}
	delete(other^)
	other^ = nil
}

// An object of `members` inserted in order, a key named twice keeping its first
// position and last value. Takes ownership of the members' keys and values,
// which come from `allocator`. Returns memory from `allocator`; free it with
// `object_destroy`.
object_from_iter :: proc(members: []Member, allocator := context.allocator) -> Object {
	object := make(Object, 0, len(members), allocator)
	for m in members {
		if old, replaced := object_insert(&object, m.key, m.value); replaced {
			value_destroy(&old, allocator)
		}
	}
	return object
}

// An empty object whose members will come from `allocator`.
object_make :: proc(allocator := context.allocator) -> Object {
	return make(Object, allocator)
}

package mln_third_party_i_tree

import "core:slice"

// A red-black tree of keys that expire: a query drops the expired keys it
// meets on its way down.
//
// `expiration` is when a key expires and `cmp` the order of the keys. Nodes
// live in `store` and are addressed by `u32`, `EMPTY_REF` for none.
Key_Exp_Tree :: struct($K, $E, $V: typeid) {
	store:      Pool(K, V), // Owned.
	root:       u32,
	expiration: proc(key: K) -> E,
	cmp:        proc(a, b: K) -> slice.Ordering,
}

@(private = "file")
NIL_INDEX :: u32(0)

// Returns memory from `allocator`; free with `key_exp_tree_destroy`.
key_exp_tree_make :: proc(
	$K, $E, $V: typeid,
	capacity: int,
	expiration: proc(key: K) -> E,
	cmp: proc(a, b: K) -> slice.Ordering,
	allocator := context.allocator,
) -> Key_Exp_Tree(K, E, V) {
	store := pool_make(K, V, capacity, allocator)
	nil_index := pool_get_free_index(&store)
	// A new pool hands out its first node first.
	assert(nil_index == NIL_INDEX)
	return Key_Exp_Tree(K, E, V){store = store, root = EMPTY_REF, expiration = expiration, cmp = cmp}
}

key_exp_tree_reserve_capacity :: proc(self: ^Key_Exp_Tree($K, $E, $V), capacity: int) {
	additional := max(capacity - cap(self.store.buffer), 0)
	if additional > 0 {
		pool_reserve(&self.store, additional)
	}
}

key_exp_tree_destroy :: proc(self: ^Key_Exp_Tree($K, $E, $V)) {
	pool_destroy(&self.store)
	self^ = {}
}

// impl(KeyExpCollection)
key_exp_tree_insert :: proc(self: ^Key_Exp_Tree($K, $E, $V), key: K, val: V, time_: E) {
	assert(self.expiration(key) >= time_, "The value is already expired")
	key_exp_tree_insert_entity(self, Key_Entity(K, V){key = key, val = val}, time_)
}

// impl(KeyExpCollection)
key_exp_tree_first_less :: proc(self: ^Key_Exp_Tree($K, $E, $V), time_: E, default: V, key: K) -> V {
	index := key_exp_tree_expire_root(self, time_)
	result := default
	for index != EMPTY_REF {
		entity := key_exp_tree_node(self, index).entity
		if self.cmp(entity.key, key) == .Less {
			result = entity.val
			index = key_exp_tree_expire_right(self, index, time_)
		} else {
			index = key_exp_tree_expire_left(self, index, time_)
		}
	}
	return result
}

// The value of the key that `f` calls equal, else of the greatest below it, else
// `default`. `f` orders a key, given `data`, against the place searched for.
// impl(KeyExpCollection)
key_exp_tree_first_less_or_equal_by :: proc(
	self: ^Key_Exp_Tree($K, $E, $V),
	time_: E,
	default: V,
	$f: proc(key: K, data: $D) -> slice.Ordering,
	data: D,
) -> V {
	index := key_exp_tree_expire_root(self, time_)
	result := default
	for index != EMPTY_REF {
		entity := key_exp_tree_node(self, index).entity
		switch f(entity.key, data) {
		case .Equal:
			return entity.val
		case .Less:
			result = entity.val
			index = key_exp_tree_expire_right(self, index, time_)
		case .Greater:
			index = key_exp_tree_expire_left(self, index, time_)
		}
	}
	return result
}

// impl(KeyExpCollection)
key_exp_tree_clear :: proc(self: ^Key_Exp_Tree($K, $E, $V)) {
	if self.root == EMPTY_REF {
		return
	}
	pool_put_back(&self.store, self.root)
	self.root = EMPTY_REF

	n := 1
	for n > 0 {
		i0 := len(self.store.unused) - n
		n = 0
		// Read once: the loop adds the children behind this level.
		i1 := len(self.store.unused)
		for i in i0 ..< i1 {
			node := key_exp_tree_node(self, self.store.unused[i])
			left, right := node.left, node.right
			if left != EMPTY_REF {
				pool_put_back(&self.store, left)
				n += 1
			}
			if right != EMPTY_REF {
				pool_put_back(&self.store, right)
				n += 1
			}
		}
	}
}

@(private = "file")
key_exp_tree_is_black :: proc(self: ^Key_Exp_Tree($K, $E, $V), index: u32) -> bool {
	return index == EMPTY_REF || key_exp_tree_node(self, index).color == .Black
}

@(private)
key_exp_tree_node :: proc(self: ^Key_Exp_Tree($K, $E, $V), index: u32) -> ^Node(K, V) {
	return &self.store.buffer[index]
}

@(private)
key_exp_tree_expire_root :: proc(self: ^Key_Exp_Tree($K, $E, $V), time_: E) -> u32 {
	index := self.root

	for index != EMPTY_REF {
		node := key_exp_tree_node(self, index)
		if node_is_not_expired(node, time_, self.expiration) {
			return index
		}
		key_exp_tree_delete_index(self, index)
		index = self.root
	}
	return index
}

@(private)
key_exp_tree_expire_left :: proc(self: ^Key_Exp_Tree($K, $E, $V), n_index: u32, time_: E) -> u32 {
	index := key_exp_tree_node(self, n_index).left

	for index != EMPTY_REF {
		node := key_exp_tree_node(self, index)
		if node_is_not_expired(node, time_, self.expiration) {
			return index
		}
		key_exp_tree_delete_index(self, index)
		index = key_exp_tree_node(self, n_index).left
	}
	return index
}

@(private)
key_exp_tree_expire_right :: proc(self: ^Key_Exp_Tree($K, $E, $V), n_index: u32, time_: E) -> u32 {
	index := key_exp_tree_node(self, n_index).right

	for index != EMPTY_REF {
		node := key_exp_tree_node(self, index)
		if node_is_not_expired(node, time_, self.expiration) {
			return index
		}
		key_exp_tree_delete_index(self, index)
		index = key_exp_tree_node(self, n_index).right
	}
	return index
}

@(private = "file")
key_exp_tree_create_nil_node :: proc(self: ^Key_Exp_Tree($K, $E, $V), parent: u32) {
	node := key_exp_tree_node(self, NIL_INDEX)
	node.parent = parent
	node.left, node.right = EMPTY_REF, EMPTY_REF
	node.color = .Red
}

@(private = "file")
key_exp_tree_insert_root :: proc(self: ^Key_Exp_Tree($K, $E, $V), entity: Key_Entity(K, V)) {
	self.root = key_exp_tree_add_node(self, entity, EMPTY_REF)
	key_exp_tree_node(self, self.root).color = .Black
}

@(private = "file")
key_exp_tree_insert_entity :: proc(self: ^Key_Exp_Tree($K, $E, $V), entity: Key_Entity(K, V), time_: E) {
	index := key_exp_tree_expire_root(self, time_)
	if index == EMPTY_REF {
		key_exp_tree_insert_root(self, entity)
		return
	}

	key := entity.key

	for {
		p_index := index
		if self.cmp(key, key_exp_tree_node(self, index).entity.key) == .Less {
			index = key_exp_tree_expire_left(self, index, time_)
			if index == EMPTY_REF {
				key_exp_tree_insert_as_left(self, entity, p_index)
				return
			}
		} else {
			index = key_exp_tree_expire_right(self, index, time_)
			if index == EMPTY_REF {
				key_exp_tree_insert_as_right(self, entity, p_index)
				return
			}
		}
	}
}

@(private = "file")
key_exp_tree_add_node :: proc(self: ^Key_Exp_Tree($K, $E, $V), entity: Key_Entity(K, V), p_index: u32) -> u32 {
	new_index := pool_get_free_index(&self.store)
	key_exp_tree_node(self, new_index)^ = {
		parent = p_index,
		left   = EMPTY_REF,
		right  = EMPTY_REF,
		color  = .Red,
		entity = entity,
	}
	return new_index
}

@(private = "file")
key_exp_tree_insert_as_left :: proc(self: ^Key_Exp_Tree($K, $E, $V), entity: Key_Entity(K, V), p_index: u32) {
	new_index := key_exp_tree_add_node(self, entity, p_index)

	parent := key_exp_tree_node(self, p_index)
	parent.left = new_index

	if parent.color == .Red {
		key_exp_tree_fix_red_black_properties_after_insert(self, new_index, p_index)
	}
}

@(private = "file")
key_exp_tree_insert_as_right :: proc(self: ^Key_Exp_Tree($K, $E, $V), entity: Key_Entity(K, V), p_index: u32) {
	new_index := key_exp_tree_add_node(self, entity, p_index)

	parent := key_exp_tree_node(self, p_index)
	parent.right = new_index

	if parent.color == .Red {
		key_exp_tree_fix_red_black_properties_after_insert(self, new_index, p_index)
	}
}

@(private = "file")
key_exp_tree_fix_red_black_properties_after_insert :: proc(
	self: ^Key_Exp_Tree($K, $E, $V),
	n_index: u32,
	p_origin: u32,
) {
	// parent is red!
	p_index := p_origin
	// Case 2:
	// Not having a grandparent means that parent is the root. If we enforce black roots
	// (rule 2), grandparent will never be null, and the following if-then block can be
	// removed.
	g_index := key_exp_tree_node(self, p_index).parent
	if g_index == EMPTY_REF {
		// As this method is only called on red nodes (either on newly inserted ones - or -
		// recursively on red grandparents), all we have to do is to recolor the root black.
		key_exp_tree_node(self, p_index).color = .Black
		return
	}

	// Case 3: Uncle is red -> recolor parent, grandparent and uncle
	u_index := key_exp_tree_get_uncle(self, p_index)

	if u_index != EMPTY_REF && key_exp_tree_node(self, u_index).color == .Red {
		key_exp_tree_node(self, p_index).color = .Black
		key_exp_tree_node(self, g_index).color = .Red
		key_exp_tree_node(self, u_index).color = .Black

		// Call recursively for grandparent, which is now red.
		// It might be root or have a red parent, in which case we need to fix more...
		gg_index := key_exp_tree_node(self, g_index).parent
		if gg_index != EMPTY_REF && key_exp_tree_node(self, gg_index).color == .Red {
			key_exp_tree_fix_red_black_properties_after_insert(self, g_index, gg_index)
		}
	} else if p_index == key_exp_tree_node(self, g_index).left {
		// Parent is left child of grandparent
		// Case 4a: Uncle is black and node is left->right "inner child" of its grandparent
		if n_index == key_exp_tree_node(self, p_index).right {
			key_exp_tree_rotate_left(self, p_index)

			// Let "parent" point to the new root node of the rotated subtree.
			// It will be recolored in the next step, which we're going to fall-through to.
			p_index = n_index
		}

		// Case 5a: Uncle is black and node is left->left "outer child" of its grandparent
		key_exp_tree_rotate_right(self, g_index)

		// Recolor original parent and grandparent
		key_exp_tree_node(self, p_index).color = .Black
		key_exp_tree_node(self, g_index).color = .Red
	} else {
		// Parent is right child of grandparent
		// Case 4b: Uncle is black and node is right->left "inner child" of its grandparent
		if n_index == key_exp_tree_node(self, p_index).left {
			key_exp_tree_rotate_right(self, p_index)

			// Let "parent" point to the new root node of the rotated subtree.
			// It will be recolored in the next step, which we're going to fall-through to.
			p_index = n_index
		}

		// Case 5b: Uncle is black and node is right->right "outer child" of its grandparent
		key_exp_tree_rotate_left(self, g_index)

		// Recolor original parent and grandparent
		key_exp_tree_node(self, p_index).color = .Black
		key_exp_tree_node(self, g_index).color = .Red
	}
}

@(private = "file")
key_exp_tree_rotate_right :: proc(self: ^Key_Exp_Tree($K, $E, $V), index: u32) {
	n := key_exp_tree_node(self, index)
	p := n.parent
	lt_index := n.left

	lt_node := key_exp_tree_node(self, lt_index)
	lt_right := lt_node.right
	lt_node.right = index

	if lt_right != EMPTY_REF {
		key_exp_tree_node(self, lt_right).parent = index
	}

	node := key_exp_tree_node(self, index)
	node.left = lt_right
	node.parent = lt_index

	key_exp_tree_replace_parents_child(self, p, index, lt_index)
}

@(private = "file")
key_exp_tree_rotate_left :: proc(self: ^Key_Exp_Tree($K, $E, $V), index: u32) {
	n := key_exp_tree_node(self, index)
	p := n.parent
	rt_index := n.right

	rt_node := key_exp_tree_node(self, rt_index)
	rt_left := rt_node.left
	rt_node.left = index

	if rt_left != EMPTY_REF {
		key_exp_tree_node(self, rt_left).parent = index
	}
	node := key_exp_tree_node(self, index)
	node.right = rt_left
	node.parent = rt_index

	key_exp_tree_replace_parents_child(self, p, index, rt_index)
}

@(private = "file")
key_exp_tree_replace_parents_child :: proc(
	self: ^Key_Exp_Tree($K, $E, $V),
	parent: u32,
	old_child: u32,
	new_child: u32,
) {
	key_exp_tree_node(self, new_child).parent = parent
	if parent == EMPTY_REF {
		self.root = new_child
		return
	}

	p := key_exp_tree_node(self, parent)
	assert(p.left == old_child || p.right == old_child, "Node is not a child of its parent")

	if p.left == old_child {
		p.left = new_child
	} else {
		p.right = new_child
	}
}

@(private = "file")
key_exp_tree_find_left_minimum :: proc(self: ^Key_Exp_Tree($K, $E, $V), i: u32) -> u32 {
	i := i
	for key_exp_tree_node(self, i).left != EMPTY_REF {
		i = key_exp_tree_node(self, i).left
	}
	return i
}

@(private)
key_exp_tree_delete_index :: proc(self: ^Key_Exp_Tree($K, $E, $V), index: u32) {
	// Node has zero or one child
	delete_index := index

	node := key_exp_tree_node(self, index)
	nd_left := node.left
	nd_right := node.right
	nd_parent := node.parent
	nd_color := node.color

	// if two children replace node with it left minimum
	if nd_left != EMPTY_REF && nd_right != EMPTY_REF {
		successor_index := key_exp_tree_find_left_minimum(self, nd_right)
		successor := key_exp_tree_node(self, successor_index)
		entity := successor.entity
		nd_parent = successor.parent
		nd_left = successor.left
		nd_right = successor.right
		nd_color = successor.color

		key_exp_tree_node(self, index).entity = entity

		delete_index = successor_index
	}

	// only one child can be!

	if nd_left != EMPTY_REF {
		key_exp_tree_replace_parents_child(self, nd_parent, delete_index, nd_left)
		key_exp_tree_fix_red_black_properties_after_delete(self, nd_left)
	} else if nd_right != EMPTY_REF {
		key_exp_tree_replace_parents_child(self, nd_parent, delete_index, nd_right)
		key_exp_tree_fix_red_black_properties_after_delete(self, nd_right)
	} else if nd_parent == EMPTY_REF {
		self.root = EMPTY_REF
	} else {
		// Node has no children -->
		// * node is red --> just remove it
		// * node is black --> replace it by a temporary NIL node (needed to fix the R-B rules)
		if nd_color == .Black {
			key_exp_tree_create_nil_node(self, nd_parent)
			key_exp_tree_set_nil_parents_child(self, nd_parent, delete_index)
			key_exp_tree_fix_red_black_properties_after_delete(self, NIL_INDEX)
			key_exp_tree_fix_parents_nil_child(self)
		} else {
			key_exp_tree_remove_parents_child(self, nd_parent, delete_index)
		}
	}

	pool_put_back(&self.store, delete_index)
}

@(private = "file")
key_exp_tree_fix_red_black_properties_after_delete :: proc(self: ^Key_Exp_Tree($K, $E, $V), n_index: u32) {
	// Case 1: Examined node is root, end of recursion
	if n_index == self.root {
		// do not color root to black
		return
	}

	s_index := key_exp_tree_get_sibling(self, n_index)

	// Case 2: Red sibling
	if key_exp_tree_node(self, s_index).color == .Red {
		key_exp_tree_handle_red_sibling(self, n_index, s_index)
		s_index = key_exp_tree_get_sibling(self, n_index) // Get new sibling for fall-through to cases 3-6
	}

	sibling := key_exp_tree_node(self, s_index)

	// Cases 3+4: Black sibling with two black children
	if key_exp_tree_is_black(self, sibling.left) && key_exp_tree_is_black(self, sibling.right) {
		key_exp_tree_node(self, s_index).color = .Red
		p_index := key_exp_tree_node(self, n_index).parent

		// Case 3: Black sibling with two black children + red parent
		parent := key_exp_tree_node(self, p_index)
		if parent.color == .Red {
			parent.color = .Black
		} else {
			// Case 4: Black sibling with two black children + black parent
			key_exp_tree_fix_red_black_properties_after_delete(self, p_index)
		}
	} else {
		// Case 5+6: Black sibling with at least one red child
		key_exp_tree_handle_black_sibling_with_at_least_one_red_child(self, n_index, s_index)
	}
}

@(private = "file")
key_exp_tree_handle_black_sibling_with_at_least_one_red_child :: proc(
	self: ^Key_Exp_Tree($K, $E, $V),
	n_index: u32,
	s_origin: u32,
) {
	p_index := key_exp_tree_node(self, n_index).parent

	s_index := s_origin
	sibling := key_exp_tree_node(self, s_index)
	sibling_left, sibling_right := sibling.left, sibling.right

	node_is_left_child := n_index == key_exp_tree_node(self, p_index).left

	// Case 5: Black sibling with at least one red child + "outer nephew" is black
	// --> Recolor sibling and its child, and rotate around sibling
	if node_is_left_child && key_exp_tree_is_black(self, sibling_right) {
		if sibling_left != EMPTY_REF {
			key_exp_tree_node(self, sibling_left).color = .Black
		}
		key_exp_tree_node(self, s_index).color = .Red
		key_exp_tree_rotate_right(self, s_index)
		s_index = key_exp_tree_node(self, p_index).right

		sibling = key_exp_tree_node(self, s_index)
		sibling_left, sibling_right = sibling.left, sibling.right
	} else if !node_is_left_child && key_exp_tree_is_black(self, sibling_left) {
		if sibling_right != EMPTY_REF {
			key_exp_tree_node(self, sibling_right).color = .Black
		}
		key_exp_tree_node(self, s_index).color = .Red
		key_exp_tree_rotate_left(self, s_index)
		s_index = key_exp_tree_node(self, p_index).left

		sibling = key_exp_tree_node(self, s_index)
		sibling_left, sibling_right = sibling.left, sibling.right
	}

	// Fall-through to case 6...

	// Case 6: Black sibling with at least one red child + "outer nephew" is red
	// --> Recolor sibling + parent + sibling's child, and rotate around parent
	key_exp_tree_node(self, s_index).color = key_exp_tree_node(self, p_index).color
	key_exp_tree_node(self, p_index).color = .Black
	if node_is_left_child {
		if sibling_right != EMPTY_REF {
			key_exp_tree_node(self, sibling_right).color = .Black
		}
		key_exp_tree_rotate_left(self, p_index)
	} else {
		if sibling_left != EMPTY_REF {
			key_exp_tree_node(self, sibling_left).color = .Black
		}
		key_exp_tree_rotate_right(self, p_index)
	}
}

@(private = "file")
key_exp_tree_handle_red_sibling :: proc(self: ^Key_Exp_Tree($K, $E, $V), n_index: u32, s_index: u32) {
	// Recolor...

	key_exp_tree_node(self, s_index).color = .Black
	p_index := key_exp_tree_node(self, n_index).parent
	parent := key_exp_tree_node(self, p_index)

	parent.color = .Red

	// ... and rotate
	if n_index == parent.left {
		key_exp_tree_rotate_left(self, p_index)
	} else {
		key_exp_tree_rotate_right(self, p_index)
	}
}

@(private = "file")
key_exp_tree_get_uncle :: proc(self: ^Key_Exp_Tree($K, $E, $V), p_index: u32) -> u32 {
	parent := key_exp_tree_node(self, p_index)
	assert(parent.parent != EMPTY_REF)
	grandparent := key_exp_tree_node(self, parent.parent)

	assert(grandparent.left == p_index || grandparent.right == p_index, "Parent is not a child of its grandparent")

	return grandparent.right if grandparent.left == p_index else grandparent.left
}

@(private = "file")
key_exp_tree_get_sibling :: proc(self: ^Key_Exp_Tree($K, $E, $V), n_index: u32) -> u32 {
	parent := key_exp_tree_node(self, key_exp_tree_node(self, n_index).parent)
	assert(n_index == parent.left || n_index == parent.right)
	return parent.right if n_index == parent.left else parent.left
}

@(private = "file")
key_exp_tree_remove_parents_child :: proc(self: ^Key_Exp_Tree($K, $E, $V), parent: u32, old_child: u32) {
	p := key_exp_tree_node(self, parent)
	assert(p.left == old_child || p.right == old_child, "Node is not a child of its parent")

	if p.left == old_child {
		p.left = EMPTY_REF
	} else {
		p.right = EMPTY_REF
	}
}

@(private = "file")
key_exp_tree_set_nil_parents_child :: proc(self: ^Key_Exp_Tree($K, $E, $V), parent: u32, old_child: u32) {
	p := key_exp_tree_node(self, parent)
	assert(p.left == old_child || p.right == old_child, "Node is not a child of its parent")

	if p.left == old_child {
		p.left = NIL_INDEX
	} else {
		p.right = NIL_INDEX
	}
}

@(private = "file")
key_exp_tree_fix_parents_nil_child :: proc(self: ^Key_Exp_Tree($K, $E, $V)) {
	p_index := key_exp_tree_node(self, NIL_INDEX).parent
	p := key_exp_tree_node(self, p_index)
	assert(p.left == NIL_INDEX || p.right == NIL_INDEX, "Node is not a child of its parent")

	if p.left == NIL_INDEX {
		p.left = EMPTY_REF
	} else {
		p.right = EMPTY_REF
	}
}

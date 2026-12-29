package mln_third_party_i_tree

@(private)
Color :: enum u8 {
	Red,
	Black,
}

@(private)
Node :: struct($K, $V: typeid) {
	parent: u32,
	left:   u32,
	right:  u32,
	color:  Color,
	entity: Key_Entity(K, V),
}

@(private)
node_is_not_expired :: proc(self: ^Node($K, $V), time_: $E, expiration: proc(key: K) -> E) -> bool {
	return expiration(self.entity.key) > time_
}

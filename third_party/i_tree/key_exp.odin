package mln_third_party_i_tree

// What `Key_Exp_List` and `Key_Exp_Tree` have in common is the proc groups
// `key_exp_collection_*`, generated from the `impl(KeyExpCollection)` marks on
// their procs:
//
//	key_exp_collection_insert(self, key: K, val: V, time: E)
//	key_exp_collection_first_less(self, time: E, default: V, key: K) -> V
//	key_exp_collection_first_less_or_equal_by(self, time: E, default: V, $f, data) -> V
//	key_exp_collection_clear(self)

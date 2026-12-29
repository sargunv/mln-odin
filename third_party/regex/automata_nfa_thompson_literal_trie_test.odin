#+test
#+private file
package mln_third_party_regex

import "core:slice"
import "core:testing"

import "mln:support/testkit"

// Converts this trie to an equivalent HIR expression, a (somewhat) human
// readable representation of the trie itself.
//
// Returns memory from `context.allocator`; free with `hir_destroy`.
literal_trie_compile_to_hir :: proc(trie: ^Literal_Trie) -> Hir {
	return literal_trie_compile_state_to_hir(trie, STATE_ID_ZERO)
}

// Notice how simple this is compared to `literal_trie_compile`, which could be
// similarly simple, but we opt to not use recursion in order to avoid
// overflowing the stack in the case of a longer literal.
literal_trie_compile_state_to_hir :: proc(trie: ^Literal_Trie, sid: State_ID) -> Hir {
	alt := make([dynamic]Hir)
	chunks := literal_trie_state_chunks(&trie.states[sid])
	for i := 0;; i += 1 {
		chunk := state_chunks_iter_next(&chunks) or_break
		if i > 0 {
			append(&alt, hir_empty())
		}
		if len(chunk) == 0 {
			continue
		}
		chunk_alt := make([dynamic]Hir)
		for t in chunk {
			concat := make([dynamic]Hir)
			append(&concat, hir_literal(slice.clone([]u8{t.byte})))
			append(&concat, literal_trie_compile_state_to_hir(trie, t.next))
			append(&chunk_alt, hir_concat(concat))
		}
		append(&alt, hir_alternation(chunk_alt))
	}
	return hir_alternation(alt)
}

// A literal with the bytes of `s`.
lit :: proc(s: string) -> Hir {
	return hir_literal(slice.clone(transmute([]u8)s))
}

hirs :: proc(items: ..Hir) -> [dynamic]Hir {
	return slice.clone_to_dynamic(items)
}

@(test)
port__nfa__thompson__literal_trie__tests__zap :: proc(t: ^testing.T) {
	testkit.begin(t)
	trie := literal_trie_forward()
	defer literal_trie_destroy(&trie)
	testing.expect_value(t, literal_trie_add(&trie, transmute([]u8)string("zapper")), nil)
	testing.expect_value(t, literal_trie_add(&trie, transmute([]u8)string("z")), nil)
	testing.expect_value(t, literal_trie_add(&trie, transmute([]u8)string("zap")), nil)

	got := literal_trie_compile_to_hir(&trie)
	defer hir_destroy(&got, context.allocator)
	expected := hir_concat(hirs(lit("z"), hir_alternation(hirs(lit("apper"), hir_empty(), lit("ap")))))
	defer hir_destroy(&expected, context.allocator)
	testing.expect(t, hir_equal(&expected, &got))
}

@(test)
port__nfa__thompson__literal_trie__tests__maker :: proc(t: ^testing.T) {
	testkit.begin(t)
	trie := literal_trie_forward()
	defer literal_trie_destroy(&trie)
	testing.expect_value(t, literal_trie_add(&trie, transmute([]u8)string("make")), nil)
	testing.expect_value(t, literal_trie_add(&trie, transmute([]u8)string("maple")), nil)
	testing.expect_value(t, literal_trie_add(&trie, transmute([]u8)string("maker")), nil)

	got := literal_trie_compile_to_hir(&trie)
	defer hir_destroy(&got, context.allocator)
	expected := hir_concat(
		hirs(
			lit("ma"),
			hir_alternation(
				hirs(hir_concat(hirs(lit("ke"), hir_alternation(hirs(hir_empty(), lit("r"))))), lit("ple")),
			),
		),
	)
	defer hir_destroy(&expected, context.allocator)
	testing.expect(t, hir_equal(&expected, &got))
}

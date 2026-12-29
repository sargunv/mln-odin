#+test
#+private file
package mln_third_party_regex

import "core:math/rand"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

// Both engines' answers for one compiled pattern.
Engines :: struct {
	re:    Regex,
	nfa:   NFA, // Borrowed: valid while `vm` is.
	vm:    Pikevm_Pike_VM,
	pike:  Pikevm_Cache,
	dfa:   Hybrid_DFA,
	cache: Hybrid_Cache,
}

engines_init :: proc(t: ^testing.T, e: ^Engines, pattern: string) -> bool {
	compiler := compiler_make()
	defer compiler_destroy(&compiler)
	hir, hir_err := parse(pattern)
	if !testing.expectf(t, hir_err == nil, "%q does not parse", pattern) {
		return false
	}
	defer hir_destroy(&hir, context.allocator)
	nfa, nfa_err := compiler_compile(&compiler, {&hir})
	if !testing.expectf(t, nfa_err == nil, "%q does not compile", pattern) {
		return false
	}
	e.vm, _ = pikevm_pike_vm_make_from_nfa(nfa)
	e.nfa = e.vm.nfa
	e.pike = pikevm_cache_make(&e.vm)
	e.dfa = hybrid_dfa_make(e.nfa)
	return true
}

engines_destroy :: proc(e: ^Engines) {
	hybrid_cache_destroy(&e.cache)
	pikevm_cache_destroy(&e.pike)
	pikevm_pike_vm_destroy(&e.vm)
}

// The DFA finds a match exactly where the Pike VM does, whatever its cache has
// learned before.
@(test)
port__hybrid__agrees_with_the_pike_vm :: proc(t: ^testing.T) {
	testkit.begin(t)
	pieces := []string{"a", "b", "B", "c", " ", "\n", "é", "\xc3", "\xff", "1", "ab"}
	patterns := []string {
		`a`,
		`^a`,
		`a$`,
		`^ab?c+$`,
		`^[A-Z][a-z]+\s+(a|bc|c1)$`,
		`(^a|b$)c?`,
		`(a|ab)(c|1)`,
		`(?i)b+\s`,
		`[^a]b`,
		`\pL{2}$`,
		`(?s).\n`,
		`[^\s\S]`,
		`(a$|^b)1`,
	}
	for pattern in patterns {
		e: Engines
		if !engines_init(t, &e, pattern) {
			continue
		}
		defer engines_destroy(&e)
		testing.expectf(t, e.dfa.enabled, "%q", pattern)
		for _ in 0 ..< 2000 {
			b := strings.builder_make(context.temp_allocator)
			for _ in 0 ..< rand.int_max(8) {
				strings.write_string(&b, rand.choice(pieces))
			}
			input := input_make(strings.to_string(b))
			matched, ok := hybrid_dfa_is_match(&e.dfa, e.nfa, &e.cache, &input)
			testing.expectf(
				t,
				ok && matched == pikevm_pike_vm_is_match(&e.vm, &e.pike, input),
				"%q on %q: %v, %v",
				pattern,
				input.haystack,
				matched,
				ok,
			)
			free_all(context.temp_allocator)
		}
	}
}

// What the DFA can't tell it leaves to the Pike VM.
@(test)
port__hybrid__declines_what_it_does_not_cover :: proc(t: ^testing.T) {
	testkit.begin(t)
	for pattern in ([]string{`a*`, `\ba`, `(?m)^a`, `(?m)a$`, `^$`}) {
		e: Engines
		if engines_init(t, &e, pattern) {
			testing.expectf(t, !e.dfa.enabled, "%q", pattern)
			engines_destroy(&e)
		}
	}
	e: Engines
	if !engines_init(t, &e, `a[ab]{12}c`) {
		return
	}
	defer engines_destroy(&e)
	part := input_make("xa")
	part.span.start = 1
	_, ok := hybrid_dfa_is_match(&e.dfa, e.nfa, &e.cache, &part)
	testing.expect(t, !ok, "a part of the haystack")
	anchored := input_anchored(input_make("a"), Anchored_Yes{})
	_, ok = hybrid_dfa_is_match(&e.dfa, e.nfa, &e.cache, &anchored)
	testing.expect(t, !ok, "an anchored search")

	// Too many states: which of the last 13 bytes are `a`.
	haystack := strings.builder_make(context.temp_allocator)
	state := u32(1)
	for _ in 0 ..< 1 << 13 {
		strings.write_byte(&haystack, 'a' if state & 1 == 0 else 'b')
		state = state >> 1 ~ (0x80200003 if state & 1 == 1 else 0)
	}
	input := input_make(strings.to_string(haystack))
	_, ok = hybrid_dfa_is_match(&e.dfa, e.nfa, &e.cache, &input)
	testing.expect(t, !ok, "a full cache")
	testing.expect(t, len(e.cache.ends) <= 256)
	// What the full cache knows it still tells.
	short := input_make("b")
	matched: bool
	matched, ok = hybrid_dfa_is_match(&e.dfa, e.nfa, &e.cache, &short)
	testing.expect(t, ok && !matched)
}

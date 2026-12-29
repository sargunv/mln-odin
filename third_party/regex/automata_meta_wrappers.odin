package mln_third_party_regex

// The Pike VM as the meta regex uses it: a cache that is made on the first
// search, and errors as `Meta_Error_Build_Error`.

import "base:runtime"

// Builds the Pike VM with the meta regex's match semantics from a new
// reference to `nfa`. Free it with `pikevm_pike_vm_destroy`; the error lives
// in temp memory.
@(private)
pike_vm_engine_make :: proc(info: ^Regex_Info, nfa: NFA) -> (vm: Pikevm_Pike_VM, err: Meta_Error_Build_Error) {
	config := Pikevm_Config {
		match_kind = meta_config_get_match_kind(info.config),
	}
	built, build_err := pikevm_pike_vm_make_from_nfa(nfa_clone(nfa), config)
	if build_err != nil {
		return {}, meta_error_build_error_make(build_err)
	}
	return built, nil
}

// Reports whether the Pike VM matches anywhere in `input`'s span, stopping
// at the first match it knows.
@(private)
pike_vm_engine_is_match :: #force_inline proc(engine: ^Pikevm_Pike_VM, cache: ^Pike_VM_Cache, input: ^Input) -> bool {
	return pikevm_pike_vm_is_match(engine, pike_vm_cache_get(cache, engine), input^)
}

// Runs the Pike VM's leftmost search, writing capture group offsets into
// `slots` (0 is an absent offset), and reports the pattern that matched.
@(private)
pike_vm_engine_search_slots :: #force_inline proc(
	engine: ^Pikevm_Pike_VM,
	cache: ^Pike_VM_Cache,
	input: ^Input,
	slots: []Non_Max_Usize,
) -> Maybe(Pattern_ID) {
	return pikevm_pike_vm_search_slots(engine, pike_vm_cache_get(cache, engine), input, slots)
}

// The Pike VM's cache, made on the first search that needs it. Free it with
// `pike_vm_cache_destroy`.
@(private)
Pike_VM_Cache :: struct {
	cache:     Maybe(Pikevm_Cache), // Owned.
	// The allocator the cache is made with.
	allocator: runtime.Allocator,
}

// A cache with nothing allocated yet, which will allocate from `allocator`.
@(private)
pike_vm_cache_none :: proc(allocator := context.allocator) -> Pike_VM_Cache {
	return {allocator = allocator}
}

// The Pike VM's cache, made for `vm` on first use. Borrowed: valid while the
// wrapper is.
@(private = "file")
pike_vm_cache_get :: proc(cache: ^Pike_VM_Cache, vm: ^Pikevm_Pike_VM) -> ^Pikevm_Cache {
	if cache.cache == nil {
		cache.cache = pikevm_cache_make(vm, cache.allocator)
	}
	c, _ := &cache.cache.?
	return c
}

// Frees the Pike VM's cache, if it was made.
@(private)
pike_vm_cache_destroy :: proc(cache: ^Pike_VM_Cache) {
	if c, ok := &cache.cache.?; ok {
		pikevm_cache_destroy(c)
	}
	cache^ = {}
}

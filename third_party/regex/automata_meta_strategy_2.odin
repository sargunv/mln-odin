package mln_third_party_regex

import "base:runtime"
import "core:sync"

import "mln:support"

// Creates the strategy for the regexes `hirs`. The strategy allocates from
// `allocator`; free it with `strategy_destroy`. The error lives in temp memory.
@(private)
strategy_create :: proc(
	info: ^Regex_Info,
	hirs: []^Hir,
	allocator := context.allocator,
) -> (
	strat: ^Strategy,
	err: Meta_Error_Build_Error,
) {
	core := core_make(info^, hirs, allocator) or_return
	p := new(Core, allocator)
	p^ = core
	p.allocator = allocator
	p.strategy.vtable = &core_vtable
	return &p.strategy, nil
}

// The one strategy there is: it runs the Pike VM on the whole haystack, or for
// `is_match` a DFA where that can answer. Free it through its `Strategy` with
// `strategy_destroy`.
@(private = "file")
Core :: struct {
	strategy:  Strategy,
	info:      Regex_Info,
	nfa:       NFA, // Strong.
	pikevm:    Pikevm_Pike_VM, // Owned.
	dfa:       Hybrid_DFA,
	allocator: runtime.Allocator,
	mutex:     sync.Mutex,
	// The caches that no search uses, as many as ran at once. Owned.
	idle:      ^Meta_Cache, // guarded by mutex
}

@(private = "file", rodata)
core_vtable := Strategy_VTable {
	destroy        = core_destroy,
	name           = core_name,
	group_info     = core_group_info,
	is_accelerated = core_is_accelerated,
	memory_usage   = core_memory_usage,
	search         = core_search,
	search_half    = core_search_half,
	is_match       = core_is_match,
	search_slots   = core_search_slots,
}

// Builds the NFA for `hirs` and the Pike VM over it. Free the NFA and the
// Pike VM with `core_destroy` once the Core is behind a `Strategy`; the
// error lives in temp memory.
@(private = "file")
core_make :: proc(
	info: Regex_Info,
	hirs: []^Hir,
	allocator: runtime.Allocator,
) -> (
	core: Core,
	err: Meta_Error_Build_Error,
) {
	info := info
	compiler := compiler_make(allocator)
	defer compiler_destroy(&compiler)
	compiler.config = meta_config_to_thompson_config(info.config)
	nfa, nfa_err := compiler_compile(&compiler, hirs)
	if nfa_err != nil {
		return {}, meta_error_build_error_make(nfa_err)
	}
	// The Pike VM can fail to build when a Unicode word boundary is used but
	// support for it is disabled at compile time.
	pikevm, pikevm_err := pike_vm_engine_make(&info, nfa)
	if pikevm_err != nil {
		nfa_destroy(&nfa)
		return {}, pikevm_err
	}
	return {info = info, nfa = nfa, pikevm = pikevm, dfa = hybrid_dfa_make(nfa)}, nil
}

@(private = "file")
core_destroy :: proc(s: ^Strategy) {
	c := container_of(s, Core, "strategy")
	allocator := c.allocator
	nfa_destroy(&c.nfa)
	pikevm_pike_vm_destroy(&c.pikevm)
	for c.idle != nil {
		cache := c.idle
		c.idle = cache.next
		meta_cache_destroy(cache)
		free(cache, support.process_allocator())
	}
	free(c, allocator)
}

@(private = "file")
core_search_nofail :: proc(c_: ^Core, cache: ^Meta_Cache, input: ^Input) -> (m: Search_Match, ok: bool) {
	caps := &cache.capmatches
	util_captures_set_pattern(caps, nil)
	pid := pike_vm_engine_search_slots(&c_.pikevm, &cache.pikevm, input, caps.slots[:])
	util_captures_set_pattern(caps, pid)
	return util_captures_get_match(caps)
}

@(private = "file")
core_name :: proc(s: ^Strategy) -> string {
	return "core"
}

@(private = "file")
core_group_info :: proc(s: ^Strategy) -> ^Group_Info {
	c := container_of(s, Core, "strategy")
	return &c.nfa.group_info
}

// The scratch space of one search. Free it with `meta_cache_destroy`.
@(private = "file")
Meta_Cache :: struct {
	capmatches: Util_Captures, // Owned.
	pikevm:     Pike_VM_Cache, // Owned.
	dfa:        Hybrid_Cache, // Owned.
	next:       ^Meta_Cache, // The next of `Core.idle`.
}

// A cache for one search: an idle one, else a new one, which comes from
// `support.process_allocator()`, as any thread may search. End the search with
// `core_give_cache`.
@(private = "file")
core_take_cache :: proc(c_: ^Core) -> ^Meta_Cache {
	sync.lock(&c_.mutex)
	cache := c_.idle
	if cache != nil {
		c_.idle = cache.next
	}
	sync.unlock(&c_.mutex)
	if cache == nil {
		cache = new(Meta_Cache, support.process_allocator())
		cache^ = {
			capmatches = util_captures_all(group_info_clone(c_.nfa.group_info), support.process_allocator()),
			pikevm     = pike_vm_cache_none(support.process_allocator()),
		}
	}
	return cache
}

// Keeps `cache`, from `core_take_cache`, for the next search.
@(private = "file")
core_give_cache :: proc(c_: ^Core, cache: ^Meta_Cache) {
	sync.lock(&c_.mutex)
	cache.next = c_.idle
	c_.idle = cache
	sync.unlock(&c_.mutex)
}

@(private = "file")
meta_cache_destroy :: proc(cache: ^Meta_Cache) {
	util_captures_destroy(&cache.capmatches)
	pike_vm_cache_destroy(&cache.pikevm)
	hybrid_cache_destroy(&cache.dfa)
	cache^ = {}
}

@(private = "file")
core_is_accelerated :: proc(s: ^Strategy) -> bool {
	// There is no prefilter that could skip ahead in the haystack.
	return false
}

@(private = "file")
core_memory_usage :: proc(s: ^Strategy) -> int {
	c := container_of(s, Core, "strategy")
	return nfa_memory_usage(c.nfa)
}

@(private = "file")
core_search :: proc(s: ^Strategy, input: ^Input) -> (m: Search_Match, ok: bool) {
	c := container_of(s, Core, "strategy")
	cache := core_take_cache(c)
	defer core_give_cache(c, cache)
	return core_search_nofail(c, cache, input)
}

@(private = "file")
core_search_half :: proc(s: ^Strategy, input: ^Input) -> (m: Half_Match, ok: bool) {
	c := container_of(s, Core, "strategy")
	cache := core_take_cache(c)
	defer core_give_cache(c, cache)
	full := core_search_nofail(c, cache, input) or_return
	return {pattern = full.pattern, offset = search_match_end(full)}, true
}

@(private = "file")
core_is_match :: proc(s: ^Strategy, input: ^Input) -> bool {
	c := container_of(s, Core, "strategy")
	cache := core_take_cache(c)
	defer core_give_cache(c, cache)
	if matched, ok := hybrid_dfa_is_match(&c.dfa, c.nfa, &cache.dfa, input, support.process_allocator()); ok {
		return matched
	}
	return pike_vm_engine_is_match(&c.pikevm, &cache.pikevm, input)
}

@(private = "file")
core_search_slots :: proc(s: ^Strategy, input: ^Input, slots: []Non_Max_Usize) -> Maybe(Pattern_ID) {
	c := container_of(s, Core, "strategy")
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	cache := core_take_cache(c)
	defer core_give_cache(c, cache)
	// Even if the regex has explicit capture groups, if the caller didn't
	// provide any explicit slots, then it doesn't make sense to try and do
	// extra work to get offsets for those slots. Ideally the caller should
	// realize this and not call this routine in the first place, but alas,
	// we try to save the caller from themselves if they do.
	if len(slots) <= group_info_implicit_slot_len(c.nfa.group_info) {
		m, ok := core_search_nofail(c, cache, input)
		if !ok {
			return nil
		}
		copy_match_to_slots(m, slots)
		return m.pattern
	}
	// The Pike VM's slot table holds `slot_len` slots per state, so no more
	// than that are passed. No capture state names a slot past `slot_len`, so
	// the slots past it would keep their values in any case.
	slot_len := group_info_slot_len(c.nfa.group_info)
	return pike_vm_engine_search_slots(&c.pikevm, &cache.pikevm, input, slots[:min(len(slots), slot_len)])
}

// Sets the slots of the implicit group of the match's pattern to the offsets of
// the match. Slots that `slots` is too short for are not set.
@(private = "file")
copy_match_to_slots :: #force_inline proc(m: Search_Match, slots: []Non_Max_Usize) {
	slot_start := int(m.pattern) * 2
	slot_end := slot_start + 1
	if slot_start < len(slots) {
		slots[slot_start] = non_max_usize_make(search_match_start(m))
	}
	if slot_end < len(slots) {
		slots[slot_end] = non_max_usize_make(search_match_end(m))
	}
}

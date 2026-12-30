package mln_third_party_harfrust

// Parsing the lookups of GSUB and GPOS on first use, and applying them. The
// types are in ot_lookup.odin.
//
// When a lookup is first used, each of its subtables is read into a
// `Cached_Subtable_Kind` that holds the parsed table together with everything
// derived from it: coverage and class tables, digests and glyph lookup
// caches. Applying a subtable is then one indirect call through
// `Cached_Subtable` that checks the kind it expects and runs.
//
// The parsed tables borrow the font data, so a lookup is kept in a
// `Shared_Lookup` with a reference to the font's shared tables.

import "base:intrinsics"
import "core:slice"
import "core:sync"
import "mln:support"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// What the budget is charged for these types: the sizes that its limit was set
// with, not their own. The others are charged at their own size.
@(private)
SHARED_LOOKUP_COST :: 120
@(private)
LOOKUP_CACHE_SLOT_COST :: 16
@(private)
CACHED_SUBTABLE_COST :: 224
@(private)
MARK_POS1_COST :: 96 // of each of the three mark kinds
@(private = "file")
PAIR_POS2_COST :: 96
@(private = "file")
PAIR_KERN2_COST :: 80
@(private = "file")
CHAIN_CONTEXT2_COST :: 144

// Takes ownership of `tables` (nil for none) and `budget`, strong
// references. The lookups come from `allocator`, whichever thread uses them
// first; free them with `lookup_cache_destroy`.
@(private)
lookup_cache_make :: proc(
	tables: ^read_fonts.Tables,
	is_subst: bool,
	budget: ^Shared_Budget,
	allocator := context.allocator,
) -> Lookup_Cache {
	count := 0 if tables == nil else int(lookup_count(tables, is_subst))
	if budget_work(&budget.budget, count) != .None ||
	   budget_alloc(&budget.budget, [LOOKUP_CACHE_SLOT_COST]u8, count) != .None {
		support.arc_release(tables)
		support.arc_release(budget)
		return LOOKUP_CACHE_EMPTY
	}
	return Lookup_Cache {
		allocator = allocator,
		lookups = make([dynamic]Lookup_Cache_Slot, count, allocator),
		tables = tables,
		is_subst = is_subst,
		budget = budget,
	}
}

// The lookup at `index`, or nil if there is none or it can't be parsed, which
// is remembered too. Borrowed: valid until the cache is destroyed.
@(private)
lookup_cache_get :: proc(self: ^Lookup_Cache, index: u16) -> ^Cached_Lookup {
	Init :: struct {
		cache: ^Lookup_Cache,
		slot:  ^Lookup_Cache_Slot,
		index: u16,
	}

	if int(index) >= len(self.lookups) {
		return nil
	}
	slot := &self.lookups[index]
	// Checked before `once_do`, whose set-up would otherwise weigh down the
	// path taken every time.
	if !sync.atomic_load_explicit(&slot.once.done, .Acquire) {
		init := Init{self, slot, index}
		sync.once_do(&slot.once, proc(data: rawptr) {
				init := (^Init)(data)
				cache := init.cache
				if cache.budget == nil {
					return
				}
				budget := &cache.budget.budget
				if budget_alloc(budget, [SHARED_LOOKUP_COST]u8, 1) != .None || cache.tables == nil {
					return
				}
				lookup, ok := cache_lookup(
					support.arc_clone(cache.tables),
					cache.is_subst,
					init.index,
					budget,
					cache.allocator,
				)
				if ok {
					init.slot.value = new_clone(lookup, cache.allocator)
				}
			}, &init)
	}
	return nil if slot.value == nil else &slot.value.lookup
}

// Parses lookup `index` of GSUB, or GPOS if `is_subst` is false. Takes
// ownership of `tables`, a strong reference, on every path. Returns memory
// from `allocator`; free it with `shared_lookup_destroy`.
@(private)
cache_lookup :: proc(
	tables: ^read_fonts.Tables,
	is_subst: bool,
	index: u16,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	lookup: Shared_Lookup,
	ok: bool,
) {
	yoke, err := build_lookup(tables, is_subst, index, budget, allocator)
	if err != .None {
		support.arc_release(tables)
		return {}, false
	}
	return Shared_Lookup{owner = tables, lookup = yoke}, true
}

// The bytes of a synthesized lookup.
@(private = "file")
Shared_Lookup_Data :: struct {
	using arc: support.Arc,
	data:      [dynamic]u8, // Owned.
}

// Parses a substitution lookup serialized on its own, as the Arabic fallback
// makes them. Takes ownership of `data` on every path. Returns memory from
// `allocator`; free it with `shared_lookup_destroy`.
@(private)
cache_synthesized_subst :: proc(
	data: [dynamic]u8,
	allocator := context.allocator,
) -> (
	lookup: Shared_Lookup,
	ok: bool,
) {
	cart := support.arc_create(Shared_Lookup_Data{data = data}, proc(self: ^Shared_Lookup_Data) {
			delete(self.data)
		}, allocator)
	budget := budget_for_table_bytes(len(cart.data))
	yoke, err := build_lookup_at(read_fonts.Font_Data{cart.data[:]}, 0, true, &budget, allocator)
	if err != .None {
		support.arc_release(cart)
		return {}, false
	}
	return Shared_Lookup{owner = cart, lookup = yoke}, true
}

// Prepares the glyph-info class cache for the hot subtable, returning true if
// it is in use.
@(private)
cached_lookup_cache_enter :: proc(self: ^Cached_Lookup, ctx: ^Apply_Context) -> bool {
	if !self.uses_class_cache || !buffer_try_allocate_var(ctx.buffer, GLYPH_INFO_SYLLABLE_VAR) {
		return false
	}
	for &info in buffer_info_slice(ctx.buffer) {
		glyph_info_set_syllable(&info, 255)
	}
	ctx.new_syllables = 255
	return true
}

@(private)
cached_lookup_cache_leave :: proc(self: ^Cached_Lookup, ctx: ^Apply_Context) {
	if self.uses_class_cache {
		ctx.new_syllables = nil
		buffer_deallocate_var(ctx.buffer, GLYPH_INFO_SYLLABLE_VAR)
	}
}

// Whether the lookup would apply to `ctx.glyphs`, of which there is at least
// one. `ok` is false if no subtable would, though the lookup may cover the
// first glyph.
@(private)
cached_lookup_would_apply :: proc(self: ^Cached_Lookup, ctx: ^Would_Apply_Context) -> (applies: bool, ok: bool) {
	glyph := u32(ctx.glyphs[0])
	if !set_digest_may_have(&self.digest, glyph) || !would_apply_context_charge(ctx, 1 + len(self.subtables)) {
		return false, true
	}
	for &subtable in self.subtables {
		if set_digest_may_have(&subtable.digest, glyph) {
			if cached_subtable_kind_would_apply(&subtable.kind, ctx, &subtable.coverage) {
				return true, true
			}
		}
	}
	return false, false
}

// Applies a lookup's only subtable. Its digest equals the lookup's, which the
// caller has already tested.
@(private)
walk_single :: proc(lookup: ^Cached_Lookup, ctx: ^Apply_Context, use_hot_subtable_cache: bool) -> (ok: bool) {
	info := buffer_cur(ctx.buffer, 0)
	if info == nil || len(lookup.subtables) == 0 {
		return false
	}
	subtable := &lookup.subtables[0]
	index := cached_subtable_coverage_index(subtable, info.glyph_id) or_return
	is_cached := use_hot_subtable_cache && lookup.hot_subtable == 0
	return subtable.fns.apply[int(is_cached)](subtable, ctx, index)
}

// Applies subtables in turn.
@(private)
walk_each :: proc(lookup: ^Cached_Lookup, ctx: ^Apply_Context, use_hot_subtable_cache: bool) -> (ok: bool) {
	info := buffer_cur(ctx.buffer, 0)
	if info == nil {
		return false
	}
	glyph := info.glyph_id
	for &subtable, position in lookup.subtables {
		if !set_digest_may_have(&subtable.digest, glyph) {
			continue
		}
		index := cached_subtable_coverage_index(&subtable, glyph) or_continue
		is_cached := use_hot_subtable_cache && lookup.hot_subtable == position
		if subtable.fns.apply[int(is_cached)](&subtable, ctx, index) {
			return true
		}
		if !ctx.buffer.successful {
			return false
		}
	}
	return false
}

// Applies subtables that adjust pairs, searching for the second glyph of the
// pair at most once for all of them.
@(private)
walk_sharing_second_glyph :: proc(lookup: ^Cached_Lookup, ctx: ^Apply_Context, _: bool) -> (ok: bool) {
	info := buffer_cur(ctx.buffer, 0)
	if info == nil {
		return false
	}
	glyph := info.glyph_id
	second: Second_Glyph
	for &subtable in lookup.subtables {
		if !set_digest_may_have(&subtable.digest, glyph) {
			continue
		}
		index := cached_subtable_coverage_index(&subtable, glyph) or_continue
		if subtable.apply_sharing(&subtable, ctx, index, &second) {
			return true
		}
	}
	return false
}

// The coverage index of the glyph a match would start at.
@(private)
cached_subtable_coverage_index :: #force_inline proc(self: ^Cached_Subtable, glyph: u32) -> (index: u32, ok: bool) {
	switch cache in self.coverage_cache {
	case ^Mapping_Cache:
		cached, hit := cache_get(cache, glyph)
		if !hit {
			return cached_subtable_coverage_index_uncached(self, glyph, cache)
		}
		if cached == cache_max_value(Mapping_Cache) {
			return 0, false
		}
		return cached, true
	case ^Binary_Cache:
		uncovered, hit := cache_get(cache, glyph)
		if !hit {
			return 0, cached_subtable_covers_uncached(self, glyph, cache)
		}
		return 0, uncovered == 0
	}
	return coverage_get(&self.coverage, font_types.Glyph_Id(glyph))
}

// Looks up a glyph the cache doesn't hold, and remembers it. Kept out of line
// so the walks inline only the cache hit.
@(private)
cached_subtable_coverage_index_uncached :: #force_no_inline proc(
	self: ^Cached_Subtable,
	glyph: u32,
	cache: ^Mapping_Cache,
) -> (
	index: u32,
	ok: bool,
) {
	return coverage_index_cached(
		font_types.Glyph_Id(glyph),
		cache,
		proc(gid: font_types.Glyph_Id, coverage: ^Coverage) -> (u32, bool) {return coverage_get(coverage, gid)},
		&self.coverage,
	)
}

@(private = "file")
cached_subtable_covers_uncached :: #force_no_inline proc(
	self: ^Cached_Subtable,
	glyph: u32,
	cache: ^Binary_Cache,
) -> bool {
	covered := coverage_covers(&self.coverage, font_types.Glyph_Id(glyph))
	cache_set(cache, glyph, u32(!covered))
	return covered
}

// The data of a subtable, or nil if it is of another kind than `T`'s, which the
// union holds as a pointer if `BOXED`.
@(private = "file")
kind_data :: #force_inline proc "contextless" ($T: typeid, $BOXED: bool, subtable: ^Cached_Subtable) -> ^T {
	when BOXED {
		data, _ := subtable.kind.(^T)
		return data
	} else {
		data, _ := &subtable.kind.(T)
		return data
	}
}

// The functions of a kind that applies plainly.
@(private = "file")
kind_fns :: proc(
	$T: typeid,
	$BOXED: bool,
	$APPLY: proc(data: ^T, ctx: ^Apply_Context, index: u32) -> (ok: bool),
) -> ^Kind_Fns {
	apply :: proc(subtable: ^Cached_Subtable, ctx: ^Apply_Context, index: u32) -> (ok: bool) {
		data := kind_data(T, BOXED, subtable)
		return data != nil && APPLY(data, ctx, index)
	}

	@(static, rodata)
	fns := Kind_Fns {
		apply         = {apply, apply},
		apply_sharing = never_shares,
	}
	return &fns
}

// The functions of a kind that adjusts pairs.
@(private = "file")
kind_fns_adjusts_pairs :: proc(
	$T: typeid,
	$BOXED: bool,
	$APPLY: proc(data: ^T, ctx: ^Apply_Context, index: u32, second: ^Second_Glyph) -> (ok: bool),
) -> ^Kind_Fns {
	apply_sharing :: proc(
		subtable: ^Cached_Subtable,
		ctx: ^Apply_Context,
		index: u32,
		second: ^Second_Glyph,
	) -> (
		ok: bool,
	) {
		data := kind_data(T, BOXED, subtable)
		return data != nil && APPLY(data, ctx, index, second)
	}
	apply :: proc(subtable: ^Cached_Subtable, ctx: ^Apply_Context, index: u32) -> (ok: bool) {
		second: Second_Glyph
		return apply_sharing(subtable, ctx, index, &second)
	}

	@(static, rodata)
	fns := Kind_Fns {
		apply               = {apply, apply},
		apply_sharing       = apply_sharing,
		shares_second_glyph = true,
	}
	return &fns
}

// The functions of a kind that keeps classes in the glyph-info cache.
@(private = "file")
kind_fns_uses_class_cache :: proc(
	$T: typeid,
	$BOXED: bool,
	$APPLY: proc(data: ^T, ctx: ^Apply_Context, index: u32, class_cache: bool) -> (ok: bool),
) -> ^Kind_Fns {
	apply :: proc(subtable: ^Cached_Subtable, ctx: ^Apply_Context, index: u32) -> (ok: bool) {
		data := kind_data(T, BOXED, subtable)
		return data != nil && APPLY(data, ctx, index, false)
	}
	apply_cached :: proc(subtable: ^Cached_Subtable, ctx: ^Apply_Context, index: u32) -> (ok: bool) {
		data := kind_data(T, BOXED, subtable)
		return data != nil && APPLY(data, ctx, index, true)
	}

	@(static, rodata)
	fns := Kind_Fns {
		apply         = {apply, apply_cached},
		apply_sharing = never_shares,
	}
	return &fns
}

// The `apply_sharing` of kinds that don't adjust pairs, which no walk calls.
@(private = "file")
never_shares :: proc(_: ^Cached_Subtable, _: ^Apply_Context, _: u32, _: ^Second_Glyph) -> (ok: bool) {
	return false
}

// Destroys a subtable's data that no `Cached_Subtable_Kind` took. Most kinds
// own nothing.
@(private)
subtable_data_destroy :: proc(data: ^$T, allocator := context.allocator) {
	when T == Reverse_Chain_Subst1 {
		reverse_chain_subst1_destroy(data, allocator)
	} else when T == Pair_Pos1 {
		pair_pos1_destroy(data, allocator)
	} else when T == Pair_Pos2 {
		pair_pos2_destroy(data, allocator)
	} else when T == Pair_Kern1 {
		pair_kern1_destroy(data, allocator)
	} else when T == Pair_Kern2 {
		pair_kern2_destroy(data, allocator)
	} else when T == Chain_Context2 {
		chain_context2_destroy(data, allocator)
	} else when T == Chain_Context3 {
		chain_context3_destroy(data, allocator)
	}
}

// Boxes the data of a kind that the union holds as a pointer, charging `COST`
// bytes. Takes ownership of `value` on every path.
@(private = "file")
wrap_payload :: proc(
	value: $T,
	$COST: int,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	boxed: ^T,
	err: Exhausted,
) {
	value := value
	if budget_alloc(budget, [COST]u8, 1) != .None {
		subtable_data_destroy(&value, allocator)
		return nil, .Exhausted
	}
	return new_clone(value, allocator), .None
}

// For the data of each kind of subtable, `into_kind_fns(T)` says how the kind
// applies, and `into_kind(data, budget, allocator)` takes ownership of the data
// on every path and boxes that of the larger kinds. Free the result with
// `cached_subtable_kind_destroy`.

// impl(IntoKind)
@(private)
single_subst1_fns :: proc($T: typeid) -> ^Kind_Fns where T == Single_Subst1 {
	return kind_fns(Single_Subst1, false, single_subst1_apply)
}

// impl(IntoKind)
@(private)
single_subst1_into_kind :: proc(
	self: Single_Subst1,
	_budget: ^Budget,
	allocator := context.allocator,
) -> (
	kind: Cached_Subtable_Kind,
	err: Exhausted,
) {
	return self, .None
}

// impl(IntoKind)
@(private)
single_subst2_fns :: proc($T: typeid) -> ^Kind_Fns where T == Single_Subst2 {
	return kind_fns(Single_Subst2, false, single_subst2_apply)
}

// impl(IntoKind)
@(private)
single_subst2_into_kind :: proc(
	self: Single_Subst2,
	_budget: ^Budget,
	allocator := context.allocator,
) -> (
	kind: Cached_Subtable_Kind,
	err: Exhausted,
) {
	return self, .None
}

// impl(IntoKind)
@(private)
multiple_subst1_fns :: proc($T: typeid) -> ^Kind_Fns where T == Multiple_Subst1 {
	return kind_fns(Multiple_Subst1, false, multiple_subst1_apply)
}

// impl(IntoKind)
@(private)
multiple_subst1_into_kind :: proc(
	self: Multiple_Subst1,
	_budget: ^Budget,
	allocator := context.allocator,
) -> (
	kind: Cached_Subtable_Kind,
	err: Exhausted,
) {
	return self, .None
}

// impl(IntoKind)
@(private)
alternate_subst1_fns :: proc($T: typeid) -> ^Kind_Fns where T == Alternate_Subst1 {
	return kind_fns(Alternate_Subst1, false, alternate_subst1_apply)
}

// impl(IntoKind)
@(private)
alternate_subst1_into_kind :: proc(
	self: Alternate_Subst1,
	_budget: ^Budget,
	allocator := context.allocator,
) -> (
	kind: Cached_Subtable_Kind,
	err: Exhausted,
) {
	return self, .None
}

// impl(IntoKind)
@(private)
ligature_subst1_fns :: proc($T: typeid) -> ^Kind_Fns where T == Ligature_Subst1 {
	return kind_fns(Ligature_Subst1, false, ligature_subst1_apply)
}

// impl(IntoKind)
@(private)
ligature_subst1_into_kind :: proc(
	self: Ligature_Subst1,
	_budget: ^Budget,
	allocator := context.allocator,
) -> (
	kind: Cached_Subtable_Kind,
	err: Exhausted,
) {
	return self, .None
}

// impl(IntoKind)
@(private)
reverse_chain_subst1_fns :: proc($T: typeid) -> ^Kind_Fns where T == Reverse_Chain_Subst1 {
	return kind_fns(Reverse_Chain_Subst1, false, reverse_chain_subst1_apply)
}

// impl(IntoKind)
@(private)
reverse_chain_subst1_into_kind :: proc(
	self: Reverse_Chain_Subst1,
	_budget: ^Budget,
	allocator := context.allocator,
) -> (
	kind: Cached_Subtable_Kind,
	err: Exhausted,
) {
	return self, .None
}

// impl(IntoKind)
@(private)
single_pos1_fns :: proc($T: typeid) -> ^Kind_Fns where T == Single_Pos1 {
	return kind_fns(Single_Pos1, false, single_pos1_apply)
}

// impl(IntoKind)
@(private)
single_pos1_into_kind :: proc(
	self: Single_Pos1,
	_budget: ^Budget,
	allocator := context.allocator,
) -> (
	kind: Cached_Subtable_Kind,
	err: Exhausted,
) {
	return self, .None
}

// impl(IntoKind)
@(private)
single_pos2_fns :: proc($T: typeid) -> ^Kind_Fns where T == Single_Pos2 {
	return kind_fns(Single_Pos2, false, single_pos2_apply)
}

// impl(IntoKind)
@(private)
single_pos2_into_kind :: proc(
	self: Single_Pos2,
	_budget: ^Budget,
	allocator := context.allocator,
) -> (
	kind: Cached_Subtable_Kind,
	err: Exhausted,
) {
	return self, .None
}

// impl(IntoKind)
@(private)
pair_pos1_fns :: proc($T: typeid) -> ^Kind_Fns where T == Pair_Pos1 {
	return kind_fns_adjusts_pairs(Pair_Pos1, false, pair_pos1_apply)
}

// impl(IntoKind)
@(private)
pair_pos1_into_kind :: proc(
	self: Pair_Pos1,
	_budget: ^Budget,
	allocator := context.allocator,
) -> (
	kind: Cached_Subtable_Kind,
	err: Exhausted,
) {
	return self, .None
}

// impl(IntoKind)
@(private)
pair_pos2_fns :: proc($T: typeid) -> ^Kind_Fns where T == Pair_Pos2 {
	return kind_fns_adjusts_pairs(Pair_Pos2, true, pair_pos2_apply)
}

// impl(IntoKind)
@(private)
pair_pos2_into_kind :: proc(
	self: Pair_Pos2,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	kind: Cached_Subtable_Kind,
	err: Exhausted,
) {
	return wrap_payload(self, PAIR_POS2_COST, budget, allocator)
}

// impl(IntoKind)
@(private)
pair_kern1_fns :: proc($T: typeid) -> ^Kind_Fns where T == Pair_Kern1 {
	return kind_fns_adjusts_pairs(Pair_Kern1, false, pair_kern1_apply)
}

// impl(IntoKind)
@(private)
pair_kern1_into_kind :: proc(
	self: Pair_Kern1,
	_budget: ^Budget,
	allocator := context.allocator,
) -> (
	kind: Cached_Subtable_Kind,
	err: Exhausted,
) {
	return self, .None
}

// impl(IntoKind)
@(private)
pair_kern2_fns :: proc($T: typeid) -> ^Kind_Fns where T == Pair_Kern2 {
	return kind_fns_adjusts_pairs(Pair_Kern2, true, pair_kern2_apply)
}

// impl(IntoKind)
@(private)
pair_kern2_into_kind :: proc(
	self: Pair_Kern2,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	kind: Cached_Subtable_Kind,
	err: Exhausted,
) {
	return wrap_payload(self, PAIR_KERN2_COST, budget, allocator)
}

// impl(IntoKind)
@(private)
cursive_pos1_fns :: proc($T: typeid) -> ^Kind_Fns where T == Cursive_Pos1 {
	return kind_fns(Cursive_Pos1, false, cursive_pos1_apply)
}

// impl(IntoKind)
@(private)
cursive_pos1_into_kind :: proc(
	self: Cursive_Pos1,
	_budget: ^Budget,
	allocator := context.allocator,
) -> (
	kind: Cached_Subtable_Kind,
	err: Exhausted,
) {
	return self, .None
}

// impl(IntoKind)
@(private)
mark_base_pos1_fns :: proc($T: typeid) -> ^Kind_Fns where T == Mark_Base_Pos1 {
	return kind_fns(Mark_Base_Pos1, true, mark_base_pos1_apply)
}

// impl(IntoKind)
@(private)
mark_base_pos1_into_kind :: proc(
	self: Mark_Base_Pos1,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	kind: Cached_Subtable_Kind,
	err: Exhausted,
) {
	return wrap_payload(self, MARK_POS1_COST, budget, allocator)
}

// impl(IntoKind)
@(private)
mark_lig_pos1_fns :: proc($T: typeid) -> ^Kind_Fns where T == Mark_Lig_Pos1 {
	return kind_fns(Mark_Lig_Pos1, true, mark_lig_pos1_apply)
}

// impl(IntoKind)
@(private)
mark_lig_pos1_into_kind :: proc(
	self: Mark_Lig_Pos1,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	kind: Cached_Subtable_Kind,
	err: Exhausted,
) {
	return wrap_payload(self, MARK_POS1_COST, budget, allocator)
}

// impl(IntoKind)
@(private)
mark_mark_pos1_fns :: proc($T: typeid) -> ^Kind_Fns where T == Mark_Mark_Pos1 {
	return kind_fns(Mark_Mark_Pos1, true, mark_mark_pos1_apply)
}

// impl(IntoKind)
@(private)
mark_mark_pos1_into_kind :: proc(
	self: Mark_Mark_Pos1,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	kind: Cached_Subtable_Kind,
	err: Exhausted,
) {
	return wrap_payload(self, MARK_POS1_COST, budget, allocator)
}

// impl(IntoKind)
@(private)
chain_context1_fns :: proc($T: typeid) -> ^Kind_Fns where T == Chain_Context1 {
	return kind_fns(Chain_Context1, false, chain_context1_apply)
}

// impl(IntoKind)
@(private)
chain_context1_into_kind :: proc(
	self: Chain_Context1,
	_budget: ^Budget,
	allocator := context.allocator,
) -> (
	kind: Cached_Subtable_Kind,
	err: Exhausted,
) {
	return self, .None
}

// impl(IntoKind)
@(private)
chain_context2_fns :: proc($T: typeid) -> ^Kind_Fns where T == Chain_Context2 {
	return kind_fns_uses_class_cache(Chain_Context2, true, chain_context2_apply)
}

// impl(IntoKind)
@(private)
chain_context2_into_kind :: proc(
	self: Chain_Context2,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	kind: Cached_Subtable_Kind,
	err: Exhausted,
) {
	return wrap_payload(self, CHAIN_CONTEXT2_COST, budget, allocator)
}

// impl(IntoKind)
@(private)
chain_context3_fns :: proc($T: typeid) -> ^Kind_Fns where T == Chain_Context3 {
	return kind_fns(Chain_Context3, false, chain_context3_apply)
}

// impl(IntoKind)
@(private)
chain_context3_into_kind :: proc(
	self: Chain_Context3,
	_budget: ^Budget,
	allocator := context.allocator,
) -> (
	kind: Cached_Subtable_Kind,
	err: Exhausted,
) {
	return self, .None
}

// Whether a substitution subtable would apply; false for a positioning one.
@(private = "file")
cached_subtable_kind_would_apply :: proc(
	self: ^Cached_Subtable_Kind,
	ctx: ^Would_Apply_Context,
	coverage: ^Coverage,
) -> bool {
	#partial switch &t in self {
	// These substitute a single glyph.
	case Single_Subst1, Single_Subst2, Multiple_Subst1, Alternate_Subst1, Reverse_Chain_Subst1:
		return len(ctx.glyphs) == 1 && coverage_covers(coverage, ctx.glyphs[0])
	case Ligature_Subst1:
		return ligature_subst1_would_apply(&t, ctx, coverage)
	case Chain_Context1:
		return chain_context1_would_apply(&t, ctx, coverage)
	case ^Chain_Context2:
		return chain_context2_would_apply(t, ctx, coverage)
	case Chain_Context3:
		return chain_context3_would_apply(&t, ctx, coverage)
	}
	return false
}

// The integers of `width` bytes in `range` of `data`; `ok` is false if the
// range is out of bounds.
@(private)
uints_make :: proc(data: read_fonts.Font_Data, range: read_fonts.Range(int), width: int) -> (uints: Uints, ok: bool) {
	bytes_ := bytes_get(data.bytes, range.start, range.end) or_return
	count := len(bytes_) / width
	return Uints{bytes = bytes_[:count * width], len = u32(count), width = u8(width)}, true
}

// `bytes_[start:end]`; `ok` is false if the range is out of bounds.
@(private = "file")
bytes_get :: #force_inline proc "contextless" (bytes_: []u8, start, end: int) -> (range: []u8, ok: bool) {
	if start < 0 || start > end || end > len(bytes_) {
		return nil, false
	}
	return bytes_[start:end], true
}

// `count` integers of `width` bytes at `start` of `data`.
@(private)
uints_at :: #force_inline proc(
	data: read_fonts.Font_Data,
	start: int,
	count: int,
	width: int,
) -> (
	uints: Uints,
	ok: bool,
) {
	size, size_overflow := intrinsics.overflow_mul(count, width)
	end, end_overflow := intrinsics.overflow_add(start, size)
	if size_overflow || end_overflow {
		return {}, false
	}
	bytes_ := bytes_get(data.bytes, start, end) or_return
	return Uints{bytes = bytes_, len = u32(count), width = u8(width)}, true
}

@(private)
uints_len :: #force_inline proc "contextless" (self: ^Uints) -> int {
	return int(self.len)
}

@(private)
uints_is_empty :: #force_inline proc "contextless" (self: ^Uints) -> bool {
	return self.len == 0
}

@(private)
uints_get :: #force_inline proc(self: ^Uints, index: int) -> (value: u32, ok: bool) {
	// Branching between two fixed widths reads faster than reading any
	// width. Indices are at most 24 bits, so the products can't overflow.
	if self.width == 3 {
		return read_be(3, self.bytes, index * 3)
	}
	return read_be(2, self.bytes, index * 2)
}

@(private)
uints_first :: #force_inline proc(self: ^Uints) -> (value: u32, ok: bool) {
	return uints_get(self, 0)
}

// Walks the values of a `Uints`.
@(private)
Uints_Iter :: struct {
	uints: Uints,
	// The index of the next value.
	index: int,
}

@(private)
uints_iter :: proc "contextless" (self: ^Uints) -> Uints_Iter {
	return Uints_Iter{uints = self^}
}

@(private)
uints_iter_next :: proc(it: ^Uints_Iter) -> (value: u32, ok: bool) {
	for it.index < uints_len(&it.uints) {
		index := it.index
		it.index += 1
		value = uints_get(&it.uints, index) or_continue
		return value, true
	}
	return 0, false
}

// The unsigned integer of `width` bytes at `pos`, which the caller has
// checked is in bounds.
@(private)
read_uint :: #force_inline proc(bytes_: []u8, pos: int, width: int) -> u32 {
	return be_uint(bytes_[pos:pos + width])
}

// The big-endian unsigned integer of `W` bytes at `pos`; `ok` is false if it
// is out of bounds.
@(private)
read_be :: #force_inline proc($W: int, bytes_: []u8, pos: int) -> (value: u32, ok: bool) {
	end, overflow := intrinsics.overflow_add(pos, W)
	if overflow {
		return 0, false
	}
	b := bytes_get(bytes_, pos, end) or_return
	when W == 2 {
		return u32(b[0]) << 8 | u32(b[1]), true
	} else when W == 3 {
		return u32(b[0]) << 16 | u32(b[1]) << 8 | u32(b[2]), true
	} else {
		return u32(b[0]) << 24 | u32(b[1]) << 16 | u32(b[2]) << 8 | u32(b[3]), true
	}
}

// The big-endian unsigned integer of two to four bytes.
@(private)
be_uint :: #force_inline proc(bytes_: []u8) -> u32 {
	b := bytes_
	switch len(b) {
	case 2:
		return u32(b[0]) << 8 | u32(b[1])
	case 3:
		return u32(b[0]) << 16 | u32(b[1]) << 8 | u32(b[2])
	case 4:
		return u32(b[0]) << 24 | u32(b[1]) << 16 | u32(b[2]) << 8 | u32(b[3])
	}
	return 0
}

@(private)
values_at :: #force_inline proc(
	$W: int,
	data: read_fonts.Font_Data,
	start: int,
	count: int,
) -> (
	values: Values(W),
	ok: bool,
) {
	bytes_ := bytes_get(data.bytes, start, start + count * W) or_return
	return Values(W){values = slice.reinterpret([][W]u8, bytes_)}, true
}

@(private)
values_len :: #force_inline proc "contextless" (self: ^Values($W)) -> int {
	return len(self.values)
}

@(private)
values_is_empty :: #force_inline proc "contextless" (self: ^Values($W)) -> bool {
	return len(self.values) == 0
}

@(private)
values_get :: #force_inline proc(self: ^Values($W), index: int) -> (value: u32, ok: bool) {
	if index < 0 || index >= len(self.values) {
		return 0, false
	}
	return be_value(self.values[index]), true
}

// The values as the matchers take them.
@(private)
values_match_values :: #force_inline proc(self: ^Values($W)) -> Match_Values {
	return {bytes = slice.reinterpret([]u8, self.values), count = len(self.values), width = W}
}

@(private)
values_first :: proc(self: ^Values($W)) -> (value: u32, ok: bool) {
	return values_get(self, 0)
}

// The big-endian value of `W` bytes, two or three.
@(private = "file")
be_value :: #force_inline proc(value: [$W]u8) -> u32 {
	when W == 2 {
		return u32(value[0]) << 8 | u32(value[1])
	} else {
		return u32(value[0]) << 16 | u32(value[1]) << 8 | u32(value[2])
	}
}

// The offsets of `width` bytes in `range` of `data`, relative to it.
@(private)
offsets_make :: proc(data: read_fonts.Font_Data, range: read_fonts.Range(int), width: int) -> Offsets {
	offsets, _ := uints_make(data, range, width)
	return Offsets{data = data, offsets = offsets}
}

// The offsets of `width` bytes in `range` of `data` after the first.
@(private)
offsets_after_first :: proc(data: read_fonts.Font_Data, range: read_fonts.Range(int), width: int) -> Offsets {
	start := min(intrinsics.saturating_add(range.start, width), range.end)
	return offsets_make(data, read_fonts.Range(int){start, range.end}, width)
}

@(private)
offsets_is_null :: proc(self: ^Offsets, index: int) -> bool {
	offset, ok := uints_get(&self.offsets, index)
	return ok && offset == 0
}

@(private)
offsets_len :: proc "contextless" (self: ^Offsets) -> int {
	return uints_len(&self.offsets)
}

// The data of the child table at `index`; `ok` is false if its offset is null
// or out of bounds.
@(private)
offsets_data :: #force_inline proc(self: ^Offsets, index: int) -> (data: read_fonts.Font_Data, ok: bool) {
	offset := int(uints_get(&self.offsets, index) or_return)
	if offset == 0 {
		return {}, false
	}
	return read_fonts.font_data_split_off(self.data, offset)
}

// Reads the child table at `index`; `ok` is false if its offset is null or it
// can't be read.
@(private)
offsets_get :: proc(self: ^Offsets, $T: typeid, index: int) -> (value: T, ok: bool) {
	data := offsets_data(self, index) or_return
	table, err := read_fonts.font_read_read(T, data)
	return table, err == nil
}

// Returns the coverage index of `gid`, remembering it in `cache`. `coverage`
// is called for a glyph the cache doesn't hold.
@(private)
coverage_index_cached :: #force_inline proc(
	gid: font_types.Glyph_Id,
	cache: ^Mapping_Cache,
	coverage: proc(gid: font_types.Glyph_Id, data: $D) -> (index: u32, ok: bool),
	data: D,
) -> (
	index: u32,
	ok: bool,
) {
	key := u32(gid)
	MAX_VALUE := cache_max_value(Mapping_Cache)
	if cached, hit := cache_get(cache, key); hit {
		if cached == MAX_VALUE {
			return 0, false
		}
		return cached, true
	}
	index, ok = coverage(gid, data)
	if !ok {
		cache_set(cache, key, MAX_VALUE)
		return 0, false
	}
	if index < MAX_VALUE {
		cache_set(cache, key, index)
	}
	return index, true
}

// Returns the class of `gid`, remembering it in `cache`.
@(private)
glyph_class_cached :: #force_inline proc(
	class_def: ^Class_Def,
	gid: font_types.Glyph_Id,
	cache: ^Mapping_Cache,
) -> u32 {
	class, hit := cache_get(cache, u32(gid))
	return class if hit else glyph_class_uncached(class_def, gid, cache)
}

// Looks up a class the cache doesn't hold, and remembers it. Kept out of line
// so callers inline only the cache hit.
@(private = "file")
glyph_class_uncached :: #force_no_inline proc(
	class_def: ^Class_Def,
	gid: font_types.Glyph_Id,
	cache: ^Mapping_Cache,
) -> u32 {
	class := class_def_get(class_def, gid)
	cache_set(cache, u32(gid), class)
	return class
}

package mln_third_party_harfrust

// Building and applying the contextual and chained contextual subtables of
// ot_lookup_context.odin, shared by GSUB and GPOS.
//
// A contextual subtable is a chained one without backtrack or lookahead,
// so both run through the same walks. Only the layout of their rules
// differs, which `Rule_Layout` records: whether they are chained, and the
// width of the offsets to them, which the extended formats widen.
//
// Rule values are glyph IDs or classes. The rule walks take their width as
// a constant, since they read many values per rule: classes are always 16
// bits, and only the glyph rules of the extended formats are 24.
//
// A subtable borrows from the font its table was read from. `ok` of an
// `_apply` is false if the subtable did not apply.

import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// The class of `gid`, remembered in `cache` if there is one (nil for none).
@(private = "file")
cached_class :: proc(class_def: ^Class_Def, gid: font_types.Glyph_Id, cache: ^Mapping_Cache) -> u32 {
	if cache != nil {
		return glyph_class_cached(class_def, gid, cache)
	}
	return class_def_get(class_def, gid)
}

// Rule set `index` of `sets`; `ok` is false if it is null or can't be read.
@(private = "file")
rule_set :: proc(sets: ^Rule_Sets, index: int, layout: Rule_Layout) -> (rules: Rules, ok: bool) {
	return rules_read(offsets_data(sets, index) or_return, layout)
}

// Charges every rule of every rule set in `sets` to `budget`, as the lookup is
// built, so that a lookup whose rule offsets alias one long rule is discarded
// here rather than walked at every glyph.
//
// Unlike digest construction, this walk is unconditional: it visits and pays
// for every set and rule, so no early exit can leave a retained rule uncharged:
// neither a digest giving up, nor an absent class definition, nor an unreadable
// rule. It charges each offset it visits before following it, so the walk
// itself stays bounded.
@(private = "file")
charge_rules :: proc($W: int, sets: ^Rule_Sets, layout: Rule_Layout, budget: ^Budget) -> (err: Exhausted) {
	budget_work(budget, offsets_len(sets)) or_return
	for index in 0 ..< offsets_len(sets) {
		if offsets_is_null(sets, index) {
			continue
		}
		rules := rule_set(sets, index, layout) or_continue
		budget_work(budget, rules_len(&rules)) or_return
		for rule_index in 0 ..< rules_len(&rules) {
			data := rules_rule(&rules, rule_index) or_continue
			rule := parsed_rule_try_parse(W, data, layout) or_continue
			budget_work(budget, parsed_rule_byte_len(&rule)) or_return
		}
	}
	return .None
}

// Calls `f` with each rule of each rule set present in `sets`, stopping
// with `ok` false at one that can't be read, and where `f` returns it.
//
// This builds digests only and charges no budget. Every caller runs
// `charge_rules` first, which pays for the same rules, so stopping early here
// never leaves a retained rule uncharged.
@(private = "file")
for_each_rule :: proc(
	$W: int,
	sets: ^Rule_Sets,
	layout: Rule_Layout,
	f: proc(rule: ^Parsed_Rule(W), data_: $D) -> (ok: bool, err: Exhausted),
	data_: D,
) -> (
	ok: bool,
	err: Exhausted,
) {
	for index in 0 ..< offsets_len(sets) {
		if offsets_is_null(sets, index) {
			continue
		}
		rules, readable := rule_set(sets, index, layout)
		if !readable {
			return false, .None
		}
		for rule_index in 0 ..< rules_len(&rules) {
			data, has_rule := rules_rule(&rules, rule_index)
			if !has_rule {
				return false, .None
			}
			rule, parsed := parsed_rule_try_parse(W, data, layout)
			if !parsed {
				return false, .None
			}
			going := f(&rule, data_) or_return
			if !going {
				return false, .None
			}
		}
	}
	return true, .None
}

// The digest of the first input class of each rule set's rules. Returns
// memory from `allocator`.
@(private = "file")
rule_set_digests :: proc(
	sets: ^Rule_Sets,
	layout: Rule_Layout,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	digests: []Rule_Set_Digest,
	err: Exhausted,
) {
	budget_work(budget, offsets_len(sets)) or_return
	budget_alloc(budget, Rule_Set_Digest, offsets_len(sets)) or_return
	digests = make([]Rule_Set_Digest, offsets_len(sets), allocator)
	for &digest, index in digests {
		if offsets_is_null(sets, index) {
			continue
		}
		rules, readable := rule_set(sets, index, layout)
		if !readable {
			digest = rule_set_digest_full()
			continue
		}
		if budget_work(budget, rules_len(&rules)) != .None {
			delete(digests, allocator)
			return nil, .Exhausted
		}
		for rule_index in 0 ..< rules_len(&rules) {
			value: u32
			data, ok := rules_rule(&rules, rule_index)
			if ok {
				value, ok = rule_first_input(CLASS, data, layout)
			}
			if !ok {
				digest = rule_set_digest_full()
				break
			}
			rule_set_digest_add(&digest, value)
		}
	}
	return digests, .None
}

@(private)
chain_context1_make :: proc(table: ^read_fonts.Chained_Sequence_Context_Format1) -> (value: Chain_Context1, ok: bool) {
	range := read_fonts.chained_sequence_context_format1_chained_seq_rule_set_offsets_byte_range(table)
	return Chain_Context1 {
			rule_sets = offsets_make(
				read_fonts.chained_sequence_context_format1_offset_data(table),
				range,
				int(CONTEXT_NARROW),
			),
			layout = Rule_Layout{chained = true, offset_width = CONTEXT_NARROW},
		},
		true
}

@(private)
chain_context1_make_wide :: proc(
	table: ^read_fonts.Chained_Sequence_Context_Format4,
) -> (
	value: Chain_Context1,
	ok: bool,
) {
	range := read_fonts.chained_sequence_context_format4_chained_seq_rule_set_offsets_byte_range(table)
	return Chain_Context1 {
			rule_sets = offsets_make(
				read_fonts.chained_sequence_context_format4_offset_data(table),
				range,
				int(CONTEXT_WIDE),
			),
			layout = Rule_Layout{chained = true, offset_width = CONTEXT_WIDE},
			wide_glyphs = true,
		},
		true
}

@(private)
chain_context1_from_plain :: proc(table: ^read_fonts.Sequence_Context_Format1) -> (value: Chain_Context1, ok: bool) {
	range := read_fonts.sequence_context_format1_seq_rule_set_offsets_byte_range(table)
	return Chain_Context1 {
			rule_sets = offsets_make(
				read_fonts.sequence_context_format1_offset_data(table),
				range,
				int(CONTEXT_NARROW),
			),
			layout = Rule_Layout{chained = false, offset_width = CONTEXT_NARROW},
		},
		true
}

@(private)
chain_context1_from_plain_wide :: proc(
	table: ^read_fonts.Sequence_Context_Format4,
) -> (
	value: Chain_Context1,
	ok: bool,
) {
	range := read_fonts.sequence_context_format4_seq_rule_set_offsets_byte_range(table)
	// Its rule sets keep 16-bit offsets to their rules.
	return Chain_Context1 {
			rule_sets = offsets_make(read_fonts.sequence_context_format4_offset_data(table), range, int(CONTEXT_WIDE)),
			layout = Rule_Layout{chained = false, offset_width = CONTEXT_NARROW},
			wide_glyphs = true,
		},
		true
}

@(private = "file")
chain_context1_rule_set :: proc(self: ^Chain_Context1, index: int) -> (rules: Rules, ok: bool) {
	return rule_set(&self.rule_sets, index, self.layout)
}

@(private)
chain_context1_apply :: proc(self: ^Chain_Context1, ctx: ^Apply_Context, index: u32) -> (ok: bool) {
	rules := chain_context1_rule_set(self, int(index)) or_return
	matchers := Chain_Matchers {
		backtrack = {call = match_glyph},
		input = {call = match_glyph},
		lookahead = {call = match_glyph},
	}
	if self.wide_glyphs {
		return apply_chain_rules(GLYPH24, ctx, &rules, &matchers, nil)
	}
	return apply_chain_rules(CLASS, ctx, &rules, &matchers, nil)
}

@(private)
chain_context1_would_apply :: proc(self: ^Chain_Context1, ctx: ^Would_Apply_Context, coverage: ^Coverage) -> bool {
	index := coverage_get(coverage, ctx.glyphs[0]) or_return
	rules := chain_context1_rule_set(self, int(index)) or_return
	if self.wide_glyphs {
		return would_apply_chain_rules(GLYPH24, ctx, &rules, nil)
	}
	return would_apply_chain_rules(CLASS, ctx, &rules, nil)
}

// impl(SubtableDigests)
@(private)
chain_context1_caches_coverage :: proc "contextless" ($T: typeid) -> bool where T == Chain_Context1 {
	return false
}

// impl(SubtableDigests)
@(private)
chain_context1_digest_second :: proc(self: ^Chain_Context1, budget: ^Budget) -> (digest: Set_Digest, err: Exhausted) {
	if self.wide_glyphs {
		return glyph_seconds(GLYPH24, &self.rule_sets, self.layout, budget)
	}
	return glyph_seconds(CLASS, &self.rule_sets, self.layout, budget)
}

// impl(SubtableDigests)
@(private)
chain_context1_cache_cost :: proc(self: ^Chain_Context1) -> u32 {
	return 0
}

// The glyphs that may follow the first one in a match of a glyph rule.
@(private = "file")
glyph_seconds :: proc(
	$W: int,
	sets: ^Rule_Sets,
	layout: Rule_Layout,
	budget: ^Budget,
) -> (
	digest: Set_Digest,
	err: Exhausted,
) {
	charge_rules(W, sets, layout, budget) or_return
	set: Set_Digest
	valid := for_each_rule(
		W,
		sets,
		layout,
		proc(rule: ^Parsed_Rule(W), set: ^Set_Digest) -> (ok: bool, err: Exhausted) {
			second, has_second := values_first(&rule.input)
			if !has_second {
				second, has_second = values_first(&rule.lookahead)
			}
			if !has_second {
				return false, .None
			}
			set_digest_add(set, second)
			return true, .None
		},
		&set,
	) or_return
	return set if valid else SET_DIGEST_FULL, .None
}

// Returns memory from `allocator`, as the three procs below do; free it with
// `chain_context2_destroy`.
@(private)
chain_context2_make :: proc(
	table: ^read_fonts.Chained_Sequence_Context_Format2,
	with_caches: bool,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	value: Chain_Context2,
	err: Exhausted,
) {
	range := read_fonts.chained_sequence_context_format2_chained_class_seq_rule_set_offsets_byte_range(table)
	return chain_context2_from_parts(
		class_def_make(read_fonts.chained_sequence_context_format2_backtrack_class_def(table)),
		class_def_make(read_fonts.chained_sequence_context_format2_input_class_def(table)),
		class_def_make(read_fonts.chained_sequence_context_format2_lookahead_class_def(table)),
		offsets_make(read_fonts.chained_sequence_context_format2_offset_data(table), range, int(CONTEXT_NARROW)),
		Rule_Layout{chained = true, offset_width = CONTEXT_NARROW},
		with_caches,
		budget,
		allocator,
	)
}

@(private)
chain_context2_make_wide :: proc(
	table: ^read_fonts.Chained_Sequence_Context_Format5,
	with_caches: bool,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	value: Chain_Context2,
	err: Exhausted,
) {
	range := read_fonts.chained_sequence_context_format5_chained_class_seq_rule_set_offsets_byte_range(table)
	return chain_context2_from_parts(
		class_def_make(read_fonts.chained_sequence_context_format5_backtrack_class_def(table)),
		class_def_make(read_fonts.chained_sequence_context_format5_input_class_def(table)),
		class_def_make(read_fonts.chained_sequence_context_format5_lookahead_class_def(table)),
		offsets_make(read_fonts.chained_sequence_context_format5_offset_data(table), range, int(CONTEXT_WIDE)),
		Rule_Layout{chained = true, offset_width = CONTEXT_WIDE},
		with_caches,
		budget,
		allocator,
	)
}

@(private)
chain_context2_from_plain :: proc(
	table: ^read_fonts.Sequence_Context_Format2,
	with_caches: bool,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	value: Chain_Context2,
	err: Exhausted,
) {
	range := read_fonts.sequence_context_format2_class_seq_rule_set_offsets_byte_range(table)
	return chain_context2_from_parts(
		nil,
		class_def_make(read_fonts.sequence_context_format2_class_def(table)),
		nil,
		offsets_make(read_fonts.sequence_context_format2_offset_data(table), range, int(CONTEXT_NARROW)),
		Rule_Layout{chained = false, offset_width = CONTEXT_NARROW},
		with_caches,
		budget,
		allocator,
	)
}

@(private)
chain_context2_from_plain_wide :: proc(
	table: ^read_fonts.Sequence_Context_Format5,
	with_caches: bool,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	value: Chain_Context2,
	err: Exhausted,
) {
	range := read_fonts.sequence_context_format5_class_seq_rule_set_offsets_byte_range(table)
	return chain_context2_from_parts(
		nil,
		class_def_make(read_fonts.sequence_context_format5_class_def(table)),
		nil,
		offsets_make(read_fonts.sequence_context_format5_offset_data(table), range, int(CONTEXT_WIDE)),
		Rule_Layout{chained = false, offset_width = CONTEXT_WIDE},
		with_caches,
		budget,
		allocator,
	)
}

@(private = "file")
chain_context2_from_parts :: proc(
	backtrack: Class_Def,
	input: Class_Def,
	lookahead: Class_Def,
	rule_sets: Rule_Sets,
	layout: Rule_Layout,
	with_caches: bool,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	value: Chain_Context2,
	err: Exhausted,
) {
	rule_sets := rule_sets
	if with_caches {
		budget_alloc(budget, Chain_Class_Caches, 1) or_return
	}
	// Before the caches, so that a failure has nothing to free.
	digests := rule_set_digests(&rule_sets, layout, budget, allocator) or_return
	class_caches: ^Chain_Class_Caches
	if with_caches {
		class_caches = new_clone(
			Chain_Class_Caches{input = cache_empty(16, 8, 256), lookahead = cache_empty(16, 8, 256)},
			allocator,
		)
	}
	return Chain_Context2 {
			backtrack = backtrack,
			input = input,
			lookahead = lookahead,
			class_caches = class_caches,
			rule_set_digests = digests,
			rule_sets = rule_sets,
			layout = layout,
		},
		.None
}

@(private = "file")
chain_context2_rule_set :: proc(self: ^Chain_Context2, index: int) -> (rules: Rules, ok: bool) {
	return rule_set(&self.rule_sets, index, self.layout)
}

// The input class of a glyph, kept in its syllable byte if
// `class_cache` is set.
@(private = "file")
chain_context2_input_class :: #force_inline proc(self: ^Chain_Context2, info: ^Glyph_Info, class_cache: bool) -> u32 {
	if !class_cache {
		return chain_context2_mapped_input_class(self, glyph_info_as_glyph(info))
	}
	if self.layout.chained {
		// The lookahead class takes the low nibble.
		return syllable_slot_class(SYLLABLE_SLOT_HIGH, &self.input, info)
	}
	return syllable_slot_class(SYLLABLE_SLOT_FULL, &self.input, info)
}

@(private = "file")
chain_context2_lookahead_class :: #force_inline proc(
	self: ^Chain_Context2,
	info: ^Glyph_Info,
	class_cache: bool,
) -> u32 {
	if class_cache {
		return syllable_slot_class(SYLLABLE_SLOT_LOW, &self.lookahead, info)
	}
	return chain_context2_mapped_lookahead_class(self, glyph_info_as_glyph(info))
}

// The mapping-cache paths stay out of line so that the syllable-byte
// reads inline into the matchers.
@(private = "file")
chain_context2_mapped_input_class :: #force_no_inline proc(self: ^Chain_Context2, gid: font_types.Glyph_Id) -> u32 {
	cache := &self.class_caches.input if self.class_caches != nil else nil
	return cached_class(&self.input, gid, cache)
}

@(private = "file")
chain_context2_mapped_lookahead_class :: #force_no_inline proc(
	self: ^Chain_Context2,
	gid: font_types.Glyph_Id,
) -> u32 {
	cache := &self.class_caches.lookahead if self.class_caches != nil else nil
	return cached_class(&self.lookahead, gid, cache)
}

// Applies, keeping glyph classes in the syllable byte if `class_cache`
// is set, and in the subtable's mapping caches otherwise.
@(private)
chain_context2_apply :: #force_no_inline proc(
	self: ^Chain_Context2,
	ctx: ^Apply_Context,
	_index: u32,
	class_cache: bool,
) -> (
	ok: bool,
) {
	Env :: struct {
		self:        ^Chain_Context2,
		class_cache: bool,
	}

	if ctx.buffer.idx >= len(ctx.buffer.info) {
		return false
	}
	index := int(chain_context2_input_class(self, &ctx.buffer.info[ctx.buffer.idx], class_cache))
	env := Env{self, class_cache}
	matchers := Chain_Matchers {
		backtrack = {env = &env, call = proc(env: rawptr, info: ^Glyph_Info, value: u32) -> bool {
				env := (^Env)(env)
				return class_def_get(&env.self.backtrack, glyph_info_as_glyph(info)) == value
			}},
		input = {env = &env, call = proc(env: rawptr, info: ^Glyph_Info, value: u32) -> bool {
				env := (^Env)(env)
				return chain_context2_input_class(env.self, info, env.class_cache) == value
			}},
		lookahead = {env = &env, call = proc(env: rawptr, info: ^Glyph_Info, value: u32) -> bool {
				env := (^Env)(env)
				return chain_context2_lookahead_class(env.self, info, env.class_cache) == value
			}},
		input_value = {env = &env, call = proc(env: rawptr, info: ^Glyph_Info) -> u32 {
				env := (^Env)(env)
				return chain_context2_input_class(env.self, info, env.class_cache)
			}},
	}
	rules := chain_context2_rule_set(self, index) or_return
	digest: Maybe(Rule_Set_Digest)
	if index < len(self.rule_set_digests) {
		digest = self.rule_set_digests[index]
	}
	return apply_chain_rules(CLASS, ctx, &rules, &matchers, digest)
}

@(private)
chain_context2_would_apply :: proc(self: ^Chain_Context2, ctx: ^Would_Apply_Context, _coverage: ^Coverage) -> bool {
	class := class_def_get(&self.input, ctx.glyphs[0])
	rules := chain_context2_rule_set(self, int(class)) or_return
	return would_apply_chain_rules(CLASS, ctx, &rules, &self.input)
}

// impl(SubtableDigests)
@(private)
chain_context2_caches_coverage :: proc "contextless" ($T: typeid) -> bool where T == Chain_Context2 {
	return true
}

// impl(SubtableDigests)
@(private)
chain_context2_digest_second :: proc(self: ^Chain_Context2, budget: ^Budget) -> (digest: Set_Digest, err: Exhausted) {
	Env :: struct {
		self:   ^Chain_Context2,
		digest: Set_Digest,
		budget: ^Budget,
	}

	// Charge the rules before any early return, so that none goes uncharged.
	charge_rules(CLASS, &self.rule_sets, self.layout, budget) or_return
	if class_def_is_none(&self.input) {
		return SET_DIGEST_FULL, .None
	}
	env := Env {
		self   = self,
		budget = budget,
	}
	valid := for_each_rule(
		CLASS,
		&self.rule_sets,
		self.layout,
		proc(rule: ^Parsed_Rule(CLASS), env: ^Env) -> (ok: bool, err: Exhausted) {
			if second, has_second := values_first(&rule.input); has_second {
				class_def_add_class_to(&env.self.input, &env.digest, second, env.budget) or_return
			} else {
				// A missing class definition puts every glyph in class 0.
				lookahead, has_lookahead := values_first(&rule.lookahead)
				if !has_lookahead || class_def_is_none(&env.self.lookahead) {
					return false, .None
				}
				class_def_add_class_to(&env.self.lookahead, &env.digest, lookahead, env.budget) or_return
			}
			return true, .None
		},
		&env,
	) or_return
	return env.digest if valid else SET_DIGEST_FULL, .None
}

// impl(SubtableDigests)
@(private)
chain_context2_cache_cost :: proc(self: ^Chain_Context2) -> u32 {
	return class_def_cost(&self.input) + class_def_cost(&self.lookahead)
}

// Returns memory from `allocator`, as the two procs below do; free it with
// `chain_context3_destroy`.
@(private)
chain_context3_make :: proc(
	table: ^read_fonts.Chained_Sequence_Context_Format3,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	value: Chain_Context3,
	err: Exhausted,
) {
	data := read_fonts.chained_sequence_context_format3_offset_data(table)
	narrow := int(CONTEXT_NARROW)
	records := read_fonts.chained_sequence_context_format3_seq_lookup_records(table)
	budget_work(budget, len(records) * size_of(read_fonts.Sequence_Lookup_Record)) or_return
	inputs := coverage_array_make(
		offsets_after_first(
			data,
			read_fonts.chained_sequence_context_format3_input_coverage_offsets_byte_range(table),
			narrow,
		),
		budget,
		allocator,
	) or_return
	defer if err != .None {
		coverage_array_destroy(&inputs, allocator)
	}
	backtrack := coverage_array_make(
		offsets_make(
			data,
			read_fonts.chained_sequence_context_format3_backtrack_coverage_offsets_byte_range(table),
			narrow,
		),
		budget,
		allocator,
	) or_return
	defer if err != .None {
		coverage_array_destroy(&backtrack, allocator)
	}
	lookahead := coverage_array_make(
		offsets_make(
			data,
			read_fonts.chained_sequence_context_format3_lookahead_coverage_offsets_byte_range(table),
			narrow,
		),
		budget,
		allocator,
	) or_return
	return Chain_Context3 {
			inputs = inputs,
			backtrack = backtrack,
			lookahead = lookahead,
			records = records,
			chained = true,
		},
		.None
}

@(private)
chain_context3_from_plain :: proc(
	table: ^read_fonts.Sequence_Context_Format3,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	value: Chain_Context3,
	err: Exhausted,
) {
	range := read_fonts.sequence_context_format3_coverage_offsets_byte_range(table)
	inputs := offsets_after_first(read_fonts.sequence_context_format3_offset_data(table), range, int(CONTEXT_NARROW))
	return chain_context3_from_plain_parts(
		inputs,
		read_fonts.sequence_context_format3_seq_lookup_records(table),
		budget,
		allocator,
	)
}

@(private)
chain_context3_from_plain_wide :: proc(
	table: ^read_fonts.Sequence_Context_Format6,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	value: Chain_Context3,
	err: Exhausted,
) {
	range := read_fonts.sequence_context_format6_coverage_offsets_byte_range(table)
	inputs := offsets_after_first(read_fonts.sequence_context_format6_offset_data(table), range, int(CONTEXT_WIDE))
	return chain_context3_from_plain_parts(
		inputs,
		read_fonts.sequence_context_format6_seq_lookup_records(table),
		budget,
		allocator,
	)
}

@(private = "file")
chain_context3_from_plain_parts :: proc(
	inputs: Offsets,
	records: []read_fonts.Sequence_Lookup_Record,
	budget: ^Budget,
	allocator := context.allocator,
) -> (
	value: Chain_Context3,
	err: Exhausted,
) {
	budget_work(budget, len(records) * size_of(read_fonts.Sequence_Lookup_Record)) or_return
	coverages := coverage_array_make(inputs, budget, allocator) or_return
	return Chain_Context3{inputs = coverages, records = records, chained = false}, .None
}

@(private)
chain_context3_apply :: proc(self: ^Chain_Context3, ctx: ^Apply_Context, _index: u32) -> (ok: bool) {
	end_index := ctx.buffer.idx
	match_end := 0
	input_matches := match_input(
		ctx,
		coverage_array_match_values(&self.inputs),
		covered_at_func(&self.inputs),
		&match_end,
		nil,
	) or_return
	if !self.chained {
		if !input_matches {
			buffer_unsafe_to_concat(ctx.buffer, ctx.buffer.idx, match_end)
			return false
		}
		buffer_unsafe_to_break(ctx.buffer, ctx.buffer.idx, match_end)
		apply_lookup(ctx, coverage_array_len(&self.inputs), match_end, self.records)
		return true
	}
	if input_matches {
		end_index = match_end
	}
	if !(input_matches &&
		   match_lookahead(
			   ctx,
			   coverage_array_match_values(&self.lookahead),
			   covered_at_func(&self.lookahead),
			   match_end,
			   &end_index,
		   )) {
		buffer_unsafe_to_concat(ctx.buffer, ctx.buffer.idx, end_index)
		return false
	}
	start_index := ctx.buffer.out_len
	if !match_backtrack(
		ctx,
		coverage_array_match_values(&self.backtrack),
		covered_at_func(&self.backtrack),
		&start_index,
	) {
		buffer_unsafe_to_concat_from_outbuffer(ctx.buffer, start_index, end_index)
		return false
	}
	buffer_unsafe_to_break_from_outbuffer(ctx.buffer, start_index, end_index)
	apply_lookup(ctx, coverage_array_len(&self.inputs), match_end, self.records)
	return true
}

@(private)
chain_context3_would_apply :: proc(self: ^Chain_Context3, ctx: ^Would_Apply_Context, _coverage: ^Coverage) -> bool {
	if ctx.zero_context && !(coverage_array_is_empty(&self.backtrack) && coverage_array_is_empty(&self.lookahead)) {
		return false
	}
	if len(ctx.glyphs) != coverage_array_len(&self.inputs) + 1 {
		return false
	}
	for glyph, index in ctx.glyphs[1:] {
		coverage := coverage_array_get(&self.inputs, index)
		if !coverage_covers(&coverage, glyph) {
			return false
		}
	}
	return true
}

// impl(SubtableDigests)
@(private)
chain_context3_caches_coverage :: proc "contextless" ($T: typeid) -> bool where T == Chain_Context3 {
	return false
}

// impl(SubtableDigests)
@(private)
chain_context3_digest_second :: proc(self: ^Chain_Context3, budget: ^Budget) -> (digest: Set_Digest, err: Exhausted) {
	coverage := coverage_array_get(&self.lookahead if coverage_array_is_empty(&self.inputs) else &self.inputs, 0)
	return coverage_digest(&coverage, budget)
}

// impl(SubtableDigests)
@(private)
chain_context3_cache_cost :: proc(self: ^Chain_Context3) -> u32 {
	return 0
}

// The class of the glyph, looked up with `class_def` the first time.
@(private = "file")
syllable_slot_class :: #force_inline proc(self: Syllable_Slot, class_def: ^Class_Def, info: ^Glyph_Info) -> u32 {
	cached := (glyph_info_syllable(info) >> self.shift) & self.unknown
	if cached < self.unknown {
		return u32(cached)
	}
	class := class_def_get(class_def, glyph_info_as_glyph(info))
	if class < u32(self.unknown) {
		mask := self.unknown << self.shift
		glyph_info_set_syllable(info, (glyph_info_syllable(info) &~ mask) | (u8(class) << self.shift))
	}
	return class
}

// Reads a rule set: a 16-bit count and the offsets to its rules.
@(private = "file")
rules_read :: proc(data: read_fonts.Font_Data, layout: Rule_Layout) -> (rules: Rules, ok: bool) {
	count := read_count(data, 0) or_return
	offsets := uints_at(data, 2, count, int(layout.offset_width)) or_return
	return Rules{data = data, offsets = offsets, layout = layout}, true
}

@(private = "file")
rules_len :: proc(self: ^Rules) -> int {
	return uints_len(&self.offsets)
}

// The data of rule `index`, if it holds at least the fixed fields of
// a rule, as reading the rule table would require.
@(private = "file")
rules_rule :: proc(self: ^Rules, index: int) -> (data: read_fonts.Font_Data, ok: bool) {
	// The extended rules have the same fixed fields.
	min_size := read_fonts.SEQUENCE_RULE_MIN_SIZE
	if self.layout.chained {
		min_size = read_fonts.CHAINED_SEQUENCE_RULE_MIN_SIZE
	}
	offset := uints_get(&self.offsets, index) or_return
	data = read_fonts.font_data_split_off(self.data, int(offset)) or_return
	return data, len(data.bytes) >= min_size
}

// Parses a rule; an unreadable one is empty.
@(private = "file")
parsed_rule_parse :: proc($W: int, data: read_fonts.Font_Data, layout: Rule_Layout) -> Parsed_Rule(W) {
	rule, ok := parsed_rule_try_parse(W, data, layout)
	if !ok {
		return {chained = layout.chained}
	}
	return rule
}

@(private = "file")
parsed_rule_try_parse :: proc(
	$W: int,
	data: read_fonts.Font_Data,
	layout: Rule_Layout,
) -> (
	rule: Parsed_Rule(W),
	ok: bool,
) {
	if layout.chained {
		return parsed_rule_try_chain(W, data)
	}
	return parsed_rule_try_plain(W, data)
}

// The lookup records of a rule, at `start..<end` of `data`; `ok` is false if
// they are out of bounds.
@(private = "file")
read_records :: #force_inline proc(
	data: read_fonts.Font_Data,
	start: int,
	end: int,
) -> (
	records: []read_fonts.Sequence_Lookup_Record,
	ok: bool,
) {
	array, err := read_fonts.font_data_read_array(
		data,
		read_fonts.Sequence_Lookup_Record,
		read_fonts.Range(int){start, end},
	)
	return array, err == nil
}

// Parses a sequence rule or class sequence rule.
@(private = "file")
parsed_rule_try_plain :: proc($W: int, data: read_fonts.Font_Data) -> (rule: Parsed_Rule(W), ok: bool) {
	glyph_count := read_count(data, 0) or_return
	record_count := read_count(data, 2) or_return
	input_end := 4 + max(glyph_count - 1, 0) * W
	records_end := input_end + record_count * size_of(read_fonts.Sequence_Lookup_Record)
	input := values_at(W, data, 4, max(glyph_count - 1, 0)) or_return
	records := read_records(data, input_end, records_end) or_return
	return Parsed_Rule(W){input = input, records = records}, true
}

// Parses a chained sequence rule or chained class sequence rule.
@(private = "file")
parsed_rule_try_chain :: proc($W: int, data: read_fonts.Font_Data) -> (rule: Parsed_Rule(W), ok: bool) {
	backtrack_count := read_count(data, 0) or_return
	backtrack_end := 2 + backtrack_count * W
	input_count := read_count(data, backtrack_end) or_return
	input_end := backtrack_end + 2 + max(input_count - 1, 0) * W
	lookahead_count := read_count(data, input_end) or_return
	lookahead_end := input_end + 2 + lookahead_count * W
	record_count := read_count(data, lookahead_end) or_return
	records_end := lookahead_end + 2 + record_count * size_of(read_fonts.Sequence_Lookup_Record)
	backtrack := values_at(W, data, 2, backtrack_count) or_return
	input := values_at(W, data, backtrack_end + 2, max(input_count - 1, 0)) or_return
	lookahead := values_at(W, data, input_end + 2, lookahead_count) or_return
	records := read_records(data, lookahead_end + 2, records_end) or_return
	return Parsed_Rule(W) {
			backtrack = backtrack,
			input = input,
			lookahead = lookahead,
			records = records,
			chained = true,
		},
		true
}

// The bytes of the rule, with its counts and lookup records: also of records
// whose sequence indices are out of range, which shaping skips and so never
// charges.
@(private = "file")
parsed_rule_byte_len :: proc(self: ^Parsed_Rule($W)) -> int {
	counts := 8 if self.chained else 4
	return(
		counts +
		(values_len(&self.backtrack) + values_len(&self.input) + values_len(&self.lookahead)) * W +
		len(self.records) * size_of(read_fonts.Sequence_Lookup_Record) \
	)
}

// Matches the input, lookahead and backtrack sequences in that order
// and applies the lookup records.
@(private = "file")
parsed_rule_apply :: proc(self: ^Parsed_Rule($W), ctx: ^Apply_Context, matchers: ^Chain_Matchers) -> (ok: bool) {
	if !ctx.buffer.successful {
		return false
	}
	end_index := ctx.buffer.idx
	match_end := 0
	matched := match_input(ctx, values_match_values(&self.input), matchers.input, &match_end, nil) or_return
	if !matched {
		if self.chained {
			buffer_unsafe_to_concat(ctx.buffer, ctx.buffer.idx, end_index)
		}
		return false
	}
	if !self.chained {
		buffer_unsafe_to_break(ctx.buffer, ctx.buffer.idx, match_end)
		apply_lookup(ctx, values_len(&self.input), match_end, self.records)
		return true
	}
	end_index = match_end
	if !match_lookahead(ctx, values_match_values(&self.lookahead), matchers.lookahead, match_end, &end_index) {
		buffer_unsafe_to_concat(ctx.buffer, ctx.buffer.idx, end_index)
		return false
	}
	start_index := ctx.buffer.out_len
	if !match_backtrack(ctx, values_match_values(&self.backtrack), matchers.backtrack, &start_index) {
		buffer_unsafe_to_concat_from_outbuffer(ctx.buffer, start_index, end_index)
		return false
	}
	buffer_unsafe_to_break_from_outbuffer(ctx.buffer, start_index, end_index)
	apply_lookup(ctx, values_len(&self.input), match_end, self.records)
	return true
}


// The first input value of a rule, after any backtrack: the second glyph
// of a match.
@(private = "file")
rule_first_input :: proc($W: int, data: read_fonts.Font_Data, layout: Rule_Layout) -> (value: u32, ok: bool) {
	probe := rule_probe_make(W, data, layout) or_return
	if probe.input_count <= 1 {
		return 0, false
	}
	return rule_probe_input(&probe, 0)
}

@(private = "file")
rule_probe_make :: proc($W: int, data: read_fonts.Font_Data, layout: Rule_Layout) -> (probe: Rule_Probe(W), ok: bool) {
	// A sequence rule's lookup count sits between its glyph count and its
	// input.
	count_pos, input_start := 0, 4
	if layout.chained {
		backtrack_count := read_count(data, 0) or_return
		count_pos = 2 + backtrack_count * W
		input_start = count_pos + 2
	}
	input_count := read_count(data, count_pos) or_return
	input_end := input_start + max(input_count - 1, 0) * W
	return Rule_Probe(W) {
			data = data,
			input_start = input_start,
			input_end = input_end,
			input_count = u16(input_count),
			chained = layout.chained,
		},
		true
}

// The length of the input sequence, including the first glyph.
@(private = "file")
rule_probe_input_len :: proc(self: ^Rule_Probe($W)) -> int {
	return max(int(self.input_count), 1)
}

@(private = "file")
rule_probe_input :: proc(self: ^Rule_Probe($W), index: int) -> (value: u32, ok: bool) {
	return read_be(W, self.data.bytes, self.input_start + index * W)
}

@(private = "file")
rule_probe_lookahead_len :: proc(self: ^Rule_Probe($W)) -> int {
	if !self.chained {
		return 0
	}
	count, _ := read_count(self.data, self.input_end)
	return count
}

@(private = "file")
rule_probe_lookahead :: proc(self: ^Rule_Probe($W), index: int) -> (value: u32, ok: bool) {
	return read_be(W, self.data.bytes, self.input_end + 2 + index * W)
}

// Whether the glyph at `idx` matches `value`; a glyph outside the buffer
// never matches.
@(private = "file")
matches_at :: proc(infos: []Glyph_Info, idx: int, value: u32, matches: Match_Func) -> bool {
	if idx >= len(infos) {
		return false
	}
	return matches.call(matches.env, &infos[idx], value)
}

// Finds the glyphs that rules are pre-matched against. The context
// iterator, unlike the input one, doesn't skip default ignorables.
// https://github.com/harfbuzz/harfbuzz/issues/4813
@(private = "file")
prematch :: #force_inline proc(
	ctx: ^Apply_Context,
	has_rules: bool,
	digest: Maybe(Rule_Set_Digest),
	matchers: ^Chain_Matchers,
) -> (
	found: Prematch,
	ok: bool,
) {
	iter := skipping_iterator_with_match_fn(ctx, true, {call = match_always})
	if !skipping_iterator_reset(&iter, iter.buffer.idx) {
		buffer_index_failed(iter.buffer)
	}
	unsafe_to1 := 0
	if !skipping_iterator_next(&iter, &unsafe_to1) {
		return Prematch_End{unsafe_to = unsafe_to1}, true
	}
	first := iter.buf_idx
	if first >= len(iter.buffer.info) {
		return {}, false
	}
	if skipping_iterator_may_skip(&iter, &iter.buffer.info[first]) != .No {
		return Prematch_Try_All{}, true
	}
	unsafe_to1 = first + 1
	if rules_digest, has_digest := digest.?; has_rules && has_digest && !rule_set_digest_is_full(rules_digest) {
		value := matchers.input_value.call(matchers.input_value.env, &iter.buffer.info[first])
		if !rule_set_digest_may_have(rules_digest, value) {
			buffer_unsafe_to_concat(iter.buffer, iter.buffer.idx, unsafe_to1)
			return Prematch_Rejected{}, true
		}
	}
	second: Maybe(int)
	unsafe_to2 := 0
	if skipping_iterator_next(&iter, nil) {
		index := iter.buf_idx
		if index >= len(iter.buffer.info) {
			return {}, false
		}
		if skipping_iterator_may_skip(&iter, &iter.buffer.info[index]) != .No {
			return Prematch_Try_All{}, true
		}
		second = index
		unsafe_to2 = index + 1
	}
	return Lookahead{first = first, unsafe_to1 = unsafe_to1, second = second, unsafe_to2 = unsafe_to2}, true
}

// Returns the index of the first rule after `index` whose first input
// isn't `first`. Rules are sorted by it, so the ones skipped would fail the
// same way; unreadable rules are skipped too.
@(private = "file")
skip_rules :: proc($W: int, rules: ^Rules, index: int, first: u32) -> int {
	index := index
	for {
		index += 1
		if index >= rules_len(rules) {
			return index
		}
		data := rules_rule(rules, index) or_continue
		if value, ok := rule_first_input(W, data, rules.layout); !ok || value != first {
			return index
		}
	}
}

// Marks the range a rule walk depended on, then returns its result.
@(private = "file")
finish_rules :: proc(ctx: ^Apply_Context, unsafe_to: Maybe(int), result: bool) -> (ok: bool) {
	if end, has_end := unsafe_to.?; has_end {
		buffer_unsafe_to_concat(ctx.buffer, ctx.buffer.idx, end)
	}
	return result
}

// Applies the first rule of a rule set that matches.
//
// Rules are pre-matched on the first two values after the current glyph,
// from the input and then the lookahead, which rejects most of them
// without parsing. HarfBuzz skips the pre-match for small rule sets; here
// it is faster at every size.
@(private = "file")
apply_chain_rules :: #force_no_inline proc(
	$W: int,
	ctx: ^Apply_Context,
	rules: ^Rules,
	matchers: ^Chain_Matchers,
	digest: Maybe(Rule_Set_Digest),
) -> (
	ok: bool,
) {
	lookahead: Lookahead
	switch found in prematch(ctx, rules_len(rules) != 0, digest, matchers) or_return {
	case Lookahead:
		lookahead = found
	case Prematch_Rejected:
		return false
	case Prematch_Try_All:
		for index in 0 ..< rules_len(rules) {
			data := rules_rule(rules, index) or_continue
			rule := parsed_rule_parse(W, data, rules.layout)
			if parsed_rule_apply(&rule, ctx, matchers) {
				return true
			}
		}
		return false
	case Prematch_End:
		// Only rules without further input or lookahead can match.
		unsafe_to: Maybe(int)
		for index in 0 ..< rules_len(rules) {
			data := rules_rule(rules, index) or_continue
			rule := parsed_rule_parse(W, data, rules.layout)
			if !values_is_empty(&rule.input) || !values_is_empty(&rule.lookahead) {
				unsafe_to = found.unsafe_to
			} else if parsed_rule_apply(&rule, ctx, matchers) {
				return finish_rules(ctx, unsafe_to, true)
			}
		}
		return finish_rules(ctx, unsafe_to, false)
	}
	unsafe_to: Maybe(int)
	index := 0
	for index < rules_len(rules) {
		data, readable := rules_rule(rules, index)
		if !readable {
			index += 1
			continue
		}
		probe, probed := rule_probe_make(W, data, rules.layout)
		if !probed {
			// An unreadable header parses as an empty rule.
			rule := parsed_rule_parse(W, data, rules.layout)
			if parsed_rule_apply(&rule, ctx, matchers) {
				return finish_rules(ctx, unsafe_to, true)
			}
			index += 1
			continue
		}
		// A rule with one input glyph is pre-matched on its lookahead.
		input_len := rule_probe_input_len(&probe)
		infos := ctx.buffer.info[:]
		first_matches := true
		if input_len > 1 {
			value, has_value := rule_probe_input(&probe, 0)
			first_matches = has_value && matches_at(infos, lookahead.first, value, matchers.input)
		} else if rule_probe_lookahead_len(&probe) != 0 {
			value, has_value := rule_probe_lookahead(&probe, 0)
			first_matches = has_value && matches_at(infos, lookahead.first, value, matchers.lookahead)
		}
		if !first_matches {
			if unsafe_to == nil {
				unsafe_to = lookahead.unsafe_to1
			}
			first: u32
			has_first := false
			if input_len > 1 {
				first, has_first = rule_probe_input(&probe, 0)
			}
			index = skip_rules(W, rules, index, first) if has_first else index + 1
			continue
		}
		second_matches := true
		if second, has_second := lookahead.second.?; has_second {
			if input_len > 2 {
				value, has_value := rule_probe_input(&probe, 1)
				second_matches = has_value && matches_at(infos, second, value, matchers.input)
			} else if rule_probe_lookahead_len(&probe) > 2 - input_len {
				value, has_value := rule_probe_lookahead(&probe, 2 - input_len)
				second_matches = has_value && matches_at(infos, second, value, matchers.lookahead)
			}
		}
		if !second_matches {
			unsafe_to = lookahead.unsafe_to2
		} else {
			rule := parsed_rule_parse(W, data, rules.layout)
			if parsed_rule_apply(&rule, ctx, matchers) {
				return finish_rules(ctx, unsafe_to, true)
			}
		}
		index += 1
	}
	return finish_rules(ctx, unsafe_to, false)
}

// Whether a rule of `rules` matches the glyphs of `ctx`. The rules may all alias
// one another, so the walk is charged to `ctx` before it runs.
@(private = "file")
would_apply_chain_rules :: proc($W: int, ctx: ^Would_Apply_Context, rules: ^Rules, input_classes: ^Class_Def) -> bool {
	if !would_apply_context_charge(ctx, rules_len(rules)) {
		return false
	}
	for index in 0 ..< rules_len(rules) {
		data := rules_rule(rules, index) or_continue
		rule := parsed_rule_try_parse(W, data, rules.layout) or_continue
		if (!ctx.zero_context || (values_is_empty(&rule.backtrack) && values_is_empty(&rule.lookahead))) &&
		   sequence_would_apply(ctx, &rule.input, input_classes) {
			return true
		}
	}
	return false
}

// Whether `input` matches the glyphs of `ctx` after the first.
@(private = "file")
sequence_would_apply :: proc(ctx: ^Would_Apply_Context, input: ^Values($W), classes: ^Class_Def) -> bool {
	if len(ctx.glyphs) != values_len(input) + 1 {
		return false
	}
	for glyph, index in ctx.glyphs[1:] {
		value, _ := values_get(input, index)
		glyph_value := class_def_get(classes, glyph) if classes != nil else u32(glyph)
		if glyph_value != value {
			return false
		}
	}
	return true
}

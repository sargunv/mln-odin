#+test
#+private file
package mln_third_party_harfrust

// The golden tests compare with results that another program, the oracle, wrote
// from the harfrust crate. The README.md of each directory of testdata/ says how
// its files are read. What a macOS font gives is in them as a SHA-256 only
// (`golden_expect_rest`).

import "base:runtime"
import "core:fmt"
import "core:log"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "mln:support"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Languages

@(test)
port__language__tests_language__new_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, ok := language_make("")
	testing.expect_value(t, ok, false)
}

@(test)
port__language__tests_language__new_basic :: proc(t: ^testing.T) {
	testkit.begin(t)
	lang, ok := language_make("en")
	defer language_destroy(&lang)
	testing.expect(t, ok)
	testing.expect_value(t, language_as_str(lang), "en")
	testing.expect_value(t, string(language_as_bytes(lang)), "en")
}

@(test)
port__language__tests_language__new_lowercases :: proc(t: ^testing.T) {
	testkit.begin(t)
	lang, ok := language_make("EN-US")
	defer language_destroy(&lang)
	testing.expect(t, ok)
	testing.expect_value(t, language_as_str(lang), "en-us")
	testing.expect_value(t, string(language_as_bytes(lang)), "en-us")
}

@(test)
port__language__tests_language__new_replaces_underscore :: proc(t: ^testing.T) {
	testkit.begin(t)
	lang, ok := language_make("en_US")
	defer language_destroy(&lang)
	testing.expect(t, ok)
	testing.expect_value(t, language_as_str(lang), "en-us")
	testing.expect_value(t, string(language_as_bytes(lang)), "en-us")
}

@(test)
port__language__tests_language__new_accepts_str :: proc(t: ^testing.T) {
	testkit.begin(t)
	lang, ok := language_make("zh-Hant")
	defer language_destroy(&lang)
	testing.expect(t, ok)
	testing.expect_value(t, language_as_str(lang), "zh-hant")
}

@(test)
port__language__tests_language__new_accepts_byte_slice :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes := []u8{'z', 'h', '-', 'H', 'a', 'n', 't'}
	lang, ok := language_make(string(bytes))
	defer language_destroy(&lang)
	testing.expect(t, ok)
	testing.expect_value(t, language_as_str(lang), "zh-hant")
}

@(test)
port__language__tests_language__new_accepts_byte_array :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes := [7]u8{'z', 'h', '-', 'H', 'a', 'n', 't'}
	lang, ok := language_make(string(bytes[:]))
	defer language_destroy(&lang)
	testing.expect(t, ok)
	testing.expect_value(t, language_as_str(lang), "zh-hant")
}

@(test)
port__language__tests_language__new_accepts_string :: proc(t: ^testing.T) {
	testkit.begin(t)
	owned := strings.clone("zh-Hant")
	defer delete(owned)
	lang, ok := language_make(owned)
	defer language_destroy(&lang)
	testing.expect(t, ok)
	testing.expect_value(t, language_as_str(lang), "zh-hant")
}

@(test)
port__language__tests_language__new_accepts_vec :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes := make([dynamic]u8)
	defer delete(bytes)
	append(&bytes, ..transmute([]u8)string("zh-Hant"))
	lang, ok := language_make(string(bytes[:]))
	defer language_destroy(&lang)
	testing.expect(t, ok)
	testing.expect_value(t, language_as_str(lang), "zh-hant")
}

// Features

// No bounds, included and excluded ones, a range starting past an excluded
// bound, an empty one, and bounds past `u32`.
@(test)
port__feature__new_clamps_its_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	check :: proc(t: ^testing.T, start, end: Range_Bound, want_start, want_end: u32, loc := #caller_location) {
		tag := font_types.Tag{'k', 'e', 'r', 'n'}
		feature := feature_make(tag, 7, start, end)
		testing.expect_value(t, feature, Feature{tag, 7, want_start, want_end}, loc = loc)
		global := want_start == 0 && want_end == max(u32)
		testing.expect_value(t, feature_is_global(&feature), global, loc = loc)
	}
	check(t, nil, nil, 0, max(u32))
	check(t, Range_Bound_Included(3), Range_Bound_Included(5), 3, 5)
	check(t, Range_Bound_Included(3), Range_Bound_Excluded(5), 3, 4)
	check(t, Range_Bound_Excluded(3), Range_Bound_Excluded(0), 4, 0)
	check(t, Range_Bound_Included(0), Range_Bound_Included(1 << 40), 0, max(u32))
	check(t, Range_Bound_Included(1 << 40), Range_Bound_Excluded(1 << 40), max(u32), max(u32))
	check(t, Range_Bound_Excluded(1 << 40), nil, max(u32), max(u32))
}

// Budgets

@(test)
port__budget__tests__allowances_are_independent_and_cannot_wrap :: proc(t: ^testing.T) {
	testkit.begin(t)
	budget := budget_make(3, 8)
	testing.expect_value(t, budget_work(&budget, 3), Exhausted.None)
	testing.expect_value(t, budget_work(&budget, 1), Exhausted.Exhausted)
	testing.expect_value(t, budget_alloc(&budget, u32, 2), Exhausted.None)
	testing.expect_value(t, budget_alloc(&budget, u32, 1), Exhausted.Exhausted)
	testing.expect_value(t, budget_alloc(&budget, u32, max(int)), Exhausted.Exhausted)
	work, bytes := budget_remaining(&budget)
	testing.expect_value(t, [2]int{work, bytes}, [2]int{0, 0})
}

@(test)
port__budget__tests__size_scaling_is_bounded :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		budget := budget_for_table_bytes(0)
		work, bytes := budget_remaining(&budget)
		testing.expect_value(t, [2]int{work, bytes}, [2]int{4 << 20, 4 << 20})
	}
	{
		budget := budget_for_table_bytes(max(int))
		work, bytes := budget_remaining(&budget)
		testing.expect_value(t, [2]int{work, bytes}, [2]int{128 << 20, 128 << 20})
	}
}

Concurrent_Builder :: struct {
	budget: ^Budget,
	spent:  int,
}

@(test)
port__budget__tests__concurrent_builders_share_the_allowance :: proc(t: ^testing.T) {
	testkit.begin(t)
	budget := budget_make(1000, 1000)
	builders: [8]Concurrent_Builder
	threads: [8]^thread.Thread
	for &builder, i in builders {
		builder.budget = &budget
		threads[i] = thread.create_and_start_with_data(&builder, proc(data: rawptr) {
			builder := (^Concurrent_Builder)(data)
			spent := 0
			for budget_work(builder.budget, 1) == .None {
				spent += 1
			}
			builder.spent = spent
		})
	}
	spent := 0
	for th, i in threads {
		thread.join(th)
		thread.destroy(th)
		spent += builders[i].spent
	}
	testing.expect_value(t, spent, 1000)
	work, bytes := budget_remaining(&budget)
	testing.expect_value(t, [2]int{work, bytes}, [2]int{0, 1000})
}

// Set digests

@(test)
port__set_digest__tests__test_single :: proc(t: ^testing.T) {
	testkit.begin(t)
	set := Set_Digest{}
	set_digest_add(&set, 2)
	testing.expect(t, set_digest_may_have(&set, 2))
}

@(test)
port__set_digest__tests__test_multiple_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	set := Set_Digest{}
	set_digest_add(&set, 2)
	set_digest_add(&set, 10)
	set_digest_add(&set, 300)
	set_digest_add(&set, 255)
	testing.expect(t, set_digest_may_have(&set, 2))
	testing.expect(t, set_digest_may_have(&set, 10))
	testing.expect(t, set_digest_may_have(&set, 255))
	testing.expect(t, set_digest_may_have(&set, 300))
}

@(test)
port__set_digest__tests__test_multiple_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	set := Set_Digest{}
	set_digest_add(&set, 245)
	set_digest_add(&set, 1060)
	set_digest_add(&set, 300)
	set_digest_add(&set, 599)
	testing.expect(t, set_digest_may_have(&set, 245))
	testing.expect(t, set_digest_may_have(&set, 1060))
	testing.expect(t, set_digest_may_have(&set, 300))
	testing.expect(t, set_digest_may_have(&set, 599))
}

@(test)
port__set_digest__tests__test_range_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	set := Set_Digest{}
	set_digest_add_range(&set, 10, 12)
	testing.expect(t, set_digest_may_have(&set, 10))
	testing.expect(t, set_digest_may_have(&set, 11))
	testing.expect(t, set_digest_may_have(&set, 12))
}

@(test)
port__set_digest__tests__test_range_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	set := Set_Digest{}
	set_digest_add_range(&set, 20, 15)
	set_digest_add_range(&set, 15, 20)
	for gid in u32(15) ..= 20 {
		testing.expect(t, set_digest_may_have(&set, gid))
	}
}

@(test)
port__set_digest__tests__test_range_3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	set := Set_Digest{}
	for i in u32(170) ..= 239 {
		set_digest_add(&set, i)
	}
	testing.expect(t, set_digest_may_have(&set, 200))
}

@(test)
port__set_digest__tests__test_complex :: proc(t: ^testing.T) {
	testkit.begin(t)
	set := Set_Digest{}
	set_digest_add_range(&set, 5670, 5675)
	set_digest_add(&set, 3)
	set_digest_add(&set, 8769)
	set_digest_add(&set, 10000)
	set_digest_add_range(&set, 3456, 3460)

	testing.expect(t, set_digest_may_have(&set, 3))
	testing.expect(t, set_digest_may_have(&set, 5670))
	testing.expect(t, set_digest_may_have(&set, 5675))
	testing.expect(t, set_digest_may_have(&set, 8769))
	testing.expect(t, set_digest_may_have(&set, 10000))
	testing.expect(t, set_digest_may_have(&set, 3456))
	testing.expect(t, set_digest_may_have(&set, 3460))
}

@(test)
port__set_digest__tests__test_intersect :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := Set_Digest{}
	b := Set_Digest{}

	set_digest_add(&a, 123)
	set_digest_add(&b, 456)
	testing.expect(t, !set_digest_may_intersect(&a, &b))

	set_digest_add(&b, 123)
	testing.expect(t, set_digest_may_intersect(&a, &b))
}

// Buffers

@(test)
port__buffer__tests__next_syllable_is_bounded :: proc(t: ^testing.T) {
	testkit.begin(t)
	buffer := buffer_make()
	defer buffer_destroy(&buffer)
	resize(&buffer.info, MAX_SYLLABLE_LENGTH + 1)
	buffer.len = len(buffer.info)
	for &info in buffer.info {
		glyph_info_set_syllable(&info, 1)
	}

	testing.expect_value(t, buffer_next_syllable(&buffer, 0), MAX_SYLLABLE_LENGTH)
	testing.expect_value(t, buffer_next_syllable(&buffer, MAX_SYLLABLE_LENGTH), buffer.len)
}

// Buffer operations, golden (testdata/buffer-01/README.md)

// The rows of a buffer-01 golden, in the temp allocator.
buffer_rows :: proc(t: ^testing.T, name: string, count: int) -> [][]string {
	context.allocator = context.temp_allocator
	data: []u8
	rows, _ := golden_rows(t, name, &data)
	testing.expectf(t, len(rows) == count, "%s: %d rows, want %d", name, len(rows), count)
	return rows
}

// FNV-1a over little-endian words, folded to 32 bits.
buffer_hash_words :: proc(hash_: ^u64, words: ..u32) {
	for word in words {
		for shift in ([4]uint{0, 8, 16, 24}) {
			hash_^ = (hash_^ ~ u64(u8(word >> shift))) * FNV_PRIME
		}
	}
}

buffer_hash_finish :: proc(hash_: u64) -> u32 {
	return u32((hash_ ~ (hash_ >> 32)) & u64(max(u32)))
}

// A hash of everything the buffer keeps, the slack of both arrays included.
buffer_state_hash :: proc(buffer: ^Buffer) -> u32 {
	h := FNV_OFFSET
	buffer_hash_words(
		&h,
		u32(buffer.successful),
		u32(buffer.have_output),
		u32(buffer.have_separate_output),
		u32(buffer.have_positions),
	)
	buffer_hash_words(&h, u32(buffer.idx), u32(buffer.len), u32(buffer.out_len))
	buffer_hash_words(&h, u32(len(buffer.info)), u32(len(buffer.pos)), u32(buffer.max_len))
	buffer_hash_words(&h, u32(buffer.max_ops), u32(buffer.serial), u32(buffer.allocated_var_bits))
	buffer_hash_words(&h, u32(buffer_backtrack_len(buffer)), u32(buffer_lookahead_len(buffer)))
	for i in 0 ..< 2 {
		info := buffer_cur(buffer, i)
		assert(info == buffer_cur(buffer, i))
		buffer_hash_words(&h, info.glyph_id if info != nil else max(u32))
	}
	prev := buffer_prev(buffer)
	assert(prev == buffer_prev(buffer))
	buffer_hash_words(&h, prev.glyph_id if prev != nil else max(u32))
	for info in buffer.info {
		buffer_hash_words(&h, info.glyph_id, info.mask, info.cluster, info.vars[0], info.vars[1])
	}
	for pos in buffer.pos {
		buffer_hash_words(&h, u32(pos.x_advance), u32(pos.y_advance), u32(pos.x_offset), u32(pos.y_offset), pos.var)
	}
	return buffer_hash_finish(h)
}

// The variables that operations.tsv names by index.
@(rodata)
buffer_shapes := [14]Buffer_Var_Shape {
	{width = 1, var_index = 1, index = 0},
	{width = 1, var_index = 1, index = 1},
	{width = 1, var_index = 1, index = 2},
	{width = 1, var_index = 1, index = 3},
	{width = 1, var_index = 2, index = 0},
	{width = 1, var_index = 2, index = 1},
	{width = 1, var_index = 2, index = 2},
	{width = 1, var_index = 2, index = 3},
	{width = 2, var_index = 1, index = 0},
	{width = 2, var_index = 1, index = 1},
	{width = 2, var_index = 2, index = 0},
	{width = 2, var_index = 2, index = 1},
	{width = 4, var_index = 1, index = 0},
	{width = 4, var_index = 2, index = 0},
}

// Runs one operation of operations.tsv; its result as the oracle writes it.
buffer_step :: proc(t: ^testing.T, buffer: ^Buffer, operation: string) -> string {
	context.allocator = context.temp_allocator
	fields := strings.split(operation, ",")
	name := fields[0]
	// The numeric arguments, and a range's optional bounds.
	args := make([]int, len(fields))
	bounds := make([]Maybe(int), len(fields))
	for field, i in fields[1:] {
		if field != "-" {
			args[i] = golden_int(t, field)
			bounds[i] = args[i]
		}
	}
	flag :: proc(b: bool) -> string {
		return "1" if b else "0"
	}
	switch name {
	case "next_glyph":
		buffer_next_glyph(buffer)
	case "next_glyphs":
		buffer_next_glyphs(buffer, args[0])
	case "skip_glyph":
		buffer_skip_glyph(buffer)
	case "replace_glyph":
		buffer_replace_glyph(buffer, u32(args[0]))
	case "replace_glyphs":
		glyphs := make([]u32, len(fields) - 2)
		for &g, i in glyphs {
			g = u32(args[i + 1])
		}
		buffer_replace_glyphs(buffer, args[0], len(glyphs), glyphs)
	case "output_glyph":
		buffer_output_glyph(buffer, u32(args[0]))
	case "output_info":
		buffer_output_info(buffer, {glyph_id = u32(args[0]), mask = u32(args[1]), cluster = u32(args[2])})
	case "copy_glyph":
		buffer_copy_glyph(buffer)
	case "move_to":
		return flag(buffer_move_to(buffer, args[0]))
	case "delete_glyph":
		buffer_delete_glyph(buffer)
	case "merge_clusters":
		buffer_merge_clusters(buffer, args[0], args[1])
	case "merge_grapheme_clusters":
		buffer_merge_grapheme_clusters(buffer, args[0], args[1])
	case "merge_out_clusters":
		buffer_merge_out_clusters(buffer, args[0], args[1])
	case "merge_out_grapheme_clusters":
		buffer_merge_out_grapheme_clusters(buffer, args[0], args[1])
	case "unsafe_to_break":
		buffer_unsafe_to_break(buffer, bounds[0], bounds[1])
	case "unsafe_to_concat":
		buffer_unsafe_to_concat(buffer, bounds[0], bounds[1])
	case "safe_to_insert_tatweel":
		buffer_safe_to_insert_tatweel(buffer, bounds[0], bounds[1])
	case "unsafe_to_break_from_outbuffer":
		buffer_unsafe_to_break_from_outbuffer(buffer, bounds[0], bounds[1])
	case "unsafe_to_concat_from_outbuffer":
		buffer_unsafe_to_concat_from_outbuffer(buffer, bounds[0], bounds[1])
	case "sync":
		return flag(buffer_sync(buffer))
	case "clear_output":
		buffer_clear_output(buffer)
	case "clear_positions":
		buffer_clear_positions(buffer)
		for &pos, i in buffer.pos {
			pos.x_advance = i32(i) + 1
			glyph_position_set_attach_chain(&pos, i16(-i))
			glyph_position_set_attach_type(&pos, 2)
		}
	case "reverse":
		buffer_reverse(buffer)
	case "reverse_range":
		buffer_reverse_range(buffer, args[0], args[1])
	case "reverse_clusters":
		buffer_reverse_groups(buffer, proc(a, b: ^Glyph_Info) -> bool {return a.cluster == b.cluster}, args[0] == 1)
	case "reverse_groups":
		buffer_reverse_groups(buffer, proc(_, b: ^Glyph_Info) -> bool {return b.glyph_id & 1 == 1}, args[0] == 1)
	case "delete_glyphs_inplace":
		buffer_delete_glyphs_inplace(buffer, proc(info: ^Glyph_Info) -> bool {return info.glyph_id % 3 == 0})
		buffer.idx = min(buffer.idx, buffer.len)
	case "sort":
		buffer_sort(buffer, args[0], args[1], proc(a, b: ^Glyph_Info) -> bool {return a.glyph_id > b.glyph_id})
	case "set_masks":
		order: Maybe(Cluster_Order)
		buffer_set_masks(buffer, u32(args[0]), u32(args[1]), u32(args[2]), u32(args[3]), &order)
	case "enter":
		buffer.scratch_flags = transmute(Scratch_Flags)max(u32)
		buffer_enter(buffer)
		return fmt.tprint(transmute(u32)buffer.scratch_flags)
	case "leave":
		buffer_leave(buffer)
	case "allocate_lig_id":
		buffer.serial = u8(args[0])
		return fmt.tprint(buffer_allocate_lig_id(buffer))
	case "update_sets":
		buffer_update_digest(buffer)
		buffer_update_glyph_set(buffer)
		h := FNV_OFFSET
		for g in u32(0) ..< 64 {
			buffer_hash_words(&h, u32(set_digest_may_have(&buffer.digest, g)))
		}
		for g in u32(0) ..< 64 {
			if read_fonts.u32_set_contains(&buffer.glyph_set, g) {
				buffer_hash_words(&h, g)
			}
		}
		buffer_hash_words(&h, u32(buffer.glyph_set.length))
		return fmt.tprintf("%x", buffer_hash_finish(h))
	case "ensure":
		return flag(buffer_ensure(buffer, args[0]))
	case "groups":
		groups := make([dynamic]string)
		count := buffer.len
		for start, end := 0, 0; start < count; start = end {
			end = buffer_next_cluster(buffer, start)
			append(&groups, fmt.tprintf("%d-%d", start, end))
		}
		for start, end := 0, 0; start < buffer.len; start = end {
			end = buffer_next_syllable(buffer, start)
			append(&groups, fmt.tprintf("%d/%d", start, end))
		}
		for start, end := 0, 0; start < count; start = end {
			end = buffer_group_end(buffer, start, proc(a, b: ^Glyph_Info) -> bool {return a.mask == b.mask})
			append(&groups, fmt.tprintf("%d+%d", start, end))
		}
		return strings.join(groups[:], ",") if len(groups) > 0 else "-"
	case "try_allocate_var":
		return flag(buffer_try_allocate_var(buffer, buffer_shapes[args[0]]))
	case "deallocate_var":
		// Freed, taken by the asserting twin and freed again.
		buffer_assert_var(buffer, buffer_shapes[args[0]])
		buffer_deallocate_var(buffer, buffer_shapes[args[0]])
		buffer_allocate_var(buffer, buffer_shapes[args[0]])
		buffer_deallocate_var(buffer, buffer_shapes[args[0]])
	case:
		testing.expectf(t, false, "unknown operation %q", operation)
	}
	return "-"
}

@(test)
port__buffer__golden_operations :: proc(t: ^testing.T) {
	testkit.begin(t)
	for row, case_ in buffer_rows(t, "buffer-01/operations.tsv", 450) {
		buffer := buffer_make()
		defer buffer_destroy(&buffer)
		buffer.cluster_level = u32(golden_int(t, row[0]))
		buffer.flags = transmute(Buffer_Flags)u32(golden_int(t, row[1]))
		infos := parse_infos(t, row[4])
		append(&buffer.info, ..infos)
		resize(&buffer.pos, len(infos))
		buffer.len = len(infos)
		buffer.max_len = golden_int(t, row[2])
		buffer.max_ops = i32(golden_int(t, row[3]))
		for step, i in strings.split(row[5], " ", context.temp_allocator) {
			parts := strings.split(step, "=", context.temp_allocator)
			result := buffer_step(t, &buffer, parts[0])
			hash_ := buffer_state_hash(&buffer)
			if result != parts[1] || hash_ != parse_hex(t, parts[2]) {
				b := strings.builder_make(context.temp_allocator)
				infos_text(&b, buffer.info[:])
				testing.expectf(
					t,
					false,
					"case %d, step %d, %s: got %s, state %x; idx %d, len %d, out_len %d, infos %s",
					case_,
					i,
					step,
					result,
					hash_,
					buffer.idx,
					buffer.len,
					buffer.out_len,
					strings.to_string(b),
				)
				break
			}
		}
	}
}

@(test)
port__buffer__golden_leaf :: proc(t: ^testing.T) {
	testkit.begin(t)
	for row in buffer_rows(t, "buffer-01/leaf.tsv", 314) {
		got: string
		switch row[0] {
		case "shape":
			shape := Buffer_Var_Shape {
				width     = u8(golden_int(t, row[1])),
				var_index = u8(golden_int(t, row[2])),
				index     = u8(golden_int(t, row[3])),
			}
			got = fmt.tprintf("%d %d %d", buffer_var_shape_start(shape), shape.width, buffer_var_shape_bits(shape))
		case "glyph":
			info := Glyph_Info {
				glyph_id = u32(golden_int(t, row[1])),
			}
			testing.expect_value(t, fmt.tprint(u32(glyph_info_as_glyph(&info))), row[2])
			testing.expect_value(t, fmt.tprint(info.glyph_id), row[4])
			gid16, ok := glyph_info_as_gid16(&info)
			testing.expect_value(t, fmt.tprint(u16(gid16)) if ok else "-", row[3])
			continue
		case "attach":
			pos := Glyph_Position {
				var = parse_hex(t, row[1]),
			}
			chain, kind := glyph_position_attach_chain(&pos), glyph_position_attach_type(&pos)
			glyph_position_set_attach_chain(&pos, i16(golden_int(t, row[2])))
			middle := pos.var
			glyph_position_set_attach_type(&pos, u8(golden_int(t, row[3])))
			got = fmt.tprintf("%d %d %x %x", chain, kind, middle, pos.var)
		case "unhide":
			infos := [1]Glyph_Info{{vars = {0x0102_0304, parse_hex(t, row[1])}}}
			glyph_info_unhide(&infos[0])
			b := strings.builder_make(context.temp_allocator)
			infos_text(&b, infos[:])
			got = strings.to_string(b)
		case "props":
			// port__buffer__golden_unicode_props
			continue
		}
		testing.expect_value(t, got, row[len(row) - 1])
	}
}

// `buffer_clear` drops the contents, and what shaping learned of them, but
// keeps how the buffer is configured.
@(test)
port__buffer__clear_keeps_the_configuration :: proc(t: ^testing.T) {
	testkit.begin(t)
	buffer := buffer_make()
	defer buffer_destroy(&buffer)
	buffer_push(&buffer, 'a', 0)
	buffer_set_direction(&buffer, .Right_To_Left)
	buffer_set_script(&buffer, SCRIPT_ARABIC)
	for tag in ([2]string{"ar", "fa"}) {
		// The second frees the first.
		language, ok := language_make(tag)
		testing.expect(t, ok)
		buffer_set_language(&buffer, language)
	}
	buffer.successful = false
	buffer.have_output = true
	buffer.have_separate_output = true
	buffer.have_positions = true
	buffer.idx = 1
	buffer.out_len = 1
	buffer.context_ = {{0 = 'b'}, {1 = 'c'}}
	buffer.context_len = {1, 2}
	buffer.serial = 9
	buffer.scratch_flags = {.Has_CGJ}
	buffer.flags = {.Produce_Unsafe_To_Concat}
	buffer.cluster_level = HB_BUFFER_CLUSTER_LEVEL_CHARACTERS
	buffer.invisible = font_types.Glyph_Id(7)
	buffer.not_found_variation_selector = 8

	buffer_clear(&buffer)
	testing.expect_value(t, buffer.content_type, nil)
	testing.expect_value(t, buffer.direction, Direction.Invalid)
	testing.expect_value(t, buffer.script, nil)
	testing.expect_value(t, buffer.language, nil)
	testing.expect_value(t, buffer.successful, true)
	testing.expect_value(t, buffer.have_output, false)
	testing.expect_value(t, buffer.have_separate_output, false)
	testing.expect_value(t, buffer.have_positions, false)
	testing.expect_value(t, buffer.idx, 0)
	testing.expect_value(t, buffer.len, 0)
	testing.expect_value(t, buffer.out_len, 0)
	testing.expect_value(t, len(buffer.info), 0)
	testing.expect_value(t, len(buffer.pos), 0)
	testing.expect_value(t, buffer.context_, [2][CONTEXT_LENGTH]Codepoint{})
	testing.expect_value(t, buffer.context_len, [2]int{0, 0})
	testing.expect_value(t, buffer.serial, 0)
	testing.expect_value(t, buffer.scratch_flags, Scratch_Flags{})

	testing.expect_value(t, buffer.flags, Buffer_Flags{.Produce_Unsafe_To_Concat})
	testing.expect_value(t, buffer.cluster_level, HB_BUFFER_CLUSTER_LEVEL_CHARACTERS)
	testing.expect_value(t, buffer.invisible, font_types.Glyph_Id(7))
	testing.expect_value(t, buffer.not_found_variation_selector, 8)
}

@(test)
port__buffer__golden_unicode_props :: proc(t: ^testing.T) {
	testkit.begin(t)
	blocks := 0
	for row in buffer_rows(t, "buffer-01/leaf.tsv", 314) {
		if row[0] != "props" {
			continue
		}
		blocks += 1
		block := parse_hex(t, row[1])
		h := FNV_OFFSET
		for u in block << 12 ..< (block + 1) << 12 {
			info := Glyph_Info {
				glyph_id = u,
				vars     = {7, 0x5555_5555},
			}
			scratch_flags := Scratch_Flags{}
			glyph_info_init_unicode_props(&info, &scratch_flags)
			buffer_hash_words(&h, info.vars[0], info.vars[1], transmute(u32)scratch_flags)
		}
		testing.expectf(
			t,
			buffer_hash_finish(h) == parse_hex(t, row[2]),
			"code points %x000..=%xfff differ",
			block,
			block,
		)
	}
	testing.expect_value(t, blocks, 0x110)
}

// Shaper fonts

@(test)
port__shaper_font__tests__extents_scale_from_corners_like_harfbuzz :: proc(t: ^testing.T) {
	testkit.begin(t)
	// HarfBuzz scales corners in floating point, rounds each of them
	// outward, and then derives width/height from them.
	Case :: struct {
		scale: [2]i32,
		want:  Glyph_Extents,
	}
	for c_ in ([]Case{{{1500, 1500}, {1, 6, 5, -5}}, {{-1500, 1500}, {-1, 6, -5, -5}}, {{1500, -1500}, {1, -6, 5, 5}}, {{-1500, -1500}, {-1, -6, -5, 5}}, {{0, 1500}, {0, 6, 0, -5}}, {{1500, 0}, {1, 0, 5, 0}}, {{0, 0}, {}}}) {
		scale := scale_make(c_.scale, 1000)
		scaled := scale_extents(&scale, Glyph_Extents{1, 4, 3, -3})
		testing.expectf(t, scaled == c_.want, "scale %v: got %v, want %v", c_.scale, scaled, c_.want)
	}
}

@(test)
port__shaper_font__tests__full_range_extents_saturate :: proc(t: ^testing.T) {
	testkit.begin(t)
	extents := Glyph_Extents {
		x_bearing = max(i32),
		y_bearing = min(i32),
		width     = max(i32),
		height    = min(i32),
	}

	scale := SCALE_DEFAULT
	scaled := scale_extents(&scale, extents)
	testing.expect_value(t, scaled.x_bearing, max(i32))
	testing.expect_value(t, scaled.y_bearing, min(i32))
	testing.expect_value(t, scaled.width, max(i32))
	testing.expect_value(t, scaled.height, min(i32))
}

// A font of ROBOTO_REGULAR's tables, given one at a time by a function that
// counts the requests for `tag` (any tag for nil) in `loads`, and those for
// `tag2` in `loads2`. The tests below ask on their own thread only.
Counted_Tables_Env :: struct {
	tag, tag2:     Maybe(font_types.Tag),
	loads, loads2: ^int, // Borrowed: valid until the font is destroyed.
}

counted_table :: proc(env: rawptr, tag: font_types.Tag) -> (blob: read_fonts.Blob, ok: bool) {
	e := (^Counted_Tables_Env)(env)
	if e.tag == nil || tag == e.tag.? {
		e.loads^ += 1
	} else if e.tag2 != nil && tag == e.tag2.? {
		e.loads2^ += 1
	}
	source, err := read_fonts.font_ref_make(ROBOTO_REGULAR)
	if err != nil {
		return {}, false
	}
	data := read_fonts.font_ref_data_for_tag(&source, tag) or_return
	return read_fonts.blob_from_dynamic(slice.clone_to_dynamic(data.bytes)), true
}

// Free it with `read_fonts.font_destroy`.
counted_font :: proc(t: ^testing.T, env: Counted_Tables_Env, loc := #caller_location) -> read_fonts.Font {
	font, ok := read_fonts.font_make(
		read_fonts.source_from_arc(support.arc_closure_create(env, read_fonts.Table_Fn(counted_table))),
		0,
	)
	testing.expect(t, ok, "not a font", loc = loc)
	return font
}

@(test)
port__shaper_font__tests__cached_table_disposition_skips_missing_tables :: proc(t: ^testing.T) {
	testkit.begin(t)
	loads := 0
	font := counted_font(t, {loads = &loads})
	defer read_fonts.font_destroy(&font)
	cache := layout_cache_make(&font)
	defer layout_cache_destroy(&cache)

	loads = 0
	ot_data := ot_data_make(&cache.ot, nil, read_fonts.Selected_Feature_Variations{})
	aat_data := aat_data_make(&cache.aat)

	_, has_gsub := ot_data_gsub(&ot_data)
	testing.expect(t, has_gsub)
	_, has_gpos := ot_data_gpos(&ot_data)
	testing.expect(t, has_gpos)
	testing.expect(t, ot_data_has_glyph_classes(&ot_data))
	testing.expect(t, aat_data.tables.morx == nil)
	testing.expect(t, aat_data.tables.mort == nil)
	testing.expect(t, aat_data.tables.ankr == nil)
	testing.expect(t, aat_data.tables.kern == nil)
	testing.expect(t, aat_data.tables.kerx == nil)
	testing.expect(t, aat_data.tables.trak == nil)
	testing.expect(t, aat_data.tables.feat == nil)
	testing.expect(t, aat_data.tables.ltag == nil)
	// The layout cache has already loaded these tables through the font.
	testing.expect_value(t, loads, 0)
}

@(test)
port__shaper_font__tests__charmap_and_glyph_metrics_load_on_first_query :: proc(t: ^testing.T) {
	testkit.begin(t)
	cmap_loads, hmtx_loads: int
	font := counted_font(
		t,
		{
			tag = font_types.Tag{'c', 'm', 'a', 'p'},
			tag2 = font_types.Tag{'h', 'm', 't', 'x'},
			loads = &cmap_loads,
			loads2 = &hmtx_loads,
		},
	)
	defer read_fonts.font_destroy(&font)
	shaper := shaper_font_make(&font)
	testing.expect_value(t, cmap_loads, 0)
	testing.expect_value(t, hmtx_loads, 0)

	_, mapped := shaper_font_nominal_glyph(&shaper, 'A')
	testing.expect(t, mapped)
	testing.expect_value(t, cmap_loads, 1)
	testing.expect_value(t, hmtx_loads, 0)

	_ = shaper_font_glyph_h_advance(&shaper, font_types.Glyph_Id(1))
	testing.expect_value(t, hmtx_loads, 1)
}

@(test)
port__shaper_font__tests__maps_legacy_arabic_symbol_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	check :: proc(t: ^testing.T, data: []u8, want: u32, loc := #caller_location) {
		font, ok := read_fonts.font_make(
			read_fonts.source_from_blob(read_fonts.blob_from_dynamic(slice.clone_to_dynamic(data))),
			0,
		)
		testing.expect(t, ok, loc = loc)
		defer read_fonts.font_destroy(&font)
		shaper := shaper_font_make(&font)
		glyph, mapped := shaper_font_nominal_glyph(&shaper, 0x0627)
		testing.expect(t, mapped, loc = loc)
		testing.expect_value(t, glyph, font_types.Glyph_Id(want), loc = loc)
	}
	check(t, #load("testdata/font-01/fonts/SimpArabicTest.ttf"), 45)
	check(t, #load("testdata/font-01/fonts/TradArabicTest.ttf"), 65)
}

// Clones and instances of a font share the layout data in its shaping-data
// slot; one holding something else gives an empty layout.
@(test)
port__shaper_font__layout_data_lives_in_the_fonts_slot :: proc(t: ^testing.T) {
	testkit.begin(t)
	for taken in ([2]bool{false, true}) {
		font, ok := read_fonts.font_make(read_fonts.source_from_blob(read_fonts.Blob(ROBOTO_REGULAR)), 0)
		testing.expect(t, ok)
		defer read_fonts.font_destroy(&font)
		if taken {
			_ = read_fonts._get_or_init_shaping_data(&font, proc(value: i32) -> support.Erased {
					return support.erased_make(value)
				}, 7)
		}
		clone := read_fonts.font_clone(&font)
		defer read_fonts.font_destroy(&clone)
		cache := layout_cache(&font)
		testing.expect_value(t, cache == nil, taken)
		testing.expect(t, layout_cache(&clone) == cache)
		shaper := shaper_font_make(&font)
		testing.expect_value(t, shaper.cmap_cache == nil, taken)
		_, has_gsub := ot_data_gsub(&shaper.ot)
		testing.expect_value(t, has_gsub, !taken)
		// The charmap is the font's own either way.
		testing.expect(t, shaper_font_has_glyph(&shaper, 'A'))
	}
}

@(test)
port__shaper_font__batches_have_their_buffers_length :: proc(t: ^testing.T) {
	testkit.begin(t)
	buffer := buffer_make()
	defer buffer_destroy(&buffer)
	resize(&buffer.info, 4)
	resize(&buffer.pos, 3)
	for &info, i in buffer.info {
		info.glyph_id = u32(i)
	}

	glyphs := Nominal_Glyphs {
		infos = buffer.info[:],
	}
	testing.expect_value(t, len(glyphs.infos), 4)
	testing.expect(t, len(glyphs.infos) != 0)
	glyphs = Nominal_Glyphs {
		infos = nil,
	}
	testing.expect(t, len(glyphs.infos) == 0)

	buffer.len = 3
	advances := advances_make(&buffer)
	testing.expect_value(t, len(advances.infos), 3)
	testing.expect(t, len(advances.infos) != 0)
	it := Advances_Iter {
		infos     = advances.infos,
		positions = advances.positions,
	}
	for glyph, advance in advances_iter_next(&it) {
		advance^ = i32(glyph) + 10
	}
	for i in 0 ..< 3 {
		testing.expect_value(t, buffer.pos[i].x_advance, i32(i) + 10)
	}
	// The raw view uses one length for both arrays, so a short one empties
	// the batch.
	buffer.len = 4
	advances = advances_make(&buffer)
	testing.expect(t, len(advances.infos) == 0)
}

// Layout tables

@(test)
port__ot__tests__exhausted_mark_sets_are_discarded_together :: proc(t: ^testing.T) {
	testkit.begin(t)
	// GDEF 1.2, with two mark-set offsets aliasing one coverage.
	data := u16s(1, 2, 0, 0, 0, 0, 14, 1, 2, 0, 12, 0, 12, 1, 1, 42)
	gdef, err := read_fonts.font_read_read(read_fonts.Gdef, read_fonts.Font_Data{data[:]})
	testing.expect(t, err == nil)
	{
		budget := budget_make(4, 1024)
		cache := cached_gdef_make(&gdef, &budget)
		defer cached_gdef_destroy(&cache)
		testing.expect_value(t, len(cache.mark_sets), 2)
		for &set in cache.mark_sets {
			testing.expect(t, mark_set_covers(&set, 42))
		}
	}

	// Exhaustion while building the second set must discard the first.
	{
		budget := budget_make(3, 1024)
		cache := cached_gdef_make(&gdef, &budget)
		defer cached_gdef_destroy(&cache)
		testing.expect_value(t, len(cache.mark_sets), 0)
	}
	{
		budget := budget_make(4, 0)
		cache := cached_gdef_make(&gdef, &budget)
		defer cached_gdef_destroy(&cache)
		testing.expect_value(t, len(cache.mark_sets), 0)
	}
}

// Font queries and layout tables, golden (testdata/font-01/README.md)

// The corpus' fonts and those of font-01/fonts.tsv, one loaded at a time, as
// the golden files keep a font's rows together.
Query_Fonts :: struct {
	data:    []u8, // Owned: `entries`' strings.
	entries: map[string]Golden_Font,
	name:    string,
	weight:  string,
	font:    Maybe(read_fonts.Font), // Owned.
}

query_fonts_make :: proc(t: ^testing.T) -> (fonts: Query_Fonts) {
	fonts.entries, _ = golden_fonts(t, &fonts.data)
	for row in golden_table(t, "font-01/fonts.tsv", 6) {
		fonts.entries[row[0]] = Golden_Font {
			name   = row[0],
			source = row[1],
			dir    = row[2],
			path   = row[3],
			index  = u32(golden_int(t, row[4])),
			sha256 = row[5],
		}
	}
	return fonts
}

query_fonts_destroy :: proc(self: ^Query_Fonts) {
	if font, ok := &self.font.?; ok {
		read_fonts.font_destroy(font)
	}
	delete(self.data)
	self^ = {}
}

// The font at the weight, valid until the next call; nil for a system font
// that is missing or whose SHA-256 is not the recorded one.
query_fonts_get :: proc(t: ^testing.T, self: ^Query_Fonts, name, weight: string) -> ^read_fonts.Font {
	if self.name != name || self.weight != weight {
		if font, ok := &self.font.?; ok {
			read_fonts.font_destroy(font)
		}
		self.font = nil
		self.name, self.weight = name, weight
		entry, found := self.entries[name]
		if testing.expectf(t, found, "fonts.tsv has no %s", name) {
			if font, ok := golden_load(t, entry, f32(golden_int(t, weight)), false); ok {
				self.font = font
			}
		}
	}
	font, ok := &self.font.?
	return font if ok else nil
}

// Codepoints run past `max(rune)`, and the last range ends at `max(u32)`.
@(test)
port__shaper_font__golden_nominal_glyphs :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := query_fonts_make(t)
	defer query_fonts_destroy(&fonts)
	for row in golden_table(t, "font-01/cmap.tsv", 5) {
		font := query_fonts_get(t, &fonts, row[0], "400")
		if font == nil {
			continue
		}
		shaper := shaper_font_make(font)
		first, last := u64(golden_int(t, row[1], 16)), u64(golden_int(t, row[2], 16))
		infos := make([]Glyph_Info, int(last - first + 1))
		defer delete(infos)
		// The second pass reads what the first left in the charmap cache.
		for _ in 0 ..< 2 {
			hash := FNV_OFFSET
			count := 0
			for c in first ..= last {
				codepoint := u32(c)
				glyph, mapped := shaper_font_nominal_glyph(&shaper, codepoint)
				if mapped {
					count += 1
					fnv1a_u32(&hash, codepoint)
					fnv1a_u32(&hash, u32(glyph))
				}
				if shaper_font_has_glyph(&shaper, codepoint) != mapped {
					testing.expectf(t, false, "%s: has_glyph(%x) is %v", row[0], codepoint, !mapped)
				}
				infos[c - first].glyph_id = codepoint
			}
			got := fmt.tprintf("%d\t%016x", count, hash)
			golden_expect_rest(t, "font-01/cmap.tsv", row, 3, got)
		}
		// The batch maps up to the first codepoint without a glyph.
		for at := 0; at < len(infos); {
			batch := infos[at:min(at + 64, len(infos))]
			done := shaper_font_nominal_glyphs(&shaper, Nominal_Glyphs{infos = batch})
			for &info in batch[:done] {
				glyph, mapped := shaper_font_nominal_glyph(&shaper, info.glyph_id)
				if !mapped || u32(glyph) != glyph_info_normalizer_glyph_index(&info) {
					testing.expectf(t, false, "%s: %x in a batch, alone %v", row[0], info, glyph)
				}
			}
			if done < len(batch) {
				_, mapped := shaper_font_nominal_glyph(&shaper, batch[done].glyph_id)
				testing.expectf(t, !mapped, "%s: a batch stopped at %x", row[0], batch[done].glyph_id)
			}
			at += max(done, 1)
		}
	}
}

@(test)
port__shaper_font__golden_variation_glyphs :: proc(t: ^testing.T) {
	testkit.begin(t)
	RANGES :: [12][2]u64 {
		{0x0, 0x5FF},
		{0x600, 0x1FFF},
		{0x2000, 0x2FFF},
		{0x3000, 0x33FF},
		{0x4E00, 0x51FF},
		{0xAC00, 0xAFFF},
		{0xE000, 0xFFFF},
		{0x1F000, 0x1FFFF},
		{0x110000, 0x1100FF},
		{0x200000, 0x2000FF},
		{0xFFFFFF00, 0xFFFFFFFF},
		{0x5200, 0x9FFF},
	}
	fonts := query_fonts_make(t)
	defer query_fonts_destroy(&fonts)
	for row in golden_table(t, "font-01/variants.tsv", 4) {
		font := query_fonts_get(t, &fonts, row[0], "400")
		if font == nil {
			continue
		}
		shaper := shaper_font_make(font)
		selector := u32(golden_int(t, row[1], 16))
		hash := FNV_OFFSET
		count := 0
		for range in RANGES {
			for c in range[0] ..= range[1] {
				if glyph, mapped := shaper_font_variation_glyph(&shaper, u32(c), selector); mapped {
					count += 1
					fnv1a_u32(&hash, u32(c))
					fnv1a_u32(&hash, u32(glyph))
					same, same_mapped := shaper_font_variation_glyph(&shaper, u32(c), selector)
					testing.expect(t, same_mapped && same == glyph)
				}
			}
		}
		got := fmt.tprintf("%d\t%016x", count, hash)
		golden_expect_rest(t, "font-01/variants.tsv", row, 2, got)
	}
}

// About 128 glyphs of the font, and some past its last one.
sampled_glyphs :: proc(num_glyphs: u32) -> []font_types.Glyph_Id {
	glyphs := make([dynamic]font_types.Glyph_Id, context.temp_allocator)
	step := max(num_glyphs / 128, 1)
	for glyph := u32(0); glyph < num_glyphs; glyph += step {
		append(&glyphs, font_types.Glyph_Id(glyph))
	}
	for glyph in ([?]u32{num_glyphs, num_glyphs + 7, 0xFFFF, 0x10000, 0xFF_FFFF, max(u32)}) {
		append(&glyphs, font_types.Glyph_Id(glyph))
	}
	return glyphs[:]
}

@(test)
port__shaper_font__golden_metrics :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := query_fonts_make(t)
	defer query_fonts_destroy(&fonts)
	for row in golden_table(t, "font-01/metrics.tsv", 6) {
		font := query_fonts_get(t, &fonts, row[0], row[1])
		if font == nil {
			continue
		}
		shaper := shaper_font_make(font)
		if row[2] != "-" {
			scale := golden_ints(t, row[2], 2)
			shaper_font_set_scale_separate(&shaper, scale[0], scale[1])
			scaled := shaper_font_with_scale_separate(shaper_font_make(font), scale[0], scale[1])
			testing.expect_value(t, scaled.scale, shaper.scale)
		}
		layout := shaper_font_layout(&shaper)
		got := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&got, "%d\t%d\t", layout.units_per_em, int(layout.apply_trak))

		glyphs := sampled_glyphs(read_fonts.font_num_glyphs(font))
		buffer := buffer_make()
		defer buffer_destroy(&buffer)
		for glyph in glyphs {
			append(&buffer.info, Glyph_Info{glyph_id = u32(glyph)})
			append(&buffer.pos, Glyph_Position{})
		}
		buffer.len = len(glyphs)
		shaper_font_glyph_h_advances(&shaper, advances_make(&buffer))

		for chunk in 0 ..< (len(glyphs) + 31) / 32 {
			hash := FNV_OFFSET
			for i in chunk * 32 ..< min((chunk + 1) * 32, len(glyphs)) {
				glyph := glyphs[i]
				h := shaper_font_glyph_h_advance(&shaper, glyph)
				testing.expectf(t, h == buffer.pos[i].x_advance, "%s: advance of %d in a batch", row[0], glyph)
				v := shaper_font_glyph_v_advance(&shaper, glyph)
				x, y := shaper_font_glyph_v_origin(&shaper, glyph)
				for value in ([4]i32{h, v, x, y}) {
					fnv1a_u32(&hash, u32(value))
				}
				extents, ok := shaper_font_glyph_extents(&shaper, glyph)
				fnv1a_u32(&hash, u32(ok))
				if ok {
					for value in ([4]i32{extents.x_bearing, extents.y_bearing, extents.width, extents.height}) {
						fnv1a_u32(&hash, u32(value))
					}
				}
				if chunk == 0 {
					testing.expect_value(t, shaper_font_glyph_h_advance(&shaper, glyph), h)
					testing.expect_value(t, shaper_font_glyph_v_advance(&shaper, glyph), v)
					default_x, default_y := shaper_font_glyph_v_origin(&shaper, glyph)
					testing.expect_value(t, [2]i32{default_x, default_y}, [2]i32{x, y})
					testing.expect_value(
						t,
						testkit.maybe(shaper_font_glyph_extents(&shaper, glyph)),
						Maybe(Glyph_Extents)(extents) if ok else nil,
					)
				}
			}
			write_space(&got, chunk)
			fmt.sbprintf(&got, "%016x", hash)
		}
		// The extents of a color glyph that turns have the bits of a sine.
		golden_expect_rest(t, "font-01/metrics.tsv", row, 3, strings.to_string(got), hashes = true)
	}
}

@(test)
port__ot__golden_glyph_definitions :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := query_fonts_make(t)
	defer query_fonts_destroy(&fonts)
	for row in golden_table(t, "font-01/gdef.tsv", 7) {
		font := query_fonts_get(t, &fonts, row[0], row[1])
		if font == nil {
			continue
		}
		shaper := shaper_font_make(font)
		ot := shaper_font_layout(&shaper).ot
		glyphs := make([dynamic]u32, context.temp_allocator)
		num_glyphs := read_fonts.font_num_glyphs(font)
		for glyph in 0 ..< min(num_glyphs, 4096) {
			append(&glyphs, glyph)
		}
		append(&glyphs, num_glyphs, 0xFFFF, 0x10000, max(u32))
		props, classes := FNV_OFFSET, FNV_OFFSET
		for glyph in glyphs {
			first := ot_data_glyph_props(ot, font_types.Glyph_Id(glyph))
			// The second answer comes from the cache.
			testing.expect_value(t, ot_data_glyph_props(ot, font_types.Glyph_Id(glyph)), first)
			fnv1a_u32(&props, u32(first))
			fnv1a_u32(&classes, u32(ot_data_glyph_class(ot, glyph)))
			fnv1a_u32(&classes, u32(ot_data_glyph_mark_attachment_class(ot, glyph)))
		}
		sets := len(ot.tables.gdef.mark_sets)
		set_hashes := strings.builder_make(context.temp_allocator)
		for set in 0 ..= sets {
			hash := FNV_OFFSET
			for glyph in glyphs {
				hash = (hash ~ u64(ot_data_is_mark_glyph(ot, glyph, u16(set)))) * FNV_PRIME
			}
			fmt.sbprintf(&set_hashes, "%s%016x", " " if set > 0 else "", hash)
		}
		got := [5]string {
			fmt.tprintf("%d %d %d", int(ot.cache.has_gdef), ot.cache.gsub_len, ot.cache.gdef_len),
			fmt.tprintf("%d %d", int(ot_data_has_glyph_classes(ot)), sets),
			fmt.tprintf("%d %d", int(ot.tables.gdef.var_store != nil), int(ot.var_store != nil)),
			fmt.tprintf("%016x %016x", props, classes),
			strings.to_string(set_hashes),
		}
		golden_expect_rest(t, "font-01/gdef.tsv", row, 2, strings.join(got[:], "\t", context.temp_allocator))
	}
}

// Lists of tags, `_` for a space, separated by commas.
LAYOUT_SCRIPT_TAGS :: [9]string {
	"",
	"latn",
	"cyrl,latn",
	"arab",
	"dev3,dev2,deva",
	"mym2,mymr",
	"hani,kana",
	"DFLT",
	"zzzz",
}
LAYOUT_LANGUAGE_TAGS :: [6]string{"", "SRB_", "ZHS_,JAN_", "URD_,SND_", "dflt", "zzzz,TRK_"}
LAYOUT_FEATURE_TAGS :: "kern,liga,locl,ccmp,mark,mkmk,init,rphf,vert,frac,aalt,rvrn,zzzz"

layout_tags :: proc(list: string) -> []font_types.Tag {
	if list == "" {
		return nil
	}
	tags := make([dynamic]font_types.Tag, context.temp_allocator)
	for name in strings.split(list, ",", context.temp_allocator) {
		spaced, _ := strings.replace_all(name, "_", " ", context.temp_allocator)
		append(&tags, golden_tag(spaced))
	}
	return tags[:]
}

write_layout_feature :: proc(b: ^strings.Builder, feature: read_fonts.Layout_Feature, ok: bool) {
	if !ok {
		strings.write_byte(b, '-')
		return
	}
	feature := feature
	for index, i in read_fonts.layout_feature_lookup_list_indices(&feature) {
		fmt.sbprintf(b, "%s%d", "," if i > 0 else "", font_types.big_endian_get(index))
	}
	strings.write_byte(b, ';')
}

// How many features and scripts the table lists.
layout_counts :: proc(table: ^Layout_Table) -> (features: u16, scripts: u16) {
	feature_list: read_fonts.Feature_List
	script_list: read_fonts.Script_List
	feature_err, script_err: read_fonts.Read_Error
	switch &t in table {
	case read_fonts.Gsub:
		feature_list, feature_err = read_fonts.gsub_feature_list(&t)
		script_list, script_err = read_fonts.gsub_script_list(&t)
	case read_fonts.Gpos:
		feature_list, feature_err = read_fonts.gpos_feature_list(&t)
		script_list, script_err = read_fonts.gpos_script_list(&t)
	}
	if feature_err == nil {
		features = u16(len(read_fonts.feature_list_feature_records(&feature_list)))
	}
	if script_err == nil {
		scripts = u16(len(read_fonts.script_list_script_records(&script_list)))
	}
	return
}

// The answer to one of the queries of a layout table.
layout_query :: proc(
	t: ^testing.T,
	ot: ^Ot_Data,
	kind: Layout_Table_Kind,
	table: ^Layout_Table,
	query: string,
) -> string {
	b := strings.builder_make(context.temp_allocator)
	features, scripts := layout_counts(table)
	items := 0
	// Items are separated by spaces, and none is `-`.
	separate :: proc(b: ^strings.Builder, items: ^int) {
		write_space(b, items^)
		items^ += 1
	}
	switch query {
	case "lookups":
		count := layout_table_lookup_count(table)
		fmt.sbprintf(&b, "%d ", count)
		gsub, has_gsub := ot_data_gsub(ot)
		gpos, has_gpos := ot_data_gpos(ot)
		testing.expect(t, has_gsub if kind == .Gsub else has_gpos)
		for i in 0 ..= int(count) {
			index := u16(i)
			separate(&b, &items)
			lookup := ot_data_lookup(ot, kind, index)
			same := layout_table_get_lookup(&gsub, index) if kind == .Gsub else layout_table_get_lookup(&gpos, index)
			testing.expect(t, lookup == same)
			if lookup == nil {
				strings.write_byte(&b, '-')
			} else {
				fmt.sbprintf(&b, "%x", lookup.props)
			}
		}
		return strings.to_string(b)
	case "variations":
		write_opt(&b, ot.feature_variations[kind])
		_, has_variations := layout_table_lookup_variations(table)
		fmt.sbprintf(&b, " %d %d", int(ot.has_lookup_variations), int(has_variations))
		return strings.to_string(b)
	case "features":
		for i in 0 ..= features {
			separate(&b, &items)
			tag, has_tag := layout_table_feature_tag(table, i)
			write_tag(&b, tag if has_tag else nil)
			strings.write_byte(&b, ':')
			write_layout_feature(&b, layout_table_feature(table, i))
		}
	case "substitutions":
		for variation in u32(0) ..< 3 {
			for i in 0 ..= features {
				if feature, ok := layout_table_feature_substitution(table, variation, i); ok {
					separate(&b, &items)
					fmt.sbprintf(&b, "%d:%d:", variation, i)
					write_layout_feature(&b, feature, true)
				}
			}
		}
	case "feature_index":
		for tag in layout_tags(LAYOUT_FEATURE_TAGS) {
			separate(&b, &items)
			write_found(&b, layout_table_feature_index(table, tag))
		}
	case "scripts":
		for list in LAYOUT_SCRIPT_TAGS {
			separate(&b, &items)
			found, index, tag, ok := layout_table_select_script(table, layout_tags(list))
			if ok {
				fmt.sbprintf(&b, "%d:%d:", int(found), index)
			}
			write_tag(&b, tag if ok else nil)
		}
	case "languages":
		for script in 0 ..= scripts {
			separate(&b, &items)
			for list, i in LAYOUT_LANGUAGE_TAGS {
				if i > 0 {
					strings.write_byte(&b, ',')
				}
				write_found(&b, layout_table_select_script_language(table, script, layout_tags(list)))
			}
		}
	case "language_features":
		for script in 0 ..= scripts {
			for language in ([4]Maybe(u16){nil, 0, 1, 9999}) {
				separate(&b, &items)
				index, tag, ok := layout_table_get_required_language_feature(table, script, language)
				if ok {
					fmt.sbprint(&b, index)
				}
				write_tag(&b, tag if ok else nil)
				for feature_tag, i in layout_tags(LAYOUT_FEATURE_TAGS) {
					strings.write_byte(&b, ',' if i > 0 else ':')
					write_found(&b, layout_table_find_language_feature(table, script, language, feature_tag))
				}
			}
		}
	case:
		testing.expectf(t, false, "query %q", query)
	}
	if items == 0 {
		return "-"
	}
	return strings.to_string(b)
}

@(test)
port__ot__golden_layout_tables :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := query_fonts_make(t)
	defer query_fonts_destroy(&fonts)
	for row in golden_table(t, "font-01/layout.tsv", 5) {
		font := query_fonts_get(t, &fonts, row[0], row[1])
		if font == nil {
			continue
		}
		shaper := shaper_font_make(font)
		ot := shaper_font_layout(&shaper).ot
		got: string
		switch row[2] {
		case "-":
			testing.expect_value(t, row[3], "tables")
			_, has_gsub := ot_data_gsub(ot)
			_, has_gpos := ot_data_gpos(ot)
			b := strings.builder_make(context.temp_allocator)
			fmt.sbprintf(&b, "%d %d", int(has_gsub), int(has_gpos))
			count := 0
			tables := ot_data_layout_tables(ot)
			for kind, table in ot_data_layout_tables_next(&tables) {
				_, is_gpos := table.(read_fonts.Gpos)
				testing.expect_value(t, is_gpos, kind == .Gpos)
				strings.write_string(&b, " gsub" if kind == .Gsub else " gpos")
				count += 1
			}
			if count == 0 {
				strings.write_string(&b, " -")
			}
			got = strings.to_string(b)
		case "gsub", "gpos":
			kind := Layout_Table_Kind.Gsub if row[2] == "gsub" else .Gpos
			table, ok := ot_data_layout_table(ot, kind)
			if !testing.expectf(t, ok, "%s has no %s", row[0], row[2]) {
				continue
			}
			got = golden_short(layout_query(t, ot, kind, &table, row[3]))
		case:
			testing.expectf(t, false, "table %q", row[2])
		}
		golden_expect_rest(t, "font-01/layout.tsv", row, 4, got)
	}
}

@(test)
port__ot__golden_mark_sets :: proc(t: ^testing.T) {
	testkit.begin(t)
	for row in golden_table(t, "font-01/mark_sets.tsv", 6) {
		data := golden_bytes(t, row[0]) if row[0] != "-" else nil
		coverage, coverage_err := read_fonts.font_read_read(read_fonts.Coverage_Table, read_fonts.Font_Data{data})
		budget := budget_make(golden_int(t, row[1]), 0)
		set, err := mark_set_make(coverage, coverage_err, &budget)
		bitmap := strings.builder_make(context.temp_allocator)
		covers := strings.builder_make(context.temp_allocator)
		if err == .Exhausted {
			strings.write_string(&bitmap, "exhausted")
			strings.write_byte(&covers, '-')
		} else {
			switch &b in set.bitmap {
			case Mark_Glyph_Set_Bitmap_Page:
				fmt.sbprintf(&bitmap, "page %d", b.bias)
				for word, i in b.bits {
					fmt.sbprintf(&bitmap, "%s%x", "," if i > 0 else " ", word)
				}
			case Set_Digest:
				fmt.sbprintf(&bitmap, "digest %x,%x,%x", b.masks[0], b.masks[1], b.masks[2])
			}
			for field, i in strings.split(row[4], " ", context.temp_allocator) {
				glyph := u32(golden_int(t, field))
				write_space(&covers, i)
				if quick, settled := mark_glyph_set_bitmap_covers(&set.bitmap, glyph); settled {
					fmt.sbprint(&covers, int(quick))
				} else {
					strings.write_byte(&covers, '?')
				}
				fmt.sbprint(&covers, int(mark_set_covers(&set, glyph)))
			}
		}
		work, _ := budget_remaining(&budget)
		got := [3]string{strings.to_string(bitmap), fmt.tprint(work), strings.to_string(covers)}
		want := [3]string{row[2], row[3], row[5]}
		testing.expectf(t, got == want, "coverage %s, work %s: got %v, want %v", row[0], row[1], got, want)
	}
}

@(test)
port__ot__golden_anchors :: proc(t: ^testing.T) {
	testkit.begin(t)
	for row in golden_table(t, "font-01/anchors.tsv", 4) {
		ot := empty_ot_data
		store: read_fonts.Item_Variation_Store
		if row[0] != "-" {
			err: read_fonts.Read_Error
			store, err = read_fonts.font_read_read(
				read_fonts.Item_Variation_Store,
				read_fonts.Font_Data{golden_bytes(t, row[0])},
			)
			testing.expect(t, err == nil)
			ot.var_store = &store
		}
		coords := [1]font_types.F2_Dot14{font_types.F2_Dot14(golden_int(t, row[1]))}
		ot.coords = coords[:]
		anchor, err := read_fonts.font_read_read(
			read_fonts.Anchor_Table,
			read_fonts.Font_Data{golden_bytes(t, row[2])},
		)
		testing.expect(t, err == nil)
		max_ops := i32(1 << 20)
		position, resolved := ot_data_resolve_anchor(&ot, &anchor, &max_ops)
		testing.expect(t, resolved)
		got := fmt.tprintf("%08x %08x", transmute(u32)position.x, transmute(u32)position.y)
		testing.expectf(
			t,
			got == row[3],
			"store %s at %s, anchor %s: got %s, want %s",
			row[0],
			row[1],
			row[2],
			got,
			row[3],
		)
	}
}

@(test)
port__ot__golden_gdef_blocklist :: proc(t: ^testing.T) {
	testkit.begin(t)
	for row in golden_table(t, "font-01/gdef_blocklist.tsv", 2) {
		lengths: [3]u32
		for field, i in strings.split(row[0], " ", context.temp_allocator) {
			lengths[i] = u32(golden_int(t, field))
		}
		blocked := is_gdef_blocklisted(lengths[0], lengths[1], lengths[2])
		testing.expectf(t, blocked == (row[1] == "1"), "%v: got %v", lengths, blocked)
	}
}

// Appends each character with the byte offset it starts at as its cluster.
push_str :: proc(buffer: ^Buffer, text: string) {
	for c, i in text {
		buffer_push(buffer, u32(c), u32(i))
	}
}

// Native direction

@(test)
port__shape__native_direction_tests__unspecified_script_keeps_emoji_graphemes_in_native_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	scripts := [?]Maybe(Script){nil, SCRIPT_COMMON, SCRIPT_UNKNOWN}
	for script in scripts {
		buffer := buffer_make()
		defer buffer_destroy(&buffer)
		buffer_push(&buffer, 0x1F44D, 0)
		buffer_push(&buffer, 0x1F3FD, 4)
		buffer_push(&buffer, 0x41, 8)
		glyph_info_set_continuation(&buffer.info[1], &buffer.scratch_flags)
		buffer.script = script
		buffer.direction = .Right_To_Left
		ensure_native_direction(&buffer)
		testing.expect_value(t, buffer.direction, Direction.Left_To_Right)
		testing.expect_value(t, buffer.info[0].glyph_id, 0x41)
		testing.expect_value(t, buffer.info[1].glyph_id, 0x1F44D)
		testing.expect_value(t, buffer.info[2].glyph_id, 0x1F3FD)
	}
}

@(test)
port__shape__native_direction_tests__explicitly_directionless_scripts_keep_requested_direction :: proc(t: ^testing.T) {
	testkit.begin(t)
	scripts := [?]Script{SCRIPT_OLD_HUNGARIAN, SCRIPT_OLD_ITALIC, SCRIPT_RUNIC, SCRIPT_TIFINAGH}
	for script in scripts {
		buffer := buffer_make()
		defer buffer_destroy(&buffer)
		push_str(&buffer, "ab")
		buffer.script = script
		buffer.direction = .Right_To_Left
		ensure_native_direction(&buffer)
		testing.expect_value(t, buffer.direction, Direction.Right_To_Left)
		testing.expect_value(t, buffer.info[0].glyph_id, 0x61)
		testing.expect_value(t, buffer.info[1].glyph_id, 0x62)
	}
}

// Variation selectors

NOT_FOUND_GLYPH :: u32(64000)
SELECTORS :: [2]int{1, 3}
BASES :: [2]int{0, 2}

// Builds the state normalization leaves behind for "x" + VS1 + "y" +
// VS17 when the font has no glyph for either variation sequence. Free it
// with `buffer_destroy`.
buffer_with_unsupported_selectors :: proc(not_found: Maybe(u32)) -> Buffer {
	buffer := buffer_make()
	push_str(&buffer, "x\uFE00y\U000E0100")
	buffer.not_found_variation_selector = not_found
	flags := buffer.scratch_flags
	for &info in buffer.info[:buffer.len] {
		glyph_info_init_unicode_props(&info, &flags)
	}
	buffer.scratch_flags = flags | {.Has_Variation_Selector_Fallback}
	for i in SELECTORS {
		glyph_info_set_variation_selector(&buffer.info[i], true)
		if _, ok := not_found.?; ok {
			glyph_info_clear_default_ignorable(&buffer.info[i])
		}
		buffer.pos[i] = Glyph_Position {
			x_advance = 500,
			y_advance = 500,
			x_offset  = 50,
			y_offset  = 50,
		}
	}
	return buffer
}

@(test)
port__shape__variation_selector_tests__unsupported_selectors_use_not_found_glyph :: proc(t: ^testing.T) {
	testkit.begin(t)
	buffer := buffer_with_unsupported_selectors(NOT_FOUND_GLYPH)
	defer buffer_destroy(&buffer)
	base_props: [len(BASES)]u16
	for i, n in BASES {
		base_props[n] = glyph_info_unicode_props(&buffer.info[i])
	}

	deal_with_variation_selectors(&buffer)

	for i in SELECTORS {
		info := &buffer.info[i]
		testing.expect_value(t, info.glyph_id, NOT_FOUND_GLYPH)
		testing.expect(t, !glyph_info_is_variation_selector(info))
		testing.expect(t, !glyph_info_is_default_ignorable(info))
		testing.expect_value(t, glyph_info_general_category(info), GENERAL_CATEGORY_NON_SPACING_MARK)
		pos := &buffer.pos[i]
		testing.expect_value(t, [4]i32{pos.x_advance, pos.y_advance, pos.x_offset, pos.y_offset}, [4]i32{0, 0, 0, 0})
	}
	// Only the selectors may be reset; base characters keep their props.
	after: [len(BASES)]u16
	for i, n in BASES {
		after[n] = glyph_info_unicode_props(&buffer.info[i])
	}
	testing.expect_value(t, after, base_props)
}

@(test)
port__shape__variation_selector_tests__unsupported_selectors_are_kept_without_not_found_glyph :: proc(t: ^testing.T) {
	testkit.begin(t)
	buffer := buffer_with_unsupported_selectors(nil)
	defer buffer_destroy(&buffer)
	props: [4]u16
	for i in 0 ..< 4 {
		props[i] = glyph_info_unicode_props(&buffer.info[i])
	}

	deal_with_variation_selectors(&buffer)

	codepoints := [2]u32{0xFE00, 0xE0100}
	for i, n in SELECTORS {
		testing.expect_value(t, buffer.info[i].glyph_id, codepoints[n])
		testing.expect(t, glyph_info_is_variation_selector(&buffer.info[i]))
		testing.expect_value(t, buffer.pos[i].x_advance, 500)
	}
	after: [4]u16
	for i in 0 ..< 4 {
		after[i] = glyph_info_unicode_props(&buffer.info[i])
	}
	testing.expect_value(t, after, props)
}

// Attachments

@(test)
port__ot__gpos__tests__propagate_attachment_offsets_saturates_deep_mark_chains :: proc(t: ^testing.T) {
	testkit.begin(t)
	LEN :: MAX_NESTING_LEVEL + 2
	pos := make([]Glyph_Position, LEN)
	defer delete(pos)

	for i in 1 ..< LEN {
		pos[i].x_offset = 40_000_000
		pos[i].y_offset = 40_000_000
		glyph_position_set_attach_type(&pos[i], ATTACH_TYPE_MARK)
		glyph_position_set_attach_chain(&pos[i], -1)
	}

	sums := advance_sums(pos, context.temp_allocator)
	propagate_attachment_offsets(pos, sums, LEN, LEN - 1, .Left_To_Right, MAX_NESTING_LEVEL)

	testing.expect_value(t, pos[LEN - 1].x_offset, max(i32))
	testing.expect_value(t, pos[LEN - 1].y_offset, 40_000_000)
}

// The `kerx` table

@(test)
port__aat__kerx__tests__format0_resolves_first_tuple_kerning_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	//odinfmt: disable
	data := [?]u8 {
		0, 0, 0, 1, // nPairs
		0, 0, 0, 0, // searchRange
		0, 0, 0, 0, // entrySelector
		0, 0, 0, 0, // rangeShift
		0, 1, 0, 2, 0, 22, // pair: glyphs 1, 2; value is tuple offset 22
		0xFF, 0x9C, 0x01, 0x2C, // tuple values: -100, 300
	}
	//odinfmt: enable
	subtable, err := read_fonts.font_read_read(read_fonts.Kerx_Subtable0, read_fonts.Font_Data{data[:]})
	testing.expect(t, err == nil)
	value, value_ok := simple_kerning(&subtable, 1, 2)
	testing.expect(t, value_ok)

	testing.expect_value(t, value, 22)
	kerning, ok := simple_kerning_resolve_tuple_kerning(&subtable, value, 2)
	testing.expect(t, ok)
	testing.expect_value(t, kerning, -100)
	kerning, ok = simple_kerning_resolve_tuple_kerning(&subtable, value, 3)
	testing.expect(t, ok)
	testing.expect_value(t, kerning, -100)
}

// ---- The shaping golden test (testdata/README.md) ----

// The size that the engine shapes text at.
SDF_FONT_SIZE :: 24

Golden_Font :: struct {
	name:   string,
	source: string, // "repo" or "system"
	dir:    string,
	path:   string,
	index:  u32,
	sha256: string,
}

// The rows of a testdata TSV after its header, split into fields; the
// strings borrow from `data`.
golden_rows :: proc(t: ^testing.T, name: string, data: ^[]u8) -> (rows: [][]string, ok: bool) {
	rel := strings.concatenate({"testdata/", name}, context.temp_allocator)
	path := testkit.package_file(rel)
	err: os.Error
	data^, err = os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err))
		return nil, false
	}
	list := make([dynamic][]string, context.temp_allocator)
	text := string(data^)
	for line in strings.split_lines_iterator(&text) {
		if line == "" || strings.has_prefix(line, "#") {
			continue
		}
		append(&list, strings.split(line, "\t", context.temp_allocator))
	}
	return list[:], true
}

// What a digest in a golden file begins with.
GOLDEN_DIGEST :: "sha256:"

// Whether the golden files have a digest in the place of the row's results.
golden_has_digest :: proc(row: []string) -> bool {
	return strings.has_prefix(row[len(row) - 1], GOLDEN_DIGEST)
}

// Compares `got`, fields joined with tabs, with those of the row of
// `testdata/<file>` from `first` on. The row of a macOS font has one field there:
// the SHA-256 of theirs.
golden_expect_rest :: proc(
	t: ^testing.T,
	file: string,
	row: []string,
	first: int,
	got: string,
	hashes := false,
	loc := #caller_location,
) {
	want := strings.join(row[first:], "\t", context.temp_allocator)
	if strings.has_prefix(want, GOLDEN_DIGEST) {
		digest := want[len(GOLDEN_DIGEST):]
		name := strings.concatenate({"harfrust/", file, ".", digest, ".txt"}, context.temp_allocator)
		testing.expectf(t, testkit.expect_sha256(t, name, digest, got, loc), "%s: %v", file, row[:first], loc = loc)
		return
	}
	testing.expectf(
		t,
		testkit.golden_text(got, want, hashes = hashes),
		"%s: %v: got %s, want %s",
		file,
		row[:first],
		got,
		want,
		loc = loc,
	)
}

golden_fonts :: proc(t: ^testing.T, data: ^[]u8) -> (fonts: map[string]Golden_Font, ok: bool) {
	rows := golden_rows(t, "fonts.tsv", data) or_return
	fonts = make(map[string]Golden_Font, context.temp_allocator)
	for row in rows {
		if !testing.expectf(t, len(row) == 6, "fonts.tsv row %v", row) {
			return nil, false
		}
		index, parsed := strconv.parse_uint(row[4], 10)
		testing.expect(t, parsed)
		fonts[row[0]] = Golden_Font {
			name   = row[0],
			source = row[1],
			dir    = row[2],
			path   = row[3],
			index  = u32(index),
			sha256 = row[5],
		}
	}
	return fonts, true
}

// The bytes of a corpus font (free them with `delete`), or `ok = false` for
// a system font that is missing or whose hash differs from the recorded
// one. A repository font that can't be read or differs fails the test.
golden_read_font :: proc(t: ^testing.T, entry: Golden_Font) -> (data: []u8, ok: bool) {
	switch entry.source {
	case "repo":
		data = testkit.read_crate_file(t, entry.dir, entry.path, context.allocator) or_return
		if actual := testkit.sha256_hex(data); actual != entry.sha256 {
			testing.expectf(t, false, "%s: SHA-256 %s, recorded %s", entry.path, actual, entry.sha256)
			delete(data)
			return nil, false
		}
		return data, true
	case "system":
		err: os.Error
		data, err = os.read_entire_file(entry.path, context.allocator)
		if err != nil {
			log.infof("skipping %s: %s", entry.path, os.error_string(err))
			return nil, false
		}
		if actual := testkit.sha256_hex(data); actual != entry.sha256 {
			log.infof("skipping %s: SHA-256 %s, recorded %s", entry.path, actual, entry.sha256)
			delete(data)
			return nil, false
		}
		return data, true
	}
	testing.expectf(t, false, "fonts.tsv: unknown source %q", entry.source)
	return nil, false
}

// The font at `weight` and `italic`; it owns its bytes. Free it with
// `read_fonts.font_destroy`.
golden_load :: proc(
	t: ^testing.T,
	entry: Golden_Font,
	weight: f32,
	italic: bool,
) -> (
	font: read_fonts.Font,
	ok: bool,
) {
	data := golden_read_font(t, entry) or_return
	defer delete(data)
	base, made := read_fonts.font_make(
		read_fonts.source_from_blob(read_fonts.blob_from_dynamic(slice.clone_to_dynamic(data))),
		entry.index,
	)
	if !testing.expectf(t, made, "%s: not a font", entry.name) {
		return {}, false
	}
	return golden_with_variations(base, weight, italic), true
}

// As the engine does: `weight` within an axis' range.
within_axis :: proc(weight, min_value, max_value: f32) -> (value: f32, ok: bool) {
	if min_value > max_value {
		return 0, false
	}
	return clamp(weight, min_value, max_value), true
}

Golden_Setting :: struct {
	tag:         font_types.Tag,
	value:       f32,
	non_default: bool,
}

// The font at a weight and slant, chosen as the engine does without explicit
// variations. Takes ownership of `base`.
golden_with_variations :: proc(base: read_fonts.Font, weight: f32, italic: bool) -> read_fonts.Font {
	font := base
	wght := font_types.Tag{'w', 'g', 'h', 't'}
	ital := font_types.Tag{'i', 't', 'a', 'l'}
	slnt := font_types.Tag{'s', 'l', 'n', 't'}
	settings := make([dynamic]Golden_Setting, context.temp_allocator)
	axes := read_fonts.font_axes(&font)
	apply :: proc(axes: read_fonts.Axes, settings: ^[dynamic]Golden_Setting, tag: font_types.Tag, value: f32) -> bool {
		axis := read_fonts.axes_get_by_tag(axes, tag) or_return
		clamped := within_axis(value, read_fonts.axis_min_value(&axis), read_fonts.axis_max_value(&axis)) or_return
		non_default := clamped != read_fonts.axis_default_value(&axis)
		for &existing in settings {
			if existing.tag == tag {
				existing = {tag, clamped, non_default}
				return true
			}
		}
		append(settings, Golden_Setting{tag, clamped, non_default})
		return true
	}
	apply(axes, &settings, wght, weight)
	if italic && !apply(axes, &settings, ital, 1.0) {
		apply(axes, &settings, slnt, -14.0)
	}
	any_non_default := false
	for setting in settings {
		if setting.non_default {
			any_non_default = true
		}
	}
	if !any_non_default {
		return font
	}
	variations := make([]read_fonts.Variation, len(settings), context.temp_allocator)
	for setting, i in settings {
		variations[i] = read_fonts.Variation {
			tag   = setting.tag,
			value = setting.value,
		}
	}
	builder := read_fonts.font_instance_builder(&font)
	builder = read_fonts.instance_builder_variations(builder, variations)
	instance := read_fonts.instance_builder_build(builder)
	read_fonts.font_destroy(&font)
	return instance
}

golden_direction :: proc(t: ^testing.T, name: string) -> Direction {
	switch name {
	case "-":
		return .Invalid
	case "ltr":
		return .Left_To_Right
	case "rtl":
		return .Right_To_Left
	case "ttb":
		return .Top_To_Bottom
	case "btt":
		return .Bottom_To_Top
	}
	testing.expectf(t, false, "direction %q", name)
	return .Invalid
}

// The script of an ISO 15924 tag, unknown for a null one.
golden_script :: proc(tag: string) -> Script {
	bytes: [4]u8
	copy(bytes[:], tag)
	script, ok := script_from_iso15924_tag(font_types.Tag(bytes))
	return script if ok else SCRIPT_UNKNOWN
}

Golden_Glyph :: struct {
	gid, cluster:   u32,
	xa, ya, xo, yo: i32,
}

// Shapes `text` as the engine shapes one part of a text, with a plan per call
// and the reused `buffer`. The glyphs are in the temp allocator.
golden_shape :: proc(
	t: ^testing.T,
	font: ^read_fonts.Font,
	shaper_font: ^Shaper_Font,
	buffer: ^Buffer,
	text: []rune,
	dir, script_tag, lang: string,
) -> []Golden_Glyph {
	direction := golden_direction(t, dir)
	script := golden_script(script_tag)
	language: Maybe(Language)
	if lang != "-" {
		language, _ = language_make(lang, buffer.allocator)
	}
	buffer_clear(buffer)
	buffer_set_direction(buffer, direction)
	buffer_set_script(buffer, script)
	buffer_set_language(buffer, language)
	for c, cluster in text {
		buffer_push(buffer, u32(c), u32(cluster))
	}
	language_ref: ^Language
	if _, ok := buffer.language.?; ok {
		language_ref = (^Language)(&buffer.language)
	}
	plan := shape_plan_make(font, direction, script, language_ref, nil)
	defer shape_plan_destroy(&plan)
	err := shape(shaper_font, buffer, Shape_Options{plan = &plan})
	testing.expectf(t, err == nil, "shape: %v", err)
	infos := buffer_glyph_infos(buffer)
	positions := buffer_glyph_positions(buffer)
	glyphs := make([]Golden_Glyph, min(len(infos), len(positions)), context.temp_allocator)
	for &glyph, i in glyphs {
		info, pos := infos[i], positions[i]
		glyph = {info.glyph_id, info.cluster, pos.x_advance, pos.y_advance, pos.x_offset, pos.y_offset}
	}
	return glyphs
}

// The glyphs as the golden files have them, `gid:cluster:xa:ya:xo:yo`.
golden_glyphs_text :: proc(glyphs: []Golden_Glyph) -> string {
	b := strings.builder_make(context.temp_allocator)
	for g, i in glyphs {
		if i > 0 {
			strings.write_byte(&b, ' ')
		}
		fmt.sbprintf(&b, "%d:%d:%d:%d:%d:%d", g.gid, g.cluster, g.xa, g.ya, g.xo, g.yo)
	}
	return strings.to_string(b)
}

// Code points from lowercase hex separated by spaces.
golden_text :: proc(t: ^testing.T, hex_: string) -> []rune {
	text := make([dynamic]rune, context.temp_allocator)
	for field in strings.fields(hex_, context.temp_allocator) {
		value, ok := strconv.parse_u64_of_base(field, 16)
		testing.expectf(t, ok, "text %q", hex_)
		append(&text, rune(value))
	}
	return text[:]
}

@(test)
port__shape__golden_cases :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts_data, cases_data: []u8
	defer delete(fonts_data)
	defer delete(cases_data)
	fonts, fonts_ok := golden_fonts(t, &fonts_data)
	if !fonts_ok {
		return
	}
	rows, rows_ok := golden_rows(t, "shape_cases.tsv", &cases_data)
	if !rows_ok {
		return
	}
	buffer := buffer_make()
	defer buffer_destroy(&buffer)
	for row in rows {
		if !testing.expectf(t, len(row) == 8 || len(row) == 9, "shape_cases.tsv row %v", row) {
			continue
		}
		name, font_name := row[0], row[1]
		weight, _ := strconv.parse_f32(row[2])
		italic := row[3] == "1"
		entry, known := fonts[font_name]
		if !testing.expectf(t, known, "%s: no font %s", name, font_name) {
			continue
		}
		font := golden_load(t, entry, weight, italic) or_continue
		defer read_fonts.font_destroy(&font)
		shaper_font := shaper_font_with_scale(shaper_font_make(&font), SDF_FONT_SIZE * 64)
		text := golden_text(t, row[7])
		glyphs := golden_shape(t, &font, &shaper_font, &buffer, text, row[4], row[5], row[6])
		golden_expect_rest(t, "shape_cases.tsv", row, 8, golden_glyphs_text(glyphs))
	}
}

// The xorshift64 generator of the oracle's random inputs.
Xor_Shift :: struct {
	state: u64,
}

xor_shift_next :: proc(self: ^Xor_Shift) -> u64 {
	x := self.state
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	self.state = x
	return x
}

// One run of a random set: `1 + next() % max_len` characters, each the `next()
// % total`-th code point of the set's ranges taken in order.
random_run :: proc(ranges: [][2]u32, max_len: u64, rng: ^Xor_Shift) -> []rune {
	total: u64 = 0
	for r in ranges {
		total += u64(r[1] - r[0] + 1)
	}
	n := 1 + xor_shift_next(rng) % max_len
	text := make([]rune, int(n), context.temp_allocator)
	for &c in text {
		pick := xor_shift_next(rng) % total
		for r in ranges {
			size := u64(r[1] - r[0] + 1)
			if pick < size {
				c = rune(r[0] + u32(pick))
				break
			}
			pick -= size
		}
	}
	return text
}

FNV_OFFSET :: u64(0xcbf2_9ce4_8422_2325)
FNV_PRIME :: u64(0x0000_0100_0000_01b3)

fnv1a_u32 :: proc(hash_: ^u64, value: u32) {
	value := value
	for _ in 0 ..< 4 {
		hash_^ ~= u64(value & 0xff)
		hash_^ *= FNV_PRIME
		value >>= 8
	}
}

// Folds one run's glyphs into a chunk hash: each glyph's six fields as
// little-endian 32-bit integers, then 0xffffffff.
hash_run :: proc(hash_: ^u64, glyphs: []Golden_Glyph) {
	for g in glyphs {
		fnv1a_u32(hash_, g.gid)
		fnv1a_u32(hash_, g.cluster)
		fields := [4]i32{g.xa, g.ya, g.xo, g.yo}
		for v in fields {
			fnv1a_u32(hash_, u32(v))
		}
	}
	fnv1a_u32(hash_, max(u32))
}

@(test)
port__shape__golden_random :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts_data, random_data: []u8
	defer delete(fonts_data)
	defer delete(random_data)
	fonts, fonts_ok := golden_fonts(t, &fonts_data)
	if !fonts_ok {
		return
	}
	rows, rows_ok := golden_rows(t, "shape_random.tsv", &random_data)
	if !rows_ok {
		return
	}
	buffer := buffer_make()
	defer buffer_destroy(&buffer)
	for row in rows {
		if !testing.expectf(t, len(row) == 10, "shape_random.tsv row %v", row) {
			continue
		}
		name, font_name := row[0], row[1]
		entry, known := fonts[font_name]
		if !testing.expectf(t, known, "%s: no font %s", name, font_name) {
			continue
		}
		seed, _ := strconv.parse_u64(row[5], 10)
		ranges := make([dynamic][2]u32, context.temp_allocator)
		for r in strings.split(row[6], ",", context.temp_allocator) {
			bounds := strings.split(r, "-", context.temp_allocator)
			lo, _ := strconv.parse_u64_of_base(bounds[0], 16)
			hi, _ := strconv.parse_u64_of_base(bounds[1], 16)
			append(&ranges, [2]u32{u32(lo), u32(hi)})
		}
		max_len, _ := strconv.parse_u64(row[7], 10)
		runs_per_chunk, _ := strconv.parse_int(row[8], 10)
		expected := strings.fields(row[9], context.temp_allocator)

		font := golden_load(t, entry, 400, false) or_continue
		defer read_fonts.font_destroy(&font)
		shaper_font := shaper_font_with_scale(shaper_font_make(&font), SDF_FONT_SIZE * 64)
		rng := Xor_Shift{seed}
		for want, chunk in expected {
			hash := FNV_OFFSET
			for _ in 0 ..< runs_per_chunk {
				text := random_run(ranges[:], max_len, &rng)
				glyphs := golden_shape(t, &font, &shaper_font, &buffer, text, row[2], row[3], row[4])
				hash_run(&hash, glyphs)
			}
			got := fmt.tprintf("%016x", hash)
			testing.expectf(
				t,
				got == want,
				"%s chunk %d: hash %s, want %s (dump with the oracle's dump-random)",
				name,
				chunk,
				got,
				want,
			)
		}
	}
}

// Compares `unicode_script` with the oracle's for every code point, and for
// a few values past the last one.
@(test)
port__unicode__golden_scripts :: proc(t: ^testing.T) {
	testkit.begin(t)
	data: []u8
	defer delete(data)
	rows, rows_ok := golden_rows(t, "scripts.tsv", &data)
	if !rows_ok {
		return
	}
	for row, i in rows {
		if !testing.expectf(t, len(row) == 2 && len(row[1]) == 4, "scripts.tsv row %v", row) {
			return
		}
		first, _ := strconv.parse_u64_of_base(row[0], 16)
		end := u64(0x11_0010)
		if i + 1 < len(rows) {
			end, _ = strconv.parse_u64_of_base(rows[i + 1][0], 16)
		}
		tag: [4]u8
		copy(tag[:], row[1])
		want := Script(font_types.Tag(tag))
		for c in first ..< end {
			if got := unicode_script(u32(c)); got != want {
				testing.expectf(t, false, "U+%04X: got %v, want %v", c, got, want)
				break
			}
		}
	}
}

golden_ints :: proc(t: ^testing.T, field: string, $N: int) -> (values: [N]i32) {
	fields := strings.fields(field, context.temp_allocator)
	if !testing.expectf(t, len(fields) == N, "%d numbers in %q", N, field) {
		return
	}
	for f, i in fields {
		value, ok := strconv.parse_i64(f, 10)
		testing.expectf(t, ok, "number %q", f)
		values[i] = i32(value)
	}
	return
}

golden_hex :: proc(bytes_: []u8) -> string {
	b := strings.builder_make(context.temp_allocator)
	for byte in bytes_ {
		fmt.sbprintf(&b, "%02x", byte)
	}
	return strings.to_string(b)
}

// `script_from_iso15924_tag`, `language_make` and `Scale` against the
// oracle's results (testdata/README.md, leaf_cases.tsv).
@(test)
port__leaf__golden_cases :: proc(t: ^testing.T) {
	testkit.begin(t)
	data: []u8
	defer delete(data)
	rows, rows_ok := golden_rows(t, "leaf_cases.tsv", &data)
	if !rows_ok {
		return
	}
	for row in rows {
		if !testing.expectf(t, len(row) == 3, "leaf_cases.tsv row %v", row) {
			continue
		}
		switch row[0] {
		case "iso15924":
			tag, _ := strconv.parse_u64_of_base(row[1], 16)
			script, ok := script_from_iso15924_tag(font_types.Tag(transmute([4]u8)u32be(tag)))
			got := "-"
			if ok {
				got = fmt.tprintf("%x", u32(transmute(u32be)([4]u8)(script_tag(script))))
			}
			testing.expectf(t, got == row[2], "iso15924 %s: got %s, want %s", row[1], got, row[2])
		case "language":
			input := make([]u8, len(row[1]) / 2, context.temp_allocator)
			for &byte, i in input {
				value, _ := strconv.parse_u64_of_base(row[1][2 * i:][:2], 16)
				byte = u8(value)
			}
			language, ok := language_make(string(input))
			defer language_destroy(&language)
			testing.expect(t, ok)
			got := fmt.tprintf(
				"%s %s",
				golden_hex(language_as_bytes(language)),
				golden_hex(transmute([]u8)language_as_str(language)),
			)
			testing.expectf(t, got == row[2], "language %s: got %s, want %s", row[1], got, row[2])
		case "scale":
			input := golden_ints(t, row[1], 7)
			want := golden_ints(t, row[2], 6)
			scale := scale_make([2]i32{input[0], input[1]}, input[2])
			e := scale_extents(
				&scale,
				Glyph_Extents{x_bearing = input[3], y_bearing = input[4], width = input[5], height = input[6]},
			)
			got := [6]i32 {
				scale_scale_x(&scale, input[3]),
				scale_scale_y(&scale, input[4]),
				e.x_bearing,
				e.y_bearing,
				e.width,
				e.height,
			}
			testing.expectf(t, got == want, "scale %s: got %v, want %v", row[1], got, want)
		case:
			testing.expectf(t, false, "leaf_cases.tsv: %s", row[0])
		}
	}
}

// Apple Advanced Typography

// The test fonts of the harfrust crate (testdata/aat-01/README.md).
AAT_TEST_LIGATURE_DELETION :: #load("testdata/aat-01/fonts/007e2c13e6baf28a7f1e8f981c2db0cb850b1f1f.ttf")
AAT_TEST_MORX_ONE :: #load("testdata/aat-01/fonts/TestMORXOne.ttf")
AAT_TEST_MORX_TWENTYEIGHT :: #load("testdata/aat-01/fonts/MORXTwentyeight.ttf")
AAT_TEST_MORT :: #load("testdata/aat-01/fonts/TestAATMort.ttf")
AAT_TEST_KERN_ONE :: #load("testdata/aat-01/fonts/TestKERNOne.otf")
AAT_TEST_PT_SANS_CAPTION :: #load("testdata/aat-01/fonts/PT_Sans-Caption-Web-Regular.ttf")

// The first font of `data`, of which it owns a copy. Free it with
// `read_fonts.font_destroy`.
aat_test_font :: proc(t: ^testing.T, data: []u8, loc := #caller_location) -> read_fonts.Font {
	font, ok := read_fonts.font_make(
		read_fonts.source_from_blob(read_fonts.blob_from_dynamic(slice.clone_to_dynamic(data))),
		0,
	)
	testing.expect(t, ok, "not a font", loc = loc)
	return font
}

@(test)
port__aat__common__tests__safe_to_break_subtable_views_are_packed_and_bounded :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, size_of(Safe_To_Break_Subtable), 16)

	wouldbe := make([dynamic]i32, 8)
	for &word in wouldbe {
		word = WOULDBE_NONE
	}
	wouldbe[read_fonts.CLASS_OUT_OF_BOUNDS] = pack_wouldbe(7, true)
	wouldbe[4 + read_fonts.CLASS_OUT_OF_BOUNDS] = pack_wouldbe(9, false)
	first_subtable := safe_to_break_subtable_make(4, 0, 4, 0, 1)
	empty_subtable := Safe_To_Break_Subtable {
		wouldbe_start  = 4,
		wouldbe_end    = 4,
		eot_tail_start = 1,
		eot_tail_end   = 1,
	}
	last_subtable := safe_to_break_subtable_make(4, 4, 8, 1, 2)
	testing.expect_value(t, safe_to_break_subtable_accel_bytes(first_subtable), 4 * 4 + 8)
	testing.expect_value(t, safe_to_break_subtable_accel_bytes(empty_subtable), 0)
	accel := Safe_To_Break_Accel {
		wouldbe  = wouldbe,
		eot_tail = slice.clone_to_dynamic([]u64{1, 2}),
	}
	defer safe_to_break_accel_destroy(&accel)

	first, first_ok := safe_to_break_accel_subtable(&accel, first_subtable)
	testing.expect(t, first_ok)
	testing.expect(t, safe_to_break_wouldbe_matches(&first, 99, 7, true))
	testing.expect(t, safe_to_break_eot_safe_high(&first, 64))
	testing.expect(t, !safe_to_break_eot_safe_high(&first, 65))
	testing.expect(t, !safe_to_break_eot_safe_high(&first, 128))

	empty, empty_ok := safe_to_break_accel_subtable(&accel, empty_subtable)
	testing.expect(t, empty_ok)
	testing.expect_value(t, len(empty.wouldbe), 0)
	testing.expect_value(t, len(empty.eot_tail), 0)

	last, last_ok := safe_to_break_accel_subtable(&accel, last_subtable)
	testing.expect(t, last_ok)
	testing.expect(t, safe_to_break_wouldbe_matches(&last, 99, 9, false))
	testing.expect(t, !safe_to_break_eot_safe_high(&last, 64))
	testing.expect(t, safe_to_break_eot_safe_high(&last, 65))
}

@(test)
port__aat__common__tests__output_deleted_glyph_at_end_of_text_marks_output :: proc(t: ^testing.T) {
	testkit.begin(t)
	source := aat_test_font(t, AAT_TEST_MORX_ONE)
	defer read_fonts.font_destroy(&source)
	font := read_fonts.instance_builder_build(read_fonts.font_instance_builder(&source))
	defer read_fonts.font_destroy(&font)
	shaper_font := shaper_font_make(&font)
	plan := shape_plan_make(&font, .Left_To_Right, nil, nil, nil)
	defer shape_plan_destroy(&plan)

	buffer := buffer_make()
	defer buffer_destroy(&buffer)
	buffer_push(&buffer, u32('A'), 0)
	buffer_clear_output(&buffer)
	buffer_next_glyph(&buffer)

	c_ := aat_apply_context_make(&plan, shaper_font_layout(&shaper_font), SCALE_DEFAULT, &buffer)
	aat_apply_context_output_glyph(&c_, DELETED_GLYPH)

	testing.expect_value(t, c_.buffer.out_len, 2)
	last := buffer_prev(c_.buffer)
	if !testing.expect(t, last != nil) {
		return
	}
	testing.expect_value(t, last.glyph_id, DELETED_GLYPH)
	testing.expect(t, glyph_info_is_aat_deleted(last))
}

@(test)
port__aat__common__tests__ligature_deletion_enables_later_subtables_in_short_and_cached_buffers :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	font := aat_test_font(t, AAT_TEST_LIGATURE_DELETION)
	defer read_fonts.font_destroy(&font)
	shaper_font := shaper_font_make(&font)
	// The font ligates 1,2 into 3, then a deleted-glyph transition
	// enables substitution 4 -> 5. Four glyphs enable the glyph set.
	Case :: struct {
		text:     string,
		expected: []u32,
	}
	for c_ in ([]Case{{"abc", {3, 5}}, {"abcc", {3, 5, 4}}}) {
		buffer := buffer_make()
		defer buffer_destroy(&buffer)
		push_str(&buffer, c_.text)
		buffer_set_direction(&buffer, .Left_To_Right)
		err := shape(&shaper_font, &buffer, {})
		testing.expectf(t, err == nil, "shape: %v", err)
		glyphs := make([dynamic]u32, context.temp_allocator)
		for info in buffer_glyph_infos(&buffer) {
			append(&glyphs, info.glyph_id)
		}
		testing.expectf(t, slice.equal(glyphs[:], c_.expected), "%s: got %v, want %v", c_.text, glyphs, c_.expected)
	}
}

// Which of the caches of `morx`, `mort`, `kern` and `kerx` exist.
aat_initialized :: proc(cache: ^Aat_Cache) -> [4]bool {
	return {cache.morx != nil, cache.mort != nil, cache.kern != nil, cache.kerx != nil}
}

// A buffer of `text`, with its script and direction guessed from it. Free it
// with `buffer_destroy`.
aat_text_buffer :: proc(text: string) -> Buffer {
	buffer := buffer_make()
	push_str(&buffer, text)
	for info in buffer.info {
		script := unicode_script(info.glyph_id)
		if script != SCRIPT_COMMON && script != SCRIPT_INHERITED && script != SCRIPT_UNKNOWN {
			buffer.script = script
			break
		}
	}
	if script, has_script := buffer.script.?; has_script {
		buffer.direction, _ = direction_from_script(script)
	}
	if buffer.direction == .Invalid {
		buffer.direction = .Left_To_Right
	}
	return buffer
}

// Free it with `buffer_destroy`.
aat_shape_text :: proc(shaper: ^Shaper_Font, text: string, plan: ^Shape_Plan) -> (buffer: Buffer, err: Shape_Error) {
	buffer = aat_text_buffer(text)
	err = shape(shaper, &buffer, Shape_Options{plan = plan})
	return buffer, err
}

// Free it with `shape_plan_destroy`.
aat_plan_for_text :: proc(font: ^read_fonts.Font, text: string) -> Shape_Plan {
	buffer := aat_text_buffer(text)
	defer buffer_destroy(&buffer)
	return shape_plan_make(font, buffer.direction, buffer.script, nil, nil)
}

@(test)
port__aat__tests__gpos_kerning_leaves_legacy_kern_cache_uninitialized :: proc(t: ^testing.T) {
	testkit.begin(t)
	font := aat_test_font(t, AAT_TEST_PT_SANS_CAPTION)
	defer read_fonts.font_destroy(&font)
	shaper := shaper_font_make(&font)
	aat := shaper_font_layout(&shaper).aat
	cache := aat.cache
	if !testing.expect(t, cache != nil) {
		return
	}
	testing.expect(t, aat.tables.kern != nil)
	testing.expect_value(t, aat_initialized(cache), [4]bool{})

	plan := aat_plan_for_text(&font, "AV")
	defer shape_plan_destroy(&plan)
	testing.expect(t, plan.apply_gpos)
	testing.expect(t, !plan.apply_kern)
	testing.expect_value(t, aat_initialized(cache), [4]bool{})
	buffer, err := aat_shape_text(&shaper, "AV", &plan)
	defer buffer_destroy(&buffer)
	testing.expectf(t, err == nil, "shape: %v", err)
	testing.expect_value(t, aat_initialized(cache), [4]bool{})
}

@(test)
port__aat__tests__aat_caches_initialize_on_first_shape_and_are_shared :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		bytes:       []u8,
		text:        string,
		cache_index: int,
	}
	cases := [?]Case {
		{AAT_TEST_MORX_TWENTYEIGHT, "AxEyDyy", 0},
		{AAT_TEST_MORT, "ABCEFGX", 1},
		{AAT_TEST_KERN_ONE, "uTuT", 2},
	}
	for c_ in cases {
		font := aat_test_font(t, c_.bytes)
		defer read_fonts.font_destroy(&font)
		shaper := shaper_font_make(&font)
		cache := shaper_font_layout(&shaper).aat.cache
		if !testing.expect(t, cache != nil) {
			return
		}
		testing.expect_value(t, aat_initialized(cache), [4]bool{})
		plan := aat_plan_for_text(&font, c_.text)
		defer shape_plan_destroy(&plan)
		testing.expect_value(t, aat_initialized(cache), [4]bool{})

		first, first_err := aat_shape_text(&shaper, c_.text, &plan)
		defer buffer_destroy(&first)
		testing.expectf(t, first_err == nil, "shape: %v", first_err)
		expected: [4]bool
		expected[c_.cache_index] = true
		testing.expect_value(t, aat_initialized(cache), expected)

		instance := read_fonts.instance_builder_build(read_fonts.font_instance_builder(&font))
		defer read_fonts.font_destroy(&instance)
		second_shaper := shaper_font_make(&instance)
		testing.expect(t, cache == shaper_font_layout(&second_shaper).aat.cache)
		second, second_err := aat_shape_text(&second_shaper, c_.text, &plan)
		defer buffer_destroy(&second)
		testing.expectf(t, second_err == nil, "shape: %v", second_err)
		// Each glyph's id, cluster, position and flags.
		testing.expect_value(t, options_glyphs_text(&first), options_glyphs_text(&second))
		testing.expect_value(t, aat_initialized(cache), expected)
	}
}

// What the table function of the test below captures: its `kerx` table.
Aat_Kerx_Env :: struct {
	kerx: [dynamic]u8, // Owned.
}

aat_kerx_env_destroy :: proc(self: ^Aat_Kerx_Env) {
	delete(self.kerx)
}

// The `kerx` table of the closure, and the other tables of TestKERNOne.otf.
aat_kerx_env_table :: proc(env: rawptr, tag: font_types.Tag) -> (blob: read_fonts.Blob, ok: bool) {
	if tag == {'k', 'e', 'r', 'x'} {
		return read_fonts.blob_from_dynamic(slice.clone_to_dynamic((^Aat_Kerx_Env)(env).kerx[:])), true
	}
	source, err := read_fonts.font_ref_make(AAT_TEST_KERN_ONE)
	if err != nil {
		return {}, false
	}
	data := read_fonts.font_ref_data_for_tag(&source, tag) or_return
	return read_fonts.blob_from_dynamic(slice.clone_to_dynamic(data.bytes)), true
}

@(test)
port__aat__tests__kerx_cache_initializes_without_legacy_kern_cache :: proc(t: ^testing.T) {
	testkit.begin(t)
	source_font := aat_test_font(t, AAT_TEST_KERN_ONE)
	defer read_fonts.font_destroy(&source_font)
	charmap := read_fonts.font_charmap(&source_font)
	left_id, left_ok := read_fonts.charmap_map_unicode(charmap, u32('u'))
	testing.expect(t, left_ok)
	right_id, right_ok := read_fonts.charmap_map_unicode(charmap, u32('T'))
	testing.expect(t, right_ok)
	left, right := u16(left_id), u16(right_id)
	// A format-0 kerx subtable with one horizontal pair adjustment of -100.
	kerx := make([dynamic]u8)
	//odinfmt: disable
	append(&kerx,
		0, 2, 0, 0, // version 2, padding
		0, 0, 0, 1, // nTables
		0, 0, 0, 34, // subtable length
		0, 0, 0, 0, // coverage: horizontal, format 0
		0, 0, 0, 0, // tupleCount
		0, 0, 0, 1, // nPairs
		0, 0, 0, 6, // searchRange
		0, 0, 0, 0, // entrySelector
		0, 0, 0, 0, // rangeShift
	)
	//odinfmt: enable
	append_u16s(&kerx, int(left), int(right), -100)
	font, font_ok := read_fonts.font_make(
		read_fonts.source_from_arc(
			support.arc_closure_create(
				Aat_Kerx_Env{kerx},
				read_fonts.Table_Fn(aat_kerx_env_table),
				aat_kerx_env_destroy,
			),
		),
		0,
	)
	defer read_fonts.font_destroy(&font)
	testing.expect(t, font_ok, "not a font")
	shaper := shaper_font_make(&font)
	aat := shaper_font_layout(&shaper).aat
	cache := aat.cache
	if !testing.expect(t, cache != nil) {
		return
	}
	testing.expect(t, aat.tables.kern != nil)
	testing.expect(t, aat.tables.kerx != nil)
	plan := aat_plan_for_text(&font, "uT")
	defer shape_plan_destroy(&plan)
	testing.expect(t, plan.apply_kerx)
	testing.expect(t, !plan.apply_kern)
	testing.expect_value(t, aat_initialized(cache), [4]bool{})

	buffer, err := aat_shape_text(&shaper, "uT", &plan)
	defer buffer_destroy(&buffer)
	testing.expectf(t, err == nil, "shape: %v", err)
	testing.expect_value(t, aat_initialized(cache), [4]bool{false, false, false, true})
	positions := buffer_glyph_positions(&buffer)
	if !testing.expect_value(t, len(positions), 2) {
		return
	}
	testing.expect_value(
		t,
		positions[0].x_advance,
		shaper_font_glyph_h_advance(&shaper, font_types.Glyph_Id(left)) - 50,
	)
	testing.expect_value(
		t,
		positions[1].x_advance,
		shaper_font_glyph_h_advance(&shaper, font_types.Glyph_Id(right)) - 50,
	)
	testing.expect_value(t, positions[1].x_offset, -50)
}

// One of the threads of the test below.
Aat_Concurrent_Shape :: struct {
	font:       ^read_fonts.Font,
	plan:       ^Shape_Plan,
	barrier:    ^sync.Barrier,
	buffer:     Buffer, // Owned: what the thread shaped.
	err:        Shape_Error,
	morx_cache: ^Morph_Table_Cache,
}

@(test)
port__aat__tests__concurrent_first_shapes_share_morx_cache :: proc(t: ^testing.T) {
	testkit.begin(t)
	font := aat_test_font(t, AAT_TEST_MORX_TWENTYEIGHT)
	defer read_fonts.font_destroy(&font)
	shaper := shaper_font_make(&font)
	cache := shaper_font_layout(&shaper).aat.cache
	if !testing.expect(t, cache != nil) {
		return
	}
	plan := aat_plan_for_text(&font, "AxEyDyy")
	defer shape_plan_destroy(&plan)
	barrier: sync.Barrier
	sync.barrier_init(&barrier, 4)
	testing.expect_value(t, aat_initialized(cache), [4]bool{})
	results: [4]Aat_Concurrent_Shape
	threads: [4]^thread.Thread
	for &result, i in results {
		result.font = &font
		result.plan = &plan
		result.barrier = &barrier
		threads[i] = thread.create_and_start_with_data(&result, proc(data: rawptr) {
			result := (^Aat_Concurrent_Shape)(data)
			shaper := shaper_font_make(result.font)
			sync.barrier_wait(result.barrier)
			result.buffer, result.err = aat_shape_text(&shaper, "AxEyDyy", result.plan)
			result.morx_cache = aat_data_morx_cache(shaper_font_layout(&shaper).aat)
		})
	}
	for th in threads {
		thread.join(th)
		thread.destroy(th)
	}
	for &result in results {
		testing.expectf(t, result.err == nil, "shape: %v", result.err)
		testing.expect(t, result.morx_cache != nil)
		testing.expect_value(t, options_glyphs_text(&result.buffer), options_glyphs_text(&results[0].buffer))
		testing.expect(t, result.morx_cache == results[0].morx_cache)
	}
	for &result in results {
		buffer_destroy(&result.buffer)
	}
	testing.expect_value(t, aat_initialized(cache), [4]bool{true, false, false, false})
}

// AAT layout and `trak`, golden (testdata/aat-01/README.md)

// The rows of a file of testdata/aat-01 that start with `kind`, in the temp
// allocator.
aat_rows :: proc(t: ^testing.T, name, kind: string, count: int) -> [][]string {
	context.allocator = context.temp_allocator
	data: []u8
	all_rows, _ := golden_rows(t, name, &data)
	rows := make([dynamic][]string)
	for row in all_rows {
		if row[0] == kind {
			append(&rows, row)
		}
	}
	testing.expectf(t, len(rows) == count, "%d %s rows, want %d", len(rows), kind, count)
	return rows[:]
}

// The integers of `field`, separated by spaces; in the temp allocator.
aat_ints :: proc(t: ^testing.T, field: string) -> []int {
	values := make([dynamic]int, context.temp_allocator)
	for text in strings.split(field, " ", context.temp_allocator) {
		append(&values, golden_int(t, text))
	}
	return values[:]
}

// The hex words of `field`, separated by commas; none for `-`. In the temp
// allocator.
aat_words :: proc(t: ^testing.T, field: string) -> []u64 {
	if field == "-" {
		return nil
	}
	words := make([dynamic]u64, context.temp_allocator)
	for text in strings.split(field, ",", context.temp_allocator) {
		value, ok := strconv.parse_u64_of_base(text, 16)
		testing.expectf(t, ok, "hex number %q", text)
		append(&words, value)
	}
	return words[:]
}

@(test)
port__aat__layout__golden_mappings :: proc(t: ^testing.T) {
	testkit.begin(t)
	rows := aat_rows(t, "aat-01/leaf.tsv", "mapping", 78)
	mappings := feature_mappings[:]
	if !testing.expect_value(t, len(mappings), len(rows)) {
		return
	}
	for row, i in rows {
		m := mappings[i]
		testing.expectf(
			t,
			m.ot_feature_tag == golden_tag(row[1]),
			"mapping %d: %v, want %s",
			i,
			m.ot_feature_tag,
			row[1],
		)
		got := fmt.tprintf("%d %d %d", m.aat_feature_type, m.selector_to_enable, m.selector_to_disable)
		testing.expectf(t, got == row[2], "%s: got %s, want %s", row[1], got, row[2])
	}
}

@(test)
port__aat__golden_blocklist :: proc(t: ^testing.T) {
	testkit.begin(t)
	for row in aat_rows(t, "aat-01/leaf.tsv", "blocklisted", 10) {
		lengths := aat_ints(t, row[1])
		got := is_morx_blocklisted(u32(lengths[0]), u32(lengths[1]), u32(lengths[2]))
		testing.expectf(t, got == (row[2] == "1"), "%s: got %v, want %s", row[1], got, row[2])
	}
}

@(test)
port__aat__common__golden_safe_to_break :: proc(t: ^testing.T) {
	testkit.begin(t)
	for row in aat_rows(t, "aat-01/leaf.tsv", "pack", 24) {
		input := aat_ints(t, row[1])
		packed := pack_wouldbe(i32(input[0]), input[1] == 1)
		testing.expectf(t, int(packed) == golden_int(t, row[2]), "pack %s: got %d, want %s", row[1], packed, row[2])
	}
	for row in aat_rows(t, "aat-01/leaf.tsv", "view", 60) {
		input := strings.split(row[1], " ", context.temp_allocator)
		wouldbe := make([dynamic]i32, context.temp_allocator)
		for word in aat_words(t, input[1]) {
			append(&wouldbe, i32(u32(word)))
		}
		view := Safe_To_Break {
			n_classes = u32(golden_int(t, input[0])),
			wouldbe   = wouldbe[:],
			eot_tail  = aat_words(t, input[2]),
		}
		b := strings.builder_make(context.temp_allocator)
		for class in 0 ..< u16(10) {
			for state in 0 ..< i32(3) {
				for advance in ([2]bool{false, true}) {
					strings.write_rune(&b, bit(safe_to_break_wouldbe_matches(&view, class, state, advance)))
				}
			}
		}
		fmt.sbprintf(&b, " %r ", bit(safe_to_break_wouldbe_matches(&view, 1, 0x7fff, true)))
		states := [?]i32{64, 65, 100, 126, 127, 128, 129, 191, 192, 200, 255, 256, 319, 320, 0x7fff, 0xffff}
		for state in states {
			strings.write_rune(&b, bit(safe_to_break_eot_safe_high(&view, state)))
		}
		got := strings.to_string(b)
		testing.expectf(t, got == row[2], "view %s: got %s, want %s", row[1], got, row[2])
	}
}

// The two sets a lookup row's table collects, through `Aat_Lookup` or
// `Typed_Lookup`; the filter takes even values.
aat_collected :: proc($T: typeid, table: []u8, num_glyphs: u32, typed: bool) -> (all: string, filtered: string) {
	multiple :: proc(value: T, divisor: u32) -> bool {return u32(value) % divisor == 0}
	data := read_fonts.Font_Data{table}
	sets: [2]read_fonts.U32_Set
	defer for &set in sets {
		read_fonts.u32_set_destroy(&set)
	}
	if typed {
		lookup, err := read_fonts.font_read_read(read_fonts.Typed_Lookup(T), data)
		if err != nil {
			return "unreadable", "unreadable"
		}
		typed_lookup_collect_glyphs(&lookup, &sets[0], num_glyphs)
		typed_lookup_collect_glyphs_filtered(&lookup, &sets[1], num_glyphs, multiple, u32(2))
	} else {
		lookup, err := read_fonts.font_read_read(read_fonts.Aat_Lookup, data)
		if err != nil {
			return "unreadable", "unreadable"
		}
		aat_lookup_collect_glyphs(&lookup, T, &sets[0], num_glyphs)
		aat_lookup_collect_glyphs_filtered(&lookup, T, &sets[1], num_glyphs, multiple, u32(2))
	}
	texts: [2]string
	for &set, i in sets {
		b := strings.builder_make(context.temp_allocator)
		set_text(&b, &set)
		texts[i] = strings.to_string(b)
	}
	return texts[0], texts[1]
}

@(test)
port__aat__common__golden_lookups :: proc(t: ^testing.T) {
	testkit.begin(t)
	rows := golden_table(t, "aat-01/lookups.tsv", 5)
	testing.expect_value(t, len(rows), 540)
	for row in rows {
		num_glyphs := u32(golden_int(t, row[1]))
		table := golden_bytes(t, row[2])
		for typed in ([2]bool{false, true}) {
			all, filtered: string
			switch row[0] {
			case "u16":
				all, filtered = aat_collected(u16, table, num_glyphs, typed)
			case "u32":
				all, filtered = aat_collected(u32, table, num_glyphs, typed)
			case "glyph":
				all, filtered = aat_collected(font_types.Glyph_Id16, table, num_glyphs, typed)
			}
			testing.expectf(t, all == row[3], "%v: all %s, want %s", row[:3], all, row[3])
			testing.expectf(t, filtered == row[4], "%v: filtered %s, want %s", row[:3], filtered, row[4])
		}
	}
}

// The glyphs of a field, none for `-`.
aat_infos :: proc(t: ^testing.T, field: string) -> []Glyph_Info {
	return nil if field == "-" else parse_infos(t, field)
}

// The glyphs as the golden files have them; `-` for none.
aat_infos_text :: proc(infos: []Glyph_Info) -> string {
	if len(infos) == 0 {
		return "-"
	}
	b := strings.builder_make(context.temp_allocator)
	infos_text(&b, infos)
	return strings.to_string(b)
}

// A buffer of `infos`, with room for positions. Free it with `buffer_destroy`.
aat_golden_buffer :: proc(infos: []Glyph_Info) -> Buffer {
	buffer := buffer_make()
	append(&buffer.info, ..infos)
	buffer.len = len(buffer.info)
	resize(&buffer.pos, buffer.len)
	return buffer
}

@(test)
port__aat__trak__golden_runs :: proc(t: ^testing.T) {
	testkit.begin(t)
	table: []u8
	runs := 0
	data: []u8
	defer delete(data)
	rows, _ := golden_rows(t, "aat-01/trak.tsv", &data)
	for row in rows {
		if row[0] == "table" {
			table = golden_bytes(t, row[1])
			_, err := read_fonts.font_read_read(read_fonts.Trak, read_fonts.Font_Data{table})
			testing.expect(t, (err == nil) == (row[2] == "1"))
			continue
		}
		runs += 1
		tables: Cached_Aat_Tables
		if parsed, err := read_fonts.font_read_read(read_fonts.Trak, read_fonts.Font_Data{table}); err == nil {
			tables.trak = parsed
		}
		aat := Aat_Data {
			tables = &tables,
		}
		layout := Layout_Data {
			ot           = &empty_ot_data,
			aat          = &aat,
			units_per_em = 1000,
			apply_trak   = true,
		}
		params := strings.split(row[1], " ", context.temp_allocator)
		scale := scale_make(
			[2]i32{i32(golden_int(t, params[0])), i32(golden_int(t, params[1]))},
			i32(golden_int(t, params[2])),
		)
		point_size: Maybe(f32)
		if params[3] != "-" {
			point_size = transmute(f32)parse_hex(t, params[3])
		}
		buffer := aat_golden_buffer(aat_infos(t, row[2]))
		defer buffer_destroy(&buffer)
		buffer_allocate_unicode_vars(&buffer)
		buffer.direction = golden_direction(t, params[4])
		if row[3] != "-" {
			for text, i in strings.split(row[3], " ", context.temp_allocator) {
				colon := strings.index_byte(text, ':')
				buffer.pos[i].x_advance = i32(golden_int(t, text[:colon]))
				buffer.pos[i].y_advance = i32(golden_int(t, text[colon + 1:]))
			}
		}
		buffer.have_positions = params[5] == "1"

		plan: Shape_Plan
		found := trak_apply(&plan, layout, scale, point_size, &buffer)
		b := strings.builder_make(context.temp_allocator)
		for pos, i in buffer.pos {
			fmt.sbprintf(&b, "%s%d:%d", "" if i == 0 else " ", pos.x_advance, pos.y_advance)
		}
		result := fmt.tprintf("%r %r", bit(found), bit(buffer.have_positions))
		advances := strings.to_string(b) if len(buffer.pos) > 0 else "-"
		testing.expectf(t, result == row[4], "%v: got %s, want %s", row[1:4], result, row[4])
		testing.expectf(t, advances == row[5], "%v: got %s, want %s", row[1:4], advances, row[5])
	}
	testing.expect_value(t, runs, 540)
}

@(test)
port__aat__common__golden_contexts :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := font_cache_make(t)
	defer font_cache_destroy(&fonts)
	rows := golden_table(t, "aat-01/context.tsv", 7)
	testing.expect_value(t, len(rows), 240)
	for row in rows {
		font := aat_golden_font(t, &fonts, row[0])
		if font == nil {
			continue
		}
		shaper_font := shaper_font_make(font)
		buffer := aat_golden_buffer(aat_infos(t, row[2]))
		defer buffer_destroy(&buffer)
		buffer.direction = .Left_To_Right
		buffer_allocate_unicode_vars(&buffer)
		buffer_allocate_gsubgpos_vars(&buffer)
		plan: Shape_Plan
		c_ := aat_apply_context_make(&plan, shaper_font_layout(&shaper_font), SCALE_DEFAULT, &buffer)
		set: read_fonts.U32_Set
		defer read_fonts.u32_set_destroy(&set)
		if row[1] != "none" {
			for glyph in aat_words(t, row[1]) {
				read_fonts.u32_set_insert(&set, u32(glyph))
			}
			c_.first_set = &set
			c_.first_digest = set_digest(&set)
		}

		results := strings.builder_make(context.temp_allocator)
		for op in strings.split(row[3], " ", context.temp_allocator) {
			parts := strings.split(op, ":", context.temp_allocator)
			switch parts[0] {
			case "glyph_set":
				aat_apply_context_setup_buffer_glyph_set(&c_)
			case "digest":
				aat_apply_context_setup_buffer_digest(&c_, golden_int(t, parts[1]))
			case "clear_output":
				buffer_clear_output(c_.buffer)
			case "next":
				buffer_next_glyph(c_.buffer)
			case "sync":
				buffer_sync(c_.buffer)
			case "output":
				ok := aat_apply_context_output_glyph(&c_, parse_hex(t, parts[1]))
				strings.write_rune(&results, bit(ok))
			case "replace":
				ok := aat_apply_context_replace_glyph(&c_, parse_hex(t, parts[1]))
				strings.write_rune(&results, bit(ok))
			case "delete":
				strings.write_rune(&results, bit(aat_apply_context_delete_glyph(&c_)))
			case "inplace":
				ok := aat_apply_context_replace_glyph_inplace(&c_, golden_int(t, parts[1]), parse_hex(t, parts[2]))
				strings.write_rune(&results, bit(ok))
			case "reverse":
				aat_apply_context_reverse_buffer(&c_)
			case "intersects":
				strings.write_rune(&results, bit(aat_apply_context_buffer_intersects_machine(&c_)))
			case:
				testing.expectf(t, false, "operation %q", op)
			}
		}
		remove_deleted_glyphs(&buffer)

		state := strings.builder_make(context.temp_allocator)
		masks := buffer.digest.masks
		fmt.sbprintf(
			&state,
			"%r %d %r %x %x.%x.%x ",
			bit(c_.buffer_is_reversed),
			buffer.len,
			bit(buffer.successful),
			transmute(u32)buffer.scratch_flags,
			masks[0],
			masks[1],
			masks[2],
		)
		set_text(&state, &buffer.glyph_set)
		got := [3]string {
			strings.to_string(results),
			strings.to_string(state),
			aat_infos_text(buffer.info[:buffer.len]),
		}
		for text, i in got {
			testing.expectf(t, text == row[4 + i], "%v: got %s, want %s", row[:4], text, row[4 + i])
		}
	}
}

// The named font of testdata/fonts.tsv or testdata/aat-01/fonts at its default
// position; nil for a system font to skip. Borrowed from `fonts`.
aat_golden_font :: proc(t: ^testing.T, fonts: ^Font_Cache, name: string) -> ^read_fonts.Font {
	if name not_in fonts.entries && name not_in fonts.loaded {
		rel := strings.concatenate({"testdata/aat-01/fonts/", name}, context.temp_allocator)
		data, err := os.read_entire_file(testkit.package_file(rel), context.temp_allocator)
		if !testing.expectf(t, err == nil, "could not read %s: %s", rel, os.error_string(err)) {
			return nil
		}
		fonts.loaded[name] = {new_clone(aat_test_font(t, data))}
	}
	return font_cache_get(t, fonts, name)
}

// Writes what one subtable's cache holds.
aat_golden_subtable_text :: proc(
	b: ^strings.Builder,
	readable: bool,
	start_end_safe_to_break: u64,
	safe_to_break: Safe_To_Break_Subtable,
	digest: Set_Digest,
	sets: []^read_fonts.U32_Set,
) {
	fmt.sbprintf(
		b,
		"%r:%x:%d-%d:%d-%d:%x.%x.%x",
		bit(readable),
		start_end_safe_to_break,
		safe_to_break.wouldbe_start,
		safe_to_break.wouldbe_end,
		safe_to_break.eot_tail_start,
		safe_to_break.eot_tail_end,
		digest.masks[0],
		digest.masks[1],
		digest.masks[2],
	)
	for set in sets {
		strings.write_byte(b, ':')
		set_text(b, set)
	}
	strings.write_byte(b, ';')
}

// What a table's caches hold; `-` for nil.
aat_golden_cache_text :: proc(cache: ^$C) -> string {
	if cache == nil {
		return "-"
	}
	b := strings.builder_make(context.temp_allocator)
	for &subtable, i in cache.subtables {
		_, readable := subtable.kind.?
		when C == Morph_Table_Cache {
			descriptor := cache.descriptors[i]
			fmt.sbprintf(&b, "%d.%x.%x/", descriptor.chain_index, descriptor.coverage, descriptor.sub_feature_flags)
			digest := subtable.glyph_digest
			sets := [?]^read_fonts.U32_Set{&subtable.glyph_set}
		} else {
			_ = i
			digest := subtable.first_digest
			sets := [?]^read_fonts.U32_Set{&subtable.first_set, &subtable.second_set}
		}
		aat_golden_subtable_text(
			&b,
			readable,
			subtable.start_end_safe_to_break,
			subtable.safe_to_break,
			digest,
			sets[:],
		)
	}
	strings.write_byte(&b, '|')
	for word in cache.safe_to_break.wouldbe {
		fmt.sbprintf(&b, " %x", word)
	}
	strings.write_string(&b, " |")
	for word in cache.safe_to_break.eot_tail {
		fmt.sbprintf(&b, " %x", word)
	}
	return fmt.tprintf("%d:%016x", len(cache.subtables), fnv1a_text(strings.to_string(b)))
}

// A font's tables and caches, then random runs through the entry points of
// aat_layout.odin.
@(test)
port__aat__layout__golden_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := font_cache_make(t)
	defer font_cache_destroy(&fonts)
	rows := golden_table(t, "aat-01/fonts.tsv", 8)
	testing.expect_value(t, len(rows), 21)
	for row in rows {
		name := row[0]
		font := aat_golden_font(t, &fonts, name)
		if font == nil {
			continue
		}
		shaper_font := shaper_font_make(font)
		layout := shaper_font_layout(&shaper_font)
		tables := layout.aat.tables
		present := [8]bool {
			tables.morx != nil,
			tables.mort != nil,
			tables.ankr != nil,
			tables.kern != nil,
			tables.kerx != nil,
			tables.trak != nil,
			tables.feat != nil,
			tables.ltag != nil,
		}
		bits := strings.builder_make(context.temp_allocator)
		for p in present {
			strings.write_rune(&bits, bit(p))
		}
		got := [7]string {
			strings.to_string(bits),
			fmt.tprintf("%d", tables.num_glyphs),
			aat_golden_cache_text(aat_data_morx_cache(layout.aat)),
			aat_golden_cache_text(aat_data_mort_cache(layout.aat)),
			aat_golden_cache_text(aat_data_kern_cache(layout.aat)),
			aat_golden_cache_text(aat_data_kerx_cache(layout.aat)),
			"", // the hashes of the runs below
		}

		sets := make([dynamic][]u32, context.temp_allocator)
		add_set :: proc(sets: ^[dynamic][]u32, set: ^read_fonts.U32_Set) {
			glyphs := make([dynamic]u32, context.temp_allocator)
			it := read_fonts.u32_set_iter(set)
			for glyph in read_fonts.u32_set_iter_next(&it) {
				append(&glyphs, glyph)
			}
			append(sets, glyphs[:])
		}
		if cache := aat_data_morx_cache(layout.aat); cache != nil {
			for &subtable in cache.subtables {
				add_set(&sets, &subtable.glyph_set)
			}
		}
		if cache := aat_data_mort_cache(layout.aat); cache != nil {
			for &subtable in cache.subtables {
				add_set(&sets, &subtable.glyph_set)
			}
		}
		if cache := aat_data_kerx_cache(layout.aat); cache != nil {
			for &subtable in cache.subtables {
				add_set(&sets, &subtable.first_set)
			}
		}

		plans := [3]Shape_Plan {
			shape_plan_make(font, .Left_To_Right, SCRIPT_LATIN, nil, nil),
			shape_plan_make(font, .Right_To_Left, SCRIPT_LATIN, nil, nil),
			shape_plan_make(font, .Top_To_Bottom, SCRIPT_LATIN, nil, nil),
		}
		defer for &plan in plans {
			shape_plan_destroy(&plan)
		}
		rng := Xor_Shift{0x5eed_aa01_0005}
		hashes := strings.builder_make(context.temp_allocator)
		for chunk in 0 ..< 6 {
			hash := FNV_OFFSET
			for _ in 0 ..< 10 {
				aat_font_run(font, layout, &plans, sets[:], &rng, &hash)
			}
			write_space(&hashes, chunk)
			fmt.sbprintf(&hashes, "%016x", hash)
		}
		got[6] = strings.to_string(hashes)
		golden_expect_rest(t, "aat-01/fonts.tsv", row, 1, strings.join(got[:], "\t", context.temp_allocator))
	}
}

// Folds the result of one random run into `hash_`.
aat_font_run :: proc(
	font: ^read_fonts.Font,
	layout: Layout_Data,
	plans: ^[3]Shape_Plan,
	sets: [][]u32,
	rng: ^Xor_Shift,
	hash_: ^u64,
) {
	below :: proc(rng: ^Xor_Shift, #any_int n: u64) -> u64 {
		return xor_shift_next(rng) % n
	}
	set: []u32
	if len(sets) > 0 {
		set = sets[below(rng, len(sets))]
	}
	length := 1 + u32(below(rng, 16))
	infos := make([]Glyph_Info, int(length), context.temp_allocator)
	for &info, cluster in infos {
		if len(set) == 0 || below(rng, 5) == 0 {
			info.glyph_id = u32(below(rng, max(read_fonts.font_num_glyphs(font), 1)))
		} else {
			info.glyph_id = set[below(rng, len(set))]
		}
		info.cluster = u32(cluster)
	}
	features := make([dynamic]Feature, context.temp_allocator)
	if below(rng, 2) == 0 {
		mappings := feature_mappings[:]
		count := 1 + below(rng, 3)
		for _ in 0 ..< count {
			feature := Feature {
				tag = mappings[below(rng, len(mappings))].ot_feature_tag,
			}
			feature.value = u32(below(rng, 3))
			feature.start = FEATURE_GLOBAL_START
			feature.end = FEATURE_GLOBAL_END
			if below(rng, 3) == 0 {
				feature.start = u32(below(rng, length))
				feature.end = feature.start + u32(below(rng, 6))
			}
			append(&features, feature)
		}
	}
	plan_choices := [6]int{0, 0, 0, 1, 1, 2}
	plan := &plans[plan_choices[below(rng, 6)]]
	upem := i32(layout.units_per_em)
	scale: Scale
	switch below(rng, 3) {
	case 0:
		scale = SCALE_DEFAULT
	case 1:
		scale = scale_make([2]i32{1536, 1536}, upem)
	case:
		scale = scale_make([2]i32{-700, 90_000}, upem)
	}
	point_sizes := [5]Maybe(f32){nil, 6.0, 12.0, 17.5, 80.0}
	point_size := point_sizes[below(rng, 5)]
	remove_first := below(rng, 2) == 0

	buffer := aat_golden_buffer(infos)
	defer buffer_destroy(&buffer)
	buffer.direction = plan.direction
	buffer.max_ops = 4096
	if below(rng, 2) == 0 {
		buffer.flags = {.Produce_Unsafe_To_Concat}
	}
	buffer_allocate_unicode_vars(&buffer)
	buffer_allocate_gsubgpos_vars(&buffer)
	substitute_start(layout.ot, &buffer)
	if layout.aat.tables.morx != nil || layout.aat.tables.mort != nil {
		layout_substitute(plan, layout, &buffer, features[:])
	}
	if remove_first {
		remove_deleted_glyphs(&buffer)
	}
	buffer_clear_positions(&buffer)
	for &pos in buffer.pos {
		pos.x_advance = 500
		pos.y_advance = -900
	}
	layout_position(plan, layout, scale, &buffer)
	trak_apply(plan, layout, scale, point_size, &buffer)
	if !remove_first {
		remove_deleted_glyphs(&buffer)
	}
	for info, i in buffer.info[:buffer.len] {
		pos := buffer.pos[i]
		values := [10]u32 {
			info.glyph_id,
			info.mask,
			info.cluster,
			info.vars[0],
			info.vars[1],
			u32(pos.x_advance),
			u32(pos.y_advance),
			u32(pos.x_offset),
			u32(pos.y_offset),
			pos.var,
		}
		for value in values {
			fnv1a_u32(hash_, value)
		}
	}
	fnv1a_u32(hash_, max(u32))
}

// `kern` and `kerx`, golden (testdata/aat-03/README.md)

// A row of tables.tsv.
Kern_Golden_Font :: struct {
	name:       string,
	num_glyphs: u32,
	table:      []u8,
	ankr:       []u8,
}

// The fonts of tables.tsv whose table is `kind`, in the temp allocator.
kern_golden_fonts :: proc(t: ^testing.T, kind: string) -> []Kern_Golden_Font {
	fonts := make([dynamic]Kern_Golden_Font, context.temp_allocator)
	for row in golden_table(t, "aat-03/tables.tsv", 4) {
		if row[0][:len(kind)] == kind {
			font := Kern_Golden_Font {
				name       = row[0],
				num_glyphs = u32(golden_int(t, row[1])),
				table      = golden_bytes(t, row[2]),
				ankr       = golden_bytes(t, row[3]),
			}
			append(&fonts, font)
		}
	}
	testing.expectf(t, len(fonts) == 100, "%d %s fonts, want 100", len(fonts), kind)
	return fonts[:]
}

// Writes the ranges of a set, `first-last`; `-` for an empty one.
set_text :: proc(b: ^strings.Builder, set: ^read_fonts.U32_Set) {
	first := true
	ranges := read_fonts.u32_set_iter_ranges(set)
	for start, end in read_fonts.u32_set_range_iter_next(&ranges) {
		if !first {
			strings.write_byte(b, ',')
		}
		first = false
		fmt.sbprintf(b, "%d-%d", start, end)
	}
	if first {
		strings.write_byte(b, '-')
	}
}

// Writes what one subtable's cache holds, of `kern` or `kerx`.
subtable_cache_text :: proc(b: ^strings.Builder, cache: ^$C) {
	_, readable := cache.kind.?
	fmt.sbprintf(
		b,
		"%d %x %d,%d,%d,%d ",
		int(readable),
		cache.start_end_safe_to_break,
		cache.safe_to_break.wouldbe_start,
		cache.safe_to_break.wouldbe_end,
		cache.safe_to_break.eot_tail_start,
		cache.safe_to_break.eot_tail_end,
	)
	set_text(b, &cache.first_set)
	masks := cache.first_digest.masks
	fmt.sbprintf(b, " %d,%d,%d ", masks[0], masks[1], masks[2])
	set_text(b, &cache.second_set)
}

// The words of both parts in hex.
safe_to_break_accel_texts :: proc(accel: ^Safe_To_Break_Accel) -> (wouldbe: string, eot_tail: string) {
	words_text :: proc(words: []$T) -> string {
		if len(words) == 0 {
			return "-"
		}
		b := strings.builder_make(context.temp_allocator)
		for word, i in words {
			fmt.sbprintf(&b, "%s%x", "" if i == 0 else ",", word)
		}
		return strings.to_string(b)
	}
	return words_text(accel.wouldbe[:]), words_text(accel.eot_tail[:])
}

// Compares what the subtable caches of a table hold with its row of
// caches.tsv; `subtables` is the caches' texts, and nil when the table can't
// be read.
expect_caches :: proc(
	t: ^testing.T,
	rows: [][]string,
	name: string,
	accel: ^Safe_To_Break_Accel,
	subtables: Maybe([]string),
) {
	texts, readable := subtables.?
	wouldbe, eot_tail := safe_to_break_accel_texts(accel)
	got := strings.join(texts, " | ", context.temp_allocator) if readable else "unreadable"
	for row in rows {
		if row[0] == name {
			testing.expectf(t, wouldbe == row[1], "%s: wouldbe %s, want %s", name, wouldbe, row[1])
			testing.expectf(t, eot_tail == row[2], "%s: eot_tail %s, want %s", name, eot_tail, row[2])
			testing.expectf(t, got == row[3], "%s: caches %s, want %s", name, got, row[3])
			return
		}
	}
	testing.expectf(t, false, "caches.tsv has no row for %s", name)
}

@(test)
port__aat__kern__golden_caches :: proc(t: ^testing.T) {
	testkit.begin(t)
	rows := golden_table(t, "aat-03/caches.tsv", 4)
	for font in kern_golden_fonts(t, "kern") {
		accel: Safe_To_Break_Accel
		defer safe_to_break_accel_destroy(&accel)
		table, err := read_fonts.font_read_read(read_fonts.Kern, read_fonts.Font_Data{font.table})
		if err != nil {
			expect_caches(t, rows, font.name, &accel, nil)
			continue
		}
		texts := make([dynamic]string, context.temp_allocator)
		subtables := read_fonts.kern_subtables(&table)
		for subtable, subtable_err in read_fonts.kern_subtables_next(&subtables) {
			if subtable_err != nil {
				continue
			}
			subtable := subtable
			cache := kern_subtable_cache_make(&subtable, font.num_glyphs, &accel)
			defer kern_subtable_cache_destroy(&cache)
			b := strings.builder_make(context.temp_allocator)
			subtable_cache_text(&b, &cache)
			append(&texts, strings.to_string(b))
		}
		expect_caches(t, rows, font.name, &accel, texts[:])
	}
}

@(test)
port__aat__kerx__golden_caches :: proc(t: ^testing.T) {
	testkit.begin(t)
	rows := golden_table(t, "aat-03/caches.tsv", 4)
	for font in kern_golden_fonts(t, "kerx") {
		accel: Safe_To_Break_Accel
		defer safe_to_break_accel_destroy(&accel)
		table, err := read_fonts.font_read_read(read_fonts.Kerx, read_fonts.Font_Data{font.table})
		if err != nil {
			expect_caches(t, rows, font.name, &accel, nil)
			continue
		}
		texts := make([dynamic]string, context.temp_allocator)
		subtable_array := read_fonts.kerx_subtables(&table)
		subtables := read_fonts.var_len_array_iter(&subtable_array)
		for subtable, subtable_err in read_fonts.var_len_array_iter_next(&subtables) {
			if subtable_err != nil {
				continue
			}
			subtable := subtable
			cache := kerx_subtable_cache_make(&subtable, font.num_glyphs, &accel)
			defer kerx_subtable_cache_destroy(&cache)
			b := strings.builder_make(context.temp_allocator)
			subtable_cache_text(&b, &cache)
			append(&texts, strings.to_string(b))
		}
		expect_caches(t, rows, font.name, &accel, texts[:])
	}
}

// The AAT cache of a font with only `font`'s tables. Free it with
// `aat_cache_destroy`. The tables borrow `font`, not a cart.
kern_golden_cache :: proc(font: Kern_Golden_Font) -> (cache: Aat_Cache) {
	cache.budget = budget_for_table_bytes(len(font.table))
	cache.allocator = context.allocator
	cache.tables = new(Cached_Aat_Tables_Yoke)
	tables := &cache.tables.yoke
	tables.num_glyphs = font.num_glyphs
	data := read_fonts.Font_Data{font.table}
	if font.name[:4] == "kerx" {
		if kerx, err := read_fonts.font_read_read(read_fonts.Kerx, data); err == nil {
			tables.kerx = kerx
		}
	} else {
		if kern, err := read_fonts.font_read_read(read_fonts.Kern, data); err == nil {
			tables.kern = kern
		}
	}
	if len(font.ankr) > 0 {
		if ankr, err := read_fonts.font_read_read(read_fonts.Ankr, read_fonts.Font_Data{font.ankr}); err == nil {
			tables.ankr = ankr
		}
	}
	return cache
}

// Runs one row of apply.tsv and compares every field after its positions.
expect_kerned :: proc(t: ^testing.T, font: Kern_Golden_Font, cache: ^Aat_Cache, row: []string) {
	params := strings.fields(row[1], context.temp_allocator)
	scale := scale_make(
		[2]i32{i32(golden_int(t, params[1])), i32(golden_int(t, params[2]))},
		i32(golden_int(t, params[3])),
	)
	plan := Shape_Plan {
		kern_mask         = parse_hex(t, params[4]),
		requested_kerning = params[5] == "1",
	}
	buffer := buffer_make()
	defer buffer_destroy(&buffer)
	append(&buffer.info, ..parse_infos(t, row[2]))
	buffer.len = len(buffer.info)
	resize(&buffer.pos, buffer.len)
	buffer_clear_positions(&buffer)
	for item, i in strings.fields(row[3], context.temp_allocator) {
		parts := strings.split(item, ":", context.temp_allocator)
		buffer.pos[i].x_advance = i32(golden_int(t, parts[0]))
		buffer.pos[i].y_advance = i32(golden_int(t, parts[1]))
		buffer.pos[i].x_offset = i32(golden_int(t, parts[2]))
		buffer.pos[i].y_offset = i32(golden_int(t, parts[3]))
	}
	buffer.direction = golden_direction(t, params[0])
	if params[6] == "1" {
		buffer.flags = {.Produce_Unsafe_To_Concat}
	}
	buffer.cluster_level = u32(golden_int(t, params[7]))
	buffer.max_ops = i32(golden_int(t, params[8]))
	buffer_allocate_gsubgpos_vars(&buffer)

	aat := Aat_Data {
		cache  = cache,
		tables = &cache.tables.yoke,
	}
	layout := Layout_Data {
		ot           = &empty_ot_data,
		aat          = &aat,
		units_per_em = 1000,
	}
	ok: bool
	if font.name[:4] == "kerx" {
		// The context of a font without glyph classes.
		c_ := Aat_Apply_Context {
			plan         = &plan,
			layout       = layout,
			scale        = scale,
			buffer       = &buffer,
			first_digest = SET_DIGEST_FULL,
		}
		ok = kerx_apply(&c_)
	} else {
		ok = kern_apply(&plan, layout, scale, &buffer)
	}

	result := fmt.tprintf(
		"%d %x %d %d %d",
		int(ok),
		transmute(u32)buffer.scratch_flags,
		int(buffer.successful),
		buffer.idx,
		buffer.max_ops,
	)
	infos := strings.builder_make(context.temp_allocator)
	infos_text(&infos, buffer.info[:])
	positions := positions_text(buffer.pos[:])
	want_infos := row[2] if row[5] == "=" else row[5]
	want_positions := row[3] if row[6] == "=" else row[6]
	expect :: proc(t: ^testing.T, row: []string, what, got, want: string) {
		testing.expectf(t, got == want, "%s %s of %s: %s %s, want %s", row[0], row[1], row[2], what, got, want)
	}
	expect(t, row, "result", result, row[4])
	expect(t, row, "glyphs", strings.to_string(infos), want_infos)
	expect(t, row, "positions", positions, want_positions)
}

expect_table_kerned :: proc(t: ^testing.T, kind: string, count: int) {
	rows := golden_table(t, "aat-03/apply.tsv", 7)
	seen := 0
	for font in kern_golden_fonts(t, kind) {
		cache := kern_golden_cache(font)
		defer aat_cache_destroy(&cache)
		for row in rows {
			if row[0] == font.name {
				seen += 1
				expect_kerned(t, font, &cache, row)
			}
		}
	}
	testing.expectf(t, seen == count, "%d %s rows, want %d", seen, kind, count)
}

@(test)
port__aat__kern__golden_applications :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_table_kerned(t, "kern", 423)
}

@(test)
port__aat__kerx__golden_applications :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_table_kerned(t, "kerx", 450)
}

// Shaping and fallbacks, golden (testdata/shape-01/README.md)

// A testdata TSV's rows, each of `columns` fields. In the temp allocator.
golden_table :: proc(t: ^testing.T, name: string, columns: int) -> [][]string {
	context.allocator = context.temp_allocator
	data: []u8
	all_rows, _ := golden_rows(t, name, &data)
	rows := make([dynamic][]string)
	for row in all_rows {
		complete := len(row) == columns || len(row) < columns && golden_has_digest(row)
		if testing.expectf(t, complete, "%s: %d fields in %v", name, len(row), row) {
			append(&rows, row)
		}
	}
	testing.expectf(t, len(rows) > 0, "%s has no rows", name)
	return rows[:]
}

// The fonts of testdata/fonts.tsv, each read on first use.
Font_Cache :: struct {
	data:    []u8, // Owned. The text of fonts.tsv, which `entries` borrows.
	entries: map[string]Golden_Font,
	loaded:  map[string]Cached_Font,
}

Cached_Font :: struct {
	font: ^read_fonts.Font, // Owned. Nil for a system font to skip.
}

font_cache_make :: proc(t: ^testing.T) -> (fonts: Font_Cache) {
	fonts.entries, _ = golden_fonts(t, &fonts.data)
	fonts.loaded = make(map[string]Cached_Font, context.allocator)
	return fonts
}

font_cache_destroy :: proc(self: ^Font_Cache) {
	for _, entry in self.loaded {
		if entry.font != nil {
			read_fonts.font_destroy(entry.font)
			free(entry.font)
		}
	}
	delete(self.loaded)
	delete(self.data)
	self^ = {}
}

// The named font at its default position; nil for a system font that is
// missing or whose SHA-256 is not the recorded one.
font_cache_get :: proc(t: ^testing.T, self: ^Font_Cache, name: string) -> ^read_fonts.Font {
	if cached, ok := self.loaded[name]; ok {
		return cached.font
	}
	font: ^read_fonts.Font
	entry, found := self.entries[name]
	if testing.expectf(t, found, "fonts.tsv has no %s", name) {
		font = font_cache_read(t, entry)
	}
	self.loaded[name] = {font}
	return font
}

font_cache_read :: proc(t: ^testing.T, entry: Golden_Font) -> ^read_fonts.Font {
	data, ok := golden_read_font(t, entry)
	if !ok {
		return nil
	}
	defer delete(data)
	font, made := read_fonts.font_make(
		read_fonts.source_from_blob(read_fonts.blob_from_dynamic(slice.clone_to_dynamic(data))),
		entry.index,
	)
	if !testing.expectf(t, made, "%s: not a font", entry.name) {
		return nil
	}
	return new_clone(font)
}

golden_int :: proc(t: ^testing.T, field: string, base := 10) -> int {
	value, ok := strconv.parse_i64_of_base(field, base)
	testing.expectf(t, ok, "number %q", field)
	return int(value)
}

golden_tag :: proc(name: string) -> font_types.Tag {
	bytes: [4]u8
	copy(bytes[:], name)
	return font_types.Tag(bytes)
}

// The script of an ISO 15924 tag; none for `-`.
golden_maybe_script :: proc(t: ^testing.T, name: string) -> Maybe(Script) {
	if name == "-" {
		return nil
	}
	script, ok := script_from_iso15924_tag(golden_tag(name))
	testing.expectf(t, ok, "script %q", name)
	return script
}

// Hex code points separated by spaces; none for `-`.
golden_codepoints :: proc(t: ^testing.T, field: string) -> []u32 {
	if field == "-" {
		return nil
	}
	codepoints := make([dynamic]u32, context.temp_allocator)
	for text in strings.split(field, " ", context.temp_allocator) {
		append(&codepoints, u32(golden_int(t, text, 16)))
	}
	return codepoints[:]
}

// ---- recategorize.tsv ----

@(test)
port__fallback__golden_recategorize :: proc(t: ^testing.T) {
	testkit.begin(t)
	buffer := buffer_make()
	defer buffer_destroy(&buffer)
	for row in golden_table(t, "shape-01/recategorize.tsv", 3) {
		want: [256]u8
		for &class, i in want {
			class = u8(i)
		}
		for pair in strings.split(row[2], " ", context.temp_allocator) {
			colon := strings.index_byte(pair, ':')
			want[golden_int(t, pair[:colon])] = u8(golden_int(t, pair[colon + 1:]))
		}
		for u in golden_int(t, row[0], 16) ..= golden_int(t, row[1], 16) {
			clear(&buffer.info)
			for class in u16(0) ..= 255 {
				info := Glyph_Info {
					glyph_id = u32(u),
				}
				props := u16(GENERAL_CATEGORY_NON_SPACING_MARK) | transmute(u16)Unicode_Props{.Continuation}
				glyph_info_set_unicode_props(&info, props | class << 8)
				append(&buffer.info, info)
			}
			buffer.len = len(buffer.info)
			recategorize_marks(&buffer)
			got: [256]u8
			for &info, i in buffer.info {
				got[i] = u8(glyph_info_unicode_props(&info) >> 8)
				testing.expect_value(t, info.glyph_id, u32(u))
			}
			testing.expectf(t, got == want, "U+%04X: got %v, want %v", u, got, want)
		}
	}
}

// ---- fallback.tsv ----

fallback_glyphs_text :: proc(buffer: ^Buffer) -> string {
	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..< buffer.len {
		info, pos := buffer.info[i], buffer.pos[i]
		if i > 0 {
			strings.write_byte(&b, ' ')
		}
		fmt.sbprintf(&b, "%d:%x:%d:%x:%x", info.glyph_id, info.mask, info.cluster, info.vars[0], info.vars[1])
		fmt.sbprintf(&b, ":%d:%d:%d:%d", pos.x_advance, pos.y_advance, pos.x_offset, pos.y_offset)
	}
	return strings.to_string(b)
}

@(test)
port__fallback__golden_positions :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := font_cache_make(t)
	defer font_cache_destroy(&fonts)
	for row in golden_table(t, "shape-01/fallback.tsv", 11) {
		name := row[0]
		font := font_cache_get(t, &fonts, row[2])
		if font == nil {
			continue
		}
		shaper_font := shaper_font_make(font)
		shaper_font_set_scale_separate(&shaper_font, i32(golden_int(t, row[3])), i32(golden_int(t, row[4])))
		buffer := buffer_make()
		defer buffer_destroy(&buffer)
		buffer.direction = golden_direction(t, row[5])
		for glyph in strings.fields(row[9], context.temp_allocator) {
			f := strings.split(glyph, ":", context.temp_allocator)
			append(
				&buffer.info,
				Glyph_Info {
					glyph_id = u32(golden_int(t, f[0])),
					mask = u32(golden_int(t, f[1], 16)),
					cluster = u32(golden_int(t, f[2])),
					vars = {u32(golden_int(t, f[3], 16)), u32(golden_int(t, f[4], 16))},
				},
			)
			append(
				&buffer.pos,
				Glyph_Position {
					x_advance = i32(golden_int(t, f[5])),
					y_advance = i32(golden_int(t, f[6])),
					x_offset = i32(golden_int(t, f[7])),
					y_offset = i32(golden_int(t, f[8])),
				},
			)
		}
		buffer.len = len(buffer.info)
		buffer.have_positions = true
		buffer.allocated_var_bits = max(u8)
		switch row[1] {
		case "marks":
			plan := shape_plan_make(font, golden_direction(t, row[6]), golden_maybe_script(t, row[7]), nil, nil)
			defer shape_plan_destroy(&plan)
			testing.expectf(t, position_marks(&plan, &shaper_font, &buffer, row[8] == "1"), "%s: out of bounds", name)
		case "spaces":
			fallback_spaces(&shaper_font, &buffer)
		case:
			testing.expectf(t, false, "%s: unknown operation %q", name, row[1])
		}
		golden_expect_rest(t, "shape-01/fallback.tsv", row, 10, fallback_glyphs_text(&buffer))
	}
}

// ---- options.tsv ----

options_glyphs_text :: proc(buffer: ^Buffer) -> string {
	b := strings.builder_make(context.temp_allocator)
	positions := buffer_glyph_positions(buffer)
	for info, i in buffer_glyph_infos(buffer) {
		pos: Glyph_Position
		if i < len(positions) {
			pos = positions[i]
		}
		if i > 0 {
			strings.write_byte(&b, ' ')
		}
		fmt.sbprintf(&b, "%d:%x:%d", info.glyph_id, info.mask, info.cluster)
		fmt.sbprintf(&b, ":%d:%d:%d:%d", pos.x_advance, pos.y_advance, pos.x_offset, pos.y_offset)
	}
	return strings.to_string(b)
}

options_context :: proc(t: ^testing.T, buffer: ^Buffer, side: int, field: string) {
	for c, i in golden_codepoints(t, field) {
		buffer.context_[side][i] = c
		buffer.context_len[side] = i + 1
	}
}

// Also checks what holds for every row: an error leaves the text alone,
// shaping keeps the direction, and a shaped buffer is not shaped again.
@(test)
port__shape__golden_options :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := font_cache_make(t)
	defer font_cache_destroy(&fonts)
	for row in golden_table(t, "shape-01/options.tsv", 18) {
		name := row[0]
		font := font_cache_get(t, &fonts, row[1])
		if font == nil {
			continue
		}
		shaper_font := shaper_font_make(font)
		shaper_font_set_scale_separate(&shaper_font, i32(golden_int(t, row[2])), i32(golden_int(t, row[3])))
		buffer := buffer_make()
		defer buffer_destroy(&buffer)
		text := golden_codepoints(t, row[16])
		for c, cluster in text {
			buffer_push(&buffer, c, u32(cluster))
		}
		direction := golden_direction(t, row[4])
		buffer_set_direction(&buffer, direction)
		buffer_set_script(&buffer, golden_maybe_script(t, row[5]))
		if row[6] != "-" {
			language, ok := language_make(row[6], buffer.allocator)
			testing.expect(t, ok)
			buffer_set_language(&buffer, language)
		}
		buffer.flags = transmute(Buffer_Flags)u32(golden_int(t, row[7], 16))
		buffer.cluster_level = u32(golden_int(t, row[8]))
		if row[9] != "-" {
			buffer.invisible = font_types.Glyph_Id(golden_int(t, row[9]))
		}
		if row[10] != "-" {
			buffer.not_found_variation_selector = u32(golden_int(t, row[10]))
		}
		options_context(t, &buffer, 0, row[11])
		options_context(t, &buffer, 1, row[12])
		features := make([dynamic]Feature, context.temp_allocator)
		if row[13] != "-" {
			for feature in strings.split(row[13], " ", context.temp_allocator) {
				f := strings.split(feature, ":", context.temp_allocator)
				append(
					&features,
					Feature {
						tag = golden_tag(f[0]),
						value = u32(golden_int(t, f[1])),
						start = u32(golden_int(t, f[2])),
						end = u32(golden_int(t, f[3])),
					},
				)
			}
		}
		options := Shape_Options {
			features = features[:],
		}
		if row[14] != "-" {
			point_size, ok := strconv.parse_f32(row[14])
			testing.expect(t, ok)
			options.point_size = point_size
		}
		plan: Shape_Plan
		defer shape_plan_destroy(&plan)
		if row[15] != "-" {
			props := strings.split_n(row[15], ":", 2, context.temp_allocator)
			language: ^Language
			if _, ok := buffer.language.?; ok {
				language = (^Language)(&buffer.language)
			}
			plan = shape_plan_make(
				font,
				golden_direction(t, props[0]),
				golden_maybe_script(t, props[1]),
				language,
				features[:],
			)
			options.plan = &plan
		}

		err := shape(&shaper_font, &buffer, options)
		if err != nil {
			b := strings.builder_make(context.temp_allocator)
			strings.write_string(&b, "error: ")
			shape_error_format(&b, err)
			golden_expect_rest(t, "shape-01/options.tsv", row, 17, strings.to_string(b))
			infos := buffer_glyph_infos(&buffer)
			testing.expectf(t, len(infos) == len(text), "%s: %d items left", name, len(infos))
			for c, i in text {
				testing.expectf(t, i < len(infos) && infos[i].glyph_id == c, "%s: text changed at %d", name, i)
			}
			continue
		}
		got := options_glyphs_text(&buffer)
		golden_expect_rest(t, "shape-01/options.tsv", row, 17, got)
		testing.expectf(t, buffer.successful, "%s: buffer failed", name)
		testing.expectf(t, buffer.direction == direction, "%s: direction %v", name, buffer.direction)
		_, already_shaped := shape(&shaper_font, &buffer, options).(Shape_Error_Already_Shaped)
		// An empty buffer stays unshaped.
		testing.expectf(t, already_shaped == (len(text) > 0), "%s: shaped twice", name)
		testing.expectf(t, options_glyphs_text(&buffer) == got, "%s: glyphs changed by the second call", name)
	}
}

// Applying lookups, golden (testdata/ot-apply-01/README.md)

// The rows of ot_apply.tsv that start with `kind`, in the temp allocator.
ot_apply_rows :: proc(t: ^testing.T, kind: string, count: int) -> [][]string {
	context.allocator = context.temp_allocator
	data: []u8
	all_rows, _ := golden_rows(t, "ot-apply-01/ot_apply.tsv", &data)
	rows := make([dynamic][]string)
	for row in all_rows {
		if row[0] == kind {
			append(&rows, row)
		}
	}
	testing.expectf(t, len(rows) == count, "%d %s rows, want %d", len(rows), kind, count)
	return rows[:]
}

parse_hex :: proc(t: ^testing.T, field: string) -> u32 {
	value, ok := strconv.parse_u64_of_base(field, 16)
	testing.expectf(t, ok, "hex number %q", field)
	return u32(value)
}

bit :: proc(b: bool) -> rune {
	return '1' if b else '0'
}

// Reads what `infos_text` writes.
parse_infos :: proc(t: ^testing.T, field: string) -> []Glyph_Info {
	infos := make([dynamic]Glyph_Info, context.temp_allocator)
	for item in strings.fields(field, context.temp_allocator) {
		parts := strings.split(item, ":", context.temp_allocator)
		append(
			&infos,
			Glyph_Info {
				glyph_id = parse_hex(t, parts[0]),
				mask = parse_hex(t, parts[1]),
				cluster = u32(golden_int(t, parts[2])),
				vars = {parse_hex(t, parts[3]), parse_hex(t, parts[4])},
			},
		)
	}
	return infos[:]
}

infos_text :: proc(b: ^strings.Builder, infos: []Glyph_Info) {
	for info, i in infos {
		if i > 0 {
			strings.write_byte(b, ' ')
		}
		fmt.sbprintf(b, "%x:%x:%d:%x:%x", info.glyph_id, info.mask, info.cluster, info.vars[0], info.vars[1])
	}
}

positions_text :: proc(positions: []Glyph_Position) -> string {
	b := strings.builder_make(context.temp_allocator)
	for &p, i in positions {
		if i > 0 {
			strings.write_byte(&b, ' ')
		}
		fmt.sbprintf(
			&b,
			"%d:%d:%d:%d:%d:%d",
			p.x_advance,
			p.y_advance,
			p.x_offset,
			p.y_offset,
			glyph_position_attach_chain(&p),
			glyph_position_attach_type(&p),
		)
	}
	return strings.to_string(b)
}

// A layout without tables: every glyph's properties are the row's.
golden_layout :: proc() -> Layout_Data {
	return Layout_Data{ot = &empty_ot_data, aat = &empty_aat_data, units_per_em = 1000, apply_trak = false}
}

@(test)
port__ot__apply__golden_random_numbers :: proc(t: ^testing.T) {
	testkit.begin(t)
	for row in ot_apply_rows(t, "random", 1) {
		buffer := buffer_make()
		defer buffer_destroy(&buffer)
		ctx := apply_context_make(.Gsub, golden_layout(), SCALE_DEFAULT, &buffer)
		for field in strings.fields(row[1], context.temp_allocator) {
			testing.expect_value(t, apply_context_random_number(&ctx), u32(golden_int(t, field)))
		}
	}
}

// A digest holds one bit per value modulo 64.
@(test)
port__ot__apply__rule_set_digest_holds_values_modulo_64 :: proc(t: ^testing.T) {
	testkit.begin(t)
	digest: Rule_Set_Digest
	rule_set_digest_add(&digest, 3)
	rule_set_digest_add(&digest, 64 + 63)
	testing.expect_value(t, digest, Rule_Set_Digest(1 << 63 | 1 << 3))
	testing.expect(t, rule_set_digest_may_have(digest, 3))
	testing.expect(t, rule_set_digest_may_have(digest, 128 + 3))
	testing.expect(t, rule_set_digest_may_have(digest, 63))
	testing.expect(t, !rule_set_digest_may_have(digest, 4))
	testing.expect(t, !rule_set_digest_is_full(digest))
	testing.expect(t, rule_set_digest_is_full(rule_set_digest_full()))
	for value in u32(0) ..< 64 {
		rule_set_digest_add(&digest, value)
	}
	testing.expect(t, rule_set_digest_is_full(digest))
}

@(test)
port__ot__layout__golden_glyph_props :: proc(t: ^testing.T) {
	testkit.begin(t)
	for row in ot_apply_rows(t, "props", 160) {
		info := Glyph_Info {
			vars = {parse_hex(t, row[1]), parse_hex(t, row[2])},
		}
		a, b := u8(golden_int(t, row[3])), u8(golden_int(t, row[4]))
		flags := [?]bool {
			glyph_info_is_unicode_mark(&info),
			glyph_info_is_unicode_space(&info),
			glyph_info_is_variation_selector(&info),
			glyph_info_is_default_ignorable(&info),
			glyph_info_is_hidden(&info),
			glyph_info_is_continuation(&info),
			glyph_info_is_unicode_format(&info),
			glyph_info_is_zwnj(&info),
			glyph_info_is_zwj(&info),
			glyph_info_is_aat_deleted(&info),
			glyph_info_ligated_internal(&info),
			glyph_info_is_base_glyph(&info),
			glyph_info_is_ligature(&info),
			glyph_info_is_mark(&info),
			glyph_info_substituted(&info),
			glyph_info_ligated(&info),
			glyph_info_multiplied(&info),
			glyph_info_ligated_and_didnt_multiply(&info),
		}
		text := strings.builder_make(context.temp_allocator)
		for flag in flags {
			strings.write_rune(&text, bit(flag))
		}
		testing.expectf(
			t,
			strings.to_string(text) == row[5],
			"%s %s: flags %s, want %s",
			row[1],
			row[2],
			strings.to_string(text),
			row[5],
		)
		numbers := fmt.tprintf(
			"%d %d %d %d %d %d %d",
			u8(glyph_info_general_category(&info)),
			glyph_info_modified_combining_class(&info),
			glyph_info_unicode_space_fallback_type(&info),
			glyph_info_lig_id(&info),
			glyph_info_lig_comp(&info),
			glyph_info_lig_num_comps(&info),
			glyph_info_lig_num_comps_in_ligation(&info),
		)
		testing.expectf(t, numbers == row[6], "%s %s: numbers %s, want %s", row[1], row[2], numbers, row[6])

		scratch_flags := Scratch_Flags{}
		changed: [15]Glyph_Info = info
		glyph_info_set_general_category(&changed[0], General_Category(a & 31))
		glyph_info_set_modified_combining_class(&changed[1], a)
		glyph_info_set_unicode_space_fallback_type(&changed[2], a)
		glyph_info_set_variation_selector(&changed[3], true)
		glyph_info_set_variation_selector(&changed[4], false)
		glyph_info_set_default_ignorable(&changed[5])
		glyph_info_clear_default_ignorable(&changed[6])
		glyph_info_set_continuation(&changed[7], &scratch_flags)
		glyph_info_clear_continuation(&changed[8])
		glyph_info_set_aat_deleted(&changed[9])
		glyph_info_set_lig_props_for_ligature(&changed[10], a & 7, b)
		glyph_info_set_lig_props_for_mark(&changed[11], a & 7, b)
		glyph_info_set_lig_props_for_component(&changed[12], b)
		glyph_info_clear_ligated_and_multiplied(&changed[13])
		glyph_info_clear_substituted(&changed[14])
		text = strings.builder_make(context.temp_allocator)
		for after in changed {
			fmt.sbprintf(&text, "%x:%x ", after.vars[0], after.vars[1])
		}
		fmt.sbprintf(&text, "%x", transmute(u32)scratch_flags)
		testing.expectf(
			t,
			strings.to_string(text) == row[7],
			"%s %s %d %d: changed to %s, want %s",
			row[1],
			row[2],
			a,
			b,
			strings.to_string(text),
			row[7],
		)
	}
}

@(test)
port__ot__gpos__golden_attachments :: proc(t: ^testing.T) {
	testkit.begin(t)
	for row in ot_apply_rows(t, "attach", 120) {
		buffer := buffer_make()
		defer buffer_destroy(&buffer)
		for item in strings.fields(row[2], context.temp_allocator) {
			parts := strings.split(item, ":", context.temp_allocator)
			pos := Glyph_Position {
				x_advance = i32(golden_int(t, parts[0])),
				y_advance = i32(golden_int(t, parts[1])),
				x_offset  = i32(golden_int(t, parts[2])),
				y_offset  = i32(golden_int(t, parts[3])),
			}
			glyph_position_set_attach_chain(&pos, i16(golden_int(t, parts[4])))
			glyph_position_set_attach_type(&pos, u8(golden_int(t, parts[5])))
			append(&buffer.pos, pos)
			append(&buffer.info, Glyph_Info{})
		}
		buffer.len = len(buffer.info)
		buffer.direction = golden_direction(t, row[1])
		buffer.have_positions = true
		buffer.scratch_flags |= {.Has_Gpos_Attachment}
		buffer_allocate_gsubgpos_vars(&buffer)

		position_finish_offsets(&buffer)

		after := positions_text(buffer.pos[:])
		testing.expectf(t, after == row[3], "%s %s: got %s, want %s", row[1], row[2], after, row[3])

		position_start(&buffer)
		for &pos in buffer.pos {
			testing.expect_value(t, glyph_position_attach_chain(&pos), 0)
			testing.expect_value(t, glyph_position_attach_type(&pos), 0)
		}
	}
}

// The match function of the golden files: glyph `(base + value) & 3`, or any
// glyph when `base` is 9.
golden_match :: proc(env: rawptr, info: ^Glyph_Info, value: u32) -> bool {
	base := (^u32)(env)^
	if base == 9 {
		return match_always(nil, info, value)
	}
	return match_glyph(nil, info, (base + value) & 3)
}

@(test)
port__ot__apply__golden_matches :: proc(t: ^testing.T) {
	testkit.begin(t)
	for row in ot_apply_rows(t, "match", 320) {
		params := strings.fields(row[1], context.temp_allocator)
		gsub := params[0] == "gsub"
		start, extra := golden_int(t, params[1]), golden_int(t, params[2])
		lookup_props, lookup_mask := parse_hex(t, params[3]), parse_hex(t, params[4])
		input_len := u16(golden_int(t, params[6]))
		backtrack_len := u16(golden_int(t, params[7]))
		lookahead_len := u16(golden_int(t, params[8]))
		base := u32(golden_int(t, params[9]))

		buffer := buffer_make()
		defer buffer_destroy(&buffer)
		append(&buffer.info, ..parse_infos(t, row[2]))
		buffer.len = len(buffer.info)
		resize(&buffer.pos, buffer.len)
		buffer_allocate_gsubgpos_vars(&buffer)
		if gsub {
			buffer_clear_output(&buffer)
			for i in 0 ..< start {
				if i == 0 {
					for _ in 0 ..< extra {
						buffer_copy_glyph(&buffer)
					}
				}
				buffer_next_glyph(&buffer)
			}
		} else {
			buffer_clear_positions(&buffer)
			buffer.idx = start
		}
		ctx := apply_context_make(.Gsub if gsub else .Gpos, golden_layout(), SCALE_DEFAULT, &buffer)
		apply_context_set_lookup_mask(&ctx, lookup_mask)
		ctx.lookup_props = lookup_props
		ctx.auto_zwnj = params[5][0] == '1'
		ctx.auto_zwj = params[5][1] == '1'
		ctx.per_syllable = params[5][2] == '1'
		apply_context_update_matchers(&ctx)

		func := Match_Func {
			call = golden_match,
			env  = &base,
		}
		end := 0
		components := u8(0)
		matched, ok := match_input(&ctx, {count = int(input_len)}, func, &end, &components)
		result := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&result, "%r %d %d", bit(matched) if ok else '-', end, components)
		after := strings.builder_make(context.temp_allocator)
		if ok && matched {
			for position, i in ctx.match_positions[:ctx.match_positions_len] {
				fmt.sbprintf(&result, "%s%d", " " if i == 0 else ",", position)
			}
			match_end := 0
			ahead := match_lookahead(&ctx, {count = int(lookahead_len)}, func, end, &match_end)
			match_start := 0
			back := match_backtrack(&ctx, {count = int(backtrack_len)}, func, &match_start)
			fmt.sbprintf(&result, " %r %d %r %d", bit(ahead), match_end, bit(back), match_start)
			if gsub {
				done := ligate_input(&ctx, int(input_len) + 1, end, components, font_types.Glyph_Id(100))
				buffer_sync(&buffer)
				fmt.sbprintf(&after, "%r %d ", bit(done), buffer.serial)
				infos_text(&after, buffer.info[:buffer.len])
			}
		}
		testing.expectf(
			t,
			strings.to_string(result) == row[3],
			"%s of %s: got %s, want %s",
			row[1],
			row[2],
			strings.to_string(result),
			row[3],
		)
		testing.expectf(
			t,
			strings.to_string(after) == row[4],
			"%s of %s: ligated to %s, want %s",
			row[1],
			row[2],
			strings.to_string(after),
			row[4],
		)
	}
}

// The Indic shaper, golden (testdata/shaper-02/README.md)

@(test)
port__ot__shaper__indic_table__golden_categories :: proc(t: ^testing.T) {
	testkit.begin(t)
	rows := golden_table(t, "shaper-02/categories.tsv", 3)
	for row, i in rows {
		first := golden_int(t, row[0], 16)
		end := golden_int(t, rows[i + 1][0], 16) if i + 1 < len(rows) else 0x12_0000
		want := [2]u8{u8(golden_int(t, row[1])), u8(golden_int(t, row[2]))}
		for u in first ..< end {
			category, position := get_categories(u32(u))
			if got := ([2]u8{category, position}); got != want {
				testing.expectf(t, false, "U+%04X: got %v, want %v", u, got, want)
				break
			}
		}
	}
	// Past the last code point.
	category, position := get_categories(max(u32))
	testing.expect_value(t, category, INDIC_CATEGORY_OT_X)
	testing.expect_value(t, position, INDIC_POSITION_POS_END)
}

@(test)
port__ot__shaper__indic__golden_compositions :: proc(t: ^testing.T) {
	testkit.begin(t)
	parts := make(map[u32][2]u32, context.temp_allocator)
	pairs := make(map[[2]u32]u32, context.temp_allocator)
	for row in golden_table(t, "shaper-02/compose.tsv", 4) {
		x, y, z := parse_hex(t, row[1]), parse_hex(t, row[2]), parse_hex(t, row[3])
		if row[0] == "decompose" {
			parts[x] = {y, z}
		} else {
			testing.expect_value(t, row[0], "compose")
			pairs[{x, y}] = z
		}
	}
	// The hooks read nothing of their context.
	ctx: Normalize_Context
	for u in u32(0x900) ..< 0xE00 {
		first, second, ok := indic_decompose(&ctx, u)
		want, decomposes := parts[u]
		testing.expectf(t, ok == decomposes, "decompose %x: %v", u, ok)
		if ok {
			testing.expectf(t, {first, second} == want, "decompose %x: got %x %x, want %x", u, first, second, want)
		}
		block := u &~ 0x7F
		for v in block ..< block + 0x80 {
			ab, composed := indic_compose(&ctx, u, v)
			want_ab, composes := pairs[{u, v}]
			testing.expectf(
				t,
				composed == composes && (!composed || ab == want_ab),
				"compose %x %x: got %x %v, want %x %v",
				u,
				v,
				ab,
				composed,
				want_ab,
				composes,
			)
		}
	}
}

// The predicate of the golden files: glyph 1 is included, 2 is when a 0
// follows.
cursor_includes :: proc(data: []Glyph_Info, i: int) -> bool {
	return data[i].glyph_id == 1 || data[i].glyph_id == 2 && i + 1 < len(data) && data[i + 1].glyph_id == 0
}

@(test)
port__ot__shaper__machine_cursor__golden_moves :: proc(t: ^testing.T) {
	testkit.begin(t)
	for row in golden_table(t, "shaper-02/cursor.tsv", 3) {
		infos := make([dynamic]Glyph_Info, context.temp_allocator)
		if row[0] != "-" {
			for item in row[0] {
				append(&infos, Glyph_Info{glyph_id = u32(item - '0')})
			}
		}
		p := machine_cursor_make(infos[:], cursor_includes)
		indices := strings.builder_make(context.temp_allocator)
		fmt.sbprint(&indices, p.pos)
		for move in strings.split(row[1], " ", context.temp_allocator) {
			before := p
			index := p.pos
			switch {
			case move == "end":
				p = machine_cursor_end(p)
				testing.expect(t, machine_cursor_equal(p, machine_cursor_end(p)))
				testing.expect_value(t, p.pos, len(infos))
			case strings.has_prefix(move, "+="):
				machine_cursor_add_assign(&p, golden_int(t, move[2:]))
			case strings.has_prefix(move, "-="):
				machine_cursor_sub_assign(&p, golden_int(t, move[2:]))
			case strings.has_prefix(move, "+"):
				p = machine_cursor_add(p, golden_int(t, move[1:]))
			case strings.has_prefix(move, "-"):
				p = machine_cursor_sub(p, golden_int(t, move[1:]))
			case:
				testing.expectf(t, false, "move %q", move)
			}
			testing.expect_value(t, before.pos, index)
			testing.expect_value(t, machine_cursor_equal(before, p), index == p.pos)
			fmt.sbprint(&indices, "", p.pos)
		}
		got := strings.to_string(indices)
		testing.expectf(t, got == row[2], "%s %s: got %s, want %s", row[0], row[1], got, row[2])
	}
}

// The corpus' fonts and the Indic ones of shaper-02/fonts.tsv. Free it with
// `font_cache_destroy`.
indic_font_cache_make :: proc(t: ^testing.T) -> Font_Cache {
	fonts := font_cache_make(t)
	for row in golden_table(t, "shaper-02/fonts.tsv", 6) {
		fonts.entries[row[0]] = Golden_Font {
			name   = row[0],
			source = row[1],
			dir    = row[2],
			path   = row[3],
			index  = u32(golden_int(t, row[4])),
			sha256 = row[5],
		}
	}
	return fonts
}

script_text :: proc(script: Maybe(Script)) -> string {
	if s, ok := script.?; ok {
		return fmt.tprintf("%c%c%c%c", s[0], s[1], s[2], s[3])
	}
	return "-"
}

masks_text :: proc(masks: []Mask) -> string {
	b := strings.builder_make(context.temp_allocator)
	for mask, i in masks {
		if i > 0 {
			strings.write_byte(&b, ' ')
		}
		fmt.sbprintf(&b, "%x", mask)
	}
	return strings.to_string(b)
}

@(test)
port__ot__shaper__indic__golden_plans :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := indic_font_cache_make(t)
	defer font_cache_destroy(&fonts)
	for row in golden_table(t, "shaper-02/plans.tsv", 10) {
		font := font_cache_get(t, &fonts, row[0])
		if font == nil {
			continue
		}
		shaper_font := shaper_font_make(font)
		plan := shape_plan_make(font, .Left_To_Right, golden_maybe_script(t, row[1]), nil, nil)
		defer shape_plan_destroy(&plan)
		p := indic_shape_plan_make(&plan)

		features := [?]Indic_Would_Substitute_Feature{p.rphf, p.pref, p.blwf, p.pstf, p.vatu}
		lookups := strings.builder_make(context.temp_allocator)
		for feature, i in features {
			fmt.sbprintf(&lookups, "%s%d-%d", " " if i > 0 else "", feature.lookups.start, feature.lookups.end)
			testing.expect_value(t, feature.zero_context, features[0].zero_context)
		}
		got := [?]string {
			script_text(p.config.script),
			fmt.tprintf("%x", p.config.virama),
			fmt.tprintf("%d %d %d", int(p.config.reph_pos), int(p.config.reph_mode), int(p.config.blwf_mode)),
			fmt.tprintf("%d %d", int(p.config.has_old_spec), int(p.is_old_spec)),
			strings.to_string(lookups),
			fmt.tprint(int(features[0].zero_context)),
			masks_text(p.mask_array[:]),
			"", // the positions below
		}

		positions := strings.builder_make(context.temp_allocator)
		virama: font_types.Glyph_Id
		mapped: bool
		max_ops := max(i32)
		if p.config.virama != 0 {
			virama, mapped = read_fonts.charmap_map_unicode(shaper_font.charmap, p.config.virama)
		}
		if mapped {
			block := p.config.virama &~ 0x7F
			for u in block ..< block + 0x80 {
				if glyph, ok := read_fonts.charmap_map_unicode(shaper_font.charmap, u); ok {
					position := consonant_position_from_ot(&plan, &p, &shaper_font.ot, glyph, virama, &max_ops)
					fmt.sbprintf(&positions, "%x", position)
				} else {
					strings.write_byte(&positions, '.')
				}
			}
		} else {
			strings.write_byte(&positions, '-')
		}
		got[len(got) - 1] = strings.to_string(positions)
		golden_expect_rest(t, "shaper-02/plans.tsv", row, 2, strings.join(got[:], "\t", context.temp_allocator))
	}
}

// The buffer's scratch flags and glyphs as reorder.tsv has them.
reorder_text :: proc(buffer: ^Buffer) -> string {
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "%x ", transmute(u32)buffer.scratch_flags)
	infos_text(&b, buffer.info[:buffer.len])
	return strings.to_string(b)
}

// Reads `reorder_text` back into the buffer.
reorder_set :: proc(t: ^testing.T, buffer: ^Buffer, field: string) {
	space := strings.index_byte(field, ' ')
	buffer.scratch_flags = transmute(Scratch_Flags)parse_hex(t, field[:space])
	clear(&buffer.info)
	append(&buffer.info, ..parse_infos(t, field[space + 1:]))
	buffer.len = len(buffer.info)
	resize(&buffer.pos, buffer.len)
}

// The text of a buffer whose glyph ids may be characters of the font's, as
// `u+<hex>`: how the rows of macOS fonts have them, which name no glyph.
golden_map_characters :: proc(t: ^testing.T, font: ^Shaper_Font, field: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for item, i in strings.split(field, " ", context.temp_allocator) {
		write_space(&b, i)
		id, _, rest := strings.partition(item, ":")
		if !strings.has_prefix(id, "u+") {
			strings.write_string(&b, item)
			continue
		}
		glyph, mapped := shaper_font_nominal_glyph(font, parse_hex(t, id[2:]))
		testing.expectf(t, mapped, "the font has no %s", id)
		fmt.sbprintf(&b, "%x:%s", glyph, rest)
	}
	return strings.to_string(b)
}

@(test)
port__ot__shaper__indic__golden_reordering :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := indic_font_cache_make(t)
	defer font_cache_destroy(&fonts)
	font := font_cache_get(t, &fonts, "noto-sans-devanagari.ttf")
	if font == nil {
		return
	}
	shaper_font := shaper_font_make(font)
	plan := shape_plan_make(font, .Left_To_Right, SCRIPT_DEVANAGARI, nil, nil)
	defer shape_plan_destroy(&plan)
	p, has_data := shape_plan_data(&plan, Indic_Shape_Plan)
	if !testing.expect(t, has_data, "the plan is not the Indic shaper's") {
		return
	}
	original := p^
	for row, i in golden_table(t, "shaper-02/reorder.tsv", 7) {
		params := strings.fields(row[1], context.temp_allocator)
		p^ = original
		p.config = indic_configs[golden_int(t, row[0])]
		p.config.virama = parse_hex(t, params[0])
		p.is_old_spec = params[1] == "1"
		if params[3] == "1" {
			p.pref.lookups = p.rphf.lookups
		}
		for feature in ([?]^Indic_Would_Substitute_Feature{&p.rphf, &p.pref, &p.blwf, &p.pstf, &p.vatu}) {
			feature.zero_context = params[2] == "1"
		}
		for mask, j in strings.fields(row[2], context.temp_allocator) {
			p.mask_array[j] = parse_hex(t, mask)
		}

		buffer := buffer_make()
		defer buffer_destroy(&buffer)
		buffer.script = p.config.script
		buffer.direction = .Left_To_Right
		if params[4] == "1" {
			buffer.flags += {.Do_Not_Insert_Dotted_Circle}
		}
		reorder_set(t, &buffer, row[3])
		buffer_allocate_unicode_vars(&buffer)
		buffer_allocate_gsubgpos_vars(&buffer)
		buffer_allocate_var(&buffer, GLYPH_INFO_INDIC_CATEGORY_VAR)
		buffer_allocate_var(&buffer, GLYPH_INFO_INDIC_POSITION_VAR)
		buffer_allocate_var(&buffer, GLYPH_INFO_SYLLABLE_VAR)

		added, ok := initial_reordering(&plan, &shaper_font, &buffer)
		testing.expectf(t, ok && buffer.successful, "row %d: initial_reordering failed", i)
		got := fmt.tprintf("%r %s", bit(added), reorder_text(&buffer))
		testing.expectf(t, got == row[4], "row %d of %s: initial got %s, want %s", i, row[3], got, row[4])

		reorder_set(t, &buffer, row[5])
		added, ok = final_reordering(&plan, &shaper_font, &buffer)
		testing.expectf(t, ok && !added && buffer.successful, "row %d: final_reordering failed", i)
		got = reorder_text(&buffer)
		testing.expectf(t, got == row[6], "row %d of %s: final got %s, want %s", i, row[5], got, row[6])

		added, ok = syllabic_clear_var(&plan, &shaper_font, &buffer)
		testing.expect(t, ok && !added)
		for &info in buffer.info {
			testing.expect_value(t, glyph_info_syllable(&info), 0)
		}
	}

	// An empty buffer has nothing to reorder.
	empty := buffer_make()
	defer buffer_destroy(&empty)
	added, ok := final_reordering(&plan, &shaper_font, &empty)
	testing.expect(t, ok && !added)
}

@(test)
port__ot__shaper__indic__golden_random :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := indic_font_cache_make(t)
	defer font_cache_destroy(&fonts)
	buffer := buffer_make()
	defer buffer_destroy(&buffer)
	for row in golden_table(t, "shaper-02/shape_random.tsv", 10) {
		font := font_cache_get(t, &fonts, row[1])
		if font == nil {
			continue
		}
		shaper_font := shaper_font_with_scale(shaper_font_make(font), SDF_FONT_SIZE * 64)
		rng := Xor_Shift{u64(golden_int(t, row[5]))}
		ranges := make([dynamic][2]u32, context.temp_allocator)
		for r in strings.split(row[6], ",", context.temp_allocator) {
			dash := strings.index_byte(r, '-')
			append(&ranges, [2]u32{parse_hex(t, r[:dash]), parse_hex(t, r[dash + 1:])})
		}
		max_len, runs_per_chunk := u64(golden_int(t, row[7])), golden_int(t, row[8])
		for want, chunk in strings.fields(row[9], context.temp_allocator) {
			hash := FNV_OFFSET
			for _ in 0 ..< runs_per_chunk {
				text := random_run(ranges[:], max_len, &rng)
				glyphs := golden_shape(t, font, &shaper_font, &buffer, text, row[2], row[3], row[4])
				hash_run(&hash, glyphs)
			}
			got := fmt.tprintf("%016x", hash)
			testing.expectf(
				t,
				got == want,
				"%s chunk %d: hash %s, want %s (dump with the oracle's dump-random)",
				row[0],
				chunk,
				got,
				want,
			)
		}
	}
}

// A font's lookups can fill a buffer up to `max_len` before the dotted circles
// go in: the pass ends then, and leaves the buffer as it was.
@(test)
port__ot__shaper__syllabic__stops_at_a_full_buffer :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := indic_font_cache_make(t)
	defer font_cache_destroy(&fonts)
	font := font_cache_get(t, &fonts, "noto-sans-devanagari.ttf")
	if font == nil {
		return
	}
	shaper_font := shaper_font_make(font)

	for repha in ([?]Maybe(u8){nil, INDIC_CATEGORY_OT_REPHA}) {
		buffer := buffer_make()
		defer buffer_destroy(&buffer)
		for i in u32(0) ..< 3 {
			buffer_push(&buffer, 10 + i, i)
			glyph_info_set_syllable(&buffer.info[i], 1 << 4 | u8(Indic_Machine_Syllable_Type.Broken_Cluster))
			glyph_info_set_indic_category(&buffer.info[i], INDIC_CATEGORY_OT_REPHA)
		}
		before := reorder_text(&buffer)
		buffer.scratch_flags |= {.Has_Broken_Syllable}
		buffer.max_len = 3

		inserted, ok := insert_dotted_circles(
			&shaper_font,
			&buffer,
			u8(Indic_Machine_Syllable_Type.Broken_Cluster),
			INDIC_CATEGORY_OT_DOTTEDCIRCLE,
			repha,
			nil,
			nil,
		)
		testing.expect(t, inserted && ok)
		testing.expect(t, !buffer.successful)
		buffer.scratch_flags = {}
		testing.expect_value(t, reorder_text(&buffer), before)
	}
}

// Khmer, Myanmar and the machines, golden (testdata/shaper-03/README.md)

// Runs a syllable machine as machines.tsv has its result: the syllable bytes,
// then `!` for a broken syllable.
machine_text :: proc(machine: string, categories: []u8) -> string {
	buffer := buffer_make()
	defer buffer_destroy(&buffer)
	for category, cluster in categories {
		buffer_push(&buffer, 0, u32(cluster))
		glyph_info_set_ot_shaper_var_u8_category(&buffer.info[cluster], category)
		// The machine sets every glyph's syllable: a stale one must go.
		glyph_info_set_syllable(&buffer.info[cluster], 0xFF)
	}
	b := strings.builder_make(context.temp_allocator)
	switch machine {
	case "indic":
		find_syllables_indic(&buffer)
	case "khmer":
		if !find_syllables_khmer(&buffer) {
			strings.write_byte(&b, '?')
		}
	case "myanmar":
		if !find_syllables_myanmar(&buffer) {
			strings.write_byte(&b, '?')
		}
	}
	for &info in buffer.info {
		fmt.sbprintf(&b, "%02x", glyph_info_syllable(&info))
	}
	if len(categories) == 0 {
		strings.write_byte(&b, '-')
	}
	if .Has_Broken_Syllable in buffer.scratch_flags {
		strings.write_byte(&b, '!')
	}
	return strings.to_string(b)
}

golden_syllables :: proc(t: ^testing.T, machine: string) {
	categories :: proc(t: ^testing.T, field: string) -> [dynamic]u8 {
		list := make([dynamic]u8, context.temp_allocator)
		if field != "-" {
			for text in strings.split(field, " ", context.temp_allocator) {
				append(&list, u8(golden_int(t, text)))
			}
		}
		return list
	}
	check :: proc(t: ^testing.T, machine: string, run: []u8, want: string) {
		got := machine_text(machine, run)
		testing.expectf(t, got == want, "%s of %v: got %s, want %s", machine, run, got, want)
	}

	next: [dynamic]u8
	rows := 0
	for row in golden_table(t, "shaper-03/machines.tsv", 4) {
		if row[0] == "next" {
			next = categories(t, row[2])
			continue
		}
		if row[1] != machine {
			continue
		}
		rows += 1
		run := categories(t, row[2])
		if row[0] == "random" {
			check(t, machine, run[:], row[3])
			continue
		}
		testing.expect_value(t, row[0], "state")
		results := strings.split(row[3], " ", context.temp_allocator)
		if !testing.expect_value(t, len(results), len(next) + 1) {
			continue
		}
		check(t, machine, run[:], results[0])
		for category, i in next {
			append(&run, category)
			check(t, machine, run[:], results[i + 1])
			pop(&run)
		}
	}
	testing.expectf(t, rows > 200, "%d rows of %s", rows, machine)
}

@(test)
port__ot__shaper__indic_machine__golden_syllables :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_syllables(t, "indic")
}

@(test)
port__ot__shaper__khmer_machine__golden_syllables :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_syllables(t, "khmer")
}

@(test)
port__ot__shaper__myanmar_machine__golden_syllables :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_syllables(t, "myanmar")
}

// The machines fail on a buffer with fewer glyphs than its length, but for the
// Indic one, which reads category 0.
@(test)
port__ot__shaper__machines__stop_at_a_missing_glyph :: proc(t: ^testing.T) {
	testkit.begin(t)
	buffer := buffer_make()
	defer buffer_destroy(&buffer)
	buffer_push(&buffer, 0, 0)
	buffer.len = 2
	testing.expect(t, !find_syllables_khmer(&buffer))
	testing.expect(t, !find_syllables_myanmar(&buffer))
	glyph_info_set_indic_category(&buffer.info[0], INDIC_CATEGORY_OT_C)
	find_syllables_indic(&buffer)
	testing.expect_value(t, glyph_info_syllable(&buffer.info[0]), 0x10)
	testing.expect_value(t, len(buffer.info), 1)
}

// The corpus' fonts and those of shaper-03/fonts.tsv. Free it with
// `font_cache_destroy`.
khmer_myanmar_font_cache_make :: proc(t: ^testing.T) -> Font_Cache {
	fonts := font_cache_make(t)
	for row in golden_table(t, "shaper-03/fonts.tsv", 6) {
		fonts.entries[row[0]] = Golden_Font {
			name   = row[0],
			source = row[1],
			dir    = row[2],
			path   = row[3],
			index  = u32(golden_int(t, row[4])),
			sha256 = row[5],
		}
	}
	return fonts
}

// A plan's GSUB stages as plans.tsv has them.
stages_text :: proc(plan: ^Shape_Plan) -> string {
	b := strings.builder_make(context.temp_allocator)
	for stage, i in ot_map_stages(&plan.ot_map, .Gsub) {
		fmt.sbprintf(&b, "%s%r|", " " if i > 0 else "", bit(stage.pause_func != nil))
		for lookup, j in ot_map_stage_lookups(&plan.ot_map, .Gsub, i) {
			fmt.sbprintf(
				&b,
				"%s%d:%r%r%r%r:%x",
				"," if j > 0 else "",
				lookup.index,
				bit(lookup.auto_zwnj),
				bit(lookup.auto_zwj),
				bit(lookup.random),
				bit(lookup.per_syllable),
				lookup.mask,
			)
		}
	}
	return strings.to_string(b)
}

golden_script_plans :: proc(t: ^testing.T, script: string) {
	fonts := khmer_myanmar_font_cache_make(t)
	defer font_cache_destroy(&fonts)
	for row in golden_table(t, "shaper-03/plans.tsv", 4) {
		if row[1] != script {
			continue
		}
		font := font_cache_get(t, &fonts, row[0])
		if font == nil {
			continue
		}
		plan := shape_plan_make(font, .Left_To_Right, golden_maybe_script(t, row[1]), nil, nil)
		defer shape_plan_destroy(&plan)
		masks := "-"
		if script == "Khmr" {
			if p, ok := shape_plan_data(&plan, Khmer_Shape_Plan);
			   testing.expectf(t, ok, "%s: the plan is not the Khmer shaper's", row[0]) {
				masks = masks_text(p.mask_array[:])
			}
		}
		golden_expect_rest(t, "shaper-03/plans.tsv", row, 2, fmt.tprintf("%s\t%s", masks, stages_text(&plan)))
	}
}

@(test)
port__ot__shaper__khmer__golden_plans :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_script_plans(t, "Khmr")
}

@(test)
port__ot__shaper__myanmar__golden_plans :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_script_plans(t, "Mymr")
}

@(test)
port__ot__shaper__khmer__golden_compositions :: proc(t: ^testing.T) {
	testkit.begin(t)
	parts := make(map[u32][2]u32, context.temp_allocator)
	pairs := make(map[[2]u32]u32, context.temp_allocator)
	for row in golden_table(t, "shaper-03/compose.tsv", 4) {
		x, y, z := parse_hex(t, row[1]), parse_hex(t, row[2]), parse_hex(t, row[3])
		if row[0] == "decompose" {
			parts[x] = {y, z}
		} else {
			testing.expect_value(t, row[0], "compose")
			pairs[{x, y}] = z
		}
	}
	check_pair :: proc(t: ^testing.T, pairs: map[[2]u32]u32, a, b: u32) {
		// The hook reads nothing of its context.
		ctx: Normalize_Context
		ab, composed := khmer_shaper.compose(&ctx, a, b)
		want, composes := pairs[{a, b}]
		testing.expectf(
			t,
			composed == composes && (!composed || ab == want),
			"compose %x %x: got %x %v, want %x %v",
			a,
			b,
			ab,
			composed,
			want,
			composes,
		)
	}
	for range in ([?][2]u32{{0xC0, 0x180}, {0x900, 0xE00}, {0x1780, 0x1800}}) {
		for ab in range[0] ..< range[1] {
			ctx: Normalize_Context
			first, second, ok := khmer_shaper.decompose(&ctx, ab)
			want, decomposes := parts[ab]
			testing.expectf(
				t,
				ok == decomposes && (!ok || {first, second} == want),
				"decompose %x: got %x %x %v, want %x %v",
				ab,
				first,
				second,
				ok,
				want,
				decomposes,
			)
			if ab < 0x900 {
				continue
			}
			block := ab &~ 0x7F
			for b in block ..< block + 0x80 {
				check_pair(t, pairs, ab, b)
			}
		}
	}
	for a in u32(0x40) ..< 0x180 {
		for b in u32(0x300) ..< 0x330 {
			check_pair(t, pairs, a, b)
		}
	}
}

golden_script_reordering :: proc(
	t: ^testing.T,
	script: string,
	shaper: ^Ot_Shaper,
	setup_syllables: Pause_Fn,
	reorder: Pause_Fn,
) {
	fonts := khmer_myanmar_font_cache_make(t)
	defer font_cache_destroy(&fonts)
	rows := 0
	for row, i in golden_table(t, "shaper-03/reorder.tsv", 8) {
		if row[1] != script {
			continue
		}
		rows += 1
		font := font_cache_get(t, &fonts, row[0])
		if font == nil {
			continue
		}
		shaper_font := shaper_font_make(font)
		// Neither pass reads more of the plan than its data.
		plan: Shape_Plan
		khmer_plan: Khmer_Shape_Plan
		if row[3] != "-" {
			for mask, j in strings.fields(row[3], context.temp_allocator) {
				khmer_plan.mask_array[j] = parse_hex(t, mask)
			}
			plan.data = support.erased_borrow(&khmer_plan)
		}

		buffer := buffer_make()
		defer buffer_destroy(&buffer)
		buffer.script = golden_maybe_script(t, script)
		buffer.direction = .Left_To_Right
		for u, cluster in golden_codepoints(t, row[4]) {
			buffer_push(&buffer, u, u32(cluster))
		}
		if row[2] == "1" {
			buffer.flags += {.Do_Not_Insert_Dotted_Circle}
		}
		buffer_allocate_unicode_vars(&buffer)
		buffer_allocate_gsubgpos_vars(&buffer)
		for &info in buffer.info {
			glyph_info_init_unicode_props(&info, &buffer.scratch_flags)
		}

		shaper.setup_masks(&plan, &shaper_font, &buffer)
		added, ok := setup_syllables(&plan, &shaper_font, &buffer)
		testing.expectf(t, ok && !added && buffer.successful, "row %d: setup_syllables failed", i)
		got := reorder_text(&buffer)
		testing.expectf(t, got == row[5], "row %d of %s: setup got %s, want %s", i, row[4], got, row[5])

		reorder_set(t, &buffer, row[6])
		added, ok = reorder(&plan, &shaper_font, &buffer)
		testing.expectf(t, ok && buffer.successful, "row %d: reordering failed", i)
		got = fmt.tprintf("%r %s", bit(added), reorder_text(&buffer))
		testing.expectf(t, got == row[7], "row %d of %s: got %s, want %s", i, row[6], got, row[7])
	}
	testing.expectf(t, rows == 240, "%d rows of %s", rows, script)
}

@(test)
port__ot__shaper__khmer__golden_reordering :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_script_reordering(t, "Khmr", &khmer_shaper, khmer_setup_syllables, reorder_khmer)
}

@(test)
port__ot__shaper__myanmar__golden_reordering :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_script_reordering(t, "Mymr", &myanmar_shaper, myanmar_setup_syllables, reorder_myanmar)
}

golden_script_random :: proc(t: ^testing.T, script: string) {
	fonts := khmer_myanmar_font_cache_make(t)
	defer font_cache_destroy(&fonts)
	buffer := buffer_make()
	defer buffer_destroy(&buffer)
	rows := 0
	for row in golden_table(t, "shaper-03/shape_random.tsv", 10) {
		if row[3] != script {
			continue
		}
		rows += 1
		font := font_cache_get(t, &fonts, row[1])
		if font == nil {
			continue
		}
		shaper_font := shaper_font_with_scale(shaper_font_make(font), SDF_FONT_SIZE * 64)
		rng := Xor_Shift{u64(golden_int(t, row[5]))}
		ranges := make([dynamic][2]u32, context.temp_allocator)
		for r in strings.split(row[6], ",", context.temp_allocator) {
			dash := strings.index_byte(r, '-')
			append(&ranges, [2]u32{parse_hex(t, r[:dash]), parse_hex(t, r[dash + 1:])})
		}
		max_len, runs_per_chunk := u64(golden_int(t, row[7])), golden_int(t, row[8])
		for want, chunk in strings.fields(row[9], context.temp_allocator) {
			hash := FNV_OFFSET
			for _ in 0 ..< runs_per_chunk {
				text := random_run(ranges[:], max_len, &rng)
				hash_run(&hash, golden_shape(t, font, &shaper_font, &buffer, text, row[2], row[3], row[4]))
			}
			got := fmt.tprintf("%016x", hash)
			testing.expectf(
				t,
				got == want,
				"%s chunk %d: hash %s, want %s (dump with the oracle's dump-random)",
				row[0],
				chunk,
				got,
				want,
			)
		}
	}
	testing.expectf(t, rows > 0, "no rows of %s", script)
}

@(test)
port__ot__shaper__khmer__golden_random :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_script_random(t, "Khmr")
}

@(test)
port__ot__shaper__myanmar__golden_random :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_script_random(t, "Mymr")
}

// The Zawgyi pseudo-script, whose shaper leaves the text alone.
@(test)
port__ot__shaper__myanmar__golden_random_zawgyi :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_script_random(t, "Qaag")
}

// Feature variations (testdata/plan-01/README.md)

ROBOTO_REGULAR :: #load("testdata/plan-01/fonts/Roboto-Regular.ttf")

// Bytes and lists below are in the temp allocator.

// Appends big-endian `u16`s.
append_u16s :: proc(bytes_: ^[dynamic]u8, values: ..int) {
	for value in values {
		append(bytes_, u8(value >> 8), u8(value))
	}
}

u16s :: proc(values: ..int) -> [dynamic]u8 {
	bytes_ := make([dynamic]u8, context.temp_allocator)
	append_u16s(&bytes_, ..values)
	return bytes_
}

put16 :: proc(bytes_: []u8, position: int, value: int) {
	assert(value >= 0 && value <= int(max(u16)))
	bytes_[position] = u8(value >> 8)
	bytes_[position + 1] = u8(value)
}

put32 :: proc(bytes_: []u8, position: int, value: int) {
	assert(value >= 0 && value <= int(max(u32)))
	put16(bytes_, position, value >> 16)
	put16(bytes_, position + 2, value & 0xFFFF)
}

variation_range :: proc(min_value, max_value: f32) -> [dynamic]u8 {
	return u16s(
		0x0001,
		0,
		int(u16(i16(font_types.f2_dot14_from_f32(min_value)))),
		int(u16(i16(font_types.f2_dot14_from_f32(max_value)))),
	)
}

// `condition` is nil for a record without one.
Variation_Record :: struct {
	condition: []u8,
	lookups:   []u16,
}

variation_conditional :: proc(records: []Variation_Record, add_defaults: bool) -> [dynamic]u8 {
	bytes_ := make([dynamic]u8, 10 + len(records) * 8, context.temp_allocator)
	put16(bytes_[:], 0, 1)
	put16(bytes_[:], 4, int(add_defaults))
	put32(bytes_[:], 6, len(records))
	for record, index in records {
		position := 10 + index * 8
		if record.condition != nil {
			offset := len(bytes_)
			put32(bytes_[:], position, offset)
			append(&bytes_, ..record.condition)
		}
		offset := len(bytes_)
		put32(bytes_[:], position + 4, offset)
		append_u16s(&bytes_, len(record.lookups))
		for lookup in record.lookups {
			append_u16s(&bytes_, int(lookup))
		}
	}
	return bytes_
}

variation_table :: proc(conditional: []u8, alternate: bool) -> [dynamic]u8 {
	count := int(alternate)
	record := 12 + count * 8
	bytes_ := make([dynamic]u8, record + 6, context.temp_allocator)
	put16(bytes_[:], 0, 1)
	put16(bytes_[:], 2, 1)
	put32(bytes_[:], 4, count)
	put32(bytes_[:], record - 4, 1)
	offset := len(bytes_)
	put32(bytes_[:], record + 2, offset)
	append(&bytes_, ..conditional)
	if alternate {
		offset = len(bytes_)
		put32(bytes_[:], 12, offset)
		// Universal feature substitution: feature 0 uses lookup 2, not 0.
		append_u16s(&bytes_, 1, 0, 1, 0, 0, 12, 0, 1, 2)
	}
	return bytes_
}

variation_layout :: proc(kind: Layout_Table_Kind, variations: []u8) -> [dynamic]u8 {
	bytes_ := u16s(1, 1, 14, 0, 0, 0, 0)
	// DFLT script, with feature 0 required by its default language system.
	append_u16s(&bytes_, 1, 0x4446, 0x4C54, 8, 4, 0, 0, 0, 0)
	put16(bytes_[:], 6, len(bytes_))
	append_u16s(&bytes_, 1, 0x6C69, 0x6761, 8, 0, 1, 0)
	list := len(bytes_)
	put16(bytes_[:], 8, list)
	append_u16s(&bytes_, 4, 0, 0, 0, 0)
	glyphs := [4][2]int{{1, 2}, {2, 3}, {3, 4}, {1, 5}}
	for glyph, index in glyphs {
		put16(bytes_[:], list + 2 + index * 2, len(bytes_) - list)
		append_u16s(&bytes_, 1, 0, 1, 8)
		input, output := glyph[0], glyph[1]
		switch kind {
		case .Gsub:
			append_u16s(&bytes_, 2, 8, 1, output, 1, 1, input)
		case .Gpos:
			append_u16s(&bytes_, 1, 8, 4, 10 << uint(index), 1, 1, 1)
		}
	}
	put32(bytes_[:], 10, len(bytes_))
	append(&bytes_, ..variations)
	return bytes_
}

// What `variation_font_table` reads.
Variation_Font_Env :: struct {
	layout_tag: font_types.Tag,
	layout:     [dynamic]u8, // Owned.
	store:      [dynamic]u8, // Owned. Empty for none.
}

variation_font_env_destroy :: proc(self: ^Variation_Font_Env) {
	delete(self.layout)
	delete(self.store)
}

variation_font_table :: proc(env: rawptr, tag: font_types.Tag) -> (blob: read_fonts.Blob, ok: bool) {
	e := (^Variation_Font_Env)(env)
	if tag == e.layout_tag {
		return read_fonts.blob_from_dynamic(slice.clone_to_dynamic(e.layout[:])), true
	}
	switch tag {
	case {'G', 'D', 'E', 'F'}:
		if len(e.store) == 0 {
			return {}, false
		}
		gdef := make([dynamic]u8)
		append_u16s(&gdef, 1, 3, 0, 0, 0, 0, 0, 0, 18)
		append(&gdef, ..e.store[:])
		return read_fonts.blob_from_dynamic(gdef), true
	case {'G', 'S', 'U', 'B'}, {'G', 'P', 'O', 'S'}:
		return {}, false
	case {'c', 'm', 'a', 'p'}:
		cmap := make([dynamic]u8)
		append_u16s(
			&cmap,
			// cmap header and encoding record.
			..[]int{0, 1, 3, 10, 0, 12, 12, 0, 0, 28, 0, 0, 0, 1, 0, 97, 0, 97, 0, 1},
		)
		return read_fonts.blob_from_dynamic(cmap), true
	case {'f', 'v', 'a', 'r'}:
		fvar := make([dynamic]u8)
		append_u16s(&fvar, 1, 0, 16, 2, 1, 20, 0, 8) // fvar header.
		append_u16s(&fvar, 0x7767, 0x6874, 0xFFFF, 0, 0, 0, 1, 0, 0, 256) // wght: -1..0..1.
		return read_fonts.blob_from_dynamic(fvar), true
	}
	source, err := read_fonts.font_ref_make(ROBOTO_REGULAR)
	if err != nil {
		return {}, false
	}
	data := read_fonts.font_ref_table_data(&source, tag) or_return
	return read_fonts.blob_from_dynamic(slice.clone_to_dynamic(data.bytes)), true
}

// Roboto with a layout table of `kind` that has `variations`, a weight axis,
// and `store` as the variation store of its GDEF, nil for none. Free it with
// `read_fonts.font_destroy`.
variation_font :: proc(
	t: ^testing.T,
	kind: Layout_Table_Kind,
	variations: []u8,
	store: []u8 = nil,
	loc := #caller_location,
) -> read_fonts.Font {
	env := Variation_Font_Env {
		layout = slice.clone_to_dynamic(variation_layout(kind, variations)[:]),
		store  = slice.clone_to_dynamic(store),
	}
	switch kind {
	case .Gsub:
		env.layout_tag = {'G', 'S', 'U', 'B'}
	case .Gpos:
		env.layout_tag = {'G', 'P', 'O', 'S'}
	}
	font, ok := read_fonts.font_make(
		read_fonts.source_from_arc(
			support.arc_closure_create(env, read_fonts.Table_Fn(variation_font_table), variation_font_env_destroy),
		),
		0,
	)
	testing.expect(t, ok, "not a font", loc = loc)
	return font
}

// Free it with `read_fonts.font_destroy`.
variation_instance :: proc(font: ^read_fonts.Font, coord: f32) -> read_fonts.Font {
	builder := read_fonts.font_instance_builder(font)
	builder = read_fonts.instance_builder_normalized_coords(builder, {font_types.f2_dot14_from_f32(coord)})
	return read_fonts.instance_builder_build(builder)
}

// Free it with `buffer_destroy`.
shape_a :: proc(t: ^testing.T, font: ^read_fonts.Font, plan: ^Shape_Plan = nil, loc := #caller_location) -> Buffer {
	buffer := buffer_make()
	push_str(&buffer, "a")
	buffer_set_direction(&buffer, .Left_To_Right)
	shaper_font := shaper_font_make(font)
	err := shape(&shaper_font, &buffer, Shape_Options{plan = plan})
	testing.expectf(t, err == nil, "shape: %v", err, loc = loc)
	testing.expect_value(t, len(buffer_glyph_infos(&buffer)), 1, loc = loc)
	testing.expect_value(t, len(buffer_glyph_positions(&buffer)), 1, loc = loc)
	return buffer
}

// The glyph and the position `shape_a` gives.
shaped_a :: proc(
	t: ^testing.T,
	font: ^read_fonts.Font,
	plan: ^Shape_Plan = nil,
	loc := #caller_location,
) -> (
	info: Glyph_Info,
	position: Glyph_Position,
) {
	buffer := shape_a(t, font, plan, loc)
	defer buffer_destroy(&buffer)
	infos, positions := buffer_glyph_infos(&buffer), buffer_glyph_positions(&buffer)
	if len(infos) == 0 || len(positions) == 0 {
		return {}, {}
	}
	return infos[0], positions[0]
}

// The font's own scaled advance of glyph 1.
advance_of_glyph_1 :: proc(font: ^read_fonts.Font) -> i32 {
	scale := SCALE_DEFAULT
	metrics := read_fonts.glyph_metrics_scaled(read_fonts.font_glyph_metrics(font), scale, &scale_type)
	return scale_clamp_x_advance(&scale, read_fonts.scaled_glyph_metrics_h_advance(&metrics, font_types.Glyph_Id(1)))
}

// The lookups a plan for `font` applies from `kind`, sorted.
plan_lookups :: proc(font: ^read_fonts.Font, kind: Layout_Table_Kind) -> []u16 {
	plan := shape_plan_make(font, .Left_To_Right, nil, nil, nil)
	defer shape_plan_destroy(&plan)
	map_ := &plan.ot_map
	lookups := make([dynamic]u16, context.temp_allocator)
	for stage in 0 ..< len(ot_map_stages(map_, kind)) {
		for lookup in ot_map_stage_lookups(map_, kind, stage) {
			append(&lookups, lookup.index)
		}
	}
	slice.sort(lookups[:])
	return slice.unique(lookups[:])
}

// The feature variation indices a plan for `font` uses.
plan_variations :: proc(font: ^read_fonts.Font) -> [Layout_Table_Kind]Maybe(u32) {
	plan := shape_plan_make(font, .Left_To_Right, nil, nil, nil)
	defer shape_plan_destroy(&plan)
	return plan.ot_map.feature_variations
}

// Whether a plan of `font`, left to right, without a script or a language,
// would select what `plan` did.
plan_key_matches :: proc(font: ^read_fonts.Font, plan: ^Shape_Plan) -> bool {
	variations := read_fonts.font_feature_variations(font)
	coords, ok := plan.ot_map.lookup_coords.?
	return(
		plan.script == nil &&
		plan.direction == .Left_To_Right &&
		plan.language == nil &&
		plan.ot_map.feature_variations[.Gsub] == variations.gsub &&
		plan.ot_map.feature_variations[.Gpos] == variations.gpos &&
		ok == variations.has_lookup_variations &&
		(!ok || slice.equal(coords, read_fonts.font_normalized_coords(font))) &&
		len(plan.user_features) == 0 \
	)
}

// The lookups of `indices` that exist: the test tables have four.
existing :: proc(indices: []u16) -> []u16 {
	lookups := make([dynamic]u16, context.temp_allocator)
	for index in indices {
		if index < 4 {
			append(&lookups, index)
		}
	}
	return lookups[:]
}

variation_records :: proc() -> []Variation_Record {
	// Deliberately unsorted and overlapping lists; every record must be tested.
	records := make([]Variation_Record, 3, context.temp_allocator)
	records[0] = {
		lookups = slice.clone([]u16{1, 1}, context.temp_allocator),
	}
	records[1] = {
		condition = variation_range(0.25, 1.0)[:],
		lookups   = slice.clone([]u16{max(u16), 1, 0, 0}, context.temp_allocator),
	}
	records[2] = {
		condition = variation_range(-1.0, -0.25)[:],
		lookups   = slice.clone([]u16{3}, context.temp_allocator),
	}
	return records
}

expect_lookups :: proc(t: ^testing.T, got, want: []u16, loc := #caller_location) {
	testing.expectf(t, slice.equal(got, want), "lookups %v, want %v", got, want, loc = loc)
}

@(test)
port__ot__lookup_variations_tests__lookup_variations_union_sort_deduplicate_and_shape_gsub_gpos :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	Case :: struct {
		coord:   f32,
		indices: []u16,
		glyph:   u32,
		delta:   i32,
	}
	cases := [?]Case{{0.0, {1}, 1, 20}, {0.5, {0, 1, max(u16)}, 3, 30}, {-0.5, {1, 3}, 5, 100}}
	for kind in Layout_Table_Kind {
		font := variation_font(
			t,
			kind,
			variation_table(variation_conditional(variation_records(), false)[:], false)[:],
		)
		defer read_fonts.font_destroy(&font)
		for c in cases {
			instance := variation_instance(&font, c.coord)
			defer read_fonts.font_destroy(&instance)
			testing.expect_value(t, plan_variations(&instance), [Layout_Table_Kind]Maybe(u32){})
			expect_lookups(t, plan_lookups(&instance, kind), existing(c.indices))
			info, position := shaped_a(t, &instance)
			switch kind {
			case .Gsub:
				testing.expect_value(t, info.glyph_id, c.glyph)
			case .Gpos:
				testing.expect_value(t, position.x_advance, advance_of_glyph_1(&instance) + c.delta)
			}
		}
	}
}

@(test)
port__ot__lookup_variations_tests__default_lookups_come_from_the_current_alternate_feature :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		coord:        f32,
		indices:      []u16,
		with_default: []u16, // `indices` and lookup 2, sorted
	}
	cases := [?]Case{{0.0, {1}, {1, 2}}, {0.5, {0, 1, max(u16)}, {0, 1, 2, max(u16)}}}
	for kind in Layout_Table_Kind {
		for add_defaults in ([2]bool{false, true}) {
			base := variation_font(
				t,
				kind,
				variation_table(variation_conditional(variation_records(), add_defaults)[:], true)[:],
			)
			defer read_fonts.font_destroy(&base)
			for c in cases {
				indices := c.with_default if add_defaults else c.indices
				font := variation_instance(&base, c.coord)
				defer read_fonts.font_destroy(&font)
				testing.expect_value(t, plan_variations(&font)[kind], Maybe(u32)(0))
				expect_lookups(t, plan_lookups(&font, kind), existing(indices))
				info, position := shaped_a(t, &font)
				if kind == .Gsub {
					glyph := u32(3)
					if c.coord == 0.0 {
						glyph = 1
					} else if add_defaults {
						glyph = 4
					}
					testing.expect_value(t, info.glyph_id, glyph)
				} else {
					delta := i32(20 if c.coord == 0.0 else 30) + i32(40 if add_defaults else 0)
					testing.expect_value(t, position.x_advance, advance_of_glyph_1(&font) + delta)
				}
			}
		}
	}
}

@(test)
port__ot__lookup_variations_tests__feature_variations_apply_at_the_default_location :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A record without conditions selects its alternate feature everywhere,
	// including the default location, where lookup 2 replaces lookup 0.
	font := variation_font(t, .Gsub, variation_table(variation_conditional(nil, true)[:], true)[:])
	defer read_fonts.font_destroy(&font)
	testing.expect_value(t, plan_variations(&font)[.Gsub], Maybe(u32)(0))
	expect_lookups(t, plan_lookups(&font, .Gsub), {2})
	info, _ := shaped_a(t, &font)
	testing.expect_value(t, info.glyph_id, 1)
	// Plans built for the font are found again by its key.
	plan := shape_plan_make(&font, .Left_To_Right, nil, nil, nil)
	defer shape_plan_destroy(&plan)
	testing.expect(t, plan_key_matches(&font, &plan))
}

@(test)
port__ot__lookup_variations_tests__empty_resolved_set_replaces_defaults_even_at_default_coords :: proc(t: ^testing.T) {
	testkit.begin(t)
	for kind in Layout_Table_Kind {
		font := variation_font(t, kind, variation_table(variation_conditional(nil, false)[:], false)[:])
		defer read_fonts.font_destroy(&font)
		expect_lookups(t, plan_lookups(&font, kind), {})
		info, position := shaped_a(t, &font)
		testing.expect_value(t, info.glyph_id, 1)
		testing.expect_value(t, position.x_advance, advance_of_glyph_1(&font))
	}
}

@(test)
port__ot__lookup_variations_tests__plan_keys_compare_locations_under_lookup_variations :: proc(t: ^testing.T) {
	testkit.begin(t)
	for kind in Layout_Table_Kind {
		font := variation_font(t, kind, variation_table(variation_conditional(variation_records(), false)[:], true)[:])
		defer read_fonts.font_destroy(&font)
		positive := variation_instance(&font, 0.5)
		defer read_fonts.font_destroy(&positive)
		same_set := variation_instance(&font, 0.75)
		defer read_fonts.font_destroy(&same_set)
		negative := variation_instance(&font, -0.5)
		defer read_fonts.font_destroy(&negative)
		default := variation_instance(&font, 0.0)
		defer read_fonts.font_destroy(&default)
		plan := shape_plan_make(&positive, .Left_To_Right, nil, nil, nil)
		defer shape_plan_destroy(&plan)
		fonts := [?]^read_fonts.Font{&positive, &same_set, &negative, &default}
		matches := [?]bool{true, false, false, false}
		for other, i in fonts {
			testing.expect_value(t, plan_variations(other)[kind], Maybe(u32)(0))
			testing.expect_value(t, plan_key_matches(other, &plan), matches[i])
		}
	}
}

@(test)
port__ot__lookup_variations_tests__variable_conditions_use_fractional_gdef_deltas :: proc(t: ^testing.T) {
	testkit.begin(t)
	store := [?]u8 {
		// ItemVariationStore.
		0,
		1,
		0,
		0,
		0,
		12,
		0,
		1,
		0,
		0,
		0,
		22,
		// One axis and one region.
		0,
		1,
		0,
		1,
		0,
		0,
		0x40,
		0,
		0x40,
		0,
		// One delta of 1.
		0,
		1,
		0,
		1,
		0,
		1,
		0,
		0,
		0,
		1,
	}
	records := [?]Variation_Record{{condition = u16s(2, 0, 0, 0)[:], lookups = {0}}, {condition = nil, lookups = {1}}}
	for kind in Layout_Table_Kind {
		variations := variation_table(variation_conditional(records[:], false)[:], false)
		for with_store in ([2]bool{false, true}) {
			base := variation_font(t, kind, variations[:], store[:] if with_store else nil)
			defer read_fonts.font_destroy(&base)
			for coord in ([4]f32{-0.5, 0.0, 0.5, 1.0}) {
				font := variation_instance(&base, coord)
				defer read_fonts.font_destroy(&font)
				both := with_store && coord > 0.0
				expect_lookups(t, plan_lookups(&font, kind), {0, 1} if both else {1})
				info, position := shaped_a(t, &font)
				if kind == .Gsub {
					testing.expect_value(t, info.glyph_id, 3 if both else 1)
				} else {
					testing.expect_value(t, position.x_advance, advance_of_glyph_1(&font) + (30 if both else 20))
				}
			}
		}
	}
}

@(test)
port__ot__lookup_variations_tests__reused_plans_shape_correctly_across_lookup_variation_locations :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	for kind in Layout_Table_Kind {
		font := variation_font(t, kind, variation_table(variation_conditional(variation_records(), false)[:], true)[:])
		defer read_fonts.font_destroy(&font)
		plans := make([dynamic]Shape_Plan)
		defer {
			support.destroy_list(&plans, shape_plan_destroy)
		}
		for coord in ([8]f32{0.5, 0.75, -0.5, 0.0, 1.0, -1.0, 0.0, 0.5}) {
			instance := variation_instance(&font, coord)
			defer read_fonts.font_destroy(&instance)
			index := -1
			for &plan, i in plans {
				if plan_key_matches(&instance, &plan) {
					index = i
					break
				}
			}
			if index < 0 {
				append(&plans, shape_plan_make(&instance, .Left_To_Right, nil, nil, nil))
				index = len(plans) - 1
			}
			info, actual := shaped_a(t, &instance, &plans[index])
			fresh, expected := shaped_a(t, &instance)
			testing.expect_value(t, info.glyph_id, fresh.glyph_id)
			testing.expect_value(t, info.cluster, fresh.cluster)
			testing.expectf(
				t,
				[4]i32{actual.x_advance, actual.y_advance, actual.x_offset, actual.y_offset} ==
				[4]i32{expected.x_advance, expected.y_advance, expected.x_offset, expected.y_offset},
				"%v, coord %v",
				kind,
				coord,
			)
		}
		// Plans are keyed by location, so each distinct one gets its own.
		testing.expect_value(t, len(plans), 6)
		found: ^Shape_Plan
		for &plan in plans {
			if plan_key_matches(&font, &plan) {
				found = &plan
				break
			}
		}
		if !testing.expect(t, found != nil) {
			continue
		}
		info, position := shaped_a(t, &font, found)
		fresh, expected := shaped_a(t, &font)
		testing.expect_value(t, info.glyph_id, fresh.glyph_id)
		testing.expect_value(t, position.x_advance, expected.x_advance)
	}
}

@(test)
port__ot__lookup_variations_tests__malformed_lookup_tables_fall_back_but_malformed_conditions_do_not_match :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	clone_bytes :: proc(bytes_: []u8) -> [dynamic]u8 {
		return slice.clone_to_dynamic(bytes_, context.temp_allocator)
	}
	for kind in Layout_Table_Kind {
		valid := variation_conditional({{condition = nil, lookups = {0}}}, false)
		bad_version := clone_bytes(valid[:])
		put16(bad_version[:], 0, 2)
		for conditional in ([2][]u8{bad_version[:], valid[:10]}) {
			font := variation_font(t, kind, variation_table(conditional, false)[:])
			defer read_fonts.font_destroy(&font)
			expect_lookups(t, plan_lookups(&font, kind), {0})
		}
		base := variation_table(valid[:], false)
		null_table := clone_bytes(base[:])
		put32(null_table[:], 14, 0)
		invalid_feature := clone_bytes(base[:])
		put16(invalid_feature[:], 12, int(max(u16)))
		duplicate_features := clone_bytes(base[:])
		inject_at(&duplicate_features, 18, ..base[12:18])
		put32(duplicate_features[:], 8, 2)
		put32(duplicate_features[:], 14, 24)
		put32(duplicate_features[:], 20, 24)
		for variations in ([4][]u8{null_table[:], invalid_feature[:], duplicate_features[:], base[:17]}) {
			font := variation_font(t, kind, variations)
			defer read_fonts.font_destroy(&font)
			expect_lookups(t, plan_lookups(&font, kind), {0})
			info, _ := shaped_a(t, &font)
			if kind == .Gsub {
				testing.expect_value(t, info.glyph_id, 2)
			}
		}

		bad_offset := clone_bytes(valid[:])
		put32(bad_offset[:], 10, int(max(u32)))
		null_indices := clone_bytes(valid[:])
		put32(null_indices[:], 14, 0)
		truncated_indices := clone_bytes(valid[:])
		pop(&truncated_indices)
		for conditional in ([3][]u8{bad_offset[:], null_indices[:], truncated_indices[:]}) {
			font := variation_font(t, kind, variation_table(conditional, false)[:])
			defer read_fonts.font_destroy(&font)
			expect_lookups(t, plan_lookups(&font, kind), {})
			info, _ := shaped_a(t, &font)
			testing.expect_value(t, info.glyph_id, 1)
		}
		// A condition of an unknown format is false, so negating one matches.
		not_unknown := variation_conditional({{condition = {0, 5, 0, 0, 5, 0, 99}, lookups = {0}}}, false)
		negated := variation_font(t, kind, variation_table(not_unknown[:], false)[:])
		defer read_fonts.font_destroy(&negated)
		expect_lookups(t, plan_lookups(&negated, kind), {0})
		// A child past the end of the data is an error, which never matches.
		not_unreadable := variation_conditional({{condition = {0, 5, 0, 1, 0}, lookups = {0}}}, false)
		unreadable := variation_font(t, kind, variation_table(not_unreadable[:], false)[:])
		defer read_fonts.font_destroy(&unreadable)
		expect_lookups(t, plan_lookups(&unreadable, kind), {})
	}
}

@(test)
port__ot__lookup_variations_tests__lookup_condition_count_and_offsets_are_full_width :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Only the final record adds lookup 1: truncating the 32-bit count loses it.
	count := 0x1_0000
	conditional := make([dynamic]u8, 10 + count * 8, context.temp_allocator)
	put16(conditional[:], 0, 1)
	put32(conditional[:], 6, count)
	empty := len(conditional)
	append_u16s(&conditional, 0)
	nonempty := len(conditional)
	append_u16s(&conditional, 1, 1)
	for index in 0 ..< count {
		put32(conditional[:], 14 + index * 8, nonempty if index + 1 == count else empty)
	}
	condition := len(conditional)
	put32(conditional[:], 10 + (count - 1) * 8, condition)
	append(&conditional, ..variation_range(0.0, 0.0)[:])
	font := variation_font(t, .Gpos, variation_table(conditional[:], false)[:])
	defer read_fonts.font_destroy(&font)
	expect_lookups(t, plan_lookups(&font, .Gpos), {1})
}

// Plans and maps, golden (testdata/plan-01/README.md)

// The procs named `write_*` below print plans and maps as the golden files have
// them.

write_tag :: proc(b: ^strings.Builder, tag: Maybe(font_types.Tag)) {
	tag, ok := tag.?
	if !ok {
		strings.write_byte(b, '-')
		return
	}
	if tag == {} {
		strings.write_byte(b, '0')
		return
	}
	bytes := ([4]u8)(tag)
	for byte in bytes {
		strings.write_byte(b, '_' if byte == ' ' else byte)
	}
}

write_opt :: proc(b: ^strings.Builder, value: Maybe($T)) {
	if v, ok := value.?; ok {
		strings.write_u64(b, u64(v))
	} else {
		strings.write_byte(b, '-')
	}
}

// The `(value, ok)` of a lookup.
write_found :: proc(b: ^strings.Builder, value: $T, ok: bool) {
	write_opt(b, Maybe(T)(value) if ok else nil)
}

write_bits :: proc(b: ^strings.Builder, flags: ..bool) {
	for flag in flags {
		strings.write_byte(b, '1' if flag else '0')
	}
}

write_hex :: proc(b: ^strings.Builder, value: u32) {
	strings.write_u64(b, u64(value), 16)
}

// Separates the items of a list.
write_space :: proc(b: ^strings.Builder, index: int) {
	if index > 0 {
		strings.write_byte(b, ' ')
	}
}

write_shaper_signature :: proc(b: ^strings.Builder, s: ^Ot_Shaper) {
	write_bits(
		b,
		s.collect_features != nil,
		s.override_features != nil,
		s.create_data != nil,
		s.preprocess_text != nil,
		s.postprocess_glyphs != nil,
		s.decompose != nil,
		s.compose != nil,
		s.setup_masks != nil,
		s.reorder_marks != nil,
	)
	fmt.sbprintf(b, " %d ", int(s.normalization_preference))
	write_tag(b, s.gpos_tag)
	fmt.sbprintf(b, " %d %d", int(s.zero_width_marks), int(s.fallback_position))
}

// The names of the shaper tables by their signature, from categorize.tsv.
shaper_names :: proc(t: ^testing.T) -> (names: map[string]string) {
	names = make(map[string]string, context.temp_allocator)
	data: []u8
	context.allocator = context.temp_allocator
	rows, _ := golden_rows(t, "plan-01/categorize.tsv", &data)
	for row in rows {
		if row[0] == "shaper" {
			names[row[2]] = row[1]
		}
	}
	testing.expect_value(t, len(names), 11)
	return names
}

write_shaper_name :: proc(b: ^strings.Builder, names: map[string]string, s: ^Ot_Shaper) {
	signature := strings.builder_make(context.temp_allocator)
	write_shaper_signature(&signature, s)
	name, ok := names[strings.to_string(signature)]
	strings.write_string(b, name if ok else strings.to_string(signature))
}

write_map :: proc(b: ^strings.Builder, map_: ^Ot_Map) {
	write_bits(b, map_.found_script[.Gsub], map_.found_script[.Gpos])
	for tag in map_.chosen_script {
		strings.write_byte(b, ' ')
		write_tag(b, tag)
	}
	strings.write_byte(b, ' ')
	write_hex(b, map_.global_mask)
	for variation in map_.feature_variations {
		strings.write_byte(b, ' ')
		write_opt(b, variation)
	}
	if coords, ok := map_.lookup_coords.?; ok {
		strings.write_string(b, " [")
		for coord, i in coords {
			fmt.sbprintf(b, "%s%d", "," if i > 0 else "", i16(coord))
		}
		strings.write_byte(b, ']')
	} else {
		strings.write_string(b, " -")
	}
	strings.write_byte(b, '\t')
	for f, i in map_.features {
		write_space(b, i)
		write_tag(b, f.tag)
		for index in f.index {
			strings.write_byte(b, ':')
			write_opt(b, index)
		}
		fmt.sbprintf(b, ":%d:%d:%d:%x:%x:", f.stage[.Gsub], f.stage[.Gpos], f.shift, f.mask, f.one_mask)
		write_bits(b, f.needs_fallback, f.auto_zwnj, f.auto_zwj, f.random, f.per_syllable)
	}
	if len(map_.features) == 0 {
		strings.write_byte(b, '-')
	}
	for lookups in map_.lookups {
		strings.write_byte(b, '\t')
		for l, i in lookups {
			write_space(b, i)
			fmt.sbprintf(b, "%d:%x:", l.index, l.mask)
			write_bits(b, l.auto_zwnj, l.auto_zwj, l.random, l.per_syllable)
		}
		if len(lookups) == 0 {
			strings.write_byte(b, '-')
		}
	}
	for stages in map_.stages {
		strings.write_byte(b, '\t')
		for s, i in stages {
			write_space(b, i)
			fmt.sbprintf(b, "%d%s", s.last_lookup, "p" if s.pause_func != nil else "")
		}
		if len(stages) == 0 {
			strings.write_byte(b, '-')
		}
	}
}

write_aat_map :: proc(b: ^strings.Builder, map_: ^Aat_Map) {
	for chain, i in map_.chain_flags {
		write_space(b, i)
		strings.write_byte(b, '[')
		for r, n in chain {
			fmt.sbprintf(b, "%s%x:%d:%d", "," if n > 0 else "", r.flags, r.cluster_first, r.cluster_last)
		}
		strings.write_byte(b, ']')
	}
	if len(map_.chain_flags) == 0 {
		strings.write_byte(b, '-')
	}
}

write_plan :: proc(b: ^strings.Builder, names: map[string]string, plan: ^Shape_Plan) {
	write_shaper_name(b, names, plan.shaper)
	strings.write_byte(b, ' ')
	write_bits(
		b,
		plan.data.ptr != nil,
		plan.requested_kerning,
		plan.has_frac,
		plan.has_vert,
		plan.has_gpos_mark,
		plan.zero_marks,
		plan.fallback_glyph_classes,
		plan.fallback_mark_positioning,
		plan.adjust_mark_positioning_when_zeroing,
		plan.apply_gpos,
		plan.apply_fallback_kern,
		plan.apply_kern,
		plan.apply_kerx,
		plan.apply_morx,
		plan.apply_trak,
	)
	for mask in ([5]Mask{plan.frac_mask, plan.numr_mask, plan.dnom_mask, plan.rtlm_mask, plan.kern_mask}) {
		strings.write_byte(b, ' ')
		write_hex(b, mask)
	}
	strings.write_byte(b, '\t')
	write_map(b, &plan.ot_map)
	strings.write_byte(b, '\t')
	write_aat_map(b, &plan.aat_map)
}

// The language a row names, from the temp allocator; nil for `-`. `storage`
// holds it.
golden_language :: proc(t: ^testing.T, name: string, storage: ^Maybe(Language)) -> ^Language {
	storage^ = nil
	if name == "-" {
		return nil
	}
	language, ok := language_make(name, context.temp_allocator)
	testing.expectf(t, ok, "language %q", name)
	storage^ = language
	return (^Language)(storage) // the union's payload is at its start
}

// The tag of `write_tag`.
golden_feature_tag :: proc(field: string) -> font_types.Tag {
	if field == "0" {
		return {}
	}
	tag := golden_tag(field)
	for &byte in tag {
		if byte == '_' {
			byte = ' '
		}
	}
	return tag
}

// The features of a row (`tag:value:start:end`); none for `-`.
golden_features :: proc(t: ^testing.T, field: string) -> []Feature {
	features := make([dynamic]Feature, context.temp_allocator)
	if field == "-" {
		return nil
	}
	for item in strings.split(field, " ", context.temp_allocator) {
		f := strings.split(item, ":", context.temp_allocator)
		append(
			&features,
			Feature {
				tag = golden_feature_tag(f[0]),
				value = u32(golden_int(t, f[1])),
				start = u32(golden_int(t, f[2])),
				end = u32(golden_int(t, f[3])),
			},
		)
	}
	return features[:]
}

@(test)
port__ot__shaper__golden_categorize :: proc(t: ^testing.T) {
	testkit.begin(t)
	names := shaper_names(t)
	gsub_scripts := [?]Maybe(font_types.Tag) {
		nil,
		font_types.Tag{'D', 'F', 'L', 'T'},
		font_types.Tag{'l', 'a', 't', 'n'},
		font_types.Tag{'m', 'y', 'm', 'r'},
		font_types.Tag{'m', 'y', 'm', '2'},
		font_types.Tag{'d', 'e', 'v', '3'},
		font_types.Tag{'a', 'r', 'a', 'b'},
	}
	directions := [2][2]Direction{{.Left_To_Right, .Right_To_Left}, {.Top_To_Bottom, .Bottom_To_Top}}
	data: []u8
	defer delete(data)
	rows, _ := golden_rows(t, "plan-01/categorize.tsv", &data)
	scripts := 0
	for row in rows {
		if row[0] != "script" {
			continue
		}
		scripts += 1
		script := Script(golden_tag(row[1]))
		for pair, i in directions {
			want := strings.split(row[2 + i], " ", context.temp_allocator)
			for direction in pair {
				for gsub_script, n in gsub_scripts {
					b := strings.builder_make(context.temp_allocator)
					write_shaper_name(&b, names, categorize(script, direction, gsub_script))
					expected := want[n] if len(want) > 1 else want[0]
					testing.expectf(
						t,
						strings.to_string(b) == expected,
						"%s %v %v: got %s, want %s",
						row[1],
						direction,
						gsub_script,
						strings.to_string(b),
						expected,
					)
				}
			}
		}
	}
	testing.expectf(t, scripts > 170, "%d scripts", scripts)
}

// A pause that changes nothing.
golden_pause :: proc(_: ^Shape_Plan, _: ^Shaper_Font, _: ^Buffer) -> (added: bool, ok: bool) {
	return false, false
}

@(test)
port__ot__map__golden_maps :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := font_cache_make(t)
	defer font_cache_destroy(&fonts)
	for row, n in golden_table(t, "plan-01/ot_map.tsv", 11) {
		font := font_cache_get(t, &fonts, row[0])
		if font == nil {
			continue
		}
		shaper_font := shaper_font_make(font)
		layout := Layout_Data {
			ot           = &shaper_font.ot,
			aat          = &shaper_font.aat,
			units_per_em = shaper_font.units_per_em,
			apply_trak   = shaper_font.apply_trak,
		}
		storage: Maybe(Language)
		builder := ot_map_builder_make(layout, golden_maybe_script(t, row[1]), golden_language(t, row[2], &storage))
		defer ot_map_builder_destroy(&builder)
		names := make([dynamic]string, context.temp_allocator)
		for operation in strings.split(row[3], " ", context.temp_allocator) {
			f := strings.split(operation, ":", context.temp_allocator)
			if len(f) > 1 {
				append(&names, f[1])
			}
			switch f[0] {
			case "simple":
				builder.is_simple = true
			case "gsub":
				ot_map_builder_add_gsub_pause(&builder, nil)
			case "gsubp":
				ot_map_builder_add_gsub_pause(&builder, golden_pause)
			case "gpos":
				ot_map_builder_add_gpos_pause(&builder, nil)
			case "gposp":
				ot_map_builder_add_gpos_pause(&builder, golden_pause)
			case "off":
				ot_map_builder_disable_feature(&builder, golden_feature_tag(f[1]))
			case "on":
				ot_map_builder_enable_feature(
					&builder,
					golden_feature_tag(f[1]),
					transmute(Map_Feature_Flags)parse_hex(t, f[2]),
					u32(golden_int(t, f[3])),
				)
			case "add":
				ot_map_builder_add_feature(
					&builder,
					golden_feature_tag(f[1]),
					transmute(Map_Feature_Flags)parse_hex(t, f[2]),
					u32(golden_int(t, f[3])),
				)
			case "":
			// a row without operations
			case:
				testing.expectf(t, false, "row %d: operation %q", n, operation)
			}
		}
		// The tags of the operations, sorted.
		slice.sort(names[:])
		queries := slice.unique(names[:])
		has := make([]bool, len(queries), context.temp_allocator)
		for name, i in queries {
			has[i] = ot_map_builder_has_feature(&builder, golden_feature_tag(name))
		}
		map_ := ot_map_builder_compile(&builder)
		defer ot_map_destroy(&map_)

		got := strings.builder_make(context.temp_allocator)
		write_map(&got, &map_)
		strings.write_byte(&got, '\t')
		if len(queries) == 0 {
			strings.write_byte(&got, '-')
		}
		for name, i in queries {
			write_space(&got, i)
			tag := golden_feature_tag(name)
			mask, shift := ot_map_get_mask(&map_, tag)
			fmt.sbprintf(
				&got,
				"%s:%d:%x:%d:%x:%d",
				name,
				int(has[i]),
				mask,
				shift,
				ot_map_get_1_mask(&map_, tag),
				int(ot_map_needs_fallback(&map_, tag)),
			)
			for kind in Layout_Table_Kind {
				strings.write_byte(&got, ':')
				write_found(&got, ot_map_get_feature_index(&map_, kind, tag))
			}
			for kind in Layout_Table_Kind {
				strings.write_byte(&got, ':')
				write_found(&got, ot_map_get_feature_stage(&map_, kind, tag))
			}
		}
		golden_expect_rest(t, "plan-01/ot_map.tsv", row, 4, strings.to_string(got))
	}
}

@(test)
port__aat__map__golden_maps :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := font_cache_make(t)
	defer font_cache_destroy(&fonts)
	for row in golden_table(t, "plan-01/aat_map.tsv", 6) {
		font := font_cache_get(t, &fonts, row[0])
		if font == nil {
			continue
		}
		shaper_font := shaper_font_make(font)
		aat := &shaper_font.aat
		storage: Maybe(Language)
		builder := aat_map_builder_make(golden_language(t, row[1], &storage))
		defer aat_map_builder_destroy(&builder)
		got := strings.builder_make(context.temp_allocator)
		features := golden_features(t, row[2])
		for &feature in features {
			write_bits(&got, aat_map_builder_add_feature(&builder, aat, &feature))
		}
		if len(features) == 0 {
			strings.write_byte(&got, '-')
		}
		strings.write_byte(&got, '\t')
		for f, i in builder.features {
			write_space(&got, i)
			fmt.sbprintf(&got, "%d:%d:%d:%d:%d", f.info.kind, f.info.setting, int(f.info.is_exclusive), f.start, f.end)
		}
		if len(builder.features) == 0 {
			strings.write_byte(&got, '-')
		}
		strings.write_byte(&got, '\t')
		map_ := aat_map_default()
		defer aat_map_destroy(&map_)
		if aat.tables.morx != nil || aat.tables.mort != nil {
			aat_map_builder_compile(&builder, aat, &map_)
		}
		write_aat_map(&got, &map_)
		golden_expect_rest(t, "plan-01/aat_map.tsv", row, 3, strings.to_string(got))
	}
}

@(test)
port__planner__golden_plans :: proc(t: ^testing.T) {
	testkit.begin(t)
	names := shaper_names(t)
	fonts := font_cache_make(t)
	defer font_cache_destroy(&fonts)
	for row in golden_table(t, "plan-01/plans.tsv", 13) {
		font := font_cache_get(t, &fonts, row[0])
		if font == nil {
			continue
		}
		features := golden_features(t, row[4])
		storage: Maybe(Language)
		script := golden_maybe_script(t, row[2])
		language := golden_language(t, row[3], &storage)
		direction := golden_direction(t, row[1])
		plan := shape_plan_make(font, direction, script, language, features)
		defer shape_plan_destroy(&plan)
		b := strings.builder_make(context.temp_allocator)
		write_plan(&b, names, &plan)
		golden_expect_rest(t, "plan-01/plans.tsv", row, 5, strings.to_string(b))
		// The plan keeps what it was made for.
		testing.expect_value(t, plan.direction, direction)
		testing.expect_value(t, plan.script, script)
		testing.expect_value(t, plan.language, storage)
		testing.expect(t, slice.equal(plan.user_features[:], features))
	}
}

// The scripts of the sweep, each of which runs with every language.
SWEEP_SCRIPTS :: [?]string {
	"-",
	"Latn",
	"Cyrl",
	"Grek",
	"Arab",
	"Syrc",
	"Hebr",
	"Deva",
	"Beng",
	"Taml",
	"Khmr",
	"Mymr",
	"Qaag",
	"Thai",
	"Laoo",
	"Tibt",
	"Mong",
	"Java",
	"Hang",
	"Hani",
	"Hira",
	"Zyyy",
	"Zinh",
	"Zzzz",
}
SWEEP_LANGUAGES :: [?]string{"-", "sr", "ur", "mr", "zh-Hant", "x-hbscdev2-hbotabcd"}

@(test)
port__planner__golden_plan_hashes :: proc(t: ^testing.T) {
	testkit.begin(t)
	names := shaper_names(t)
	fonts := font_cache_make(t)
	defer font_cache_destroy(&fonts)
	for row in golden_table(t, "plan-01/plan_hashes.tsv", 3) {
		font := font_cache_get(t, &fonts, row[0])
		if font == nil {
			continue
		}
		direction := golden_direction(t, row[1])
		want := strings.split(row[2], " ", context.temp_allocator)
		for language_name, i in SWEEP_LANGUAGES {
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
			storage: Maybe(Language)
			language := golden_language(t, language_name, &storage)
			hash := FNV_OFFSET
			for script_name in SWEEP_SCRIPTS {
				plan := shape_plan_make(font, direction, golden_maybe_script(t, script_name), language, nil)
				defer shape_plan_destroy(&plan)
				b := strings.builder_make(context.temp_allocator)
				write_plan(&b, names, &plan)
				strings.write_byte(&b, '\n')
				for byte in b.buf {
					hash ~= u64(byte)
					hash *= FNV_PRIME
				}
			}
			got := fmt.tprintf("%016x", hash)
			testing.expectf(
				t,
				i < len(want) && got == want[i],
				"%s %s %s: hash %s, want %s",
				row[0],
				row[1],
				language_name,
				got,
				row[2],
			)
		}
	}
}

// `morx`, golden (testdata/aat-02/README.md)

// The rows of synthetic.tsv that start with `kind`, in the temp allocator.
aat_morx_rows :: proc(t: ^testing.T, kind: string, columns, count: int) -> [][]string {
	context.allocator = context.temp_allocator
	data: []u8
	all_rows, _ := golden_rows(t, "aat-02/synthetic.tsv", &data)
	rows := make([dynamic][]string)
	for row in all_rows {
		if row[0] == kind && testing.expectf(t, len(row) == columns, "synthetic.tsv: %d fields in %v", len(row), row) {
			append(&rows, row)
		}
	}
	testing.expectf(t, len(rows) == count, "%d %s rows, want %d", len(rows), kind, count)
	return rows[:]
}

golden_bytes :: proc(t: ^testing.T, field: string) -> []u8 {
	bytes := make([]u8, len(field) / 2, context.temp_allocator)
	for &byte, i in bytes {
		byte = u8(golden_int(t, field[2 * i:][:2], 16))
	}
	return bytes
}

// The parsed tables of a `table` row. They borrow temp memory.
aat_morx_tables :: proc(t: ^testing.T, row: []string) -> (tables: Cached_Aat_Tables) {
	data := read_fonts.Font_Data{golden_bytes(t, row[4])}
	if row[2] == "mort" {
		if mort, err := read_fonts.font_read_read(read_fonts.Mort, data); err == nil {
			tables.mort = mort
		}
	} else {
		if morx, err := read_fonts.font_read_read(read_fonts.Morx, data); err == nil {
			tables.morx = morx
		}
	}
	if row[5] != "-" {
		ltag, err := read_fonts.font_read_read(read_fonts.Ltag, read_fonts.Font_Data{golden_bytes(t, row[5])})
		if err == nil {
			tables.ltag = ltag
		}
	}
	tables.num_glyphs = u32(golden_int(t, row[3]))
	return tables
}

// The caches of the font's morph table, made as `MorphTableCache` makes
// them. Free them with `morph_table_cache_destroy`.
aat_morx_caches :: proc(tables: ^Cached_Aat_Tables) -> (caches: Morph_Table_Cache) {
	caches.safe_to_break = {
		wouldbe  = make([dynamic]i32),
		eot_tail = make([dynamic]u64),
	}
	caches.subtables = make([dynamic]Morph_Subtable_Cache)
	caches.descriptors = make([dynamic]Morph_Subtable_Descriptor)
	if morx, has_morx := &tables.morx.?; has_morx {
		chains := read_fonts.morx_chains(morx)
		chain_index := -1
		it := read_fonts.var_len_array_iter(&chains)
		for chain, chain_err in read_fonts.var_len_array_iter_next(&it) {
			chain := chain
			chain_index += 1
			if chain_err != nil {
				continue
			}
			subtables := read_fonts.morx_chain_subtables(&chain)
			subtables_it := read_fonts.var_len_array_iter(&subtables)
			for subtable, err in read_fonts.var_len_array_iter_next(&subtables_it) {
				subtable := subtable
				if err != nil {
					continue
				}
				cache := morph_subtable_cache_make_morx(&subtable, tables.num_glyphs, &caches.safe_to_break)
				append(&caches.descriptors, morph_subtable_cache_descriptor_morx(chain_index, &subtable))
				append(&caches.subtables, cache)
			}
		}
	} else if mort, has_mort := &tables.mort.?; has_mort {
		chains := read_fonts.mort_chains(mort)
		chain_index := -1
		it := read_fonts.var_len_array_iter(&chains)
		for chain, chain_err in read_fonts.var_len_array_iter_next(&it) {
			chain := chain
			chain_index += 1
			if chain_err != nil {
				continue
			}
			subtables := read_fonts.mort_chain_subtables(&chain)
			subtables_it := read_fonts.var_len_array_iter(&subtables)
			for subtable, err in read_fonts.var_len_array_iter_next(&subtables_it) {
				subtable := subtable
				if err != nil {
					continue
				}
				cache := morph_subtable_cache_make_mort(&subtable, tables.num_glyphs, &caches.safe_to_break)
				append(&caches.descriptors, morph_subtable_cache_descriptor_mort(chain_index, &subtable))
				append(&caches.subtables, cache)
			}
		}
	}
	return caches
}

aat_morx_kind_letter :: proc(kind: Maybe(Morph_Subtable_Kind)) -> rune {
	parsed, readable := kind.?
	if !readable {
		return '-'
	}
	letter: rune
	switch morph in parsed {
	case read_fonts.Morx_Subtable_Kind:
		switch _ in morph {
		case read_fonts.Extended_State_Table(read_fonts.No_Payload):
			letter = 'R'
		case read_fonts.Morx_Contextual_Subtable:
			letter = 'C'
		case read_fonts.Morx_Ligature_Subtable:
			letter = 'L'
		case read_fonts.Lookup_U16:
			letter = 'N'
		case read_fonts.Morx_Insertion_Subtable:
			letter = 'I'
		}
	case read_fonts.Mort_Subtable_Kind:
		switch _ in morph {
		case read_fonts.State_Table(read_fonts.No_Payload):
			letter = 'r'
		case read_fonts.Mort_Contextual_Subtable:
			letter = 'c'
		case read_fonts.Mort_Ligature_Subtable:
			letter = 'l'
		case read_fonts.Lookup_U16:
			letter = 'n'
		case read_fonts.Mort_Insertion_Subtable:
			letter = 'i'
		}
	}
	return letter
}

// What the caches of a `morx` table hold.
aat_morx_caches_text :: proc(caches: ^Morph_Table_Cache) -> string {
	b := strings.builder_make(context.temp_allocator)
	for &cache, i in caches.subtables {
		descriptor := caches.descriptors[i]
		fmt.sbprintf(
			&b,
			"%r:%d:%x:%x:%x:%d-%d:%d-%d:%x.%x.%x:",
			aat_morx_kind_letter(cache.kind),
			descriptor.chain_index,
			descriptor.coverage,
			descriptor.sub_feature_flags,
			cache.start_end_safe_to_break,
			cache.safe_to_break.wouldbe_start,
			cache.safe_to_break.wouldbe_end,
			cache.safe_to_break.eot_tail_start,
			cache.safe_to_break.eot_tail_end,
			cache.glyph_digest.masks[0],
			cache.glyph_digest.masks[1],
			cache.glyph_digest.masks[2],
		)
		first := true
		ranges := read_fonts.u32_set_iter_ranges(&cache.glyph_set)
		for start, end in read_fonts.u32_set_range_iter_next(&ranges) {
			fmt.sbprintf(&b, "%s%d-%d", "" if first else ",", start, end)
			first = false
		}
		strings.write_byte(&b, ' ')
	}
	strings.write_byte(&b, '|')
	for value in caches.safe_to_break.wouldbe {
		fmt.sbprintf(&b, " %x", value)
	}
	strings.write_string(&b, " |")
	for value in caches.safe_to_break.eot_tail {
		fmt.sbprintf(&b, " %x", value)
	}
	return strings.to_string(b)
}

fnv1a_text :: proc(text: string) -> u64 {
	hash := FNV_OFFSET
	for byte in transmute([]u8)text {
		hash = (hash ~ u64(byte)) * FNV_PRIME
	}
	return hash
}

// A text as the golden files have it: a long one is its length and hash.
golden_short :: proc(text: string) -> string {
	if len(text) <= 1200 {
		return text
	}
	return fmt.tprintf("#%d:%016x", len(text), fnv1a_text(text))
}

@(test)
port__aat__morx__golden_caches :: proc(t: ^testing.T) {
	testkit.begin(t)
	for row in aat_morx_rows(t, "table", 7, 120) {
		tables := aat_morx_tables(t, row)
		caches := aat_morx_caches(&tables)
		defer morph_table_cache_destroy(&caches)
		got := golden_short(aat_morx_caches_text(&caches))
		testing.expectf(t, got == row[6], "table %s: got %s, want %s", row[1], got, row[6])
	}
}

// A range of clusters and the AAT features it gets, sorted.
Aat_Morx_Range :: struct {
	first, last: u32,
	features:    []Aat_Map_Feature_Info,
}

// Each chain's flags for the ranges in turn, as `AatMapBuilder::compile`
// collects them. Free the map with `aat_map_destroy`.
aat_morx_map :: proc(
	tables: ^Cached_Aat_Tables,
	language: Maybe(Language),
	ranges: []Aat_Morx_Range,
) -> (
	m: Aat_Map,
	found: bool,
) {
	aat := Aat_Data {
		cache  = nil,
		tables = tables,
	}
	m = Aat_Map {
		allocator   = context.allocator,
		chain_flags = make([dynamic][dynamic]Range_Flags),
	}
	for range in ranges {
		builder := Aat_Map_Builder {
			allocator        = context.temp_allocator,
			language         = language,
			current_features = slice.clone_to_dynamic(range.features, context.temp_allocator),
			range_first      = int(range.first),
			range_last       = int(range.last),
		}
		found = compile_flags(&aat, &builder, &m)
	}
	return m, found
}

aat_morx_map_text :: proc(m: ^Aat_Map) -> string {
	b := strings.builder_make(context.temp_allocator)
	for chain, i in m.chain_flags {
		if i > 0 {
			strings.write_byte(&b, ';')
		}
		for flags, j in chain {
			fmt.sbprintf(&b, "%s%x@%d-%d", "" if j == 0 else ",", flags.flags, flags.cluster_first, flags.cluster_last)
		}
	}
	return strings.to_string(b)
}

// Runs `apply_table` on `buffer` the way `morx_apply` does.
aat_morx_apply :: proc(caches: ^Morph_Table_Cache, m: ^Aat_Map, buffer: ^Buffer) -> (ok: bool) {
	cx := Aat_Apply_Context {
		layout              = golden_layout(),
		scale               = SCALE_DEFAULT,
		buffer              = buffer,
		first_digest        = SET_DIGEST_FULL,
		using_buffer_digest = len(caches.descriptors) >= MIN_DIGESTED_SUBTABLES,
	}
	buffer_unsafe_to_concat(buffer, nil, nil)
	cx.using_buffer_glyph_set = buffer.len >= 4
	if cx.using_buffer_glyph_set {
		buffer_update_glyph_set(buffer)
	}
	if cx.using_buffer_digest {
		buffer_update_digest(buffer)
	}
	return apply_table(&cx, m, &caches.safe_to_break, caches.subtables[:], caches.descriptors[:])
}

@(test)
port__aat__morx__golden_runs :: proc(t: ^testing.T) {
	testkit.begin(t)
	table_rows := aat_morx_rows(t, "table", 7, 120)
	for row in aat_morx_rows(t, "run", 11, 600) {
		tables := aat_morx_tables(t, table_rows[golden_int(t, row[1])])
		caches := aat_morx_caches(&tables)
		defer morph_table_cache_destroy(&caches)

		language: Maybe(Language)
		if row[2] != "-" {
			language, _ = language_make(row[2], context.temp_allocator)
		}
		ranges := make([dynamic]Aat_Morx_Range, context.temp_allocator)
		for text in strings.split(row[3], ";", context.temp_allocator) {
			colon := strings.index_byte(text, ':')
			dash := strings.index_byte(text, '-')
			features := make([dynamic]Aat_Map_Feature_Info, context.temp_allocator)
			if colon + 1 < len(text) {
				for feature in strings.split(text[colon + 1:], ",", context.temp_allocator) {
					slash := strings.index_byte(feature, '/')
					kind, setting := golden_int(t, feature[:slash]), golden_int(t, feature[slash + 1:])
					append(&features, Aat_Map_Feature_Info{kind = u16(kind), setting = u16(setting)})
				}
			}
			append(
				&ranges,
				Aat_Morx_Range {
					first = u32(golden_int(t, text[:dash])),
					last = u32(golden_int(t, text[dash + 1:colon])),
					features = features[:],
				},
			)
		}
		m, found := aat_morx_map(&tables, language, ranges[:])
		defer aat_map_destroy(&m)
		flags := fmt.tprintf("%d %s", int(found), aat_morx_map_text(&m))
		testing.expectf(t, flags == row[9], "table %s, %s %s: got %s, want %s", row[1], row[2], row[3], flags, row[9])

		buffer := buffer_make()
		defer buffer_destroy(&buffer)
		append(&buffer.info, ..parse_infos(t, row[8]))
		buffer.len = len(buffer.info)
		resize(&buffer.pos, buffer.len)
		buffer.direction = golden_direction(t, row[4])
		buffer.cluster_level = u32(golden_int(t, row[5]))
		if row[6] == "1" {
			buffer.flags = {.Produce_Unsafe_To_Concat}
		}
		buffer.max_ops = i32(golden_int(t, row[7]))
		ok := aat_morx_apply(&caches, &m, &buffer)
		glyphs := strings.builder_make(context.temp_allocator)
		infos_text(&glyphs, buffer.info[:buffer.len])
		got := fmt.tprintf(
			"%d %d %d %x %s",
			int(ok),
			int(buffer.successful),
			buffer.max_ops,
			transmute(u32)buffer.scratch_flags,
			golden_short(strings.to_string(glyphs)),
		)
		testing.expectf(t, got == row[10], "table %s, %v: got %s, want %s", row[1], row[2:10], got, row[10])
	}
}

// Random runs through a corpus font's own table.
@(test)
port__aat__morx__golden_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := font_cache_make(t)
	defer font_cache_destroy(&fonts)
	for row in golden_table(t, "aat-02/fonts.tsv", 5) {
		name := row[0]
		font := font_cache_get(t, &fonts, name)
		if font == nil {
			continue
		}
		source := read_fonts._table_cache_host(font)
		defer support.arc_release(source)
		tables: Cached_Aat_Tables
		if morx, err := read_fonts.table_provider_morx(source); err == nil {
			tables.morx = morx
		} else if mort, mort_err := read_fonts.table_provider_mort(source); mort_err == nil {
			tables.mort = mort
		}
		if ltag, err := read_fonts.table_provider_ltag(source); err == nil {
			tables.ltag = ltag
		}
		tables.num_glyphs = read_fonts.font_num_glyphs(font)
		caches := aat_morx_caches(&tables)
		defer morph_table_cache_destroy(&caches)
		got := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&got, "%d\t%d\t", tables.num_glyphs, len(caches.subtables))
		fmt.sbprintf(&got, "%016x\t", fnv1a_text(aat_morx_caches_text(&caches)))

		features := make([dynamic]Aat_Map_Feature_Info, context.temp_allocator)
		add :: proc(
			feature_type, feature_setting: u16,
			enable_flags, disable_flags: u32,
			features: ^[dynamic]Aat_Map_Feature_Info,
		) {
			append(features, Aat_Map_Feature_Info{kind = feature_type, setting = feature_setting})
		}
		if morx, has_morx := &tables.morx.?; has_morx {
			chains := read_fonts.morx_chains(morx)
			it := read_fonts.var_len_array_iter(&chains)
			for chain, err in read_fonts.var_len_array_iter_next(&it) {
				chain := chain
				if err == nil {
					morph_chain_for_each_feature(&chain, add, &features)
				}
			}
		} else if mort, has_mort := &tables.mort.?; has_mort {
			chains := read_fonts.mort_chains(mort)
			it := read_fonts.var_len_array_iter(&chains)
			for chain, err in read_fonts.var_len_array_iter_next(&it) {
				chain := chain
				if err == nil {
					morph_chain_for_each_feature(&chain, add, &features)
				}
			}
		}
		sets := make([][dynamic]u32, len(caches.subtables), context.temp_allocator)
		for &set, i in sets {
			set = make([dynamic]u32, context.temp_allocator)
			it := read_fonts.u32_set_iter(&caches.subtables[i].glyph_set)
			for glyph in read_fonts.u32_set_iter_next(&it) {
				append(&set, glyph)
			}
		}

		rng := Xor_Shift{0x5eed_aa70_0003}
		for chunk in 0 ..< 6 {
			hash := FNV_OFFSET
			for _ in 0 ..< 10 {
				aat_morx_font_run(&tables, &caches, sets, features[:], &rng, &hash)
			}
			write_space(&got, chunk)
			fmt.sbprintf(&got, "%016x", hash)
		}
		golden_expect_rest(t, "aat-02/fonts.tsv", row, 1, strings.to_string(got))
	}
}

// Folds the result of one random run into `hash_`.
aat_morx_font_run :: proc(
	tables: ^Cached_Aat_Tables,
	caches: ^Morph_Table_Cache,
	sets: [][dynamic]u32,
	features: []Aat_Map_Feature_Info,
	rng: ^Xor_Shift,
	hash_: ^u64,
) {
	below :: proc(rng: ^Xor_Shift, #any_int n: u64) -> u64 {
		return xor_shift_next(rng) % n
	}
	set: []u32
	if len(sets) > 0 {
		set = sets[below(rng, len(sets))][:]
	}
	length := 1 + u32(below(rng, 16))
	buffer := buffer_make()
	defer buffer_destroy(&buffer)
	for cluster in 0 ..< length {
		glyph_id: u32
		if len(set) == 0 || below(rng, 5) == 0 {
			glyph_id = u32(below(rng, max(tables.num_glyphs, 1)))
		} else {
			glyph_id = set[below(rng, len(set))]
		}
		append(&buffer.info, Glyph_Info{glyph_id = glyph_id, cluster = cluster})
	}
	buffer.len = len(buffer.info)
	resize(&buffer.pos, buffer.len)
	split := below(rng, 3) == 0
	chosen := make([dynamic]Aat_Map_Feature_Info, context.temp_allocator)
	picks := below(rng, 4) // drawn once: a range's bound is evaluated again each time
	for _ in 0 ..< picks {
		if len(features) > 0 {
			append(&chosen, features[below(rng, len(features))])
		}
	}
	slice.sort_by(chosen[:], proc(a, b: Aat_Map_Feature_Info) -> bool {
		return a.setting < b.setting if a.kind == b.kind else a.kind < b.kind
	})
	ranges := make([dynamic]Aat_Morx_Range, context.temp_allocator)
	if split {
		append(&ranges, Aat_Morx_Range{first = 0, last = length / 2})
	}
	first := length / 2 + 1 if split else 0
	append(&ranges, Aat_Morx_Range{first = first, last = max(u32), features = slice.unique(chosen[:])})
	m, _ := aat_morx_map(tables, nil, ranges[:])
	defer aat_map_destroy(&m)
	buffer.direction = .Right_To_Left if below(rng, 3) == 0 else .Left_To_Right
	if below(rng, 2) == 0 {
		buffer.flags = {.Produce_Unsafe_To_Concat}
	}
	buffer.max_ops = 4096
	_ = aat_morx_apply(caches, &m, &buffer)
	for info in buffer.info[:buffer.len] {
		for value in ([5]u32{info.glyph_id, info.mask, info.cluster, info.vars[0], info.vars[1]}) {
			fnv1a_u32(hash_, value)
		}
	}
	fnv1a_u32(hash_, max(u32))
}

// Lookups, coverages and building them

// `tables` is a new strong reference to the tables of `data`, which is
// borrowed for as long as anything holds them.
lookup_tables :: proc(t: ^testing.T, data: []u8, loc := #caller_location) -> ^read_fonts.Tables {
	tables, ok := read_fonts.tables_make(read_fonts.source_from_blob(read_fonts.Blob(data)), 0)
	testing.expect(t, ok, "not a font", loc = loc)
	return support.arc_create(tables, read_fonts.tables_destroy)
}

// Whether the slot remembers a lookup that can't be used.
memoized_none :: proc(slot: ^Lookup_Cache_Slot) -> bool {
	return sync.atomic_load_explicit(&slot.once.done, .Acquire) && slot.value == nil
}

@(test)
port__ot__lookup__tests__exhausted_lookups_are_memoized :: proc(t: ^testing.T) {
	testkit.begin(t)
	tables := lookup_tables(t, #load("testdata/ot-lookup-01/fonts/PT_Sans-Caption-Web-Regular.ttf"))
	budget := support.arc_create(Shared_Budget{budget = budget_make(1 << 20, 1 << 20)})
	defer support.arc_release(budget)
	cache := lookup_cache_make(tables, true, support.arc_clone(budget))
	defer lookup_cache_destroy(&cache)
	if !testing.expect(t, len(cache.lookups) != 0) {
		return
	}
	left, _ := budget_remaining(&budget.budget)
	testing.expect_value(t, budget_work(&budget.budget, left), Exhausted.None)
	testing.expect(t, lookup_cache_get(&cache, 0) == nil)
	testing.expect(t, memoized_none(&cache.lookups[0]))
	work, bytes := budget_remaining(&budget.budget)
	testing.expect(t, lookup_cache_get(&cache, 0) == nil)
	work_after, bytes_after := budget_remaining(&budget.budget)
	testing.expect_value(t, [2]int{work_after, bytes_after}, [2]int{work, bytes})
}

@(test)
port__ot__lookup__tests__overlapping_pair_sets_exhaust_the_shared_budget :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := #load("testdata/ot-lookup-01/fonts/clusterfuzz-5665051575648256-overlapping-pair-sets.otf")
	cache := ot_cache_make(lookup_tables(t, data))
	defer ot_cache_destroy(&cache)
	// Many lookup indices point at the same expensive lookup.
	for index in ([3]u16{53, 87, 118}) {
		testing.expect(t, lookup_cache_get(&cache.gpos, index) == nil)
		testing.expect(t, memoized_none(&cache.gpos.lookups[index]))
	}
	testing.expect(t, cache.gsub.budget != nil && cache.gsub.budget == cache.gpos.budget)
}

// Data holding 16-bit offsets followed by `tables`. nil is a null offset and
// `at` points `at` bytes into `tables`. In the temp allocator.
offsets_then :: proc(offsets: []Maybe(u16), tables: []u8) -> [dynamic]u8 {
	base := u16(len(offsets) * 2)
	bytes := make([dynamic]u8, context.temp_allocator)
	for offset in offsets {
		at, ok := offset.?
		append_u16s(&bytes, int(base + at) if ok else 0)
	}
	append(&bytes, ..tables)
	return bytes
}

coverage_array_of :: proc(t: ^testing.T, bytes_: []u8, count: int, budget: ^Budget) -> Coverage_Array {
	offsets := offsets_make(read_fonts.Font_Data{bytes_}, {0, count * 2}, 2)
	coverages, err := coverage_array_make(offsets, budget)
	testing.expect_value(t, err, Exhausted.None)
	return coverages
}

@(test)
port__ot__lookup__coverage__tests__class_range_expansion_is_charged :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes := u16s(2, 1, 0, int(max(u16)), 1)
	class := class_def_make(read_fonts.font_read_read(read_fonts.Class_Def, read_fonts.Font_Data{bytes[:]}))
	digest := Set_Digest{}
	small := budget_make(10, 0)
	testing.expect_value(t, class_def_add_class_to(&class, &digest, 1, &small), Exhausted.Exhausted)
	testing.expect(t, !set_digest_may_have(&digest, 0))
	enough := budget_make(65_537, 0)
	testing.expect_value(t, class_def_add_class_to(&class, &digest, 1, &enough), Exhausted.None)
	testing.expect(t, set_digest_may_have(&digest, u32(max(u16))))
}

@(test)
port__ot__lookup__coverage__tests__coverage_arrays_keep_long_contexts_without_parsing_every_offset :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// Two format 1 coverages, of glyphs 42 and 43.
	tables := []u8{0, 1, 0, 1, 0, 42, 0, 1, 0, 1, 0, 43}
	for count in ([3]int{MAX_CONTEXT_LENGTH, MAX_CONTEXT_LENGTH + 1, 20_000}) {
		// Many entries can alias the same coverage in a tiny font.
		offsets := make([]Maybe(u16), count, context.temp_allocator)
		slice.fill(offsets, 0)
		offsets[count - 1] = 6
		bytes := offsets_then(offsets, tables)
		budget := budget_for_table_bytes(len(bytes))
		coverages := coverage_array_of(t, bytes[:], count, &budget)
		defer coverage_array_destroy(&coverages)
		testing.expect_value(t, coverage_array_len(&coverages), count)
		testing.expect(t, !coverage_array_is_empty(&coverages))
		first, last := coverage_array_get(&coverages, 0), coverage_array_get(&coverages, count - 1)
		index, covered := coverage_get(&first, 42)
		testing.expect(t, covered && index == 0)
		index, covered = coverage_get(&last, 43)
		testing.expect(t, covered && index == 0)
		testing.expect(t, !coverage_covers(&last, 42))
		past := coverage_array_get(&coverages, count)
		testing.expect(t, coverage_is_none(&past))
		_, cached := coverages.(Coverage_Array_Cached)
		testing.expect_value(t, cached, count <= MAX_CONTEXT_LENGTH)
	}
}

@(test)
port__ot__lookup__coverage__tests__cached_and_uncached_arrays_handle_unreadable_coverages_the_same_way :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	tables := []u8{0, 1, 0, 1, 0, 42}
	for count in ([2]int{MAX_CONTEXT_LENGTH, MAX_CONTEXT_LENGTH + 1}) {
		offsets := make([]Maybe(u16), count, context.temp_allocator)
		slice.fill(offsets, 0)
		// Null, out of bounds, and an unsupported coverage format.
		offsets[0] = nil
		offsets[1] = max(u16) - u16(count * 2)
		offsets[2] = 1
		bytes := offsets_then(offsets, tables)
		budget := budget_for_table_bytes(len(bytes))
		coverages := coverage_array_of(t, bytes[:], count, &budget)
		defer coverage_array_destroy(&coverages)
		for index in ([4]int{0, 1, 2, count}) {
			coverage := coverage_array_get(&coverages, index)
			testing.expect(t, coverage_is_none(&coverage))
			testing.expect(t, !coverage_covers(&coverage, 42))
			none := budget_make(0, 0)
			digest, err := coverage_digest(&coverage, &none)
			testing.expect_value(t, err, Exhausted.None)
			testing.expect(t, set_digest_may_have(&digest, 42))
		}
		coverage := coverage_array_get(&coverages, 3)
		index, covered := coverage_get(&coverage, 42)
		testing.expect(t, covered && index == 0)
	}
}

@(test)
port__ot__lookup__coverage__tests__empty_coverage_arrays_cover_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	budget := budget_make(0, 0)
	arrays := [2]Coverage_Array{{}, coverage_array_of(t, nil, 0, &budget)}
	for &coverages in arrays {
		testing.expect(t, coverage_array_is_empty(&coverages))
		testing.expect_value(t, coverage_array_len(&coverages), 0)
		coverage := coverage_array_get(&coverages, 0)
		testing.expect(t, coverage_is_none(&coverage))
		coverage_array_destroy(&coverages)
	}
}

// In the temp allocator.
repeated_single_subst :: proc(count: int) -> [dynamic]u8 {
	offset := 6 + count * 2
	data := u16s(1, 0, count)
	for _ in 0 ..< count {
		append_u16s(&data, offset)
	}
	// SingleSubst format 1, followed by coverage of glyph 42.
	append_u16s(&data, 1, 6, 1, 1, 1, 42)
	return data
}

// Builds the lookup at the start of `data`.
lookup_built :: proc(data: []u8, is_subst: bool, budget: ^Budget) -> (lookup: Cached_Lookup, err: Build_Error) {
	return build_lookup_at(read_fonts.Font_Data{data}, 0, is_subst, budget)
}

@(test)
port__ot__lookup__build__tests__exhaustion_discards_previously_built_subtables :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := repeated_single_subst(2)
	{
		// Header, two offsets, and the first subtable and coverage fit.
		// Reading the second subtable must abort the whole lookup.
		budget := budget_make(5, 1 << 20)
		_, err := lookup_built(data[:], true, &budget)
		testing.expect_value(t, err, Build_Error.Exhausted)
	}
	budget := budget_make(7, 1 << 20)
	lookup, err := lookup_built(data[:], true, &budget)
	defer cached_lookup_destroy(&lookup)
	testing.expect_value(t, err, Build_Error.None)
	testing.expect_value(t, len(lookup.subtables), 2)
}

@(test)
port__ot__lookup__build__tests__subtable_storage_is_reserved_before_building :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := repeated_single_subst(2)
	budget := budget_make(100, CACHED_SUBTABLE_COST * 2 - 1)
	_, err := lookup_built(data[:], true, &budget)
	testing.expect_value(t, err, Build_Error.Exhausted)
	work, _ := budget_remaining(&budget)
	testing.expect_value(t, work, 97)
}

@(test)
port__ot__lookup__build__tests__thousands_of_subtables_are_allowed :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Gulzar has a lookup with 3625 subtables. Counts alone must not reject
	// it; this synthetic lookup exercises an even larger count.
	data := repeated_single_subst(3800)
	budget := budget_make(1 << 20, 16 << 20)
	lookup, err := lookup_built(data[:], true, &budget)
	defer cached_lookup_destroy(&lookup)
	testing.expect_value(t, err, Build_Error.None)
	testing.expect_value(t, len(lookup.subtables), 3800)
}

@(test)
port__ot__lookup__build__tests__malformed_subtables_do_not_abort_a_lookup :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := repeated_single_subst(2)
	// Only the first offset points outside the data.
	put16(data[:], 6, int(max(u16)))
	budget := budget_for_table_bytes(len(data))
	lookup, err := lookup_built(data[:], true, &budget)
	defer cached_lookup_destroy(&lookup)
	testing.expect_value(t, err, Build_Error.None)
	testing.expect_value(t, len(lookup.subtables), 1)
}

lookup_with_recursive_extension :: proc(lookup_type: int) -> (data: [16]u8) {
	// Lookup table.
	put16(data[:], 0, lookup_type)
	put16(data[:], 4, 1)
	put16(data[:], 6, 8)
	// ExtensionSubstFormat1/ExtensionPosFormat1 subtable.
	put16(data[:], 8, 1)
	put16(data[:], 10, lookup_type)
	return data
}

@(test)
port__ot__lookup__build__tests__gsub_extension_lookup_cannot_target_extension_lookup :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := lookup_with_recursive_extension(7)
	budget := budget_for_table_bytes(len(data))
	lookup, err := lookup_built(data[:], true, &budget)
	defer cached_lookup_destroy(&lookup)
	testing.expect_value(t, err, Build_Error.None)
	testing.expect(t, len(lookup.subtables) == 0)
}

@(test)
port__ot__lookup__build__tests__gpos_extension_lookup_cannot_target_extension_lookup :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := lookup_with_recursive_extension(9)
	budget := budget_for_table_bytes(len(data))
	lookup, err := lookup_built(data[:], false, &budget)
	defer cached_lookup_destroy(&lookup)
	testing.expect_value(t, err, Build_Error.None)
	testing.expect(t, len(lookup.subtables) == 0)
}

// `cache_synthesized_subst` takes its data, and frees it on error.
@(test)
port__ot__lookup__synthesized_data_is_owned_on_every_path :: proc(t: ^testing.T) {
	testkit.begin(t)
	for truncated in ([2]bool{false, true}) {
		data := slice.clone_to_dynamic(repeated_single_subst(1)[:])
		if truncated {
			resize(&data, 4)
		}
		lookup, ok := cache_synthesized_subst(data)
		testing.expect_value(t, ok, !truncated)
		testing.expect_value(t, len(lookup.lookup.subtables), int(!truncated))
		shared_lookup_destroy(&lookup)
	}
}

// Extended layout formats

// Tests of the extended layout formats of ISO/IEC 14496-22:2026: 24-bit glyph
// IDs, coverage indices, counts and offsets, through the cached lookups that
// apply them. Byte lists are in the temp allocator.

ext_bytes :: proc(values: ..u8) -> [dynamic]u8 {
	return slice.clone_to_dynamic(values, context.temp_allocator)
}

append_u24s :: proc(bytes_: ^[dynamic]u8, values: ..int) {
	for value in values {
		append(bytes_, u8(value >> 16), u8(value >> 8), u8(value))
	}
}

append_u32s :: proc(bytes_: ^[dynamic]u8, values: ..int) {
	for value in values {
		append_u16s(bytes_, value >> 16, value)
	}
}

put24 :: proc(bytes_: []u8, position: int, value: int) {
	bytes_[position] = u8(value >> 16)
	put16(bytes_, position + 1, value & 0xFFFF)
}

read32 :: proc(bytes_: []u8, position: int) -> int {
	return int(be_uint(bytes_[position:position + 4]))
}

// A lookup of `lookup_type` holding `subtable` alone.
ext_lookup_bytes :: proc(lookup_type: int, subtable: []u8) -> [dynamic]u8 {
	bytes := u16s(lookup_type, 0, 1, 8)
	append(&bytes, ..subtable)
	return bytes
}

// Free the result, like every `Buffer` below, with `buffer_destroy`.
// `configure` changes the context before it is applied.
apply_subtable :: proc {
	apply_subtable_plain,
	apply_subtable_data,
}

apply_subtable_plain :: proc(
	t: ^testing.T,
	lookup_type: int,
	is_subst: bool,
	subtable: []u8,
	glyphs: []u32,
	configure: proc(ctx: ^Apply_Context) = nil,
	loc := #caller_location,
) -> Buffer {
	return apply_subtable_data(t, lookup_type, is_subst, subtable, glyphs, configure_plain, configure, loc)
}

// The `configure` of a caller without data, which is the data here.
configure_plain :: proc(ctx: ^Apply_Context, configure: proc(ctx: ^Apply_Context)) {
	if configure != nil {
		configure(ctx)
	}
}

apply_subtable_data :: proc(
	t: ^testing.T,
	lookup_type: int,
	is_subst: bool,
	subtable: []u8,
	glyphs: []u32,
	configure: proc(ctx: ^Apply_Context, data: $D),
	data: D,
	loc := #caller_location,
) -> Buffer {
	bytes := ext_lookup_bytes(lookup_type, subtable)
	budget := budget_for_table_bytes(len(bytes))
	lookup, err := lookup_built(bytes[:], is_subst, &budget)
	defer cached_lookup_destroy(&lookup)
	testing.expect_value(t, err, Build_Error.None, loc = loc)
	testing.expect_value(t, len(lookup.subtables), 1, loc = loc)
	return apply_lookup_configured(t, &lookup, golden_layout(), glyphs, false, configure, data, loc)
}

// Whether a lookup holding `subtable` alone would apply to `glyphs`.
ext_would_apply :: proc(
	t: ^testing.T,
	lookup_type: int,
	subtable: []u8,
	glyphs: []u32,
	zero_context: bool,
	loc := #caller_location,
) -> bool {
	bytes := ext_lookup_bytes(lookup_type, subtable)
	budget := budget_for_table_bytes(len(bytes))
	lookup, err := lookup_built(bytes[:], true, &budget)
	defer cached_lookup_destroy(&lookup)
	testing.expect_value(t, err, Build_Error.None, loc = loc)
	ids := make([dynamic]font_types.Glyph_Id, context.temp_allocator)
	for glyph in glyphs {
		append(&ids, font_types.Glyph_Id(glyph))
	}
	max_ops := max(i32)
	ctx := Would_Apply_Context {
		glyphs       = ids[:],
		zero_context = zero_context,
		max_ops      = &max_ops,
	}
	applies, ok := cached_lookup_would_apply(&lookup, &ctx)
	return ok && applies
}

apply_lookup_configured :: proc(
	t: ^testing.T,
	lookup: ^Cached_Lookup,
	layout: Layout_Data,
	glyphs: []u32,
	use_hot_cache: bool,
	configure: proc(ctx: ^Apply_Context, data: $D),
	data: D,
	loc := #caller_location,
) -> (
	buffer: Buffer,
) {
	is_subst := lookup.is_subst
	buffer = buffer_make()
	resize(&buffer.info, len(glyphs))
	resize(&buffer.pos, len(glyphs))
	buffer.len = len(glyphs)
	buffer_set_direction(&buffer, .Left_To_Right)
	buffer_allocate_gsubgpos_vars(&buffer)
	for glyph, i in glyphs {
		buffer.info[i].glyph_id = glyph
		buffer.info[i].mask = 1
	}
	if is_subst && !lookup.is_reversed {
		buffer_clear_output(&buffer)
	} else if !is_subst {
		buffer_clear_positions(&buffer)
	}
	ctx := apply_context_make(.Gsub if is_subst else .Gpos, layout, SCALE_DEFAULT, &buffer)
	ctx.lookup_props = lookup.props
	configure(&ctx, data)
	apply_context_update_matchers(&ctx)
	hot := use_hot_cache && cached_lookup_cache_enter(lookup, &ctx)
	if lookup.is_reversed {
		for index := buffer.len - 1; index >= 0; index -= 1 {
			buffer.idx = index
			_ = lookup.walk(lookup, &ctx, hot)
		}
	} else {
		for buffer.idx < buffer.len {
			if !lookup.walk(lookup, &ctx, hot) {
				buffer_next_glyph(&buffer)
			}
		}
	}
	if hot {
		cached_lookup_cache_leave(lookup, &ctx)
	}
	if is_subst && !lookup.is_reversed {
		testing.expect(t, buffer_sync(&buffer), loc = loc)
	}
	return buffer
}

// A font of one table, `bytes` of `tag`.
Nested_Font_Env :: struct {
	tag:   font_types.Tag,
	bytes: [dynamic]u8, // Owned.
}

// Applies a context subtable as lookup 0 of a GSUB or GPOS table whose lookup
// 1 substitutes glyph 65537 by 65538, or adds 10 to its advance.
apply_nested_context :: proc(
	t: ^testing.T,
	lookup_type: int,
	is_subst: bool,
	subtable: []u8,
	glyphs: []u32,
	use_hot_cache := false,
	loc := #caller_location,
) -> (
	buffer: Buffer,
) {
	target := ext_bytes(0, 1, 0, 0, 0, 1, 0, 8)
	if is_subst {
		append(&target, 0, 3, 0, 0, 0, 9, 0, 0, 1)
	} else {
		append(&target, 0, 3, 0, 0, 0, 10, 0, 4, 0, 10)
	}
	append(&target, 0, 3, 0, 0, 1, 1, 0, 1)

	bytes := slice.clone_to_dynamic([]u8{0, 1, 0, 0, 0, 0, 0, 0, 0, 10, 0, 2})
	append_u16s(&bytes, 6 + len(target), 6)
	append(&bytes, ..target[:])
	append_u16s(&bytes, lookup_type)
	append(&bytes, 0, 0, 0, 1, 0, 8)
	append(&bytes, ..subtable)

	table :: proc(env: rawptr, requested: font_types.Tag) -> (blob: read_fonts.Blob, ok: bool) {
		e := (^Nested_Font_Env)(env)
		if requested != e.tag {
			return {}, false
		}
		return read_fonts.blob_from_dynamic(slice.clone_to_dynamic(e.bytes[:])), true
	}
	env := Nested_Font_Env {
		tag   = {'G', 'S', 'U', 'B'} if is_subst else {'G', 'P', 'O', 'S'},
		bytes = bytes,
	}
	font, made := read_fonts.font_make(
		read_fonts.source_from_arc(
			support.arc_closure_create(env, read_fonts.Table_Fn(table), proc(env: ^Nested_Font_Env) {
					delete(env.bytes)
				}),
		),
		0,
	)
	testing.expect(t, made, "not a font", loc = loc)
	defer read_fonts.font_destroy(&font)
	cache := layout_cache_make(&font)
	defer layout_cache_destroy(&cache)
	ot := ot_data_make(&cache.ot, nil, read_fonts.Selected_Feature_Variations{})
	lookups: ^Lookup_Cache
	if is_subst {
		gsub, has_gsub := ot_data_gsub(&ot)
		testing.expect(t, has_gsub, loc = loc)
		lookups = gsub.lookups
	} else {
		gpos, has_gpos := ot_data_gpos(&ot)
		testing.expect(t, has_gpos, loc = loc)
		lookups = gpos.lookups
	}
	lookup := lookup_cache_get(lookups, 0)
	if !testing.expect(t, lookup != nil, loc = loc) {
		return buffer_make()
	}
	testing.expect_value(t, len(lookup.subtables), 1, loc = loc)
	layout := golden_layout()
	layout.ot = &ot
	return apply_lookup_configured(t, lookup, layout, glyphs, use_hot_cache, configure_plain, nil, loc)
}

expect_glyphs :: proc(t: ^testing.T, buffer: ^Buffer, want: []u32, loc := #caller_location) {
	infos := buffer_glyph_infos(buffer)
	got := make([]u32, len(infos), context.temp_allocator)
	for info, i in infos {
		got[i] = info.glyph_id
	}
	testing.expectf(t, slice.equal(got, want), "glyphs %v, want %v", got, want, loc = loc)
}

expect_glyph :: proc(t: ^testing.T, buffer: ^Buffer, index: int, want: u32, loc := #caller_location) {
	testing.expect_value(t, buffer_glyph_infos(buffer)[index].glyph_id, want, loc = loc)
}

expect_x_advance :: proc(t: ^testing.T, buffer: ^Buffer, index: int, want: i32, loc := #caller_location) {
	testing.expect_value(t, buffer_glyph_positions(buffer)[index].x_advance, want, loc = loc)
}

// `want` is x offset, y offset, x advance and y advance.
expect_position :: proc(t: ^testing.T, buffer: ^Buffer, index: int, want: [4]i32, loc := #caller_location) {
	pos := buffer_glyph_positions(buffer)[index]
	testing.expect_value(t, [4]i32{pos.x_offset, pos.y_offset, pos.x_advance, pos.y_advance}, want, loc = loc)
}

expect_offsets :: proc(t: ^testing.T, buffer: ^Buffer, index: int, want: [2]i32, loc := #caller_location) {
	pos := buffer_glyph_positions(buffer)[index]
	testing.expect_value(t, [2]i32{pos.x_offset, pos.y_offset}, want, loc = loc)
}

expect_attach_chain :: proc(t: ^testing.T, buffer: ^Buffer, index: int, want: i16, loc := #caller_location) {
	testing.expect_value(t, glyph_position_attach_chain(&buffer_glyph_positions(buffer)[index]), want, loc = loc)
}

ext_coverage :: proc(bytes_: []u8) -> Coverage {
	return coverage_make(read_fonts.font_read_read(read_fonts.Coverage_Table, read_fonts.Font_Data{bytes_}))
}

ext_class_def :: proc(bytes_: []u8) -> Class_Def {
	return class_def_make(read_fonts.font_read_read(read_fonts.Class_Def, read_fonts.Font_Data{bytes_}))
}

// The coverage index of `glyph`, or nil.
ext_covered :: proc(coverage: ^Coverage, glyph: u32) -> Maybe(u32) {
	index, ok := coverage_get(coverage, font_types.Glyph_Id(glyph))
	return index if ok else nil
}

ext_cached :: proc(cache: ^Mapping_Cache, glyph: u32) -> Maybe(u32) {
	value, ok := cache_get(cache, glyph)
	return value if ok else nil
}

@(test)
port__ot__lookup__extended_tests__wide_coverage_indices_and_counts_are_not_truncated :: proc(t: ^testing.T) {
	testkit.begin(t)
	coverage := ext_coverage({0, 4, 0, 0, 1, 1, 0, 0, 1, 0, 2, 1, 0, 0})
	testing.expect_value(t, ext_covered(&coverage, 65538), 65538)
	testing.expect_value(t, ext_covered(&coverage, 2), nil)

	bytes := ext_bytes(0, 3, 1, 0, 1)
	for gid in 0 ..= 65536 {
		append_u24s(&bytes, gid)
	}
	coverage = ext_coverage(bytes[:])
	testing.expect_value(t, ext_covered(&coverage, 65536), 65536)
}

@(test)
port__ot__lookup__extended_tests__wide_classes_do_not_alias_narrow_classes :: proc(t: ^testing.T) {
	testkit.begin(t)
	class_def := ext_class_def({0, 3, 1, 0, 0, 0, 0, 2, 1, 0, 1, 0xFF, 0xFF, 0xFF})
	testing.expect_value(t, class_def_get(&class_def, 65536), 65537)
	testing.expect_value(t, class_def_get(&class_def, 65537), 0x00FF_FFFF)
	testing.expect_value(t, class_def_get(&class_def, 0), 0)

	class_def = ext_class_def({0, 4, 0, 0, 1, 1, 0, 0, 1, 0, 2, 0xFF, 0xFF})
	testing.expect_value(t, class_def_get(&class_def, 65538), 65535)
	testing.expect_value(t, class_def_get(&class_def, 2), 0)
}

@(test)
port__ot__lookup__extended_tests__wide_values_bypass_compact_mapping_caches :: proc(t: ^testing.T) {
	testkit.begin(t)
	WIDE :: u32(65537)
	MAX_VALUE := cache_max_value(Mapping_Cache)
	cache := cache_make(16, 8, 256, u16)
	coverage :: proc(_: font_types.Glyph_Id, index: Maybe(u32)) -> (u32, bool) {return index.?}
	index, ok := coverage_index_cached(7, &cache, coverage, Maybe(u32)(WIDE))
	testing.expect(t, ok && index == WIDE)
	testing.expect_value(t, ext_cached(&cache, 7), nil)
	_, ok = coverage_index_cached(7, &cache, coverage, Maybe(u32)(nil))
	testing.expect(t, !ok)
	testing.expect_value(t, ext_cached(&cache, 7), MAX_VALUE)

	// Glyph 7 in class 65537, then in class 1, and glyph 65543 in class 2.
	wide_class := ext_class_def({0, 3, 0, 0, 7, 0, 0, 1, 1, 0, 1})
	narrow_class := ext_class_def({0, 1, 0, 7, 0, 1, 0, 1})
	wide_glyph := ext_class_def({0, 3, 1, 0, 7, 0, 0, 1, 0, 0, 2})
	cache = cache_make(16, 8, 256, u16)
	testing.expect_value(t, glyph_class_cached(&wide_class, 7, &cache), WIDE)
	testing.expect_value(t, ext_cached(&cache, 7), nil)
	testing.expect_value(t, glyph_class_cached(&narrow_class, 7, &cache), 1)
	testing.expect_value(t, ext_cached(&cache, 7), 1)
	testing.expect_value(t, glyph_class_cached(&wide_glyph, 65543, &cache), 2)
	testing.expect_value(t, ext_cached(&cache, 7), 1)
}

@(test)
port__ot__lookup__extended_tests__digests_and_mark_bitmaps_cover_wide_glyphs :: proc(t: ^testing.T) {
	testkit.begin(t)
	for bytes in ([2][]u8{{0, 3, 0, 0, 2, 1, 0, 0, 1, 0, 2}, {0, 4, 0, 0, 1, 1, 0, 0, 1, 0, 2, 0, 0, 0}}) {
		table, read_err := read_fonts.font_read_read(read_fonts.Coverage_Table, read_fonts.Font_Data{bytes})
		testing.expect(t, read_err == nil)
		digest := set_digest_from_coverage(&table)
		budget := budget_for_table_bytes(len(bytes))
		coverage := coverage_make(table, nil)
		cached_digest, digest_err := coverage_digest(&coverage, &budget)
		testing.expect_value(t, digest_err, Exhausted.None)
		// `mark_set_make` keeps the bitmap that it makes of the coverage.
		set, set_err := mark_set_make(table, nil, &budget)
		testing.expect_value(t, set_err, Exhausted.None)
		page, is_page := set.bitmap.(Mark_Glyph_Set_Bitmap_Page)
		testing.expect(t, is_page && page.bias == 65536)
		it := read_fonts.coverage_table_iter(&table)
		for glyph in read_fonts.coverage_table_iter_next(&it) {
			testing.expect(t, set_digest_may_have(&digest, u32(glyph)))
			testing.expect(t, set_digest_may_have(&cached_digest, u32(glyph)))
			covers, known := mark_glyph_set_bitmap_covers(&set.bitmap, u32(glyph))
			testing.expect(t, known && covers)
		}
		for glyph in ([2]u32{0, 65539}) {
			covers, known := mark_glyph_set_bitmap_covers(&set.bitmap, glyph)
			testing.expect(t, known && !covers)
		}
	}
}

@(test)
port__ot__lookup__extended_tests__gdef_14_caches_resolved_wide_tables :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes := make([dynamic]u8, 65536, context.temp_allocator)
	copy(bytes[:], []u8{0, 1, 0, 4})
	put32(bytes[:], 18, 65536)
	append(&bytes, 0, 4, 0, 0, 1, 1, 0, 0, 1, 0, 2, 0, 3)
	mark_class_offset := len(bytes)
	put32(bytes[:], 30, mark_class_offset)
	append(&bytes, 0, 4, 0, 0, 1, 1, 0, 0, 1, 0, 2, 0, 7)
	mark_sets_offset := len(bytes)
	put32(bytes[:], 34, mark_sets_offset)
	append(&bytes, 0, 1, 0, 1, 0, 0, 0, 8)
	append(&bytes, 0, 4, 0, 0, 1, 1, 0, 0, 1, 0, 2, 0, 0, 0)
	gdef, err := read_fonts.font_read_read(read_fonts.Gdef, read_fonts.Font_Data{bytes[:]})
	testing.expect(t, err == nil)
	budget := budget_for_table_bytes(len(bytes))
	cache := cached_gdef_make(&gdef, &budget)
	defer cached_gdef_destroy(&cache)
	testing.expect_value(t, class_def_get(&cache.classes, 65538), 3)
	testing.expect_value(t, class_def_get(&cache.mark_classes, 65538), 7)
	if !testing.expect_value(t, len(cache.mark_sets), 1) {
		return
	}
	covers, known := mark_glyph_set_bitmap_covers(&cache.mark_sets[0].bitmap, 65538)
	testing.expect(t, known && covers)
	testing.expect(t, mark_set_covers(&cache.mark_sets[0], 65538))
}

@(test)
port__ot__lookup__extended_tests__truncated_wide_arrays_do_not_match :: proc(t: ^testing.T) {
	testkit.begin(t)
	for bytes in ([2][]u8{{0, 3, 0, 0, 1}, {0, 4, 0, 0, 1}}) {
		coverage := ext_coverage(bytes)
		testing.expect_value(t, ext_covered(&coverage, 0), nil)
	}
	for bytes in ([2][]u8{{0, 3, 1, 0, 0, 0, 0, 1}, {0, 4, 0, 0, 1}}) {
		class_def := ext_class_def(bytes)
		testing.expect_value(t, class_def_get(&class_def, 65536), 0)
	}
}

@(test)
port__ot__lookup__extended_tests__overflowing_original_coverage_indices_do_not_match :: proc(t: ^testing.T) {
	testkit.begin(t)
	coverage := ext_coverage({0, 2, 0, 1, 0, 0, 0, 2, 0xFF, 0xFF})
	testing.expect_value(t, ext_covered(&coverage, 0), 65535)
	testing.expect_value(t, ext_covered(&coverage, 2), nil)
}

@(test)
port__ot__lookup__extended_tests__single_subst3_wraps_signed_deltas_in_24_bits :: proc(t: ^testing.T) {
	testkit.begin(t)
	for row in ([4][3]int{{65535, 1, 65536}, {65536, -1, 65535}, {0x00FF_FFFF, 1, 0}, {0, -1, 0x00FF_FFFF}}) {
		glyph, delta, expected := row[0], row[1], row[2]
		subtable := ext_bytes(0, 3, 0, 0, 0, 9)
		append_u24s(&subtable, delta)
		append(&subtable, 0, 3, 0, 0, 1)
		append_u24s(&subtable, glyph)
		output := apply_subtable(t, 1, true, subtable[:], {u32(glyph)})
		defer buffer_destroy(&output)
		expect_glyph(t, &output, 0, u32(expected))
		testing.expect(t, ext_would_apply(t, 1, subtable[:], {u32(glyph)}, false))
	}
}

@(test)
port__ot__lookup__extended_tests__single_subst4_keeps_wide_coverage_indices_and_replacements :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		subtable := ext_bytes(0, 4, 0, 0, 0, 12, 0, 0, 1, 2, 0, 1)
		append(&subtable, 0, 3, 0, 0, 1, 1, 0, 0)
		output := apply_subtable(t, 1, true, subtable[:], {65536, 1})
		defer buffer_destroy(&output)
		expect_glyphs(t, &output, {131_073, 1})
	}

	// The selected replacement is at index 65536, not index zero.
	count := 65537
	subtable := ext_bytes(0, 4)
	append_u32s(&subtable, 9 + count * 3)
	append_u24s(&subtable, count)
	for replacement in 0 ..< count {
		append_u24s(&subtable, replacement + 1)
	}
	append(&subtable, 0, 4, 0, 0, 1, 1, 0, 0, 1, 0, 0, 1, 0, 0)
	output := apply_subtable(t, 1, true, subtable[:], {65536})
	defer buffer_destroy(&output)
	expect_glyph(t, &output, 0, 65537)
}

@(test)
port__ot__lookup__extended_tests__extension_lookup_applies_wide_single_substitution :: proc(t: ^testing.T) {
	testkit.begin(t)
	subtable := ext_bytes(0, 1, 0, 1, 0, 0, 0, 8)
	append(&subtable, 0, 3, 0, 0, 0, 9, 0, 0, 1)
	append(&subtable, 0, 3, 0, 0, 1, 1, 0, 0)
	output := apply_subtable(t, 7, true, subtable[:], {65536})
	defer buffer_destroy(&output)
	expect_glyph(t, &output, 0, 65537)
}

@(test)
port__ot__lookup__extended_tests__multiple_subst2_preserves_expansion_and_single_glyph_behavior :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	for replacements in ([3][]u32{{65537, 131_073}, {131_073}, {}}) {
		subtable := ext_bytes(0, 2, 0, 0, 0, 12, 0, 0, 1, 0, 0, 20)
		append(&subtable, 0, 3, 0, 0, 1, 1, 0, 0)
		append_u16s(&subtable, len(replacements))
		for glyph in replacements {
			append_u24s(&subtable, int(glyph))
		}
		output := apply_subtable(t, 2, true, subtable[:], {65536, 1})
		defer buffer_destroy(&output)
		expected := slice.clone_to_dynamic(replacements, context.temp_allocator)
		append(&expected, 1)
		expect_glyphs(t, &output, expected[:])
		infos := buffer_glyph_infos(&output)
		if len(replacements) > 1 {
			testing.expect(t, glyph_info_multiplied(&infos[0]))
			testing.expect(t, glyph_info_multiplied(&infos[1]))
			testing.expect_value(t, glyph_info_lig_comp(&infos[0]), 0)
			testing.expect_value(t, glyph_info_lig_comp(&infos[1]), 1)
		} else if len(replacements) == 1 {
			testing.expect(t, !glyph_info_multiplied(&infos[0]))
		}
	}
}

@(test)
port__ot__lookup__extended_tests__multiple_subst2_resolves_large_sequence_offsets :: proc(t: ^testing.T) {
	testkit.begin(t)
	subtable := ext_bytes(0, 2, 0, 0, 0, 12, 0, 0, 1, 1, 0, 0)
	append(&subtable, 0, 3, 0, 0, 1, 1, 0, 0)
	resize(&subtable, 65536)
	append(&subtable, 0, 1, 2, 0, 1)
	output := apply_subtable(t, 2, true, subtable[:], {65536})
	defer buffer_destroy(&output)
	expect_glyph(t, &output, 0, 131_073)
}

@(test)
port__ot__lookup__extended_tests__alternate_subst2_uses_feature_values_to_select_wide_glyphs :: proc(t: ^testing.T) {
	testkit.begin(t)
	subtable := []u8 {
		// Header and set offset.
		0,
		2,
		0,
		0,
		0,
		12,
		0,
		0,
		1,
		0,
		0,
		20,
		// Coverage.
		0,
		3,
		0,
		0,
		1,
		1,
		0,
		0,
		// Two alternates.
		0,
		2,
		1,
		0,
		1,
		2,
		0,
		1,
	}
	for row in ([4][2]u32{{0, 65536}, {1, 65537}, {2, 131_073}, {3, 65536}}) {
		value, expected := row[0], row[1]
		output := apply_subtable(t, 3, true, subtable, {65536}, proc(ctx: ^Apply_Context, mask: ^u32) {
				apply_context_set_lookup_mask(ctx, 3)
				buffer_glyph_infos(ctx.buffer)[0].mask = mask^
			}, &value)
		defer buffer_destroy(&output)
		expect_glyph(t, &output, 0, expected)
	}

	output := apply_subtable(t, 3, true, subtable, {65536}, proc(ctx: ^Apply_Context) {
		apply_context_set_lookup_mask(ctx, OT_MAP_MAX_VALUE)
		buffer_glyph_infos(ctx.buffer)[0].mask = OT_MAP_MAX_VALUE
		ctx.random = true
	})
	defer buffer_destroy(&output)
	// The initial random state yields 48271, so choose the second alternate.
	expect_glyph(t, &output, 0, 131_073)
}

@(test)
port__ot__lookup__extended_tests__alternate_subst2_resolves_large_set_offsets :: proc(t: ^testing.T) {
	testkit.begin(t)
	subtable := ext_bytes(0, 2, 0, 0, 0, 12, 0, 0, 1, 1, 0, 0)
	append(&subtable, 0, 3, 0, 0, 1, 1, 0, 0)
	resize(&subtable, 65536)
	append(&subtable, 0, 1, 2, 0, 1)
	output := apply_subtable(t, 3, true, subtable[:], {65536})
	defer buffer_destroy(&output)
	expect_glyph(t, &output, 0, 131_073)
}

@(test)
port__ot__lookup__extended_tests__reverse_chain_subst2_matches_wide_backtrack_and_lookahead :: proc(t: ^testing.T) {
	testkit.begin(t)
	subtable := []u8 {
		// Header and coverage offset.
		0,
		2,
		0,
		0,
		0,
		22,
		// Backtrack coverage.
		0,
		1,
		0,
		0,
		30,
		// Lookahead coverage.
		0,
		1,
		0,
		0,
		38,
		// One replacement.
		0,
		0,
		1,
		2,
		0,
		1,
		// Input glyph.
		0,
		3,
		0,
		0,
		1,
		1,
		0,
		0,
		// Backtrack glyph.
		0,
		3,
		0,
		0,
		1,
		1,
		0,
		1,
		// Lookahead glyph.
		0,
		3,
		0,
		0,
		1,
		1,
		0,
		2,
	}
	for row in ([3][2][3]u32{{{65537, 65536, 65538}, {65537, 131_073, 65538}}, {{1, 65536, 65538}, {1, 65536, 65538}}, {{65537, 65536, 1}, {65537, 65536, 1}}}) {
		glyphs, expected := row[0], row[1]
		output := apply_subtable(t, 8, true, subtable, glyphs[:])
		defer buffer_destroy(&output)
		expect_glyphs(t, &output, expected[:])
	}

	extension := ext_bytes(0, 1, 0, 8, 0, 0, 0, 8)
	append(&extension, ..subtable)
	output := apply_subtable(t, 7, true, extension[:], {65537, 65536, 65538})
	defer buffer_destroy(&output)
	expect_glyph(t, &output, 1, 131_073)
}

@(test)
port__ot__lookup__extended_tests__reverse_chain_subst2_applies_in_reverse_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	subtable := []u8 {
		// Header and coverage offset.
		0,
		2,
		0,
		0,
		0,
		19,
		// No backtrack glyphs.
		0,
		0,
		// Lookahead uses the same coverage.
		0,
		1,
		0,
		0,
		19,
		// One replacement.
		0,
		0,
		1,
		1,
		0,
		1,
		// Coverage.
		0,
		3,
		0,
		0,
		1,
		1,
		0,
		0,
	}
	output := apply_subtable(t, 8, true, subtable, {65536, 65536, 65536})
	defer buffer_destroy(&output)
	expect_glyphs(t, &output, {65536, 65537, 65536})
}

@(test)
port__ot__lookup__extended_tests__ligature_subst2_matches_wide_components_and_results :: proc(t: ^testing.T) {
	testkit.begin(t)
	subtable := []u8 {
		// Header and set offset.
		0,
		2,
		0,
		0,
		0,
		12,
		0,
		0,
		1,
		0,
		0,
		20,
		// Coverage.
		0,
		3,
		0,
		0,
		1,
		1,
		0,
		0,
		// Two ligature offsets.
		0,
		2,
		0,
		0,
		8,
		0,
		0,
		16,
		// First ligature.
		1,
		0,
		1,
		0,
		2,
		1,
		0,
		2,
		// Second ligature.
		2,
		0,
		1,
		0,
		2,
		1,
		0,
		3,
	}
	Case :: struct {
		input:    [2]u32,
		expected: []u32,
	}
	for case_ in ([3]Case{{{65536, 65538}, {65537}}, {{65536, 65539}, {131_073}}, {{65536, 65540}, {65536, 65540}}}) {
		input := case_.input
		output := apply_subtable(t, 4, true, subtable, input[:])
		defer buffer_destroy(&output)
		expect_glyphs(t, &output, case_.expected)
	}
	testing.expect(t, ext_would_apply(t, 4, subtable, {65536, 65539}, false))
	testing.expect(t, !ext_would_apply(t, 4, subtable, {65536, 3}, false))
}

@(test)
port__ot__lookup__extended_tests__ligature_subst2_resolves_large_ligature_offsets :: proc(t: ^testing.T) {
	testkit.begin(t)
	subtable := ext_bytes(0, 2, 0, 0, 0, 12, 0, 0, 1, 0, 0, 20)
	append(&subtable, 0, 3, 0, 0, 1, 1, 0, 0)
	append(&subtable, 0, 1, 1, 0, 0)
	resize(&subtable, 20 + 65536)
	append(&subtable, 2, 0, 1, 0, 2, 1, 0, 2)
	output := apply_subtable(t, 4, true, subtable[:], {65536, 65538})
	defer buffer_destroy(&output)
	expect_glyphs(t, &output, {131_073})
}

@(test)
port__ot__lookup__extended_tests__ligature_subst2_keeps_wide_set_counts_and_coverage_indices :: proc(t: ^testing.T) {
	testkit.begin(t)
	count := 65537
	coverage_offset := 9 + count * 3
	subtable := ext_bytes(0, 2)
	append_u32s(&subtable, coverage_offset)
	append_u24s(&subtable, count)
	resize(&subtable, coverage_offset - 3)
	append_u24s(&subtable, coverage_offset + 14)
	append(&subtable, 0, 4, 0, 0, 1, 1, 0, 0, 1, 0, 0, 1, 0, 0)
	append(&subtable, 0, 1, 0, 0, 5, 2, 0, 1, 0, 2, 1, 0, 2)
	output := apply_subtable(t, 4, true, subtable[:], {65536, 65538})
	defer buffer_destroy(&output)
	expect_glyphs(t, &output, {131_073})
}

@(test)
port__ot__lookup__extended_tests__single_pos3_applies_scaled_values_in_both_directions :: proc(t: ^testing.T) {
	testkit.begin(t)
	subtable := []u8 {
		// Header and value format.
		0,
		3,
		0,
		0,
		0,
		16,
		0,
		15,
		// Placement and advances.
		0,
		10,
		0xFF,
		0xEC,
		0,
		30,
		0xFF,
		0xD8,
		// Coverage.
		0,
		3,
		0,
		0,
		1,
		1,
		0,
		0,
	}
	Case :: struct {
		direction: Direction,
		expected:  [4]i32,
	}
	for case_ in ([2]Case{{.Left_To_Right, {20, -10, 60, 0}}, {.Top_To_Bottom, {20, -10, 0, 20}}}) {
		direction := case_.direction
		output := apply_subtable(t, 1, false, subtable, {65536, 1}, proc(ctx: ^Apply_Context, direction: ^Direction) {
				buffer_set_direction(ctx.buffer, direction^)
				ctx.scale = scale_make([2]i32{2000, 500}, 1000)
			}, &direction)
		defer buffer_destroy(&output)
		expect_position(t, &output, 0, case_.expected)
		expect_position(t, &output, 1, {})
	}
}

@(test)
port__ot__lookup__extended_tests__single_pos4_keeps_wide_record_counts_and_indices :: proc(t: ^testing.T) {
	testkit.begin(t)
	count := 65537
	subtable := ext_bytes(0, 4)
	append_u32s(&subtable, 11 + count * 2)
	append_u16s(&subtable, 4) // X advance.
	append_u24s(&subtable, count)
	resize(&subtable, 11 + (count - 1) * 2)
	append_u16s(&subtable, -10)
	append(&subtable, 0, 4, 0, 0, 1, 1, 0, 0, 1, 0, 0, 1, 0, 0)
	output := apply_subtable(t, 1, false, subtable[:], {65536})
	defer buffer_destroy(&output)
	expect_x_advance(t, &output, 0, -10)

	extension := ext_bytes(0, 1, 0, 1, 0, 0, 0, 8)
	append(&extension, ..subtable[:])
	extended := apply_subtable(t, 9, false, extension[:], {65536})
	defer buffer_destroy(&extended)
	expect_x_advance(t, &extended, 0, -10)
}

@(test)
port__ot__lookup__extended_tests__single_pos4_rejects_coverage_indices_outside_the_value_array :: proc(t: ^testing.T) {
	testkit.begin(t)
	subtable := []u8 {
		// Header and one value.
		0,
		4,
		0,
		0,
		0,
		13,
		0,
		4,
		0,
		0,
		1,
		0,
		20,
		// Index 1 is out of bounds.
		0,
		4,
		0,
		0,
		1,
		1,
		0,
		0,
		1,
		0,
		0,
		0,
		0,
		1,
	}
	output := apply_subtable(t, 1, false, subtable, {65536})
	defer buffer_destroy(&output)
	expect_x_advance(t, &output, 0, 0)
}

@(test)
port__ot__lookup__extended_tests__cursive_pos_formats_attach_glyphs_in_all_directions :: proc(t: ^testing.T) {
	testkit.begin(t)
	narrow := []u8 {
		// Header and two records.
		0,
		1,
		0,
		14,
		0,
		2,
		// First glyph's exit anchor.
		0,
		0,
		0,
		22,
		// Second glyph's entry anchor.
		0,
		28,
		0,
		0,
		// Coverage.
		0,
		1,
		0,
		2,
		0,
		1,
		0,
		2,
		// Exit anchor.
		0,
		1,
		0,
		100,
		0,
		50,
		// Entry anchor.
		0,
		1,
		0,
		20,
		0,
		10,
	}
	wide := []u8 {
		// Header and two records.
		0,
		2,
		0,
		0,
		0,
		21,
		0,
		0,
		2,
		// First glyph's exit anchor.
		0,
		0,
		0,
		0,
		0,
		32,
		// Second glyph's entry anchor.
		0,
		0,
		38,
		0,
		0,
		0,
		// Coverage.
		0,
		3,
		0,
		0,
		2,
		1,
		0,
		0,
		1,
		0,
		1,
		// Exit anchor.
		0,
		1,
		0,
		100,
		0,
		50,
		// Entry anchor.
		0,
		1,
		0,
		20,
		0,
		10,
	}
	Format :: struct {
		subtable: []u8,
		glyphs:   [2]u32,
	}
	Case :: struct {
		direction: Direction,
		expected:  [2][4]i32,
	}
	for format in ([2]Format{{narrow, {1, 2}}, {wide, {65536, 65537}}}) {
		glyphs := format.glyphs
		for case_ in ([4]Case{{.Left_To_Right, {{0, 0, 100, 0}, {-20, 40, -20, 0}}}, {.Right_To_Left, {{-100, 0, -100, 0}, {0, 40, 20, 0}}}, {.Top_To_Bottom, {{0, 0, 0, 50}, {80, -10, 0, -10}}}, {.Bottom_To_Top, {{0, -50, 0, -50}, {80, 0, 0, 10}}}}) {
			direction := case_.direction
			output := apply_subtable(
				t,
				3,
				false,
				format.subtable,
				glyphs[:],
				proc(ctx: ^Apply_Context, direction: ^Direction) {
					buffer_set_direction(ctx.buffer, direction^)
				},
				&direction,
			)
			defer buffer_destroy(&output)
			expect_position(t, &output, 0, case_.expected[0])
			expect_position(t, &output, 1, case_.expected[1])
			expect_attach_chain(t, &output, 1, -1)
			testing.expect_value(
				t,
				glyph_position_attach_type(&buffer_glyph_positions(&output)[1]),
				ATTACH_TYPE_CURSIVE,
			)
		}

		output := apply_subtable(t, 3, false, format.subtable, glyphs[:], proc(ctx: ^Apply_Context) {
			ctx.lookup_props |= u32(LOOKUP_FLAGS_RIGHT_TO_LEFT)
		})
		defer buffer_destroy(&output)
		expect_attach_chain(t, &output, 0, 1)
		testing.expect_value(t, buffer_glyph_positions(&output)[0].y_offset, -40)
	}
}

@(test)
port__ot__lookup__extended_tests__cursive_pos2_resolves_large_and_nullable_anchor_offsets :: proc(t: ^testing.T) {
	testkit.begin(t)
	subtable := ext_bytes(
	..[]u8 {
		// Header and two records.
		0,
		2,
		0,
		0,
		0,
		21,
		0,
		0,
		2,
		// First glyph's exit anchor at 65536.
		0,
		0,
		0,
		1,
		0,
		0,
		// Second glyph's entry anchor at 65542.
		1,
		0,
		6,
		0,
		0,
		0,
		// Coverage.
		0,
		3,
		0,
		0,
		2,
		1,
		0,
		0,
		1,
		0,
		1,
	},
	)
	resize(&subtable, 65536)
	append(&subtable, 0, 1, 0, 100, 0, 50, 0, 1, 0, 20, 0, 10)
	output := apply_subtable(t, 3, false, subtable[:], {65536, 65537})
	defer buffer_destroy(&output)
	expect_x_advance(t, &output, 0, 100)
	testing.expect_value(t, buffer_glyph_positions(&output)[1].y_offset, 40)

	slice.zero(subtable[15:18])
	unattached := apply_subtable(t, 3, false, subtable[:], {65536, 65537})
	defer buffer_destroy(&unattached)
	expect_x_advance(t, &unattached, 0, 0)
	expect_attach_chain(t, &unattached, 1, 0)
}

@(test)
port__ot__lookup__extended_tests__pair_class_indices_cannot_alias_another_matrix_row :: proc(t: ^testing.T) {
	testkit.begin(t)
	for class in ([2]int{2, 65536}) {
		subtable := ext_bytes(
		..[]u8 {
			// Header.
			0,
			2,
			0,
			24,
			0,
			4,
			0,
			0,
			0,
			32,
			0,
			43,
			0,
			2,
			0,
			2,
			// A nonzero value in the next row.
			0,
			0,
			0,
			0,
			0,
			100,
			0,
			0,
			// Coverage.
			0,
			3,
			0,
			0,
			1,
			1,
			0,
			0,
			// First class is zero.
			0,
			3,
			1,
			0,
			0,
			0,
			0,
			1,
			0,
			0,
			0,
			// Second class is outside the matrix.
			0,
			3,
			1,
			0,
			1,
			0,
			0,
			1,
		},
		)
		append_u24s(&subtable, class)
		output := apply_subtable(t, 2, false, subtable[:], {65536, 65537})
		defer buffer_destroy(&output)
		expect_x_advance(t, &output, 0, 0)
	}
}

class_pair_pos4 :: proc(large_offsets: bool) -> [dynamic]u8 {
	coverage_offset := 65536 if large_offsets else 38
	subtable := ext_bytes(0, 4)
	append_u32s(&subtable, coverage_offset)
	append(&subtable, 0, 4, 0, 2) // X advance and Y placement.
	append_u32s(&subtable, coverage_offset + 11)
	append_u32s(&subtable, coverage_offset + 25)
	append(&subtable, 0, 2, 0, 2) // Class counts remain 16-bit.
	append(&subtable, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 100, 0xFF, 0xEC)
	resize(&subtable, coverage_offset)
	append(&subtable, 0, 3, 0, 0, 2, 1, 0, 0, 1, 0, 1)
	append(&subtable, 0, 3, 1, 0, 0, 0, 0, 2, 0, 0, 1, 0, 0, 0)
	append(&subtable, 0, 3, 1, 0, 0, 0, 0, 2, 0, 0, 0, 0, 0, 1)
	return subtable
}

@(test)
port__ot__lookup__extended_tests__pair_pos4_applies_wide_class_pairs :: proc(t: ^testing.T) {
	testkit.begin(t)
	for large_offsets in ([2]bool{false, true}) {
		subtable := class_pair_pos4(large_offsets)
		output := apply_subtable(t, 2, false, subtable[:], {65536, 65537})
		defer buffer_destroy(&output)
		expect_x_advance(t, &output, 0, 100)
		testing.expect_value(t, buffer_glyph_positions(&output)[1].y_offset, -20)
	}
}

@(test)
port__ot__lookup__extended_tests__pair_pos4_does_not_truncate_wide_classes_to_matrix_indices :: proc(t: ^testing.T) {
	testkit.begin(t)
	subtable := class_pair_pos4(false)
	put24(subtable[:], 57, 65537)
	output := apply_subtable(t, 2, false, subtable[:], {65536, 65537})
	defer buffer_destroy(&output)
	expect_x_advance(t, &output, 0, 0)
	testing.expect_value(t, buffer_glyph_positions(&output)[1].y_offset, 0)
}

@(test)
port__ot__lookup__extended_tests__pair_pos3_matches_wide_second_glyphs_and_applies_both_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	subtable := []u8 {
		// Header.
		0,
		3,
		0,
		0,
		0,
		16,
		0,
		4,
		0,
		2,
		0,
		0,
		1,
		0,
		0,
		24,
		// Coverage.
		0,
		3,
		0,
		0,
		1,
		1,
		0,
		0,
		// Pair count.
		0,
		0,
		2,
		// First pair.
		1,
		0,
		1,
		0,
		10,
		0,
		20,
		// Second pair.
		1,
		0,
		2,
		0xFF,
		0xF6,
		0xFF,
		0xEC,
	}
	for row in ([3][3]i32{{65537, 10, 20}, {65538, -10, -20}, {1, 0, 0}}) {
		second, advance, placement := u32(row[0]), row[1], row[2]
		output := apply_subtable(t, 2, false, subtable, {65536, second})
		defer buffer_destroy(&output)
		expect_x_advance(t, &output, 0, advance)
		testing.expect_value(t, buffer_glyph_positions(&output)[1].y_offset, placement)
	}
}

@(test)
port__ot__lookup__extended_tests__pair_pos3_keeps_wide_pair_counts :: proc(t: ^testing.T) {
	testkit.begin(t)
	subtable := ext_bytes(0, 3, 0, 0, 0, 16, 0, 4, 0, 0, 0, 0, 1, 1, 0, 0)
	append(&subtable, 0, 3, 0, 0, 1, 1, 0, 0)
	resize(&subtable, 65536)
	append_u24s(&subtable, 65537)
	for glyph in 0 ..= 65536 {
		append_u24s(&subtable, glyph)
		append_u16s(&subtable, 100 if glyph == 65536 else 0)
	}
	output := apply_subtable(t, 2, false, subtable[:], {65536, 65536})
	defer buffer_destroy(&output)
	expect_x_advance(t, &output, 0, 100)
}

@(test)
port__ot__lookup__extended_tests__pair_pos3_keeps_wide_set_counts_and_coverage_indices :: proc(t: ^testing.T) {
	testkit.begin(t)
	count := 65537
	coverage_offset := 13 + count * 3
	subtable := ext_bytes(0, 3)
	append_u32s(&subtable, coverage_offset)
	append(&subtable, 0, 4, 0, 0)
	append_u24s(&subtable, count)
	resize(&subtable, coverage_offset - 3)
	append_u24s(&subtable, coverage_offset + 14)
	append(&subtable, 0, 4, 0, 0, 1, 1, 0, 0, 1, 0, 0, 1, 0, 0)
	append(&subtable, 0, 0, 1, 1, 0, 1, 0, 100)
	output := apply_subtable(t, 2, false, subtable[:], {65536, 65537})
	defer buffer_destroy(&output)
	expect_x_advance(t, &output, 0, 100)
}

mark_base_pos2 :: proc(large_offsets: bool) -> [dynamic]u8 {
	mark_anchor := 65536 if large_offsets else 8
	base_anchor := 65536 if large_offsets else 6
	base_array := 36 + mark_anchor + 6
	subtable := ext_bytes(0, 2, 0, 0, 0, 20, 0, 0, 0, 28, 0, 1, 0, 0, 0, 36)
	append_u32s(&subtable, base_array)
	append(&subtable, 0, 3, 0, 0, 1, 1, 0, 1)
	append(&subtable, 0, 3, 0, 0, 1, 1, 0, 0)
	append(&subtable, 0, 0, 1, 0, 0)
	append_u24s(&subtable, mark_anchor)
	resize(&subtable, 36 + mark_anchor)
	append(&subtable, 0, 1, 0, 20, 0, 10)
	append(&subtable, 0, 0, 1)
	append_u24s(&subtable, base_anchor)
	resize(&subtable, base_array + base_anchor)
	append(&subtable, 0, 1, 0, 100, 0, 50)
	return subtable
}

@(test)
port__ot__lookup__extended_tests__boxed_payload_is_charged_to_allocation_budget :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes := ext_lookup_bytes(4, mark_base_pos2(false)[:])
	storage, payload := CACHED_SUBTABLE_COST, MARK_POS1_COST
	for allowance in ([2]int{storage, storage + payload - 1}) {
		budget := budget_make(1 << 20, allowance)
		_, err := lookup_built(bytes[:], false, &budget)
		testing.expect_value(t, err, Build_Error.Exhausted)
	}
	budget := budget_make(1 << 20, storage + payload)
	lookup, err := lookup_built(bytes[:], false, &budget)
	defer cached_lookup_destroy(&lookup)
	testing.expect_value(t, err, Build_Error.None)
	testing.expect_value(t, len(lookup.subtables), 1)
	_, left := budget_remaining(&budget)
	testing.expect_value(t, left, 0)
}

@(test)
port__ot__lookup__extended_tests__mark_base_pos2_attaches_wide_glyphs_and_resolves_large_anchors :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	for large_offsets in ([2]bool{false, true}) {
		subtable := mark_base_pos2(large_offsets)
		output := apply_subtable(t, 4, false, subtable[:], {65536, 65537})
		defer buffer_destroy(&output)
		expect_offsets(t, &output, 1, {80, 40})
		expect_attach_chain(t, &output, 1, -1)
		testing.expect_value(t, glyph_position_attach_type(&buffer_glyph_positions(&output)[1]), ATTACH_TYPE_MARK)

		base_array := read32(subtable[:], 16)
		slice.zero(subtable[base_array + 3:base_array + 6])
		unattached := apply_subtable(t, 4, false, subtable[:], {65536, 65537})
		defer buffer_destroy(&unattached)
		expect_attach_chain(t, &unattached, 1, 0)
	}
}

@(test)
port__ot__lookup__extended_tests__mark_base_pos2_keeps_wide_mark_and_base_counts :: proc(t: ^testing.T) {
	testkit.begin(t)
	count := 65537
	mark_array := 48
	mark_anchor := 3 + count * 5
	base_array := mark_array + mark_anchor + 6
	base_anchor := 3 + count * 3
	subtable := ext_bytes(0, 2, 0, 0, 0, 20, 0, 0, 0, 34, 0, 1)
	append_u32s(&subtable, mark_array, base_array)
	append(&subtable, 0, 4, 0, 0, 1, 1, 0, 1, 1, 0, 1, 1, 0, 0)
	append(&subtable, 0, 4, 0, 0, 1, 1, 0, 0, 1, 0, 0, 1, 0, 0)
	append_u24s(&subtable, count)
	resize(&subtable, mark_array + mark_anchor - 5)
	append(&subtable, 0, 0)
	append_u24s(&subtable, mark_anchor)
	append(&subtable, 0, 1, 0, 20, 0, 10)
	append_u24s(&subtable, count)
	resize(&subtable, base_array + base_anchor - 3)
	append_u24s(&subtable, base_anchor)
	append(&subtable, 0, 1, 0, 100, 0, 50)
	output := apply_subtable(t, 4, false, subtable[:], {65536, 65537})
	defer buffer_destroy(&output)
	expect_offsets(t, &output, 1, {80, 40})
	expect_attach_chain(t, &output, 1, -1)
}

ext_set_props :: proc(info: ^Glyph_Info, props: Glyph_Props_Flags) {
	glyph_info_set_glyph_props(info, transmute(u16)props)
}

@(test)
port__ot__lookup__extended_tests__mark_base_pos2_skips_marks_and_preserves_scaled_cross_offsets :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	subtable := mark_base_pos2(false)
	output := apply_subtable(t, 4, false, subtable[:], {65536, 65538, 65537}, proc(ctx: ^Apply_Context) {
		for &info in buffer_glyph_infos(ctx.buffer)[1:] {
			ext_set_props(&info, {.Mark})
		}
		ctx.scale = scale_make([2]i32{2000, 500}, 1000)
		buffer_glyph_positions(ctx.buffer)[0].y_offset = 30
	})
	defer buffer_destroy(&output)
	expect_offsets(t, &output, 2, {160, 50})
	expect_attach_chain(t, &output, 2, -2)
}

mark_mark_pos2 :: proc(large_offsets: bool) -> [dynamic]u8 {
	subtable := mark_base_pos2(large_offsets)
	array := read32(subtable[:], 16)
	anchor := int(be_uint(subtable[array + 3:array + 6]))
	// Unlike BaseArray2, Mark2Array2 retains a 16-bit count.
	put16(subtable[:], array, 1)
	put24(subtable[:], array + 2, anchor)
	return subtable
}

@(test)
port__ot__lookup__extended_tests__mark_mark_pos2_preserves_ligature_component_matching :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		components: [2][2]u8, // Ligature ID and component of each mark.
		matches:    bool,
	}
	for large_offsets in ([2]bool{false, true}) {
		subtable := mark_mark_pos2(large_offsets)
		for case_ in ([5]Case{{{{0, 0}, {0, 0}}, true}, {{{1, 2}, {1, 2}}, true}, {{{1, 1}, {1, 2}}, false}, {{{1, 1}, {2, 1}}, false}, {{{1, 0}, {2, 1}}, true}}) {
			components := case_.components
			output := apply_subtable(
				t,
				6,
				false,
				subtable[:],
				{65536, 65537},
				proc(ctx: ^Apply_Context, components: ^[2][2]u8) {
					for component, i in components {
						info := &buffer_glyph_infos(ctx.buffer)[i]
						ext_set_props(info, {.Mark})
						glyph_info_set_lig_props_for_mark(info, component[0], component[1])
					}
				},
				&components,
			)
			defer buffer_destroy(&output)
			expect_offsets(t, &output, 1, {80, 40} if case_.matches else {0, 0})
			expect_attach_chain(t, &output, 1, -1 if case_.matches else 0)
		}
	}
}

@(test)
port__ot__lookup__extended_tests__mark_mark_pos2_does_not_truncate_wide_mark2_indices :: proc(t: ^testing.T) {
	testkit.begin(t)
	original := mark_mark_pos2(false)
	subtable := ext_bytes(..original[:28])
	append(&subtable, 0, 4, 0, 0, 1, 1, 0, 0, 1, 0, 0, 1, 0, 0)
	append(&subtable, ..original[36:])
	put32(subtable[:], 12, 42)
	put32(subtable[:], 16, 56)
	output := apply_subtable(t, 6, false, subtable[:], {65536, 65537}, proc(ctx: ^Apply_Context) {
		for &info in buffer_glyph_infos(ctx.buffer) {
			ext_set_props(&info, {.Mark})
		}
	})
	defer buffer_destroy(&output)
	expect_attach_chain(t, &output, 1, 0)
}

mark_lig_pos2 :: proc(large_offsets: bool) -> [dynamic]u8 {
	subtable := mark_base_pos2(large_offsets)
	array := read32(subtable[:], 16)
	attach_offset := 65536 if large_offsets else 6
	anchor_offset := 65536 if large_offsets else 8
	resize(&subtable, array)
	append(&subtable, 0, 0, 1)
	append_u24s(&subtable, attach_offset)
	attach := array + attach_offset
	resize(&subtable, attach)
	append_u16s(&subtable, 2) // Component count stays 16-bit.
	append_u24s(&subtable, anchor_offset, anchor_offset + 6)
	resize(&subtable, attach + anchor_offset)
	append(&subtable, 0, 1, 0, 100, 0, 50, 0, 1, 0, 200, 0, 100)
	return subtable
}

@(test)
port__ot__lookup__extended_tests__mark_lig_pos2_selects_the_component_and_resolves_large_offsets :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	Case :: struct {
		mark_id, component: u8,
		expected:           [2]i32,
	}
	for large_offsets in ([2]bool{false, true}) {
		subtable := mark_lig_pos2(large_offsets)
		for case_ in ([5]Case{{1, 1, {80, 40}}, {1, 2, {180, 90}}, {1, 15, {180, 90}}, {1, 0, {180, 90}}, {2, 1, {180, 90}}}) {
			case_ := case_
			output := apply_subtable(
				t,
				5,
				false,
				subtable[:],
				{65536, 65537},
				proc(ctx: ^Apply_Context, case_: ^Case) {
					infos := buffer_glyph_infos(ctx.buffer)
					ext_set_props(&infos[0], {.Ligature})
					glyph_info_set_lig_props_for_ligature(&infos[0], 1, 2)
					ext_set_props(&infos[1], {.Mark})
					glyph_info_set_lig_props_for_mark(&infos[1], case_.mark_id, case_.component)
				},
				&case_,
			)
			defer buffer_destroy(&output)
			expect_offsets(t, &output, 1, case_.expected)
			expect_attach_chain(t, &output, 1, -1)
		}
	}
}

@(test)
port__ot__lookup__extended_tests__mark_lig_pos2_keeps_wide_ligature_counts_and_coverage_indices :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	count := 65537
	subtable := ext_bytes(0, 2, 0, 0, 0, 20, 0, 0, 0, 28, 0, 1, 0, 0, 0, 42, 0, 0, 0, 56)
	append(&subtable, 0, 3, 0, 0, 1, 1, 0, 1)
	append(&subtable, 0, 4, 0, 0, 1, 1, 0, 0, 1, 0, 0, 1, 0, 0)
	append(&subtable, 0, 0, 1, 0, 0, 0, 0, 8, 0, 1, 0, 20, 0, 10)
	append_u24s(&subtable, count)
	attach_offset := 3 + count * 3
	resize(&subtable, 56 + attach_offset - 3)
	append_u24s(&subtable, attach_offset)
	append(&subtable, 0, 1, 0, 0, 5, 0, 1, 0, 200, 0, 100)
	output := apply_subtable(t, 5, false, subtable[:], {65536, 65537})
	defer buffer_destroy(&output)
	expect_offsets(t, &output, 1, {180, 90})
	expect_attach_chain(t, &output, 1, -1)
}

@(test)
port__ot__lookup__extended_tests__mark_lig_pos2_rejects_empty_component_arrays :: proc(t: ^testing.T) {
	testkit.begin(t)
	subtable := mark_lig_pos2(false)
	slice.zero(subtable[56:58])
	output := apply_subtable(t, 5, false, subtable[:], {65536, 65537})
	defer buffer_destroy(&output)
	expect_attach_chain(t, &output, 1, 0)
}

// Applies the context as a GSUB lookup of type 5 and a GPOS one of type 7 (or
// 6 and 8 if `chained`), whose nested lookup changes the glyph at `index` if
// `matches`.
expect_nested :: proc(
	t: ^testing.T,
	chained: bool,
	subtable: []u8,
	input: []u32,
	index: int,
	matches: bool,
	use_hot_cache := false,
	loc := #caller_location,
) {
	{
		output := apply_nested_context(t, 6 if chained else 5, true, subtable, input, use_hot_cache, loc)
		defer buffer_destroy(&output)
		expect_glyph(t, &output, index, 65538 if matches else input[index], loc)
	}
	output := apply_nested_context(t, 8 if chained else 7, false, subtable, input, use_hot_cache, loc)
	defer buffer_destroy(&output)
	expect_x_advance(t, &output, index, 10 if matches else 0, loc)
}

@(test)
port__ot__lookup__extended_tests__context6_applies_nested_substitution_and_positioning :: proc(t: ^testing.T) {
	testkit.begin(t)
	for large_offsets in ([2]bool{false, true}) {
		coverage_offset := 65536 if large_offsets else 16
		subtable := ext_bytes(0, 6, 0, 2, 0, 1)
		append_u24s(&subtable, coverage_offset, coverage_offset + 8)
		append(&subtable, 0, 1, 0, 1) // Apply lookup 1 at the second glyph.
		resize(&subtable, coverage_offset)
		append(&subtable, 0, 3, 0, 0, 1, 1, 0, 0)
		append(&subtable, 0, 3, 0, 0, 1, 1, 0, 1)
		expect_nested(t, false, subtable[:], {65536, 65537}, 1, true)
		expect_nested(t, false, subtable[:], {65536, 1}, 1, false)
		expect_nested(t, false, subtable[:], {1, 65537}, 1, false)
	}
}

context4 :: proc(rule_set_offset: int, coverage_index: int) -> [dynamic]u8 {
	set_count := coverage_index + 1
	coverage_offset := 9 + set_count * 3
	subtable := ext_bytes(0, 4)
	append_u32s(&subtable, coverage_offset)
	append_u24s(&subtable, set_count)
	resize(&subtable, coverage_offset)
	put24(subtable[:], 9 + coverage_index * 3, rule_set_offset)
	// Coverage 4 allows a high coverage index without a long glyph array.
	append(&subtable, 0, 4, 0, 0, 1, 1, 0, 0, 1, 0, 0)
	append_u24s(&subtable, coverage_index)
	resize(&subtable, rule_set_offset)
	// Three rules: two fail on their first input glyph, the last succeeds.
	// Rule offsets remain 16-bit in SequenceRuleSet2.
	append(&subtable, 0, 3, 0, 8, 0, 22, 0, 36)
	for second in ([3]int{65538, 65538, 65537}) {
		append(&subtable, 0, 3, 0, 1)
		append_u24s(&subtable, second, 65539)
		append(&subtable, 0, 1, 0, 1)
	}
	return subtable
}

Ext_Match :: struct {
	input:   [3]u32,
	matches: bool,
}

@(test)
port__ot__lookup__extended_tests__context4_applies_full_width_glyph_rules :: proc(t: ^testing.T) {
	testkit.begin(t)
	for offsets in ([3][2]int{{26, 0}, {65536, 0}, {200_000, 65536}}) {
		subtable := context4(offsets[0], offsets[1])
		for case_ in ([4]Ext_Match{{{65536, 65537, 65539}, true}, {{65536, 1, 65539}, false}, {{65536, 65537, 3}, false}, {{0, 65537, 65539}, false}}) {
			input := case_.input
			testing.expect_value(t, ext_would_apply(t, 5, subtable[:], input[:], true), case_.matches)
			expect_nested(t, false, subtable[:], input[:], 1, case_.matches)
		}
	}
}

@(test)
port__ot__lookup__extended_tests__context4_rejects_null_rule_sets_and_truncated_rules :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		subtable := context4(26, 0)
		slice.zero(subtable[9:12])
		output := apply_nested_context(t, 5, true, subtable[:], {65536, 65537, 65539})
		defer buffer_destroy(&output)
		expect_glyph(t, &output, 1, 65537)
	}

	subtable := context4(26, 0)
	resize(&subtable, len(subtable) - 6)
	output := apply_nested_context(t, 5, true, subtable[:], {65536, 65537, 65539})
	defer buffer_destroy(&output)
	expect_glyph(t, &output, 1, 65537)
}

context5 :: proc(first_class: int, second_class: int, large_offsets: bool) -> [dynamic]u8 {
	set_count := first_class + 1
	header_end := 13 + set_count * 3
	coverage_offset := max(header_end, 65536) if large_offsets else header_end
	class_def_offset := coverage_offset + 8
	rule_set_offset := class_def_offset + 17
	rule_offset := 65536 if large_offsets else 11
	subtable := ext_bytes(0, 5)
	append_u32s(&subtable, coverage_offset, class_def_offset)
	append_u24s(&subtable, set_count)
	resize(&subtable, coverage_offset)
	put24(subtable[:], 13 + first_class * 3, rule_set_offset)
	append(&subtable, 0, 3, 0, 0, 1, 1, 0, 0)
	append(&subtable, 0, 3, 1, 0, 0, 0, 0, 3) // ClassDef3: three glyphs.
	append_u24s(&subtable, first_class, second_class, 301)
	append(&subtable, 0, 3)
	append_u24s(&subtable, rule_offset, rule_offset + 12, rule_offset + 24)
	resize(&subtable, rule_set_offset + rule_offset)
	// Classes within ClassSequenceRule remain 16-bit.
	for second in ([3]int{302, 302, 300}) {
		append(&subtable, 0, 3, 0, 1)
		append_u16s(&subtable, second, 301)
		append(&subtable, 0, 1, 0, 1)
	}
	return subtable
}

@(test)
port__ot__lookup__extended_tests__context5_applies_class_rules_with_wide_offsets_and_set_counts :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	for first_class in ([3]int{1, 300, 65536}) {
		for large_offsets in ([2]bool{false, true}) {
			subtable := context5(first_class, 300, large_offsets)
			for case_ in ([3]Ext_Match{{{65536, 65537, 65538}, true}, {{65536, 1, 65538}, false}, {{65536, 65537, 2}, false}}) {
				input := case_.input
				testing.expect_value(t, ext_would_apply(t, 5, subtable[:], input[:], true), case_.matches)
				for use_hot_cache in ([2]bool{false, true}) {
					expect_nested(t, false, subtable[:], input[:], 1, case_.matches, use_hot_cache)
				}
			}
		}
	}
}

@(test)
port__ot__lookup__extended_tests__context5_does_not_truncate_wide_classes_to_match_rule_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	subtable := context5(1, 65536 + 300, false)
	for use_hot_cache in ([2]bool{false, true}) {
		output := apply_nested_context(t, 5, true, subtable[:], {65536, 65537, 65538}, use_hot_cache)
		defer buffer_destroy(&output)
		expect_glyph(t, &output, 1, 65537)
	}
}

chain_context4 :: proc(coverage_index: int, large_offsets: bool, input_count: int) -> [dynamic]u8 {
	set_count := coverage_index + 1
	coverage_offset := 9 + set_count * 3
	rule_set_offset := max(coverage_offset + 14, 65536) if large_offsets else coverage_offset + 14
	rule_offset := 65536 if large_offsets else 11
	rule_len := 24 + (input_count - 1) * 3
	subtable := ext_bytes(0, 4)
	append_u32s(&subtable, coverage_offset)
	append_u24s(&subtable, set_count)
	resize(&subtable, coverage_offset)
	put24(subtable[:], 9 + coverage_index * 3, rule_set_offset)
	append(&subtable, 0, 4, 0, 0, 1, 1, 0, 1, 1, 0, 1)
	append_u24s(&subtable, coverage_index)
	resize(&subtable, rule_set_offset)
	append(&subtable, 0, 3)
	append_u24s(&subtable, rule_offset, rule_offset + rule_len, rule_offset + 2 * rule_len)
	resize(&subtable, rule_set_offset + rule_offset)
	for matches in ([3]bool{false, false, true}) {
		append(&subtable, 0, 2)
		append_u24s(&subtable, 65540, 65541)
		append_u16s(&subtable, input_count)
		for index in 1 ..< input_count {
			append_u24s(&subtable, 65539 if !matches && index == 1 else 65537 + index)
		}
		append(&subtable, 0, 2)
		append_u24s(&subtable, 65543 if !matches && input_count == 1 else 65542, 65543)
		append(&subtable, 0, 1, 0, 0, 0, 1)
	}
	return subtable
}

// Two backtrack glyphs, `input_count` input glyphs and two lookahead ones.
chain_input :: proc(input_count: int) -> [dynamic]u32 {
	input := make([dynamic]u32, context.temp_allocator)
	append(&input, 65541, 65540)
	for index in 0 ..< input_count {
		append(&input, 65537 + u32(index))
	}
	append(&input, 65542, 65543)
	return input
}

@(test)
port__ot__lookup__extended_tests__chain_context4_matches_wide_backtrack_input_and_lookahead :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		coverage_index: int,
		large_offsets:  bool,
	}
	for input_count in 1 ..= 3 {
		for case_ in ([3]Case{{0, false}, {0, true}, {65536, true}}) {
			subtable := chain_context4(case_.coverage_index, case_.large_offsets, input_count)
			input := chain_input(input_count)
			glyphs := input[2:2 + input_count]
			testing.expect(t, ext_would_apply(t, 6, subtable[:], glyphs, false))
			testing.expect(t, !ext_would_apply(t, 6, subtable[:], glyphs, true))
			expect_nested(t, true, subtable[:], input[:], 2, true)
			for mismatch in 0 ..< len(input) {
				if mismatch == 2 {
					continue
				}
				unmatched := slice.clone(input[:], context.temp_allocator)
				unmatched[mismatch] &= 0xFFFF
				expect_nested(t, true, subtable[:], unmatched, 2, false)
			}
		}
	}
}

chain_context5 :: proc(first_class: int, large_offsets: bool, input_count: int) -> [dynamic]u8 {
	set_count := first_class + 1
	header_end := 20 + set_count * 3
	coverage_offset := max(header_end, 65536) if large_offsets else header_end
	backtrack_class_offset := coverage_offset + 8
	input_class_offset := backtrack_class_offset + 32
	lookahead_class_offset := input_class_offset + 32
	rule_set_offset := lookahead_class_offset + 32
	rule_offset := 65536 if large_offsets else 11
	rule_len := 20 + (input_count - 1) * 2
	subtable := ext_bytes(0, 5)
	append_u32s(&subtable, coverage_offset, backtrack_class_offset, input_class_offset, lookahead_class_offset)
	// Unlike SequenceContext5, this rule-set count is still 16-bit.
	append_u16s(&subtable, set_count)
	resize(&subtable, coverage_offset)
	put24(subtable[:], 20 + first_class * 3, rule_set_offset)
	append(&subtable, 0, 3, 0, 0, 1, 1, 0, 1)
	for classes in ([3][8]int{{0, 0, 0, 0, 401, 402, 0, 0}, {0, first_class, 201, 202, 0, 0, 0, 0}, {0, 0, 0, 0, 0, 0, 501, 502}}) {
		classes := classes
		append(&subtable, 0, 3, 1, 0, 0, 0, 0, 8)
		append_u24s(&subtable, ..classes[:])
	}
	append(&subtable, 0, 3)
	append_u24s(&subtable, rule_offset, rule_offset + rule_len, rule_offset + 2 * rule_len)
	resize(&subtable, rule_set_offset + rule_offset)
	for matches in ([3]bool{false, false, true}) {
		append(&subtable, 0, 2, 1, 145, 1, 146) // Backtrack classes 401/402.
		append_u16s(&subtable, input_count)
		for index in 1 ..< input_count {
			append_u16s(&subtable, 202 if !matches && index == 1 else 200 + index)
		}
		append(&subtable, 0, 2)
		append_u16s(&subtable, 502 if !matches && input_count == 1 else 501, 502)
		append(&subtable, 0, 1, 0, 0, 0, 1)
	}
	return subtable
}

@(test)
port__ot__lookup__extended_tests__chain_context5_matches_class_rules_with_wide_offsets :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		first_class:   int,
		large_offsets: bool,
	}
	for case_ in ([3]Case{{1, false}, {300, true}, {65534, true}}) {
		for input_count in 1 ..= 3 {
			subtable := chain_context5(case_.first_class, case_.large_offsets, input_count)
			input := chain_input(input_count)
			glyphs := input[2:2 + input_count]
			testing.expect(t, ext_would_apply(t, 6, subtable[:], glyphs, false))
			testing.expect(t, !ext_would_apply(t, 6, subtable[:], glyphs, true))
			for use_hot_cache in ([2]bool{false, true}) {
				expect_nested(t, true, subtable[:], input[:], 2, true, use_hot_cache)
				for mismatch in 0 ..< len(input) {
					if mismatch == 2 {
						continue
					}
					unmatched := slice.clone(input[:], context.temp_allocator)
					unmatched[mismatch] &= 0xFFFF
					output := apply_nested_context(t, 6, true, subtable[:], unmatched, use_hot_cache)
					defer buffer_destroy(&output)
					expect_glyph(t, &output, 2, 65537)
				}
			}
		}
	}
}

@(test)
port__ot__lookup__extended_tests__chain_context5_does_not_truncate_wide_classes :: proc(t: ^testing.T) {
	testkit.begin(t)
	for case_ in ([4][3]int{{10, 1, 1}, {10, 2, 201}, {6, 4, 401}, {14, 6, 501}}) {
		offset_pos, class_index, class := case_[0], case_[1], case_[2]
		subtable := chain_context5(1, false, 2)
		class_offset := read32(subtable[:], offset_pos)
		put24(subtable[:], class_offset + 8 + class_index * 3, 65536 + class)
		for use_hot_cache in ([2]bool{false, true}) {
			output := apply_nested_context(
				t,
				6,
				true,
				subtable[:],
				{65541, 65540, 65537, 65538, 65542, 65543},
				use_hot_cache,
			)
			defer buffer_destroy(&output)
			expect_glyph(t, &output, 2, 65537)
		}
	}
}

// Lookups and coverages, golden (testdata/ot-lookup-01/README.md)

cache_masks_text :: proc(digest: ^Set_Digest) -> string {
	return fmt.tprintf("%x,%x,%x", digest.masks[0], digest.masks[1], digest.masks[2])
}

// Glyph ids around the coverages' own and around the limits of 16 and 24 bits.
cache_probes :: proc() -> []u32 {
	glyphs := make([dynamic]u32, context.temp_allocator)
	for glyph in u32(0) ..= 40 {
		append(&glyphs, glyph)
	}
	for glyph in u32(65520) ..= 65580 {
		append(&glyphs, glyph)
	}
	append(&glyphs, 0x00FF_FFFE, 0x00FF_FFFF, 0x0100_0000, 0x0100_0001, max(u32))
	return glyphs[:]
}

// `!` if the budget ran out, the digest, and the work left.
cache_digest_text :: proc(err: Exhausted, digest: ^Set_Digest, budget: ^Budget) -> string {
	left, _ := budget_remaining(budget)
	return fmt.tprintf("%s%s:%d", "" if err == .None else "!", cache_masks_text(digest), left)
}

cache_join :: proc(items: []string) -> string {
	return strings.join(items, " ", context.temp_allocator)
}

@(test)
port__ot__lookup__coverage__golden_coverages :: proc(t: ^testing.T) {
	testkit.begin(t)
	rows := 0
	for row in golden_table(t, "ot-lookup-01/coverage.tsv", 5) {
		if row[0] != "coverage" {
			continue
		}
		rows += 1
		coverage := ext_coverage(nil if row[1] == "-" else lookup_bytes(t, row[1]))
		facts := fmt.tprintf("%r %d", bit(coverage_is_none(&coverage)), coverage_cost(&coverage))
		testing.expectf(t, facts == row[2], "%s: %s, want %s", row[1], facts, row[2])
		covered := make([dynamic]string, context.temp_allocator)
		for glyph in cache_probes() {
			index, ok := coverage_get(&coverage, font_types.Glyph_Id(glyph))
			testing.expect_value(t, coverage_covers(&coverage, font_types.Glyph_Id(glyph)), ok)
			if ok {
				append(&covered, fmt.tprintf("%x:%d", glyph, index))
			}
		}
		got := cache_join(covered[:])
		testing.expectf(t, got == row[3], "%s: %s, want %s", row[1], got, row[3])
		digests: [2]string
		for work, i in ([2]int{LOOKUP_LARGE_BUDGET, 3}) {
			budget := budget_make(work, 0)
			digest, err := coverage_digest(&coverage, &budget)
			digests[i] = cache_digest_text(err, &digest, &budget)
		}
		got = cache_join(digests[:])
		testing.expectf(t, got == row[4], "%s: digests %s, want %s", row[1], got, row[4])
	}
	testing.expect_value(t, rows, 160)
}

@(test)
port__ot__lookup__coverage__golden_class_definitions :: proc(t: ^testing.T) {
	testkit.begin(t)
	rows := 0
	for row in golden_table(t, "ot-lookup-01/coverage.tsv", 5) {
		if row[0] != "class" {
			continue
		}
		rows += 1
		class_def := ext_class_def(nil if row[1] == "-" else lookup_bytes(t, row[1]))
		facts := fmt.tprintf("%r %d", bit(class_def_is_none(&class_def)), class_def_cost(&class_def))
		testing.expectf(t, facts == row[2], "%s: %s, want %s", row[1], facts, row[2])
		classes := make([dynamic]string, context.temp_allocator)
		for glyph in cache_probes() {
			if class := class_def_get(&class_def, font_types.Glyph_Id(glyph)); class != 0 {
				append(&classes, fmt.tprintf("%x:%d", glyph, class))
			}
		}
		got := cache_join(classes[:])
		testing.expectf(t, got == row[3], "%s: %s, want %s", row[1], got, row[3])
		added := make([dynamic]string, context.temp_allocator)
		for work in ([2]int{LOOKUP_LARGE_BUDGET, 60}) {
			for class in ([5]u32{0, 1, 2, 65535, 65537}) {
				budget := budget_make(work, 0)
				digest := Set_Digest{}
				err := class_def_add_class_to(&class_def, &digest, class, &budget)
				append(&added, cache_digest_text(err, &digest, &budget))
			}
		}
		got = cache_join(added[:])
		testing.expectf(t, got == row[4], "%s: adds %s, want %s", row[1], got, row[4])
	}
	testing.expect_value(t, rows, 160)
}

// The index of a subtable's kind in the golden files.
cache_kind_index :: proc(kind: ^Cached_Subtable_Kind) -> (index: int) {
	switch _ in kind {
	case Single_Subst1:
		index = 0
	case Single_Subst2:
		index = 1
	case Multiple_Subst1:
		index = 2
	case Alternate_Subst1:
		index = 3
	case Ligature_Subst1:
		index = 4
	case Reverse_Chain_Subst1:
		index = 5
	case Single_Pos1:
		index = 6
	case Single_Pos2:
		index = 7
	case Pair_Pos1:
		index = 8
	case ^Pair_Pos2:
		index = 9
	case Pair_Kern1:
		index = 10
	case ^Pair_Kern2:
		index = 11
	case Cursive_Pos1:
		index = 12
	case ^Mark_Base_Pos1:
		index = 13
	case ^Mark_Lig_Pos1:
		index = 14
	case ^Mark_Mark_Pos1:
		index = 15
	case Chain_Context1:
		index = 16
	case ^Chain_Context2:
		index = 17
	case Chain_Context3:
		index = 18
	}
	return index
}

// What a lookup holds, then its subtables, as the golden files have them.
cache_lookup_text :: proc(lookup: ^Cached_Lookup) -> (text: string, subtables: string) {
	walk := '?'
	switch lookup.walk {
	case walk_single:
		walk = 's'
	case walk_sharing_second_glyph:
		walk = 'p'
	case walk_each:
		walk = 'e'
	}
	hot, has_hot := lookup.hot_subtable.?
	text = fmt.tprintf(
		"%x %r %r %s %s %s %r %r %d",
		lookup.props,
		bit(lookup.is_subst),
		bit(lookup.is_reversed),
		cache_masks_text(&lookup.digest),
		cache_masks_text(&lookup.digest_second),
		fmt.tprintf("%d", hot) if has_hot else "-",
		bit(lookup.uses_class_cache),
		walk,
		len(lookup.subtables),
	)
	items := make([dynamic]string, context.temp_allocator)
	for &subtable in lookup.subtables {
		kind, length: int
		switch coverage in subtable.coverage {
		case []font_types.Big_Endian(font_types.Glyph_Id16):
			kind, length = 1, len(coverage)
		case []read_fonts.Range_Record:
			kind, length = 2, len(coverage)
		case []font_types.Big_Endian(font_types.Glyph_Id24):
			kind, length = 3, len(coverage)
		case []read_fonts.Range_Record2:
			kind, length = 4, len(coverage)
		}
		append(
			&items,
			fmt.tprintf(
				"%d %s %d/%d %r%r",
				cache_kind_index(&subtable.kind),
				cache_masks_text(&subtable.digest),
				kind,
				length,
				bit(subtable.coverage_cache != nil),
				bit(subtable.fns.shares_second_glyph),
			),
		)
	}
	return text, strings.join(items[:], "|", context.temp_allocator) if len(items) > 0 else "-"
}

// The subtables that lookups.tsv names, by the names it gives them. In the
// temp allocator.
cache_subtable_pool :: proc(t: ^testing.T) -> map[string][]u8 {
	pool := make(map[string][]u8, context.temp_allocator)
	for table in lookup_table_rows(t) {
		pool[fmt.tprintf("s:%s", table.name)] = table.bytes
	}
	data: []u8
	rows, _ := golden_rows(t, "ot-lookup-03/synthetic.tsv", &data)
	defer delete(data)
	for row in rows {
		if row[0] == "table" {
			pool[fmt.tprintf("p:%s", row[1])] = lookup_bytes(t, row[3])
		}
	}
	return pool
}

// A synthetic lookup of lookups.tsv.
Cache_Lookup_Row :: struct {
	name:     string, // The row's number.
	is_subst: bool,
	bytes:    []u8,
	row:      []string,
}

// The rows, each with its lookup table put together from the parts that it
// names. In the temp allocator.
cache_lookup_rows :: proc(t: ^testing.T) -> []Cache_Lookup_Row {
	pool := cache_subtable_pool(t)
	lookups := make([dynamic]Cache_Lookup_Row, context.temp_allocator)
	for row in golden_table(t, "ot-lookup-01/lookups.tsv", 8) {
		header := strings.fields(row[1], context.temp_allocator)
		flag := int(parse_hex(t, header[2]))
		names := strings.fields(row[2], context.temp_allocator)
		bytes := u16s(golden_int(t, header[1]), flag, len(names))
		resize(&bytes, 6 + len(names) * 2)
		if flag & 0x10 != 0 {
			append_u16s(&bytes, golden_int(t, header[3]))
		}
		Link :: struct {
			position: int,
			part:     []u8,
		}
		links := make([dynamic]Link, context.temp_allocator)
		for name, i in names {
			if name == "!" {
				put16(bytes[:], 6 + i * 2, 0xFFFF)
				continue
			}
			put16(bytes[:], 6 + i * 2, len(bytes))
			slash := strings.index_byte(name, '/')
			part, found := pool[name[slash + 1:]]
			testing.expectf(t, found, "row %s: no subtable %s", row[0], name)
			if slash < 0 {
				append(&bytes, ..part)
				continue
			}
			append_u16s(&bytes, 1, golden_int(t, name[:slash]))
			append(&links, Link{len(bytes), part})
			append_u32s(&bytes, 0)
		}
		for link in links {
			put32(bytes[:], link.position, len(bytes) - link.position + 4)
			append(&bytes, ..link.part)
		}
		append(&lookups, Cache_Lookup_Row{row[0], header[0] == "gsub", bytes[:], row})
	}
	testing.expect_value(t, len(lookups), 210)
	return lookups[:]
}

@(test)
port__ot__lookup__golden_lookups :: proc(t: ^testing.T) {
	testkit.begin(t)
	for &item in cache_lookup_rows(t) {
		budget := budget_make(LOOKUP_LARGE_BUDGET, LOOKUP_LARGE_BUDGET)
		lookup, err := lookup_built(item.bytes, item.is_subst, &budget)
		defer cached_lookup_destroy(&lookup)
		if !testing.expectf(t, err == .None, "row %s: %v", item.name, err) {
			continue
		}
		text, subtables := cache_lookup_text(&lookup)
		testing.expectf(t, text == item.row[3], "row %s: %s, want %s", item.name, text, item.row[3])
		testing.expectf(t, subtables == item.row[4], "row %s: %s, want %s", item.name, subtables, item.row[4])
	}
}

// A build that runs out of its budget frees what it had built.
@(test)
port__ot__lookup__golden_lookup_budgets :: proc(t: ^testing.T) {
	testkit.begin(t)
	for &item in cache_lookup_rows(t) {
		for want in strings.fields(item.row[5], context.temp_allocator) {
			allowance := strings.split(want[:strings.index_byte(want, '=')], ":", context.temp_allocator)
			budget := budget_make(golden_int(t, allowance[0]), golden_int(t, allowance[1]))
			lookup, err := lookup_built(item.bytes, item.is_subst, &budget)
			defer cached_lookup_destroy(&lookup)
			result: string
			switch err {
			case .None:
				result = fmt.tprintf("%d", len(lookup.subtables))
			case .Exhausted:
				result = "!"
			case .Invalid:
				result = "x"
			}
			work, memory := budget_remaining(&budget)
			got := fmt.tprintf("%s:%s=%s:%d:%d", allowance[0], allowance[1], result, work, memory)
			testing.expectf(t, got == want, "row %s: %s, want %s", item.name, got, want)
		}
	}
}

@(test)
port__ot__lookup__golden_lookups_would_apply :: proc(t: ^testing.T) {
	testkit.begin(t)
	for &item in cache_lookup_rows(t) {
		budget := budget_make(LOOKUP_LARGE_BUDGET, LOOKUP_LARGE_BUDGET)
		lookup, _ := lookup_built(item.bytes, item.is_subst, &budget)
		defer cached_lookup_destroy(&lookup)
		for want in strings.fields(item.row[6], context.temp_allocator) {
			equals := strings.index_byte(want, '=')
			glyphs := make([dynamic]font_types.Glyph_Id, context.temp_allocator)
			for glyph in strings.split(want[2:equals], ",", context.temp_allocator) {
				append(&glyphs, font_types.Glyph_Id(parse_hex(t, glyph)))
			}
			max_ops := max(i32)
			ctx := Would_Apply_Context {
				glyphs       = glyphs[:],
				zero_context = want[0] == '1',
				max_ops      = &max_ops,
			}
			applies, ok := cached_lookup_would_apply(&lookup, &ctx)
			got := bit(applies) if ok else '-'
			testing.expectf(t, got == rune(want[equals + 1]), "row %s: %s: got %r", item.name, want, got)
		}
	}
}

// Applies the lookup to a buffer of `glyphs` (`glyph.props`, in hex) and gives
// how often it applied and a hash of the buffer after.
cache_apply_text :: proc(t: ^testing.T, lookup: ^Cached_Lookup, glyphs: string, use_hot_cache, rtl: bool) -> string {
	buffer := buffer_make()
	defer buffer_destroy(&buffer)
	for item, i in strings.split(glyphs, ",", context.temp_allocator) {
		dot := strings.index_byte(item, '.')
		info := Glyph_Info {
			glyph_id = parse_hex(t, item[:dot]),
			mask     = 1,
			cluster  = u32(i),
		}
		glyph_info_set_glyph_props(&info, u16(parse_hex(t, item[dot + 1:])))
		append(&buffer.info, info)
	}
	buffer.len = len(buffer.info)
	resize(&buffer.pos, buffer.len)
	buffer_set_direction(&buffer, .Right_To_Left if rtl else .Left_To_Right)
	buffer.flags = {.Produce_Unsafe_To_Concat}
	buffer_allocate_gsubgpos_vars(&buffer)
	reverse := lookup.is_reversed
	if !lookup.is_subst {
		buffer_clear_positions(&buffer)
	} else if !reverse {
		buffer_clear_output(&buffer)
	}
	ctx := apply_context_make(.Gsub if lookup.is_subst else .Gpos, golden_layout(), SCALE_DEFAULT, &buffer)
	ctx.lookup_props = lookup.props
	apply_context_update_matchers(&ctx)
	hot := use_hot_cache && cached_lookup_cache_enter(lookup, &ctx)
	applied := 0
	if reverse {
		for index := buffer.len - 1; index >= 0; index -= 1 {
			buffer.idx = index
			applied += int(lookup.walk(lookup, &ctx, hot))
		}
	} else {
		for buffer.idx < buffer.len && applied < 1000 {
			if lookup.walk(lookup, &ctx, hot) {
				applied += 1
			} else {
				buffer_next_glyph(&buffer)
			}
		}
	}
	if hot {
		cached_lookup_cache_leave(lookup, &ctx)
	}
	if lookup.is_subst && !reverse {
		testing.expect(t, buffer_sync(&buffer))
	}
	hash := FNV_OFFSET
	for info in buffer.info[:buffer.len] {
		for value in ([5]u32{info.glyph_id, info.mask, info.cluster, info.vars[0], info.vars[1]}) {
			fnv1a_u32(&hash, value)
		}
	}
	if !lookup.is_subst {
		for &pos in buffer.pos[:buffer.len] {
			for value in ([4]i32{pos.x_advance, pos.y_advance, pos.x_offset, pos.y_offset}) {
				fnv1a_u32(&hash, u32(value))
			}
			fnv1a_u32(&hash, u32(u16(glyph_position_attach_chain(&pos))))
			fnv1a_u32(&hash, u32(glyph_position_attach_type(&pos)))
		}
	}
	return fmt.tprintf("%d:%016x", applied, hash)
}

@(test)
port__ot__lookup__golden_lookup_runs :: proc(t: ^testing.T) {
	testkit.begin(t)
	for &item in cache_lookup_rows(t) {
		budget := budget_make(LOOKUP_LARGE_BUDGET, LOOKUP_LARGE_BUDGET)
		lookup, _ := lookup_built(item.bytes, item.is_subst, &budget)
		defer cached_lookup_destroy(&lookup)
		// The runs share the lookup, and so its caches.
		for want in strings.fields(item.row[7], context.temp_allocator) {
			equals := strings.index_byte(want, '=')
			got := cache_apply_text(t, &lookup, want[3:equals], want[0] == '1', want[1] == '1')
			testing.expectf(t, got == want[equals + 1:], "row %s: %s: got %s", item.name, want, got)
		}
	}
}

// Every lookup of the fonts, built on first use under one budget as
// `ot_cache_make` shares it.
@(test)
port__ot__lookup__golden_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	data: []u8
	defer delete(data)
	entries, _ := golden_fonts(t, &data)
	for row in golden_table(t, "font-01/fonts.tsv", 6) {
		entries[row[0]] = Golden_Font {
			name   = row[0],
			source = row[1],
			dir    = row[2],
			path   = row[3],
			index  = u32(golden_int(t, row[4])),
			sha256 = row[5],
		}
	}
	rows := golden_table(t, "ot-lookup-01/fonts.tsv", 5)
	for i := 0; i + 1 < len(rows); i += 2 {
		name := rows[i][0]
		testing.expect(t, rows[i + 1][0] == name && rows[i][1] == "gsub" && rows[i + 1][1] == "gpos")
		bytes_: []u8
		index: u32
		owned := false
		switch name {
		case "pt-sans":
			bytes_ = #load("testdata/ot-lookup-01/fonts/PT_Sans-Caption-Web-Regular.ttf")
		case "overlapping-pair-sets":
			bytes_ = #load("testdata/ot-lookup-01/fonts/clusterfuzz-5665051575648256-overlapping-pair-sets.otf")
		case:
			entry, found := entries[name]
			if !testing.expectf(t, found, "fonts.tsv has no %s", name) {
				continue
			}
			bytes_, owned = golden_read_font(t, entry)
			index = entry.index
			if !owned {
				continue
			}
		}
		defer if owned {
			delete(bytes_)
		}
		made, ok := read_fonts.tables_make(read_fonts.source_from_blob(read_fonts.Blob(bytes_)), index)
		if !testing.expectf(t, ok, "%s: not a font", name) {
			continue
		}
		tables := support.arc_create(made, read_fonts.tables_destroy)
		defer support.arc_release(tables)
		length := 0
		for tag in ([3]font_types.Tag{{'G', 'S', 'U', 'B'}, {'G', 'P', 'O', 'S'}, {'G', 'D', 'E', 'F'}}) {
			ref, _ := read_fonts.font_ref_from_index(bytes_, index)
			if table, has := read_fonts.font_ref_table_data(&ref, tag); has {
				length += len(table.bytes)
			}
		}
		budget := support.arc_create(Shared_Budget{budget = budget_for_table_bytes(length)})
		defer support.arc_release(budget)
		for row in rows[i:i + 2] {
			cache := lookup_cache_make(support.arc_clone(tables), row[1] == "gsub", support.arc_clone(budget))
			defer lookup_cache_destroy(&cache)
			count := len(cache.lookups)
			testing.expect(t, lookup_cache_get(&cache, u16(count)) == nil)
			hashes := strings.builder_make(context.temp_allocator)
			if count == 0 {
				strings.write_string(&hashes, "none")
			}
			for lookup_index in 0 ..< count {
				write_space(&hashes, lookup_index)
				lookup := lookup_cache_get(&cache, u16(lookup_index))
				if lookup == nil {
					strings.write_byte(&hashes, '-')
					continue
				}
				facts, subtables := cache_lookup_text(lookup)
				hash := fnv1a_text(fmt.tprintf("%s\t%s", facts, subtables))
				fmt.sbprintf(&hashes, "%08x", u32(hash & 0xFFFF_FFFF) ~ u32(hash >> 32))
				if name != "overlapping-pair-sets" {
					testing.expect(t, lookup_cache_get(&cache, u16(lookup_index)) == lookup)
				}
			}
			work, memory := budget_remaining(&budget.budget)
			got := fmt.tprintf("%d\t%d %d\t%s", count, work, memory, strings.to_string(hashes))
			golden_expect_rest(t, "ot-lookup-01/fonts.tsv", row, 2, got)
		}
	}
}

Concurrent_Lookups :: struct {
	cache: ^Lookup_Cache,
	found: [dynamic]^Cached_Lookup,
}

// Threads that ask for a lookup at once share the one that is built.
@(test)
port__ot__lookup__concurrent_threads_share_each_lookup :: proc(t: ^testing.T) {
	testkit.begin(t)
	tables := lookup_tables(t, #load("testdata/ot-lookup-01/fonts/PT_Sans-Caption-Web-Regular.ttf"))
	budget := support.arc_create(Shared_Budget{budget = budget_make(1 << 24, 1 << 24)})
	defer support.arc_release(budget)
	cache := lookup_cache_make(tables, true, support.arc_clone(budget))
	defer lookup_cache_destroy(&cache)
	// The threads find this one built, and race for the others.
	testing.expect(t, lookup_cache_get(&cache, 0) != nil)
	users: [4]Concurrent_Lookups
	threads: [4]^thread.Thread
	for &user, i in users {
		user = Concurrent_Lookups{&cache, make([dynamic]^Cached_Lookup, len(cache.lookups))}
		threads[i] = thread.create_and_start_with_data(&user, proc(data: rawptr) {
			user := (^Concurrent_Lookups)(data)
			for &found, index in user.found {
				found = lookup_cache_get(user.cache, u16(index))
			}
		})
	}
	for th in threads {
		thread.join(th)
		thread.destroy(th)
	}
	defer for user in users {
		delete(user.found)
	}
	for found, index in users[0].found {
		testing.expect(t, found != nil && found == &cache.lookups[index].value.lookup)
		for user in users[1:] {
			testing.expect(t, user.found[index] == found)
		}
	}
}

// Substitutions

seconds_of :: proc(t: ^testing.T, data: []u8, budget: ^Budget) -> (seconds: Set_Digest, err: Exhausted) {
	table, read_err := read_fonts.font_read_read(read_fonts.Ligature_Subst_Format1, read_fonts.Font_Data{data})
	testing.expect(t, read_err == nil)
	subst := ligature_subst1_make(&table, budget) or_return
	return subst.seconds, .None
}

@(test)
port__ot__lookup__gsub__tests__collect_seconds_bails_on_too_many_ligature_sets :: proc(t: ^testing.T) {
	testkit.begin(t)
	LIGATURE_SET_COUNT :: 17
	data: [6 + LIGATURE_SET_COUNT * 2]u8
	data[1] = 1
	data[5] = LIGATURE_SET_COUNT
	budget := budget_make(16, 0)
	_, err := seconds_of(t, data[:], &budget)
	testing.expect_value(t, err, Exhausted.Exhausted)
}

@(test)
port__ot__lookup__gsub__tests__collect_seconds_bails_on_too_many_ligatures :: proc(t: ^testing.T) {
	testkit.begin(t)
	LIGATURE_COUNT :: 16
	data: [10 + LIGATURE_COUNT * 2]u8
	data[1] = 1
	data[5] = 1
	data[7] = 8
	data[9] = LIGATURE_COUNT
	budget := budget_make(16, 0)
	_, err := seconds_of(t, data[:], &budget)
	testing.expect_value(t, err, Exhausted.Exhausted)
}

// Substitutions and contexts, golden (testdata/ot-lookup-02/README.md)

// The budget of a table's first build.
LOOKUP_LARGE_BUDGET :: 1 << 30

// A glyph a golden subtable's coverage holds, and its coverage index.
Lookup_Covered :: struct {
	glyph: u32,
	index: u32,
}

// A row of tables.tsv. In the temp allocator.
Lookup_Table_Row :: struct {
	name:     string,
	kind:     int, // The GSUB lookup type.
	caches:   bool,
	bytes:    []u8,
	covered:  []Lookup_Covered,
	coverage: Coverage,
	facts:    string,
	budgets:  string,
}

// Reads hex bytes; a part `z<n>`, between dots, is `n` zeros.
lookup_bytes :: proc(t: ^testing.T, field: string) -> []u8 {
	bytes := make([dynamic]u8, context.temp_allocator)
	for part in strings.split(field, ".", context.temp_allocator) {
		if strings.has_prefix(part, "z") {
			resize(&bytes, len(bytes) + golden_int(t, part[1:]))
			continue
		}
		testing.expectf(t, len(part) % 2 == 0, "hex bytes %q", part)
		for i := 0; i + 1 < len(part); i += 2 {
			append(&bytes, u8(parse_hex(t, part[i:i + 2])))
		}
	}
	return bytes[:]
}

lookup_table_row :: proc(t: ^testing.T, row: []string) -> (table: Lookup_Table_Row) {
	covered := make([dynamic]Lookup_Covered, context.temp_allocator)
	ranges := make([dynamic]u8, context.temp_allocator)
	for item in strings.fields(row[4], context.temp_allocator) {
		parts := strings.split(item, ":", context.temp_allocator)
		entry := Lookup_Covered{parse_hex(t, parts[0]), u32(golden_int(t, parts[1]))}
		append(&covered, entry)
		// A `RangeRecord2` of the one glyph.
		for value in ([3]u32{entry.glyph, entry.glyph, entry.index}) {
			append(&ranges, u8(value >> 16), u8(value >> 8 & 0xff), u8(value & 0xff))
		}
	}
	table = Lookup_Table_Row {
		name    = row[0],
		kind    = golden_int(t, row[1]),
		caches  = row[2] == "1",
		bytes   = lookup_bytes(t, row[3]),
		covered = covered[:],
		facts   = row[5],
		budgets = row[6],
	}
	if len(ranges) > 0 {
		table.coverage = slice.reinterpret([]read_fonts.Range_Record2, ranges[:])
	}
	return table
}

lookup_table_rows :: proc(t: ^testing.T) -> []Lookup_Table_Row {
	rows := golden_table(t, "ot-lookup-02/tables.tsv", 7)
	testing.expect_value(t, len(rows), 214)
	tables := make([dynamic]Lookup_Table_Row, context.temp_allocator)
	for row in rows {
		append(&tables, lookup_table_row(t, row))
	}
	return tables[:]
}

// The rows of applications.tsv that start with `kind`, in the temp allocator.
lookup_application_rows :: proc(t: ^testing.T, kind: string, count: int) -> [][]string {
	rows := make([dynamic][]string, context.temp_allocator)
	for row in golden_table(t, "ot-lookup-02/applications.tsv", 6) {
		if row[0] == kind {
			append(&rows, row)
		}
	}
	testing.expectf(t, len(rows) == count, "%d %s rows, want %d", len(rows), kind, count)
	return rows[:]
}

// Builds a golden subtable. `ok` is false when it can't be made of its
// table. Destroy the result with `cached_subtable_kind_destroy`.
lookup_subtable_build :: proc(
	t: ^testing.T,
	table: ^Lookup_Table_Row,
	budget: ^Budget,
) -> (
	subtable: Cached_Subtable_Kind,
	ok: bool,
	err: Exhausted,
) {
	read :: proc(t: ^testing.T, table: ^Lookup_Table_Row, $T: typeid) -> T {
		value, err := read_fonts.font_read_read(T, read_fonts.Font_Data{table.bytes})
		testing.expectf(t, err == nil, "%s: read error %v", table.name, err)
		return value
	}
	// The variant is a pointer, so the value is put on the heap.
	boxed :: proc(value: Chain_Context2, err: Exhausted) -> (Cached_Subtable_Kind, bool, Exhausted) {
		if err != .None {
			return Cached_Subtable_Kind{}, false, err
		}
		return new_clone(value), true, .None
	}

	switch table.kind {
	case 1:
		subst := read(t, table, read_fonts.Single_Subst)
		switch &format in subst {
		case read_fonts.Single_Subst_Format1:
			subtable, ok = single_subst1_make(&format)
		case read_fonts.Single_Subst_Format2:
			subtable, ok = single_subst2_make(&format)
		case read_fonts.Single_Subst_Format3:
			subtable, ok = single_subst1_make_wide(&format)
		case read_fonts.Single_Subst_Format4:
			subtable, ok = single_subst2_make_wide(&format)
		}
	case 2:
		subst := read(t, table, read_fonts.Multiple_Subst)
		switch &format in subst {
		case read_fonts.Multiple_Subst_Format1:
			subtable, ok = multiple_subst1_make(&format)
		case read_fonts.Multiple_Subst_Format2:
			subtable, ok = multiple_subst1_make_wide(&format)
		}
	case 3:
		subst := read(t, table, read_fonts.Alternate_Subst)
		switch &format in subst {
		case read_fonts.Alternate_Subst_Format1:
			subtable, ok = alternate_subst1_make(&format)
		case read_fonts.Alternate_Subst_Format2:
			subtable, ok = alternate_subst1_make_wide(&format)
		}
	case 4:
		subst := read(t, table, read_fonts.Ligature_Subst)
		switch &format in subst {
		case read_fonts.Ligature_Subst_Format1:
			subtable, err = ligature_subst1_make(&format, budget)
		case read_fonts.Ligature_Subst_Format2:
			subtable, err = ligature_subst1_make_wide(&format, budget)
		}
		ok = err == .None
	case 8:
		subst := read(t, table, read_fonts.Reverse_Chain_Single_Subst)
		switch &format in subst {
		case read_fonts.Reverse_Chain_Single_Subst_Format1:
			subtable, ok, err = reverse_chain_subst1_make(&format, budget)
		case read_fonts.Reverse_Chain_Single_Subst_Format2:
			subtable, ok, err = reverse_chain_subst1_make_wide(&format, budget)
		}
	case 5:
		sequence := read(t, table, read_fonts.Sequence_Context)
		switch &format in sequence {
		case read_fonts.Sequence_Context_Format1:
			subtable, ok = chain_context1_from_plain(&format)
		case read_fonts.Sequence_Context_Format2:
			subtable, ok, err = boxed(chain_context2_from_plain(&format, table.caches, budget))
		case read_fonts.Sequence_Context_Format3:
			subtable, err = chain_context3_from_plain(&format, budget)
			ok = err == .None
		case read_fonts.Sequence_Context_Format4:
			subtable, ok = chain_context1_from_plain_wide(&format)
		case read_fonts.Sequence_Context_Format5:
			subtable, ok, err = boxed(chain_context2_from_plain_wide(&format, table.caches, budget))
		case read_fonts.Sequence_Context_Format6:
			subtable, err = chain_context3_from_plain_wide(&format, budget)
			ok = err == .None
		}
	case 6:
		sequence := read(t, table, read_fonts.Chained_Sequence_Context)
		switch &format in sequence {
		case read_fonts.Chained_Sequence_Context_Format1:
			subtable, ok = chain_context1_make(&format)
		case read_fonts.Chained_Sequence_Context_Format2:
			subtable, ok, err = boxed(chain_context2_make(&format, table.caches, budget))
		case read_fonts.Chained_Sequence_Context_Format3:
			subtable, err = chain_context3_make(&format, budget)
			ok = err == .None
		case read_fonts.Chained_Sequence_Context_Format4:
			subtable, ok = chain_context1_make_wide(&format)
		case read_fonts.Chained_Sequence_Context_Format5:
			subtable, ok, err = boxed(chain_context2_make_wide(&format, table.caches, budget))
		}
	case:
		testing.expectf(t, false, "%s: lookup type %d", table.name, table.kind)
	}
	return subtable, ok, err
}

lookup_subtable_digest_second :: proc(
	subtable: ^Cached_Subtable_Kind,
	budget: ^Budget,
) -> (
	digest: Set_Digest,
	err: Exhausted,
) {
	#partial switch &data in subtable {
	case Single_Subst1:
		return subtable_digests_digest_second(&data, budget)
	case Single_Subst2:
		return subtable_digests_digest_second(&data, budget)
	case Multiple_Subst1:
		return subtable_digests_digest_second(&data, budget)
	case Alternate_Subst1:
		return subtable_digests_digest_second(&data, budget)
	case Ligature_Subst1:
		return subtable_digests_digest_second(&data, budget)
	case Reverse_Chain_Subst1:
		return subtable_digests_digest_second(&data, budget)
	case Chain_Context1:
		return subtable_digests_digest_second(&data, budget)
	case ^Chain_Context2:
		return subtable_digests_digest_second(data, budget)
	case Chain_Context3:
		return subtable_digests_digest_second(&data, budget)
	case:
		return {}, .None
	}
}

lookup_subtable_cache_facts :: proc(subtable: ^Cached_Subtable_Kind) -> (cost: u32, caches_coverage: bool) {
	#partial switch &data in subtable {
	case Single_Subst1:
		return subtable_digests_cache_cost(&data), subtable_digests_caches_coverage(Single_Subst1)
	case Single_Subst2:
		return subtable_digests_cache_cost(&data), subtable_digests_caches_coverage(Single_Subst2)
	case Multiple_Subst1:
		return subtable_digests_cache_cost(&data), subtable_digests_caches_coverage(Multiple_Subst1)
	case Alternate_Subst1:
		return subtable_digests_cache_cost(&data), subtable_digests_caches_coverage(Alternate_Subst1)
	case Ligature_Subst1:
		return subtable_digests_cache_cost(&data), subtable_digests_caches_coverage(Ligature_Subst1)
	case Reverse_Chain_Subst1:
		return subtable_digests_cache_cost(&data), subtable_digests_caches_coverage(Reverse_Chain_Subst1)
	case Chain_Context1:
		return subtable_digests_cache_cost(&data), subtable_digests_caches_coverage(Chain_Context1)
	case ^Chain_Context2:
		return subtable_digests_cache_cost(data), subtable_digests_caches_coverage(Chain_Context2)
	case Chain_Context3:
		return subtable_digests_cache_cost(&data), subtable_digests_caches_coverage(Chain_Context3)
	case:
		return 0, false
	}
}

lookup_subtable_apply :: proc(
	subtable: ^Cached_Subtable_Kind,
	ctx: ^Apply_Context,
	index: u32,
	class_cache: bool,
) -> bool {
	#partial switch &data in subtable {
	case Single_Subst1:
		return single_subst1_apply(&data, ctx, index)
	case Single_Subst2:
		return single_subst2_apply(&data, ctx, index)
	case Multiple_Subst1:
		return multiple_subst1_apply(&data, ctx, index)
	case Alternate_Subst1:
		return alternate_subst1_apply(&data, ctx, index)
	case Ligature_Subst1:
		return ligature_subst1_apply(&data, ctx, index)
	case Reverse_Chain_Subst1:
		return reverse_chain_subst1_apply(&data, ctx, index)
	case Chain_Context1:
		return chain_context1_apply(&data, ctx, index)
	case ^Chain_Context2:
		return chain_context2_apply(data, ctx, index, class_cache)
	case Chain_Context3:
		return chain_context3_apply(&data, ctx, index)
	case:
		return false
	}
}

@(test)
port__ot__lookup__golden_subtables :: proc(t: ^testing.T) {
	testkit.begin(t)
	tables := lookup_table_rows(t)
	for &table in tables {
		budget := budget_make(LOOKUP_LARGE_BUDGET, LOOKUP_LARGE_BUDGET)
		subtable, some, err := lookup_subtable_build(t, &table, &budget)
		defer cached_subtable_kind_destroy(&subtable)
		testing.expectf(t, err == .None, "%s: exhausted", table.name)
		if table.facts == "none" || !some {
			testing.expectf(t, !some && table.facts == "none", "%s: made %v, want %s", table.name, some, table.facts)
			continue
		}
		digest, digest_err := lookup_subtable_digest_second(&subtable, &budget)
		testing.expectf(t, digest_err == .None, "%s: digest exhausted", table.name)
		work, memory := budget_remaining(&budget)
		cost, caches_coverage := lookup_subtable_cache_facts(&subtable)
		facts := fmt.tprintf(
			"%x %x %x %d %r %d %d",
			digest.masks[0],
			digest.masks[1],
			digest.masks[2],
			cost,
			bit(caches_coverage),
			LOOKUP_LARGE_BUDGET - work,
			LOOKUP_LARGE_BUDGET - memory,
		)
		testing.expectf(t, facts == table.facts, "%s: %s, want %s", table.name, facts, table.facts)
	}
}

@(test)
port__ot__lookup__golden_budgets :: proc(t: ^testing.T) {
	testkit.begin(t)
	for &table in lookup_table_rows(t) {
		for item in strings.fields(table.budgets, context.temp_allocator) {
			parts := strings.split(item, ":", context.temp_allocator)
			budget := budget_make(golden_int(t, parts[0]), golden_int(t, parts[1]))
			subtable, some, err := lookup_subtable_build(t, &table, &budget)
			defer cached_subtable_kind_destroy(&subtable)
			result := "ok"
			if err != .None {
				result = "new"
			} else if testing.expectf(t, some, "%s: not made", table.name) {
				if _, digest_err := lookup_subtable_digest_second(&subtable, &budget); digest_err != .None {
					result = "digest"
				}
			}
			work, memory := budget_remaining(&budget)
			text := fmt.tprintf("%s:%s:%s:%d:%d", parts[0], parts[1], result, work, memory)
			testing.expectf(t, text == item, "%s: %s, want %s", table.name, text, item)
		}
	}
}

@(test)
port__ot__lookup__golden_would_apply :: proc(t: ^testing.T) {
	testkit.begin(t)
	tables := lookup_table_rows(t)
	for row in lookup_application_rows(t, "would", 596) {
		table := lookup_table_named(t, tables, row[1])
		if table == nil {
			continue
		}
		budget := budget_make(LOOKUP_LARGE_BUDGET, LOOKUP_LARGE_BUDGET)
		subtable, some, _ := lookup_subtable_build(t, table, &budget)
		defer cached_subtable_kind_destroy(&subtable)
		if !testing.expectf(t, some, "%s: not made", table.name) {
			continue
		}
		glyphs := make([dynamic]font_types.Glyph_Id, context.temp_allocator)
		for field in strings.fields(row[3], context.temp_allocator) {
			append(&glyphs, font_types.Glyph_Id(parse_hex(t, field)))
		}
		max_ops := max(i32)
		ctx := Would_Apply_Context {
			glyphs       = glyphs[:],
			zero_context = row[2] == "1",
			max_ops      = &max_ops,
		}
		would := false
		#partial switch &data in subtable {
		case Ligature_Subst1:
			would = ligature_subst1_would_apply(&data, &ctx, &table.coverage)
		case Chain_Context1:
			would = chain_context1_would_apply(&data, &ctx, &table.coverage)
		case ^Chain_Context2:
			would = chain_context2_would_apply(data, &ctx, &table.coverage)
		case Chain_Context3:
			would = chain_context3_would_apply(&data, &ctx, &table.coverage)
		case:
			testing.expectf(t, false, "%s: no would_apply", table.name)
		}
		testing.expectf(t, would == (row[4] == "1"), "%s: %s: %v, want %s", table.name, row[3], would, row[4])
	}
}

lookup_table_named :: proc(t: ^testing.T, tables: []Lookup_Table_Row, name: string) -> ^Lookup_Table_Row {
	for &table in tables {
		if table.name == name {
			return &table
		}
	}
	testing.expectf(t, false, "tables.tsv has no %s", name)
	return nil
}

// Applies the subtable at each glyph its coverage holds, first to last, or
// last to first for a reverse chain. A step is `-` for a glyph that is not
// covered, else whether the subtable applied.
lookup_apply_steps :: proc(
	t: ^testing.T,
	table: ^Lookup_Table_Row,
	subtable: ^Cached_Subtable_Kind,
	ctx: ^Apply_Context,
	class_cache: bool,
) -> string {
	step :: proc(
		b: ^strings.Builder,
		table: ^Lookup_Table_Row,
		subtable: ^Cached_Subtable_Kind,
		ctx: ^Apply_Context,
		class_cache: bool,
	) -> bool {
		glyph := buffer_cur(ctx.buffer, 0).glyph_id
		for entry in table.covered {
			if entry.glyph == glyph {
				ok := lookup_subtable_apply(subtable, ctx, entry.index, class_cache)
				strings.write_rune(b, bit(ok))
				return ok
			}
		}
		strings.write_rune(b, '-')
		return false
	}
	b := strings.builder_make(context.temp_allocator)
	if table.kind == 8 {
		for index := ctx.buffer.len - 1; index >= 0; index -= 1 {
			ctx.buffer.idx = index
			step(&b, table, subtable, ctx, class_cache)
		}
	} else {
		for ctx.buffer.idx < ctx.buffer.len {
			if !step(&b, table, subtable, ctx, class_cache) {
				buffer_next_glyph(ctx.buffer)
			}
			if !testing.expectf(t, strings.builder_len(b) < 1000, "%s: never ends", table.name) {
				break
			}
		}
	}
	return strings.to_string(b)
}

@(test)
port__ot__lookup__golden_applications :: proc(t: ^testing.T) {
	testkit.begin(t)
	tables := lookup_table_rows(t)
	for row in lookup_application_rows(t, "apply", 1006) {
		table := lookup_table_named(t, tables, row[1])
		if table == nil {
			continue
		}
		budget := budget_make(LOOKUP_LARGE_BUDGET, LOOKUP_LARGE_BUDGET)
		subtable, some, _ := lookup_subtable_build(t, table, &budget)
		defer cached_subtable_kind_destroy(&subtable)
		if !testing.expectf(t, some, "%s: not made", table.name) {
			continue
		}
		params := strings.fields(row[2], context.temp_allocator)
		gsub, flags := params[0] == "gsub", params[3]
		class_cache := flags[4] == '1'
		reverse := table.kind == 8

		buffer := buffer_make()
		defer buffer_destroy(&buffer)
		append(&buffer.info, ..parse_infos(t, row[3]))
		buffer.len = len(buffer.info)
		resize(&buffer.pos, buffer.len)
		if flags[5] == '1' {
			buffer.flags = {.Produce_Unsafe_To_Concat}
		}
		buffer_allocate_gsubgpos_vars(&buffer)
		if !gsub {
			buffer_clear_positions(&buffer)
		} else if !reverse {
			buffer_clear_output(&buffer)
		}
		max_ops := buffer.max_ops
		ctx := apply_context_make(.Gsub if gsub else .Gpos, golden_layout(), SCALE_DEFAULT, &buffer)
		apply_context_set_lookup_mask(&ctx, parse_hex(t, params[2]))
		ctx.lookup_props = parse_hex(t, params[1])
		ctx.auto_zwnj = flags[0] == '1'
		ctx.auto_zwj = flags[1] == '1'
		ctx.per_syllable = flags[2] == '1'
		ctx.random = flags[3] == '1'
		if flags[6] == '1' {
			ctx.nesting_level_left -= 1
		}
		apply_context_update_matchers(&ctx)
		if class_cache {
			for &info in buffer.info {
				glyph_info_set_syllable(&info, 255)
			}
			ctx.new_syllables = u8(255)
		}

		steps := lookup_apply_steps(t, table, &subtable, &ctx, class_cache)
		synced := '-'
		if gsub && !reverse {
			synced = bit(buffer_sync(&buffer))
		}
		result := fmt.tprintf(
			"%s %r %r %d %d %d",
			steps,
			synced,
			bit(buffer.successful),
			max_ops - buffer.max_ops,
			buffer.serial,
			ctx.random_state,
		)
		testing.expectf(t, result == row[4], "%s %s of %s: got %s, want %s", row[1], row[2], row[3], result, row[4])
		after := strings.builder_make(context.temp_allocator)
		infos_text(&after, buffer.info[:buffer.len])
		testing.expectf(
			t,
			strings.to_string(after) == row[5],
			"%s %s of %s: glyphs %s, want %s",
			row[1],
			row[2],
			row[3],
			strings.to_string(after),
			row[5],
		)
	}
}

// Hangul, Thai and Hebrew, golden (testdata/shaper-05/README.md)

// The corpus' fonts, those of shaper-05/fonts.tsv and the built ones of
// shaper-05/synthetic.tsv. Free it with `font_cache_destroy`.
shaper_05_font_cache_make :: proc(t: ^testing.T) -> Font_Cache {
	fonts := font_cache_make(t)
	for row in golden_table(t, "shaper-05/fonts.tsv", 6) {
		fonts.entries[row[0]] = Golden_Font {
			name   = row[0],
			source = row[1],
			dir    = row[2],
			path   = row[3],
			index  = u32(golden_int(t, row[4])),
			sha256 = row[5],
		}
	}
	for row in golden_table(t, "shaper-05/synthetic.tsv", 2) {
		bytes := slice.clone_to_dynamic(golden_bytes(t, row[1]))
		font, made := read_fonts.font_make(read_fonts.source_from_blob(read_fonts.blob_from_dynamic(bytes)), 0)
		if testing.expectf(t, made, "%s: not a font", row[0]) {
			fonts.loaded[row[0]] = {new_clone(font)}
		}
	}
	return fonts
}

// The rows of preprocess.tsv for the `preprocess_text` hook of a script's
// shaper.
golden_preprocess :: proc(t: ^testing.T, scripts: []string, shaper: ^Ot_Shaper) {
	fonts := shaper_05_font_cache_make(t)
	defer font_cache_destroy(&fonts)
	ran := 0
	for row, i in golden_table(t, "shaper-05/preprocess.tsv", 6) {
		if !slice.contains(scripts, row[1]) {
			continue
		}
		font := font_cache_get(t, &fonts, row[0])
		if font == nil {
			continue
		}
		ran += 1
		shaper_font := shaper_font_make(font)
		plan := shape_plan_make(font, .Left_To_Right, golden_script(row[1]), nil, nil)
		defer shape_plan_destroy(&plan)
		buffer := buffer_make()
		defer buffer_destroy(&buffer)
		no_circle, missing := row[2][:1], golden_int(t, row[2][2:])
		if no_circle == "1" {
			buffer.flags += {.Do_Not_Insert_Dotted_Circle}
		}
		reorder_set(t, &buffer, row[3])
		buffer.len += missing
		buffer_allocate_unicode_vars(&buffer)
		max_ops := buffer.max_ops
		ok := shaper.preprocess_text(&plan, &shaper_font, &buffer)
		state := fmt.tprintf(
			"%d %d %d %d %d %d",
			int(ok),
			int(buffer.successful),
			max_ops - buffer.max_ops,
			buffer.idx,
			buffer.out_len,
			buffer.len,
		)
		testing.expectf(t, state == row[4], "row %d, %s of %s: got %s, want %s", i, row[0], row[3], state, row[4])
		b := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&b, "%x ", transmute(u32)buffer.scratch_flags)
		infos_text(&b, buffer.info[:min(buffer.len, len(buffer.info))])
		got := strings.to_string(b)
		testing.expectf(t, got == row[5], "row %d, %s of %s: got %s, want %s", i, row[0], row[3], got, row[5])
	}
	testing.expectf(t, ran > 300, "%d rows for %v", ran, scripts)
}

@(test)
port__ot__shaper__hangul__golden_preprocess :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_preprocess(t, {"Hang"}, &hangul_shaper)
}

@(test)
port__ot__shaper__thai__golden_preprocess :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_preprocess(t, {"Thai", "Laoo"}, &thai_shaper)
}

@(test)
port__ot__shaper__hangul__golden_masks :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := shaper_05_font_cache_make(t)
	defer font_cache_destroy(&fonts)
	for row, i in golden_table(t, "shaper-05/masks.tsv", 3) {
		font := font_cache_get(t, &fonts, row[0])
		if font == nil {
			continue
		}
		shaper_font := shaper_font_make(font)
		plan := shape_plan_make(font, .Left_To_Right, SCRIPT_HANGUL, nil, nil)
		defer shape_plan_destroy(&plan)
		buffer := buffer_make()
		defer buffer_destroy(&buffer)
		reorder_set(t, &buffer, row[1])
		buffer_allocate_unicode_vars(&buffer)
		buffer_allocate_var(&buffer, GLYPH_INFO_HANGUL_SHAPING_FEATURE_VAR)
		hangul_shaper.setup_masks(&plan, &shaper_font, &buffer)
		got := reorder_text(&buffer)
		testing.expectf(t, got == row[2], "row %d, %s of %s: got %s, want %s", i, row[0], row[1], got, row[2])
		// The hook gives the variable back.
		testing.expect(t, buffer_try_allocate_var(&buffer, GLYPH_INFO_HANGUL_SHAPING_FEATURE_VAR))
	}
}

@(test)
port__ot__shaper__hebrew__golden_compositions :: proc(t: ^testing.T) {
	testkit.begin(t)
	pairs: [2]map[[2]u32]u32
	for &p in pairs {
		p = make(map[[2]u32]u32, context.temp_allocator)
	}
	for row in golden_table(t, "shaper-05/compose.tsv", 4) {
		pairs[golden_int(t, row[0])][{parse_hex(t, row[1]), parse_hex(t, row[2])}] = parse_hex(t, row[3])
	}
	fonts := shaper_05_font_cache_make(t)
	defer font_cache_destroy(&fonts)
	font := font_cache_get(t, &fonts, "hebrew-forms")
	if font == nil {
		return
	}
	shaper_font := shaper_font_make(font)
	plan := shape_plan_make(font, .Right_To_Left, SCRIPT_HEBREW, nil, nil)
	defer shape_plan_destroy(&plan)
	buffer := buffer_make()
	defer buffer_destroy(&buffer)
	compose := hebrew_shaper.compose
	first_ranges := [?][2]u32{{0x41, 0x5B}, {0x0590, 0x0600}, {0xFB1D, 0xFB50}}
	second_ranges := [?][2]u32{{0x0300, 0x0310}, {0x0590, 0x0600}}
	for want_pairs, has_gpos_mark in pairs {
		plan.has_gpos_mark = has_gpos_mark == 1
		ctx := Normalize_Context {
			plan    = &plan,
			buffer  = &buffer,
			font    = &shaper_font,
			compose = compose,
		}
		found := 0
		for r in first_ranges {
			for a in r[0] ..< r[1] {
				for s in second_ranges {
					for b in s[0] ..< s[1] {
						ab, ok := compose(&ctx, a, b)
						want, composes := want_pairs[{a, b}]
						testing.expectf(
							t,
							ok == composes && (!ok || ab == want),
							"compose %x %x with has_gpos_mark %d: got %x %v, want %x %v",
							a,
							b,
							has_gpos_mark,
							ab,
							ok,
							want,
							composes,
						)
						found += int(ok)
					}
				}
			}
		}
		testing.expect_value(t, found, len(want_pairs))
	}
}

@(test)
port__ot__shaper__hebrew__golden_reordering :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := shaper_05_font_cache_make(t)
	defer font_cache_destroy(&fonts)
	font := font_cache_get(t, &fonts, "hebrew-forms")
	if font == nil {
		return
	}
	plan := shape_plan_make(font, .Right_To_Left, SCRIPT_HEBREW, nil, nil)
	defer shape_plan_destroy(&plan)
	for row, i in golden_table(t, "shaper-05/reorder.tsv", 3) {
		buffer := buffer_make()
		defer buffer_destroy(&buffer)
		reorder_set(t, &buffer, row[1])
		buffer_allocate_unicode_vars(&buffer)
		space := strings.index_byte(row[0], ' ')
		start, end := golden_int(t, row[0][:space]), golden_int(t, row[0][space + 1:])
		hebrew_shaper.reorder_marks(&plan, &buffer, start, end)
		testing.expectf(t, buffer.successful, "row %d failed", i)
		got := reorder_text(&buffer)
		testing.expectf(t, got == row[2], "row %d, %s of %s: got %s, want %s", i, row[0], row[1], got, row[2])
	}
}

// The sets of shaper-05/shape_random.tsv for some scripts.
shaper_05_random :: proc(t: ^testing.T, scripts: []string) {
	fonts := shaper_05_font_cache_make(t)
	defer font_cache_destroy(&fonts)
	buffer := buffer_make()
	defer buffer_destroy(&buffer)
	ran := 0
	for row in golden_table(t, "shaper-05/shape_random.tsv", 10) {
		if !slice.contains(scripts, row[3]) {
			continue
		}
		font := font_cache_get(t, &fonts, row[1])
		if font == nil {
			continue
		}
		ran += 1
		shaper_font := shaper_font_with_scale(shaper_font_make(font), SDF_FONT_SIZE * 64)
		rng := Xor_Shift{u64(golden_int(t, row[5]))}
		ranges := make([dynamic][2]u32, context.temp_allocator)
		for r in strings.split(row[6], ",", context.temp_allocator) {
			dash := strings.index_byte(r, '-')
			append(&ranges, [2]u32{parse_hex(t, r[:dash]), parse_hex(t, r[dash + 1:])})
		}
		max_len, runs_per_chunk := u64(golden_int(t, row[7])), golden_int(t, row[8])
		for want, chunk in strings.fields(row[9], context.temp_allocator) {
			hash := FNV_OFFSET
			for _ in 0 ..< runs_per_chunk {
				text := random_run(ranges[:], max_len, &rng)
				glyphs := golden_shape(t, font, &shaper_font, &buffer, text, row[2], row[3], row[4])
				hash_run(&hash, glyphs)
			}
			got := fmt.tprintf("%016x", hash)
			testing.expectf(
				t,
				got == want,
				"%s chunk %d: hash %s, want %s (dump with the oracle's dump-random)",
				row[0],
				chunk,
				got,
				want,
			)
		}
	}
	testing.expectf(t, ran >= 5, "%d sets for %v", ran, scripts)
}

@(test)
port__ot__shaper__hangul__golden_random :: proc(t: ^testing.T) {
	testkit.begin(t)
	shaper_05_random(t, {"Hang"})
}

@(test)
port__ot__shaper__thai__golden_random :: proc(t: ^testing.T) {
	testkit.begin(t)
	shaper_05_random(t, {"Thai", "Laoo"})
}

@(test)
port__ot__shaper__hebrew__golden_random :: proc(t: ^testing.T) {
	testkit.begin(t)
	shaper_05_random(t, {"Hebr"})
}

// Positioning

@(test)
port__ot__lookup__gpos__tests__repeated_pair_sets_charge_every_record_visit :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Three offsets alias one pair set of four records. Value records
	// are empty, so each pair record consists only of its second glyph.
	data := u16s(1, 0, 0, 0, 3, 16, 16, 16, 4, 10, 20, 30, 40)
	table, read_err := read_fonts.font_read_read(read_fonts.Pair_Pos_Format1, read_fonts.Font_Data{data[:]})
	testing.expect(t, read_err == nil)
	exhausted := budget_make(14, 1024)
	refused, refused_err := pair_pos1_make(&table, &exhausted)
	defer pair_pos1_destroy(&refused)
	testing.expect_value(t, refused_err, Exhausted.Exhausted)
	enough := budget_make(15, 1024)
	pairs, pairs_err := pair_pos1_make(&table, &enough)
	defer pair_pos1_destroy(&pairs)
	testing.expect_value(t, pairs_err, Exhausted.None)
}

// A kerning class pair subtable claiming a 65535 by 65535 matrix while
// holding one value, which overflows the matrix size on 32-bit targets.
@(test)
port__ot__lookup__gpos__tests__oversized_class_matrix_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := u16s(2, 18, 4, 0, 24, 24, 65535, 65535) // header
	append_u16s(&data, 0xffce) // the only value
	append_u16s(&data, 1, 1, 36) // coverage of glyph 36
	append_u16s(&data, 2, 0) // an empty class definition
	table, read_err := read_fonts.font_read_read(read_fonts.Pair_Pos_Format2, read_fonts.Font_Data{data[:]})
	testing.expect(t, read_err == nil)
	pairs := class_pairs_make(&table)
	testing.expect(t, pairs.matrix_ == nil)
	budget := budget_make(0, 0)
	_, has_kern, kern_err := pair_kern2_make(&pairs, false, &budget)
	testing.expect_value(t, kern_err, Exhausted.None)
	testing.expect(t, !has_kern)
	_, has_pairs, pairs_err := pair_pos2_make(&pairs, false, &budget)
	testing.expect_value(t, pairs_err, Exhausted.None)
	testing.expect(t, !has_pairs)
}

@(test)
port__ot__lookup__gpos__tests__reverse_cursive_minor_offset_ignores_out_of_range_chain :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A truncated attach_chain can make `i + chain` point past the end of
	// the buffer; reverse_cursive_minor_offset must not index out of
	// bounds. See https://github.com/harfbuzz/harfrust/issues/410.
	pos: [4]Glyph_Position
	glyph_position_set_attach_type(&pos[0], ATTACH_TYPE_CURSIVE)
	glyph_position_set_attach_chain(&pos[0], 30000) // 0 + 30000 is far past the buffer end

	reverse_cursive_minor_offset(pos[:], 0, .Left_To_Right, 3)

	// The out-of-range link is cleared and no other glyph is touched.
	testing.expect_value(t, glyph_position_attach_chain(&pos[0]), 0)
}

@(test)
port__ot__lookup__gpos__tests__reverse_cursive_minor_offset_saturates_negation :: proc(t: ^testing.T) {
	testkit.begin(t)
	pos: [2]Glyph_Position
	glyph_position_set_attach_type(&pos[0], ATTACH_TYPE_CURSIVE)
	glyph_position_set_attach_chain(&pos[0], 1)
	pos[0].y_offset = min(i32)

	reverse_cursive_minor_offset(pos[:], 0, .Left_To_Right, max(int))

	testing.expect_value(t, pos[1].y_offset, max(i32))
}

// Positioning, golden (testdata/ot-lookup-03/README.md)

// A subtable of any kind; nil is a table that gives none.
Gpos_Sub :: union {
	Single_Pos1,
	Single_Pos2,
	Pair_Pos1,
	Pair_Pos2,
	Pair_Kern1,
	Pair_Kern2,
	Cursive_Pos1,
	Mark_Base_Pos1,
	Mark_Lig_Pos1,
	Mark_Mark_Pos1,
}

gpos_sub_destroy :: proc(self: ^Gpos_Sub) {
	#partial switch &sub in self {
	case Pair_Pos1:
		pair_pos1_destroy(&sub)
	case Pair_Pos2:
		pair_pos2_destroy(&sub)
	case Pair_Kern1:
		pair_kern1_destroy(&sub)
	case Pair_Kern2:
		pair_kern2_destroy(&sub)
	}
	self^ = nil
}

gpos_sub_digest_second :: proc(self: ^Gpos_Sub, budget: ^Budget) -> (digest: Set_Digest, err: Exhausted) {
	switch &sub in self {
	case Single_Pos1:
		return subtable_digests_digest_second(&sub, budget)
	case Single_Pos2:
		return subtable_digests_digest_second(&sub, budget)
	case Pair_Pos1:
		return subtable_digests_digest_second(&sub, budget)
	case Pair_Pos2:
		return subtable_digests_digest_second(&sub, budget)
	case Pair_Kern1:
		return subtable_digests_digest_second(&sub, budget)
	case Pair_Kern2:
		return subtable_digests_digest_second(&sub, budget)
	case Cursive_Pos1:
		return subtable_digests_digest_second(&sub, budget)
	case Mark_Base_Pos1:
		return subtable_digests_digest_second(&sub, budget)
	case Mark_Lig_Pos1:
		return subtable_digests_digest_second(&sub, budget)
	case Mark_Mark_Pos1:
		return subtable_digests_digest_second(&sub, budget)
	}
	return
}

gpos_sub_apply :: proc(self: ^Gpos_Sub, ctx: ^Apply_Context, index: u32, second: ^Second_Glyph) -> (ok: bool) {
	switch &sub in self {
	case Single_Pos1:
		return single_pos1_apply(&sub, ctx, index)
	case Single_Pos2:
		return single_pos2_apply(&sub, ctx, index)
	case Pair_Pos1:
		return pair_pos1_apply(&sub, ctx, index, second)
	case Pair_Pos2:
		return pair_pos2_apply(&sub, ctx, index, second)
	case Pair_Kern1:
		return pair_kern1_apply(&sub, ctx, index, second)
	case Pair_Kern2:
		return pair_kern2_apply(&sub, ctx, index, second)
	case Cursive_Pos1:
		return cursive_pos1_apply(&sub, ctx, index)
	case Mark_Base_Pos1:
		return mark_base_pos1_apply(&sub, ctx, index)
	case Mark_Lig_Pos1:
		return mark_lig_pos1_apply(&sub, ctx, index)
	case Mark_Mark_Pos1:
		return mark_mark_pos1_apply(&sub, ctx, index)
	}
	return false
}

gpos_sub_attaches_marks :: proc(self: ^Gpos_Sub) -> bool {
	#partial switch _ in self {
	case Mark_Base_Pos1, Mark_Lig_Pos1, Mark_Mark_Pos1:
		return true
	}
	return false
}

gpos_sub_adjusts_pairs :: proc(self: ^Gpos_Sub) -> bool {
	#partial switch _ in self {
	case Pair_Pos1, Pair_Pos2, Pair_Kern1, Pair_Kern2:
		return true
	}
	return false
}

// A readable coverage, or nil.
gpos_coverage :: proc(
	coverage: read_fonts.Coverage_Table,
	err: read_fonts.Read_Error,
) -> Maybe(read_fonts.Coverage_Table) {
	return coverage if err == nil else nil
}

// Reads `bytes_` as `kind`, which must succeed, and builds its subtable. A kind
// ending in `c` keeps class caches.
gpos_build :: proc(
	t: ^testing.T,
	kind: string,
	bytes_: []u8,
	budget: ^Budget,
) -> (
	sub: Gpos_Sub,
	coverage: Maybe(read_fonts.Coverage_Table),
	err: Exhausted,
) {
	read :: proc(t: ^testing.T, $T: typeid, bytes_: []u8) -> T {
		table, err := read_fonts.font_read_read(T, read_fonts.Font_Data{bytes_})
		testing.expectf(t, err == nil, "unreadable %v", typeid_of(T))
		return table
	}
	made: bool
	caches := strings.has_suffix(kind, "c")
	switch strings.trim_suffix(kind, "c") {
	case "single1":
		table := read(t, read_fonts.Single_Pos_Format1, bytes_)
		coverage = gpos_coverage(read_fonts.single_pos_format1_coverage(&table))
		sub, made = single_pos1_make(&table)
	case "single3":
		table := read(t, read_fonts.Single_Pos_Format3, bytes_)
		coverage = gpos_coverage(read_fonts.single_pos_format3_coverage(&table))
		sub, made = single_pos1_make_wide(&table)
	case "single2":
		table := read(t, read_fonts.Single_Pos_Format2, bytes_)
		coverage = gpos_coverage(read_fonts.single_pos_format2_coverage(&table))
		sub, made = single_pos2_make(&table)
	case "single4":
		table := read(t, read_fonts.Single_Pos_Format4, bytes_)
		coverage = gpos_coverage(read_fonts.single_pos_format4_coverage(&table))
		sub, made = single_pos2_make_wide(&table)
	case "pair1":
		table := read(t, read_fonts.Pair_Pos_Format1, bytes_)
		coverage = gpos_coverage(read_fonts.pair_pos_format1_coverage(&table))
		sub, err = pair_pos1_make(&table, budget)
		made = true
	case "pair3":
		table := read(t, read_fonts.Pair_Pos_Format3, bytes_)
		coverage = gpos_coverage(read_fonts.pair_pos_format3_coverage(&table))
		sub, err = pair_pos1_make_wide(&table, budget)
		made = true
	case "kern1":
		table := read(t, read_fonts.Pair_Pos_Format1, bytes_)
		coverage = gpos_coverage(read_fonts.pair_pos_format1_coverage(&table))
		sub, made, err = pair_kern1_make(&table, budget)
	case "pair2":
		table := read(t, read_fonts.Pair_Pos_Format2, bytes_)
		coverage = gpos_coverage(read_fonts.pair_pos_format2_coverage(&table))
		pairs := class_pairs_make(&table)
		sub, made, err = pair_pos2_make(&pairs, caches, budget)
	case "pair4":
		table := read(t, read_fonts.Pair_Pos_Format4, bytes_)
		coverage = gpos_coverage(read_fonts.pair_pos_format4_coverage(&table))
		pairs := class_pairs_make_wide(&table)
		sub, made, err = pair_pos2_make(&pairs, caches, budget)
	case "kern2":
		table := read(t, read_fonts.Pair_Pos_Format2, bytes_)
		coverage = gpos_coverage(read_fonts.pair_pos_format2_coverage(&table))
		pairs := class_pairs_make(&table)
		sub, made, err = pair_kern2_make(&pairs, caches, budget)
	case "kern4":
		table := read(t, read_fonts.Pair_Pos_Format4, bytes_)
		coverage = gpos_coverage(read_fonts.pair_pos_format4_coverage(&table))
		pairs := class_pairs_make_wide(&table)
		sub, made, err = pair_kern2_make(&pairs, caches, budget)
	case "cursive1":
		table := read(t, read_fonts.Cursive_Pos_Format1, bytes_)
		coverage = gpos_coverage(read_fonts.cursive_pos_format1_coverage(&table))
		sub, made = cursive_pos1_make(&table)
	case "cursive2":
		table := read(t, read_fonts.Cursive_Pos_Format2, bytes_)
		coverage = gpos_coverage(read_fonts.cursive_pos_format2_coverage(&table))
		sub, made = cursive_pos1_make_wide(&table)
	case "base1":
		table := read(t, read_fonts.Mark_Base_Pos_Format1, bytes_)
		coverage = gpos_coverage(read_fonts.mark_base_pos_format1_mark_coverage(&table))
		sub, made = mark_base_pos1_make(&table)
	case "base2":
		table := read(t, read_fonts.Mark_Base_Pos_Format2, bytes_)
		coverage = gpos_coverage(read_fonts.mark_base_pos_format2_mark_coverage(&table))
		sub, made = mark_base_pos1_make_wide(&table)
	case "lig1":
		table := read(t, read_fonts.Mark_Lig_Pos_Format1, bytes_)
		coverage = gpos_coverage(read_fonts.mark_lig_pos_format1_mark_coverage(&table))
		sub, made = mark_lig_pos1_make(&table)
	case "lig2":
		table := read(t, read_fonts.Mark_Lig_Pos_Format2, bytes_)
		coverage = gpos_coverage(read_fonts.mark_lig_pos_format2_mark_coverage(&table))
		sub, made = mark_lig_pos1_make_wide(&table)
	case "mark1":
		table := read(t, read_fonts.Mark_Mark_Pos_Format1, bytes_)
		coverage = gpos_coverage(read_fonts.mark_mark_pos_format1_mark1_coverage(&table))
		sub, made = mark_mark_pos1_make(&table)
	case "mark2":
		table := read(t, read_fonts.Mark_Mark_Pos_Format2, bytes_)
		coverage = gpos_coverage(read_fonts.mark_mark_pos_format2_mark1_coverage(&table))
		sub, made = mark_mark_pos1_make_wide(&table)
	case:
		testing.expectf(t, false, "kind %s", kind)
	}
	if !made || err != .None {
		gpos_sub_destroy(&sub)
	}
	return
}

// What building a subtable gives with the budget of `want` (`work/bytes=...`):
// `!` past the budget, `-` for no subtable, else what is left and the digest.
gpos_outcome :: proc(t: ^testing.T, kind: string, bytes_: []u8, want: string) -> string {
	limits, _, _ := strings.partition(want, "=")
	work, _, memory := strings.partition(limits, "/")
	budget := budget_make(golden_int(t, work), golden_int(t, memory))
	sub, _, err := gpos_build(t, kind, bytes_, &budget)
	defer gpos_sub_destroy(&sub)
	if err != .None {
		return fmt.tprintf("%s=!", limits)
	}
	if sub == nil {
		return fmt.tprintf("%s=-", limits)
	}
	work_left, memory_left := budget_remaining(&budget)
	digest, digest_err := gpos_sub_digest_second(&sub, &budget)
	if digest_err != .None {
		return fmt.tprintf("%s=%d:%d:!", limits, work_left, memory_left)
	}
	return fmt.tprintf(
		"%s=%d:%d:%x:%x:%x",
		limits,
		work_left,
		memory_left,
		digest.masks[0],
		digest.masks[1],
		digest.masks[2],
	)
}

// What a run needs besides its subtable and glyphs.
Gpos_Setup :: struct {
	direction:        Direction,
	unsafe_to_concat: bool,
	lookup_props:     u32,
	scale:            Scale,
	ot:               Ot_Data,
}

// OpenType data with nothing but a variation store and a location.
gpos_ot_data :: proc(store: ^read_fonts.Item_Variation_Store, coords: []font_types.F2_Dot14) -> Ot_Data {
	ot := empty_ot_data
	ot.var_store = store if len(coords) > 0 else nil
	ot.coords = coords
	return ot
}

// The feature mask of the glyphs that a run's lookup applies to.
GPOS_MASK :: Mask(8)

// Walks the buffer as a lookup does, applying the subtable at each covered
// glyph. The trace has a character per step: `.` for a glyph that is not
// covered, then `1` or `0` for whether the subtable applied, and after a `0` of
// a pair subtable, the result of applying it again with the same second glyph.
// A mark attachment walks the buffer again after a `|`, as the next lookup
// would, which finds the base cache of the first walk ahead of it. Free the
// buffer with `buffer_destroy`.
gpos_walk :: proc(
	t: ^testing.T,
	sub: ^Gpos_Sub,
	coverage: ^Maybe(read_fonts.Coverage_Table),
	setup: ^Gpos_Setup,
	infos: []Glyph_Info,
	positions: []Glyph_Position,
) -> (
	trace: string,
	state: string,
	buffer: Buffer,
) {
	buffer = buffer_make()
	append(&buffer.info, ..infos)
	append(&buffer.pos, ..positions)
	buffer.len = len(buffer.info)
	buffer.have_positions = true
	buffer.direction = setup.direction
	if setup.unsafe_to_concat {
		buffer.flags = {.Produce_Unsafe_To_Concat}
	}
	buffer_allocate_gsubgpos_vars(&buffer)
	layout := golden_layout()
	layout.ot = &setup.ot
	ctx := apply_context_make(.Gpos, layout, setup.scale, &buffer)
	apply_context_set_lookup_mask(&ctx, GPOS_MASK)
	ctx.lookup_props = setup.lookup_props
	apply_context_update_matchers(&ctx)

	b := strings.builder_make(context.temp_allocator)
	for pass in 0 ..< (2 if gpos_sub_attaches_marks(sub) else 1) {
		if pass > 0 {
			strings.write_byte(&b, '|')
			buffer.idx = 0
		}
		for buffer.idx < buffer.len {
			index: u32
			covered := false
			if table, readable := &coverage.?; readable {
				index, covered = read_fonts.coverage_table_get(table, glyph_info_as_glyph(&buffer.info[buffer.idx]))
			}
			if !covered {
				strings.write_byte(&b, '.')
				buffer.idx += 1
				continue
			}
			before := buffer.idx
			second: Second_Glyph
			if gpos_sub_apply(sub, &ctx, index, &second) {
				strings.write_byte(&b, '1')
				if !testing.expect(t, buffer.idx > before) {
					break
				}
				continue
			}
			strings.write_byte(&b, '0')
			testing.expect_value(t, buffer.idx, before)
			if gpos_sub_adjusts_pairs(sub) {
				again := gpos_sub_apply(sub, &ctx, index, &second)
				strings.write_rune(&b, bit(again))
			}
			buffer.idx = before + 1
		}
	}
	state = fmt.tprintf(
		"%d %d %x %d",
		ctx.last_base,
		ctx.last_base_until,
		transmute(u32)buffer.scratch_flags,
		1 if buffer.successful else 0,
	)
	return strings.to_string(b), state, buffer
}

// Reads what `positions_text` writes.
parse_positions :: proc(t: ^testing.T, field: string) -> []Glyph_Position {
	positions := make([dynamic]Glyph_Position, context.temp_allocator)
	for item in strings.fields(field, context.temp_allocator) {
		parts := strings.split(item, ":", context.temp_allocator)
		pos := Glyph_Position {
			x_advance = i32(golden_int(t, parts[0])),
			y_advance = i32(golden_int(t, parts[1])),
			x_offset  = i32(golden_int(t, parts[2])),
			y_offset  = i32(golden_int(t, parts[3])),
		}
		glyph_position_set_attach_chain(&pos, i16(golden_int(t, parts[4])))
		glyph_position_set_attach_type(&pos, u8(golden_int(t, parts[5])))
		append(&positions, pos)
	}
	return positions[:]
}

@(test)
port__ot__lookup__gpos__golden_subtables :: proc(t: ^testing.T) {
	testkit.begin(t)
	directions := [?]Direction{.Left_To_Right, .Right_To_Left, .Top_To_Bottom, .Bottom_To_Top, .Invalid}
	data: []u8
	defer delete(data)
	rows, rows_ok := golden_rows(t, "ot-lookup-03/synthetic.tsv", &data)
	if !rows_ok {
		return
	}
	store: read_fonts.Item_Variation_Store
	sub: Gpos_Sub
	defer gpos_sub_destroy(&sub)
	coverage: Maybe(read_fonts.Coverage_Table)
	kind: string
	tables, runs := 0, 0
	for row in rows {
		switch row[0] {
		case "store":
			err: read_fonts.Read_Error
			store, err = read_fonts.font_read_read(
				read_fonts.Item_Variation_Store,
				read_fonts.Font_Data{golden_bytes(t, row[1])},
			)
			testing.expect(t, err == nil)
		case "table":
			tables += 1
			kind = row[2]
			bytes_ := golden_bytes(t, row[3])
			for want in strings.fields(row[4], context.temp_allocator) {
				got := gpos_outcome(t, kind, bytes_, want)
				testing.expectf(t, got == want, "table %s (%s): got %s, want %s", row[1], kind, got, want)
			}
			gpos_sub_destroy(&sub)
			budget := budget_make(1 << 20, 1 << 20)
			sub, coverage, _ = gpos_build(t, kind, bytes_, &budget)
		case "run":
			runs += 1
			if !testing.expectf(t, len(row) == 9 && sub != nil, "run of table %s", row[1]) {
				continue
			}
			params := strings.fields(row[2], context.temp_allocator)
			coords := make([dynamic]font_types.F2_Dot14, context.temp_allocator)
			if params[6] != "-" {
				for coord in strings.split(params[6], ",", context.temp_allocator) {
					append(&coords, font_types.F2_Dot14(i16(golden_int(t, coord))))
				}
			}
			scale: Maybe([2]i32)
			upem := i32(golden_int(t, params[5]))
			if upem != 0 {
				scale = [2]i32{i32(golden_int(t, params[3])), i32(golden_int(t, params[4]))}
			}
			setup := Gpos_Setup {
				direction        = directions[golden_int(t, params[0])],
				unsafe_to_concat = params[1] == "1",
				lookup_props     = parse_hex(t, params[2]),
				scale            = scale_make(scale, upem),
				ot               = gpos_ot_data(&store, coords[:]),
			}
			trace, state, buffer := gpos_walk(
				t,
				&sub,
				&coverage,
				&setup,
				parse_infos(t, row[3]),
				parse_positions(t, row[4]),
			)
			defer buffer_destroy(&buffer)
			masks := strings.builder_make(context.temp_allocator)
			for info, i in buffer.info {
				write_space(&masks, i)
				write_hex(&masks, info.mask)
			}
			got := [4]string{trace, state, strings.to_string(masks), positions_text(buffer.pos[:])}
			for name, i in ([4]string{"trace", "state", "masks", "positions"}) {
				want := row[5 + i]
				testing.expectf(
					t,
					got[i] == want,
					"run %d of table %s (%s) with %s: %s %s, want %s",
					runs,
					row[1],
					kind,
					row[2],
					name,
					got[i],
					want,
				)
			}
		case:
			testing.expectf(t, false, "synthetic.tsv: %s", row[0])
		}
	}
	testing.expect_value(t, tables, 198)
	testing.expect_value(t, runs, 1244)
}

@(test)
port__ot__lookup__gpos__pairs_and_class_kinds_cache_their_coverage :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, !subtable_digests_caches_coverage(Single_Pos1))
	testing.expect(t, !subtable_digests_caches_coverage(Single_Pos2))
	testing.expect(t, subtable_digests_caches_coverage(Pair_Pos1))
	testing.expect(t, subtable_digests_caches_coverage(Pair_Pos2))
	testing.expect(t, subtable_digests_caches_coverage(Pair_Kern1))
	testing.expect(t, subtable_digests_caches_coverage(Pair_Kern2))
	testing.expect(t, !subtable_digests_caches_coverage(Cursive_Pos1))
	testing.expect(t, !subtable_digests_caches_coverage(Mark_Base_Pos1))
	testing.expect(t, !subtable_digests_caches_coverage(Mark_Lig_Pos1))
	testing.expect(t, !subtable_digests_caches_coverage(Mark_Mark_Pos1))
}

// At most this many glyphs of a coverage or class definition are drawn from.
GPOS_POOL :: 512

gpos_coverage_pool :: proc(coverage: Maybe(read_fonts.Coverage_Table)) -> []u32 {
	pool := make([dynamic]u32, context.temp_allocator)
	if table, ok := coverage.?; ok {
		it := read_fonts.coverage_table_iter(&table)
		for len(pool) < GPOS_POOL {
			glyph := read_fonts.coverage_table_iter_next(&it) or_break
			append(&pool, u32(glyph))
		}
	}
	return pool[:]
}

gpos_class_pool :: proc(class_def: read_fonts.Class_Def, err: read_fonts.Read_Error) -> []u32 {
	pool := make([dynamic]u32, context.temp_allocator)
	if err == nil {
		class_def := class_def
		it := read_fonts.class_def_iter(&class_def)
		for len(pool) < GPOS_POOL {
			glyph, _ := read_fonts.class_def_iter_next(&it) or_break
			append(&pool, u32(glyph))
		}
	}
	return pool[:]
}

// The results of a lookup's runs.
Gpos_Lookup_Runs :: struct {
	rng:         ^Xor_Shift,
	ot:          [2]Ot_Data,
	lookup_flag: u16,
	budget:      Budget,
	steps:       int,
	applied:     int,
	hash:        u64,
}

// Folds in the digests of `subs`, which are built from one subtable, then
// applies them to the same four random runs and destroys them. `classes` are
// the glyph properties of the glyphs from `firsts` and `seconds`, nil for
// none.
gpos_lookup_run :: proc(
	t: ^testing.T,
	self: ^Gpos_Lookup_Runs,
	coverage: Maybe(read_fonts.Coverage_Table),
	seconds: []u32,
	classes: Maybe([2]u16),
	subs: ..Gpos_Sub,
) {
	below :: proc(rng: ^Xor_Shift, n: int) -> int {
		return int(xor_shift_next(rng) % u64(n))
	}
	defer for &sub in subs {
		gpos_sub_destroy(&sub)
	}
	for &sub in subs {
		if sub == nil {
			continue
		}
		digest, err := gpos_sub_digest_second(&sub, &self.budget)
		testing.expect_value(t, err, Exhausted.None)
		for mask in digest.masks {
			fnv1a_u32(&self.hash, u32(mask & 0xffff_ffff))
			fnv1a_u32(&self.hash, u32(mask >> 32))
		}
	}
	firsts := gpos_coverage_pool(coverage)
	if len(firsts) == 0 {
		return
	}
	seconds := seconds if len(seconds) > 0 else firsts
	coverage := coverage
	for run in 0 ..< 4 {
		length := 2 + below(self.rng, 9)
		direction := Direction.Left_To_Right if below(self.rng, 2) == 0 else .Right_To_Left
		infos := make([]Glyph_Info, length, context.temp_allocator)
		for &info, index in infos {
			first := below(self.rng, 3) != 0
			pool := firsts if first else seconds
			info = Glyph_Info {
				glyph_id = pool[below(self.rng, len(pool))],
				mask     = GPOS_MASK,
				cluster  = u32(index),
			}
			glyph_info_set_unicode_props(&info, 7)
			if props, has_classes := classes.?; has_classes {
				glyph_info_set_glyph_props(&info, props[0] if first else props[1])
				if first && below(self.rng, 2) == 0 {
					glyph_info_set_lig_props_for_mark(&info, 1, u8(1 + below(self.rng, 2)))
				} else if !first && props[1] == 4 {
					glyph_info_set_lig_props_for_ligature(&info, 1, 2)
				}
			}
		}
		positions := make([]Glyph_Position, length, context.temp_allocator)
		for &pos in positions {
			pos.x_advance = 100 + i32(below(self.rng, 1000))
		}
		setup := Gpos_Setup {
			direction        = direction,
			unsafe_to_concat = true,
			// Mark filtering sets need the font's GDEF.
			lookup_props     = u32(self.lookup_flag & ~u16(0x10)),
			scale            = scale_make([2]i32{SDF_FONT_SIZE * 64, SDF_FONT_SIZE * 64}, 1000),
			ot               = self.ot[run % 2],
		}
		for &sub in subs {
			if sub == nil {
				continue
			}
			trace, state, buffer := gpos_walk(t, &sub, &coverage, &setup, infos, positions)
			defer buffer_destroy(&buffer)
			self.steps += len(trace)
			self.applied += strings.count(trace, "1")
			for text in ([2]string{trace, state}) {
				for byte in transmute([]u8)text {
					self.hash = (self.hash ~ u64(byte)) * FNV_PRIME
				}
			}
			for info in buffer.info {
				fnv1a_u32(&self.hash, info.mask)
			}
			for &pos in buffer.pos {
				for value in ([4]i32{pos.x_advance, pos.y_advance, pos.x_offset, pos.y_offset}) {
					fnv1a_u32(&self.hash, u32(value))
				}
				fnv1a_u32(&self.hash, u32(u16(glyph_position_attach_chain(&pos))))
				fnv1a_u32(&self.hash, u32(glyph_position_attach_type(&pos)))
			}
		}
	}
}

// One lookup's kind and results; `ok` is false for a contextual lookup.
gpos_lookup_row :: proc(
	t: ^testing.T,
	runs: ^Gpos_Lookup_Runs,
	lookup: ^read_fonts.Position_Lookup,
) -> (
	kind: string,
	ok: bool,
) {
	subtables, subtables_err := read_fonts.position_lookup_subtables(lookup)
	testing.expect(t, subtables_err == nil)
	#partial switch &s in subtables {
	case read_fonts.Position_Subtables_Single:
		for i in 0 ..< read_fonts.subtables_len(&s) {
			subtable, err := read_fonts.subtables_get(&s, i)
			testing.expect(t, err == nil)
			#partial switch &table in subtable {
			case read_fonts.Single_Pos_Format1:
				sub, _ := single_pos1_make(&table)
				gpos_lookup_run(t, runs, gpos_coverage(read_fonts.single_pos_format1_coverage(&table)), nil, nil, sub)
			case read_fonts.Single_Pos_Format2:
				sub, _ := single_pos2_make(&table)
				gpos_lookup_run(t, runs, gpos_coverage(read_fonts.single_pos_format2_coverage(&table)), nil, nil, sub)
			}
		}
		return "single", true
	case read_fonts.Position_Subtables_Pair:
		for i in 0 ..< read_fonts.subtables_len(&s) {
			subtable, err := read_fonts.subtables_get(&s, i)
			testing.expect(t, err == nil)
			#partial switch &table in subtable {
			case read_fonts.Pair_Pos_Format1:
				seconds := make([dynamic]u32, context.temp_allocator)
				sets := read_fonts.pair_pos_format1_pair_sets(&table)
				for j in 0 ..< min(read_fonts.array_of_offsets_len(&sets), 64) {
					set, set_err := read_fonts.array_of_offsets_get(&sets, j)
					testing.expect(t, set_err == nil)
					records := read_fonts.pair_set_pair_value_records(&set)
					for k in 0 ..< min(records.len, 8) {
						record, record_err := read_fonts.computed_array_get(&records, k)
						testing.expect(t, record_err == nil)
						glyph := read_fonts.pair_value_record_second_glyph(record)
						append(&seconds, u32(glyph))
					}
				}
				subs: [2]Gpos_Sub
				has_kern: bool
				pairs_err, kern_err: Exhausted
				subs[0], pairs_err = pair_pos1_make(&table, &runs.budget)
				subs[1], has_kern, kern_err = pair_kern1_make(&table, &runs.budget)
				if !has_kern {
					subs[1] = nil
				}
				testing.expect(t, pairs_err == .None && kern_err == .None)
				coverage := gpos_coverage(read_fonts.pair_pos_format1_coverage(&table))
				gpos_lookup_run(t, runs, coverage, seconds[:], nil, ..subs[:])
			case read_fonts.Pair_Pos_Format2:
				pairs := class_pairs_make(&table)
				subs: [2]Gpos_Sub
				made: [2]bool
				pairs_err, kern_err: Exhausted
				subs[0], made[0], pairs_err = pair_pos2_make(&pairs, true, &runs.budget)
				subs[1], made[1], kern_err = pair_kern2_make(&pairs, true, &runs.budget)
				for &sub, j in subs {
					if !made[j] {
						sub = nil
					}
				}
				testing.expect(t, pairs_err == .None && kern_err == .None)
				coverage := gpos_coverage(read_fonts.pair_pos_format2_coverage(&table))
				seconds := gpos_class_pool(read_fonts.pair_pos_format2_class_def2(&table))
				gpos_lookup_run(t, runs, coverage, seconds, nil, ..subs[:])
			}
		}
		return "pair", true
	case read_fonts.Position_Subtables_Cursive:
		for i in 0 ..< read_fonts.subtables_len(&s) {
			subtable, err := read_fonts.subtables_get(&s, i)
			testing.expect(t, err == nil)
			if table, narrow := &subtable.(read_fonts.Cursive_Pos_Format1); narrow {
				sub, made := cursive_pos1_make(table)
				testing.expect(t, made)
				gpos_lookup_run(t, runs, gpos_coverage(read_fonts.cursive_pos_format1_coverage(table)), nil, nil, sub)
			}
		}
		return "cursive", true
	case read_fonts.Position_Subtables_Mark_To_Base:
		for i in 0 ..< read_fonts.subtables_len(&s) {
			subtable, err := read_fonts.subtables_get(&s, i)
			testing.expect(t, err == nil)
			if table, narrow := &subtable.(read_fonts.Mark_Base_Pos_Format1); narrow {
				sub, _ := mark_base_pos1_make(table)
				coverage := gpos_coverage(read_fonts.mark_base_pos_format1_mark_coverage(table))
				bases := gpos_coverage(read_fonts.mark_base_pos_format1_base_coverage(table))
				gpos_lookup_run(t, runs, coverage, gpos_coverage_pool(bases), [2]u16{8, 2}, sub)
			}
		}
		return "base", true
	case read_fonts.Position_Subtables_Mark_To_Lig:
		for i in 0 ..< read_fonts.subtables_len(&s) {
			subtable, err := read_fonts.subtables_get(&s, i)
			testing.expect(t, err == nil)
			if table, narrow := &subtable.(read_fonts.Mark_Lig_Pos_Format1); narrow {
				sub, _ := mark_lig_pos1_make(table)
				coverage := gpos_coverage(read_fonts.mark_lig_pos_format1_mark_coverage(table))
				ligatures := gpos_coverage(read_fonts.mark_lig_pos_format1_ligature_coverage(table))
				gpos_lookup_run(t, runs, coverage, gpos_coverage_pool(ligatures), [2]u16{8, 4}, sub)
			}
		}
		return "lig", true
	case read_fonts.Position_Subtables_Mark_To_Mark:
		for i in 0 ..< read_fonts.subtables_len(&s) {
			subtable, err := read_fonts.subtables_get(&s, i)
			testing.expect(t, err == nil)
			if table, narrow := &subtable.(read_fonts.Mark_Mark_Pos_Format1); narrow {
				sub, _ := mark_mark_pos1_make(table)
				coverage := gpos_coverage(read_fonts.mark_mark_pos_format1_mark1_coverage(table))
				marks := gpos_coverage(read_fonts.mark_mark_pos_format1_mark2_coverage(table))
				gpos_lookup_run(t, runs, coverage, gpos_coverage_pool(marks), [2]u16{8, 8}, sub)
			}
		}
		return "mark", true
	}
	return "", false
}

// The rows of a font: one for each of its GPOS lookups but the contextual ones.
gpos_font_rows :: proc(t: ^testing.T, name: string, data: []u8, index: u32) -> [][]string {
	context.allocator = context.temp_allocator
	font, font_err := read_fonts.font_ref_from_index(data, index)
	testing.expectf(t, font_err == nil, "%s: not a font", name)
	gpos, gpos_err := read_fonts.table_provider_gpos(&font)
	testing.expectf(t, gpos_err == nil, "%s: no GPOS", name)
	store: read_fonts.Item_Variation_Store
	has_store := false
	if gdef, gdef_err := read_fonts.table_provider_gdef(&font); gdef_err == nil {
		store_err: read_fonts.Read_Error
		store, store_err, has_store = read_fonts.gdef_item_var_store(&gdef)
		has_store &&= store_err == nil
	}
	coords: [4]font_types.F2_Dot14
	for bits, i in ([4]i16{0x2000, -0x1000, 0x3000, 0x0800}) {
		coords[i] = font_types.F2_Dot14(bits)
	}
	rng := Xor_Shift{0x5eed_0903_0001}
	rows := make([dynamic][]string)
	list, list_err := read_fonts.gpos_lookup_list(&gpos)
	testing.expectf(t, list_err == nil, "%s: no lookup list", name)
	lookups := read_fonts.selected_lookup_list_lookups(&list, read_fonts.Position_Lookup)
	for number in 0 ..< read_fonts.layout_offset_array_len(&lookups) {
		lookup, lookup_err := read_fonts.layout_offset_array_get(&lookups, number)
		testing.expectf(t, lookup_err == nil, "%s: lookup %d", name, number)
		runs := Gpos_Lookup_Runs {
			rng         = &rng,
			ot          = {
				gpos_ot_data(&store if has_store else nil, nil),
				gpos_ot_data(&store if has_store else nil, coords[:]),
			},
			lookup_flag = u16(read_fonts.position_lookup_lookup_flag(&lookup)),
			budget      = budget_make(1 << 40, 1 << 40),
			hash        = FNV_OFFSET,
		}
		kind := gpos_lookup_row(t, &runs, &lookup) or_continue
		row := make([]string, 6)
		row[0] = name
		row[1] = fmt.aprint(number)
		row[2] = kind
		row[3] = fmt.aprint(runs.steps)
		row[4] = fmt.aprint(runs.applied)
		row[5] = fmt.aprintf("%016x", runs.hash)
		append(&rows, row)
	}
	return rows[:]
}

@(test)
port__ot__lookup__gpos__golden_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	rows := golden_table(t, "ot-lookup-03/fonts.tsv", 6)
	entries_data: []u8
	defer delete(entries_data)
	entries, _ := golden_fonts(t, &entries_data)
	for start := 0; start < len(rows); {
		name := rows[start][0]
		end := start
		for end < len(rows) && rows[end][0] == name {
			end += 1
		}
		want := rows[start:end]
		start = end
		entry, known := entries[name]
		if !testing.expectf(t, known, "fonts.tsv has no %s", name) {
			continue
		}
		data := golden_read_font(t, entry) or_continue
		defer delete(data)
		got := gpos_font_rows(t, name, data, entry.index)
		if golden_has_digest(want[0]) {
			// Of the rows without the font, each with its line feed.
			b := strings.builder_make(context.temp_allocator)
			for row in got {
				strings.write_string(&b, strings.join(row[1:], "\t", context.temp_allocator))
				strings.write_byte(&b, '\n')
			}
			golden_expect_rest(t, "ot-lookup-03/fonts.tsv", want[0], 1, strings.to_string(b))
			continue
		}
		testing.expectf(t, len(got) == len(want), "%s: %d lookups, want %d", name, len(got), len(want))
		for i in 0 ..< min(len(got), len(want)) {
			testing.expectf(t, slice.equal(got[i], want[i]), "got %v, want %v", got[i], want[i])
		}
	}
}

// Arabic fallbacks

@(test)
port__ot__shaper__arabic_fallback__tests__serializes_single_substitution_lookup :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, ok := serialize_single_lookup({{3, 8}, {7, 9}}, LOOKUP_FLAGS_IGNORE_MARKS)
	testing.expect(t, ok)
	//odinfmt: disable
	want := [?]u8 {
		0, 1, 0, 8, 0, 1, 0, 8, // Lookup
		0, 2, 0, 10, 0, 2, 0, 8, 0, 9, // SingleSubstFormat2
		0, 1, 0, 2, 0, 3, 0, 7, // CoverageFormat1
	}
	//odinfmt: enable
	testing.expectf(t, slice.equal(data[:], want[:]), "got %v", data)
	lookup, cached := cache_synthesized_subst(data)
	defer shared_lookup_destroy(&lookup)
	testing.expect(t, cached)
}

@(test)
port__ot__shaper__arabic_fallback__tests__serializes_ligature_substitution_lookup :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, ok := serialize_ligature_lookup(
		[]Ligature_Table_Entry(2){{{3, 4}, 9}, {{3, 5}, 10}, {{7, 8}, 11}},
		LOOKUP_FLAGS_IGNORE_MARKS,
	)
	testing.expect(t, ok)
	lookup, cached := cache_synthesized_subst(data)
	defer shared_lookup_destroy(&lookup)
	testing.expect(t, cached)
}

@(test)
port__ot__shaper__arabic_fallback__tests__win1256_tables_are_sorted :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The lookups are serialized from these tables as they are.
	for mappings in ([?][][2]u16{win1256_init_mappings[:], win1256_medi_mappings[:], win1256_fina_mappings[:]}) {
		for i in 1 ..< len(mappings) {
			testing.expect(t, mappings[i - 1][0] <= mappings[i][0])
		}
	}
	for ligatures in ([?][]Ligature_Table_Entry(2){win1256_lam_alef_ligatures[:], win1256_shadda_ligatures[:]}) {
		for i in 1 ..< len(ligatures) {
			testing.expect(t, ligatures[i - 1].components[0] <= ligatures[i].components[0])
		}
	}
}

@(test)
port__ot__shaper__arabic_fallback__tests__serializes_win1256_fallback_lookups :: proc(t: ^testing.T) {
	testkit.begin(t)
	single, single_ok := serialize_single_lookup(win1256_medi_mappings[:], LOOKUP_FLAGS_IGNORE_MARKS)
	testing.expect(t, single_ok)
	single_lookup, single_cached := cache_synthesized_subst(single)
	defer shared_lookup_destroy(&single_lookup)
	testing.expect(t, single_cached)

	ligature, ligature_ok := serialize_ligature_lookup(win1256_lam_alef_ligatures[:], LOOKUP_FLAGS_IGNORE_MARKS)
	testing.expect(t, ligature_ok)
	ligature_lookup, ligature_cached := cache_synthesized_subst(ligature)
	defer shared_lookup_destroy(&ligature_lookup)
	testing.expect(t, ligature_cached)
}

// The Arabic shaper, golden (testdata/shaper-01/README.md)

@(test)
port__ot__shaper__arabic_table__golden_joining_types :: proc(t: ^testing.T) {
	testkit.begin(t)
	runs := make([dynamic][3]u32, context.temp_allocator)
	for row in golden_table(t, "shaper-01/tables.tsv", 4) {
		if row[0] == "joining" {
			append(&runs, [3]u32{parse_hex(t, row[1]), u32(golden_int(t, row[2])), u32(golden_int(t, row[3]))})
		}
	}
	testing.expect(t, len(runs) > 100)
	for run, i in runs {
		end := runs[i + 1][0] if i + 1 < len(runs) else 0x11_0010
		for u in run[0] ..< end {
			type := u32(joining_type(u))
			resolved := u32(get_joining_type(u, general_category_for(u)))
			if type != run[1] || resolved != run[2] {
				testing.expectf(t, false, "U+%04X: got %d %d, want %v", u, type, resolved, run)
				break
			}
		}
	}
	testing.expect_value(t, joining_type(max(u32)), Arabic_Joining_Type.X)
}

@(test)
port__ot__shaper__arabic_pua__golden_maps :: proc(t: ^testing.T) {
	testkit.begin(t)
	maps := make(map[u32][2]u16, context.temp_allocator)
	for row in golden_table(t, "shaper-01/tables.tsv", 4) {
		if row[0] == "pua" {
			maps[parse_hex(t, row[1])] = {u16(parse_hex(t, row[2])), u16(parse_hex(t, row[3]))}
		}
	}
	testing.expect(t, len(maps) > 100)
	for u in u32(0) ..< 0x1_0100 {
		got := [2]u16{arabic_pua_simp_map(int(u)), arabic_pua_trad_map(int(u))}
		testing.expectf(t, got == maps[u], "U+%04X: got %x, want %x", u, got, maps[u])
	}
	testing.expect_value(t, arabic_pua_simp_map(int(max(u32))), 0)
	testing.expect_value(t, arabic_pua_trad_map(int(max(u32))), 0)
}

// The ligatures of a serialize.tsv row, `first+second:ligature` each.
golden_ligatures :: proc(t: ^testing.T, field: string, $N: int) -> []Ligature_Table_Entry(N) {
	ligatures := make([dynamic]Ligature_Table_Entry(N), context.temp_allocator)
	for item in strings.fields(field, context.temp_allocator) {
		colon := strings.index_byte(item, ':')
		entry: Ligature_Table_Entry(N)
		components := strings.split(item[:colon], "+", context.temp_allocator)
		if !testing.expect_value(t, len(components), N) {
			continue
		}
		for component, i in components {
			entry.components[i] = u16(golden_int(t, component))
		}
		entry.ligature = u16(golden_int(t, item[colon + 1:]))
		append(&ligatures, entry)
	}
	return ligatures[:]
}

// `count` ligatures, `per_set` for each first component.
many_ligatures :: proc(count: int, per_set: int, $N: int) -> []Ligature_Table_Entry(N) {
	ligatures := make([]Ligature_Table_Entry(N), count, context.temp_allocator)
	for &entry, i in ligatures {
		entry.components[0] = u16(i / per_set)
		for &component, n in entry.components[1:] {
			component = u16(i + 1 + n)
		}
		entry.ligature = u16(i)
	}
	return ligatures
}

@(test)
port__ot__shaper__arabic_fallback__golden_serializations :: proc(t: ^testing.T) {
	testkit.begin(t)
	for row, i in golden_table(t, "shaper-01/serialize.tsv", 4) {
		flags := u16(golden_int(t, row[1]))
		many := strings.has_suffix(row[0], "_many")
		count, per_set: int
		if many {
			numbers := golden_ints(t, row[2], 2)
			count, per_set = int(numbers[0]), int(numbers[1])
		}
		data: [dynamic]u8
		ok: bool
		switch row[0] {
		case "single":
			mappings := make([dynamic][2]u16, context.temp_allocator)
			for item in strings.fields(row[2], context.temp_allocator) {
				colon := strings.index_byte(item, ':')
				append(&mappings, [2]u16{u16(golden_int(t, item[:colon])), u16(golden_int(t, item[colon + 1:]))})
			}
			data, ok = serialize_single_lookup(mappings[:], flags)
		case "ligature2":
			data, ok = serialize_ligature_lookup(golden_ligatures(t, row[2], 2), flags)
		case "ligature3":
			data, ok = serialize_ligature_lookup(golden_ligatures(t, row[2], 3), flags)
		case "single_many":
			mappings := make([][2]u16, count, context.temp_allocator)
			for &mapping, n in mappings {
				mapping = {u16(n), u16(n ~ 1)}
			}
			data, ok = serialize_single_lookup(mappings, flags)
		case "ligature2_many":
			data, ok = serialize_ligature_lookup(many_ligatures(count, per_set, 2), flags)
		case "ligature3_many":
			data, ok = serialize_ligature_lookup(many_ligatures(count, per_set, 3), flags)
		case:
			testing.expectf(t, false, "row %d: %s", i, row[0])
		}
		got := "-"
		if ok && many {
			hash := FNV_OFFSET
			for byte in data {
				hash = (hash ~ u64(byte)) * FNV_PRIME
			}
			got = fmt.tprintf("%d %016x", len(data), hash)
		} else if ok {
			got = golden_hex(data[:])
		}
		testing.expectf(t, got == row[3], "row %d, %s of %s: got %s, want %s", i, row[0], row[2], got, row[3])
		if ok {
			delete(data)
		}
	}
}

// The corpus' fonts, those of shaper-01/fonts.tsv and the built ones of
// shaper-01/synthetic.tsv. Free it with `font_cache_destroy`.
arabic_font_cache_make :: proc(t: ^testing.T) -> Font_Cache {
	fonts := font_cache_make(t)
	for row in golden_table(t, "shaper-01/fonts.tsv", 6) {
		fonts.entries[row[0]] = Golden_Font {
			name   = row[0],
			source = row[1],
			dir    = row[2],
			path   = row[3],
			index  = u32(golden_int(t, row[4])),
			sha256 = row[5],
		}
	}
	for row in golden_table(t, "shaper-01/synthetic.tsv", 2) {
		bytes := slice.clone_to_dynamic(golden_bytes(t, row[1]))
		font, made := read_fonts.font_make(read_fonts.source_from_blob(read_fonts.blob_from_dynamic(bytes)), 0)
		if testing.expectf(t, made, "%s: not a font", row[0]) {
			fonts.loaded[row[0]] = {new_clone(font)}
		}
	}
	return fonts
}

// The lookups of a fallback plan as plans.tsv has them.
fallback_text :: proc(plan: ^Fallback_Plan) -> string {
	b := strings.builder_make(context.temp_allocator)
	for &lookup, i in plan.lookups {
		if i > 0 {
			strings.write_byte(&b, ' ')
		}
		cached := &lookup.lookup.lookup
		fmt.sbprintf(&b, "%x:%x", lookup.mask, cached.props)
		for digest in ([?]^Set_Digest{&cached.digest, &cached.digest_second}) {
			fmt.sbprintf(&b, ":%d/%d/%d", digest.masks[0], digest.masks[1], digest.masks[2])
		}
	}
	return strings.to_string(b)
}

@(test)
port__ot__shaper__arabic__golden_plans :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := arabic_font_cache_make(t)
	defer font_cache_destroy(&fonts)
	for row in golden_table(t, "shaper-01/plans.tsv", 6) {
		font := font_cache_get(t, &fonts, row[0])
		if font == nil {
			continue
		}
		plan := shape_plan_make(font, .Right_To_Left, golden_script(row[1]), nil, nil)
		defer shape_plan_destroy(&plan)
		p, has_data := shape_plan_data(&plan, Arabic_Shape_Plan)
		if !testing.expectf(t, has_data, "%s %s: the plan is not the Arabic shaper's", row[0], row[1]) {
			continue
		}
		shaper_font := shaper_font_make(font)
		fallback, ok := fallback_plan_make(&plan, &shaper_font)
		defer fallback_plan_destroy(&fallback)
		got := [?]string {
			fmt.tprintf("%s %r %r", masks_text(p.mask_array[:]), bit(p.do_fallback), bit(p.has_stch)),
			stages_text(&plan),
			fmt.tprintf("%r", bit(is_win1256_font(&shaper_font))),
			fallback_text(&fallback) if ok else "-",
		}
		golden_expect_rest(t, "shaper-01/plans.tsv", row, 2, strings.join(got[:], "\t", context.temp_allocator))
	}
}

@(test)
port__ot__shaper__arabic__golden_joining :: proc(t: ^testing.T) {
	testkit.begin(t)
	for row, i in golden_table(t, "shaper-01/joining.tsv", 6) {
		buffer := buffer_make()
		defer buffer_destroy(&buffer)
		if row[1][0] == '1' {
			buffer.flags += {.Produce_Unsafe_To_Concat}
		}
		if row[1][1] == '1' {
			buffer.flags += {.Produce_Safe_To_Insert_Tatweel}
		}
		for field, side in row[2:4] {
			codepoints := golden_codepoints(t, field)
			copy(buffer.context_[side][:], codepoints)
			buffer.context_len[side] = len(codepoints)
		}
		reorder_set(t, &buffer, row[4])
		buffer_allocate_unicode_vars(&buffer)
		buffer_allocate_var(&buffer, GLYPH_INFO_ARABIC_SHAPING_ACTION_VAR)
		// A bit for each action, so that the masks tell which a glyph has.
		arabic_plan := Arabic_Shape_Plan {
			mask_array = {0x10, 0x20, 0x40, 0x80, 0x1000, 0x2000, 0x4000, 0},
		}
		setup_masks_inner(&arabic_plan, golden_maybe_script(t, row[0]), &buffer)
		testing.expectf(t, buffer.successful, "row %d failed", i)
		got := reorder_text(&buffer)
		testing.expectf(t, got == row[5], "row %d, %s: got %s, want %s", i, row[4], got, row[5])
	}
}

@(test)
port__ot__shaper__arabic__golden_reordering :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The hook reads nothing of the plan.
	plan: Shape_Plan
	for row, i in golden_table(t, "shaper-01/reorder.tsv", 3) {
		buffer := buffer_make()
		defer buffer_destroy(&buffer)
		reorder_set(t, &buffer, row[1])
		buffer_allocate_unicode_vars(&buffer)
		range := golden_ints(t, row[0], 2)
		arabic_shaper.reorder_marks(&plan, &buffer, int(range[0]), int(range[1]))
		testing.expectf(t, buffer.successful, "row %d failed", i)
		got := reorder_text(&buffer)
		testing.expectf(t, got == row[2], "row %d, %s of %s: got %s, want %s", i, row[0], row[1], got, row[2])
	}
}

@(test)
port__ot__shaper__arabic__golden_stretching :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := arabic_font_cache_make(t)
	defer font_cache_destroy(&fonts)
	font := font_cache_get(t, &fonts, "arab-stch")
	if font == nil {
		return
	}
	data: []u8
	defer delete(data)
	rows, _ := golden_rows(t, "shaper-01/stretch.tsv", &data)
	counts: [2]int
	for row, i in rows {
		buffer := buffer_make()
		defer buffer_destroy(&buffer)
		buffer_allocate_unicode_vars(&buffer)
		buffer_allocate_gsubgpos_vars(&buffer)
		buffer_allocate_var(&buffer, GLYPH_INFO_ARABIC_SHAPING_ACTION_VAR)
		arabic_plan: Arabic_Shape_Plan
		plan := Shape_Plan {
			data = support.erased_borrow(&arabic_plan),
		}
		if row[0] == "record" {
			if !testing.expect_value(t, len(row), 4) {
				continue
			}
			counts[0] += 1
			shaper_font := shaper_font_make(font)
			arabic_plan.has_stch = row[1] == "1"
			reorder_set(t, &buffer, row[2])
			added, ok := record_stch(&plan, &shaper_font, &buffer)
			testing.expect(t, ok && !added)
			got := reorder_text(&buffer)
			testing.expectf(t, got == row[3], "row %d of %s: got %s, want %s", i, row[2], got, row[3])
			continue
		}
		if !testing.expect_value(t, row[0], "stretch") || !testing.expect_value(t, len(row), 7) {
			continue
		}
		counts[1] += 1
		params := strings.fields(row[1], context.temp_allocator)
		shaper_font := shaper_font_with_scale(shaper_font_make(font), i32(golden_int(t, params[0])))
		buffer.direction = golden_direction(t, params[1])
		buffer.max_len = golden_int(t, params[2])
		reorder_set(t, &buffer, row[2])
		clear(&buffer.pos)
		append(&buffer.pos, ..parse_positions(t, row[3]))
		buffer.have_positions = true
		arabic_shaper.postprocess_glyphs(&plan, &shaper_font, &buffer)
		testing.expectf(t, buffer.successful == (row[4] == "1"), "row %d: successful %v", i, buffer.successful)
		got := reorder_text(&buffer)
		testing.expectf(t, got == row[5], "row %d of %s: got %s, want %s", i, row[2], got, row[5])
		positions := positions_text(buffer.pos[:buffer.len])
		testing.expectf(t, positions == row[6], "row %d of %s: got %s, want %s", i, row[2], positions, row[6])
	}
	testing.expect_value(t, counts, [2]int{40, 220})
}

@(test)
port__ot__shaper__arabic__golden_fallback_shaping :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := arabic_font_cache_make(t)
	defer font_cache_destroy(&fonts)
	rows := golden_table(t, "shaper-01/fallback.tsv", 5)
	plan: Shape_Plan
	defer shape_plan_destroy(&plan)
	for row, i in rows {
		font := font_cache_get(t, &fonts, row[0])
		if font == nil {
			continue
		}
		// One plan for all rows of a font, which builds its fallback once.
		if i == 0 || rows[i - 1][0] != row[0] || rows[i - 1][1] != row[1] {
			shape_plan_destroy(&plan)
			plan = shape_plan_make(font, .Right_To_Left, golden_script(row[1]), nil, nil)
		}
		shaper_font := shaper_font_make(font)
		buffer := buffer_make()
		defer buffer_destroy(&buffer)
		reorder_set(t, &buffer, golden_map_characters(t, &shaper_font, row[2]))
		resize(&buffer.pos, len(buffer.info))
		buffer_allocate_unicode_vars(&buffer)
		buffer_allocate_gsubgpos_vars(&buffer)
		buffer_update_digest(&buffer)
		added, ok := arabic_fallback_shape(&plan, &shaper_font, &buffer)
		testing.expectf(t, ok && buffer.successful, "row %d failed", i)
		got := fmt.tprintf("%r\t%s", bit(added), reorder_text(&buffer))
		golden_expect_rest(t, "shaper-01/fallback.tsv", row, 3, got)
	}
}

// The sets of shaper-01/shape_random.tsv for a script.
arabic_random :: proc(t: ^testing.T, script: string, count: int) {
	fonts := arabic_font_cache_make(t)
	defer font_cache_destroy(&fonts)
	buffer := buffer_make()
	defer buffer_destroy(&buffer)
	rows := 0
	for row in golden_table(t, "shaper-01/shape_random.tsv", 10) {
		if row[3] != script {
			continue
		}
		rows += 1
		font := font_cache_get(t, &fonts, row[1])
		if font == nil {
			continue
		}
		shaper_font := shaper_font_with_scale(shaper_font_make(font), SDF_FONT_SIZE * 64)
		rng := Xor_Shift{u64(golden_int(t, row[5]))}
		ranges := make([dynamic][2]u32, context.temp_allocator)
		for r in strings.split(row[6], ",", context.temp_allocator) {
			dash := strings.index_byte(r, '-')
			append(&ranges, [2]u32{parse_hex(t, r[:dash]), parse_hex(t, r[dash + 1:])})
		}
		max_len, runs_per_chunk := u64(golden_int(t, row[7])), golden_int(t, row[8])
		for want, chunk in strings.fields(row[9], context.temp_allocator) {
			hash := FNV_OFFSET
			for _ in 0 ..< runs_per_chunk {
				text := random_run(ranges[:], max_len, &rng)
				hash_run(&hash, golden_shape(t, font, &shaper_font, &buffer, text, row[2], row[3], row[4]))
			}
			got := fmt.tprintf("%016x", hash)
			testing.expectf(
				t,
				got == want,
				"%s chunk %d: hash %s, want %s (dump with the oracle's dump-random)",
				row[0],
				chunk,
				got,
				want,
			)
		}
	}
	testing.expect_value(t, rows, count)
}

@(test)
port__ot__shaper__arabic__golden_random :: proc(t: ^testing.T) {
	testkit.begin(t)
	arabic_random(t, "Arab", 25)
}

@(test)
port__ot__shaper__arabic__golden_random_syriac :: proc(t: ^testing.T) {
	testkit.begin(t)
	arabic_random(t, "Syrc", 6)
}

// Mongolian joins as Arabic does, but its shaper is the Universal Shaping
// Engine's.
@(test)
port__ot__shaper__arabic__golden_random_mongolian :: proc(t: ^testing.T) {
	testkit.begin(t)
	arabic_random(t, "Mong", 2)
}

// The Universal Shaping Engine (testdata/shaper-04/README.md)

@(test)
port__ot__shaper__use___tests__symbol_clusters_reorder_prebase_marks :: proc(t: ^testing.T) {
	testkit.begin(t)
	for base in ([?]u8{USE_CATEGORY_O, USE_CATEGORY_GB, USE_CATEGORY_SB}) {
		for mark in ([?]u8{USE_CATEGORY_V_PRE, USE_CATEGORY_VM_PRE}) {
			buffer := buffer_make()
			defer buffer_destroy(&buffer)
			buffer_push(&buffer, 0x111CD, 0)
			buffer_push(&buffer, 0x111CE, 4)
			glyph_info_set_use_category(&buffer.info[0], base)
			glyph_info_set_use_category(&buffer.info[1], mark)
			find_syllables(&buffer)
			want: Use_Machine_Syllable_Type = .Standard_Cluster if base == USE_CATEGORY_GB else .Symbol_Cluster
			testing.expect_value(t, glyph_info_syllable(&buffer.info[0]) & 0x0F, u8(want))
			reorder_syllable_use(0, 2, &buffer)
			testing.expect_value(t, buffer.info[0].glyph_id, 0x111CE)
			testing.expect_value(t, buffer.info[1].glyph_id, 0x111CD)
			testing.expect_value(t, buffer.info[0].cluster, 0)
			testing.expect_value(t, buffer.info[1].cluster, 0)
		}
	}
}

@(test)
port__ot__shaper__use_table__golden_categories :: proc(t: ^testing.T) {
	testkit.begin(t)
	rows := golden_table(t, "shaper-04/categories.tsv", 2)
	testing.expect(t, len(rows) > 1000)
	for row, i in rows {
		first := golden_int(t, row[0], 16)
		end := golden_int(t, rows[i + 1][0], 16) if i + 1 < len(rows) else 0x12_0000
		want := u8(golden_int(t, row[1]))
		for u in first ..< end {
			if got := use_get_category(u); got != want {
				testing.expectf(t, false, "U+%04X: got %d, want %d", u, got, want)
				break
			}
		}
	}
	// Past the last code point.
	testing.expect_value(t, use_get_category(int(max(u32))), USE_CATEGORY_O)
}

// A glyph of machine.tsv: its category, and whether its character is a mark.
Use_Golden_Glyph :: struct {
	category: u8,
	mark:     bool,
}

use_golden_run :: proc(t: ^testing.T, field: string) -> [dynamic]Use_Golden_Glyph {
	run := make([dynamic]Use_Golden_Glyph, context.temp_allocator)
	if field != "-" {
		for text in strings.split(field, " ", context.temp_allocator) {
			mark := strings.has_suffix(text, "m")
			append(&run, Use_Golden_Glyph{u8(golden_int(t, strings.trim_suffix(text, "m"))), mark})
		}
	}
	return run
}

// A buffer of `text` with its Unicode properties set. Free it with
// `buffer_destroy`.
use_golden_buffer :: proc(script: Maybe(Script), text: []u32) -> Buffer {
	buffer := buffer_make()
	buffer.script = script
	buffer.direction = .Left_To_Right
	for u, cluster in text {
		buffer_push(&buffer, u, u32(cluster))
	}
	buffer_allocate_unicode_vars(&buffer)
	for &info in buffer.info {
		glyph_info_init_unicode_props(&info, &buffer.scratch_flags)
	}
	return buffer
}

// Runs the machine as machine.tsv has its result.
use_machine_text :: proc(run: []Use_Golden_Glyph) -> string {
	text := make([]u32, len(run), context.temp_allocator)
	for glyph, i in run {
		text[i] = 0x0300 if glyph.mark else 0x0061
	}
	buffer := use_golden_buffer(SCRIPT_JAVANESE, text)
	defer buffer_destroy(&buffer)
	for glyph, i in run {
		glyph_info_set_use_category(&buffer.info[i], glyph.category)
		// A glyph no syllable has keeps the syllable it has.
		glyph_info_set_syllable(&buffer.info[i], 0xFF)
	}
	b := strings.builder_make(context.temp_allocator)
	if !find_syllables(&buffer) {
		strings.write_byte(&b, '?')
	}
	for &info in buffer.info {
		fmt.sbprintf(&b, "%02x", glyph_info_syllable(&info))
	}
	if len(run) == 0 {
		strings.write_byte(&b, '-')
	}
	if .Has_Broken_Syllable in buffer.scratch_flags {
		strings.write_byte(&b, '!')
	}
	return strings.to_string(b)
}

@(test)
port__ot__shaper__use_machine__golden_syllables :: proc(t: ^testing.T) {
	testkit.begin(t)
	check :: proc(t: ^testing.T, run: []Use_Golden_Glyph, want: string) {
		got := use_machine_text(run)
		testing.expectf(t, got == want, "%v: got %s, want %s", run, got, want)
	}
	next: [dynamic]Use_Golden_Glyph
	states, random := 0, 0
	for row in golden_table(t, "shaper-04/machine.tsv", 3) {
		run := use_golden_run(t, row[1])
		switch row[0] {
		case "next":
			next = run
		case "random":
			random += 1
			check(t, run[:], row[2])
		case "state":
			states += 1
			results := strings.split(row[2], " ", context.temp_allocator)
			if !testing.expect_value(t, len(results), len(next) + 1) {
				continue
			}
			check(t, run[:], results[0])
			for glyph, i in next {
				append(&run, glyph)
				check(t, run[:], results[i + 1])
				pop(&run)
			}
		case:
			testing.expectf(t, false, "machine.tsv: %s", row[0])
		}
	}
	testing.expect_value(t, states, 127)
	testing.expect_value(t, random, 600)
}

@(test)
port__ot__shaper__vowel_constraints__golden_dotted_circles :: proc(t: ^testing.T) {
	testkit.begin(t)
	pair_rows, text_rows := 0, 0
	for row in golden_table(t, "shaper-04/vowels.tsv", 5) {
		script := golden_maybe_script(t, row[1])
		if row[0] == "text" {
			text_rows += 1
			buffer := use_golden_buffer(script, golden_codepoints(t, row[3]))
			defer buffer_destroy(&buffer)
			if row[2] == "1" {
				buffer.flags += {.Do_Not_Insert_Dotted_Circle}
			}
			preprocess_text_vowel_constraints(&buffer)
			testing.expect(t, buffer.successful)
			got := reorder_text(&buffer)
			testing.expectf(t, got == row[4], "%s %s: got %s, want %s", row[1], row[3], got, row[4])
			continue
		}
		testing.expect_value(t, row[0], "pairs")
		pair_rows += 1
		split := make(map[[2]u32]bool, context.temp_allocator)
		if row[4] != "-" {
			for pair in strings.split(row[4], " ", context.temp_allocator) {
				plus := strings.index_byte(pair, '+')
				split[{parse_hex(t, pair[:plus]), parse_hex(t, pair[plus + 1:])}] = true
			}
		}
		block := parse_hex(t, row[2])
		buffer := buffer_make()
		defer buffer_destroy(&buffer)
		for a in block ..< block + 0x80 {
			for b in block ..< block + 0x80 {
				buffer_clear(&buffer)
				buffer.script = script
				buffer_push(&buffer, a, 0)
				buffer_push(&buffer, b, 1)
				preprocess_text_vowel_constraints(&buffer)
				got := [3]u32{buffer.info[0].glyph_id, buffer.info[1].glyph_id, 0}
				if buffer.len == 3 {
					got[2] = buffer.info[2].glyph_id
				}
				want := [3]u32{a, 0x25CC, b} if split[{a, b}] else [3]u32{a, b, 0}
				testing.expectf(t, got == want, "%s %x %x: got %x, want %x", row[1], a, b, got, want)
			}
		}
	}
	testing.expect_value(t, pair_rows, 18)
	testing.expect_value(t, text_rows, 18 * 24)
}

// The corpus' fonts and those of shaper-04/fonts.tsv. Free it with
// `font_cache_destroy`.
use_font_cache_make :: proc(t: ^testing.T) -> Font_Cache {
	fonts := font_cache_make(t)
	for row in golden_table(t, "shaper-04/fonts.tsv", 6) {
		fonts.entries[row[0]] = Golden_Font {
			name   = row[0],
			source = row[1],
			dir    = row[2],
			path   = row[3],
			index  = u32(golden_int(t, row[4])),
			sha256 = row[5],
		}
	}
	return fonts
}

@(test)
port__ot__shaper__use___golden_plans :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := use_font_cache_make(t)
	defer font_cache_destroy(&fonts)
	for row in golden_table(t, "shaper-04/plans.tsv", 5) {
		font := font_cache_get(t, &fonts, row[0])
		if font == nil {
			continue
		}
		plan := shape_plan_make(font, .Left_To_Right, golden_maybe_script(t, row[1]), nil, nil)
		defer shape_plan_destroy(&plan)
		got := [3]string{"-", "-", "-"}
		if p, ok := shape_plan_data(&plan, Universal_Shape_Plan); ok {
			got[0] = fmt.tprintf("%x", p.rphf_mask)
			if arabic, has_arabic := &p.arabic_plan.?; has_arabic {
				got[1] = fmt.tprintf(
					"%s %r %r",
					masks_text(arabic.mask_array[:]),
					bit(arabic.do_fallback),
					bit(arabic.has_stch),
				)
			}
			got[2] = stages_text(&plan)
		}
		golden_expect_rest(t, "shaper-04/plans.tsv", row, 2, strings.join(got[:], "\t", context.temp_allocator))
	}
}

@(test)
port__ot__shaper__use___golden_compositions :: proc(t: ^testing.T) {
	testkit.begin(t)
	pairs := make(map[[2]u32]u32, context.temp_allocator)
	for row in golden_table(t, "shaper-04/compose.tsv", 3) {
		pairs[{parse_hex(t, row[0]), parse_hex(t, row[1])}] = parse_hex(t, row[2])
	}
	found := 0
	check_pair :: proc(t: ^testing.T, pairs: map[[2]u32]u32, found: ^int, a, b: u32) {
		// The hook reads nothing of its context.
		ctx: Normalize_Context
		ab, composed := universal_shaper.compose(&ctx, a, b)
		want, composes := pairs[{a, b}]
		found^ += int(composes)
		testing.expectf(
			t,
			composed == composes && (!composed || ab == want),
			"compose %x %x: got %x %v, want %x %v",
			a,
			b,
			ab,
			composed,
			want,
			composes,
		)
	}
	for a in u32(0x40) ..< 0x180 {
		for b in u32(0x300) ..< 0x330 {
			check_pair(t, pairs, &found, a, b)
		}
	}
	blocks := [?]u32 {
		0x0900,
		0x0980,
		0x0B00,
		0x0B80,
		0x0C00,
		0x0C80,
		0x0D00,
		0x0D80,
		0x1000,
		0x1B00,
		0x11080,
		0x11100,
		0x11300,
		0x11380,
		0x11480,
		0x11580,
		0x11900,
		0x16100,
		0x16D00,
	}
	for block in blocks {
		for a in block ..< block + 0x80 {
			for b in block ..< block + 0x80 {
				check_pair(t, pairs, &found, a, b)
			}
		}
	}
	testing.expect_value(t, found, len(pairs))
}

@(test)
port__ot__shaper__use___golden_reordering :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := use_font_cache_make(t)
	defer font_cache_destroy(&fonts)
	rows := golden_table(t, "shaper-04/reorder.tsv", 8)
	testing.expect_value(t, len(rows), 600)
	plan: Shape_Plan
	defer shape_plan_destroy(&plan)
	for row, i in rows {
		font := font_cache_get(t, &fonts, row[0])
		if font == nil {
			continue
		}
		script := golden_maybe_script(t, row[1])
		if i == 0 || rows[i - 1][0] != row[0] || rows[i - 1][1] != row[1] {
			shape_plan_destroy(&plan)
			plan = shape_plan_make(font, .Left_To_Right, script, nil, nil)
		}
		shaper_font := shaper_font_make(font)
		own_data := plan.data
		defer plan.data = own_data
		universal_plan: Universal_Shape_Plan
		if row[3] != "-" {
			universal_plan.rphf_mask = parse_hex(t, row[3])
			plan.data = support.erased_borrow(&universal_plan)
		}

		buffer := use_golden_buffer(script, golden_codepoints(t, row[4]))
		defer buffer_destroy(&buffer)
		if row[2] == "1" {
			buffer.flags += {.Do_Not_Insert_Dotted_Circle}
		}
		buffer_allocate_gsubgpos_vars(&buffer)

		universal_shaper.setup_masks(&plan, &shaper_font, &buffer)
		added, ok := use_setup_syllables(&plan, &shaper_font, &buffer)
		testing.expectf(t, ok && !added && buffer.successful, "row %d: setup_syllables failed", i)
		got: [4]string
		got[0] = reorder_text(&buffer)

		reorder_set(t, &buffer, golden_map_characters(t, &shaper_font, row[5]))
		added, ok = record_rphf(&plan, &shaper_font, &buffer)
		testing.expectf(t, ok && !added && buffer.successful, "row %d: record_rphf failed", i)
		got[1] = reorder_text(&buffer)

		reorder_set(t, &buffer, golden_map_characters(t, &shaper_font, row[6]))
		added, ok = record_pref(&plan, &shaper_font, &buffer)
		testing.expectf(t, ok && !added && buffer.successful, "row %d: record_pref failed", i)
		got[2] = reorder_text(&buffer)

		added, ok = reorder_use(&plan, &shaper_font, &buffer)
		testing.expectf(t, ok && buffer.successful, "row %d: reorder_use failed", i)
		got[3] = fmt.tprintf("%r %s", bit(added), reorder_text(&buffer))
		golden_expect_rest(t, "shaper-04/reorder.tsv", row, 7, strings.join(got[:], "\t", context.temp_allocator))
	}
}

@(test)
port__ot__shaper__use___golden_random :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := use_font_cache_make(t)
	defer font_cache_destroy(&fonts)
	buffer := buffer_make()
	defer buffer_destroy(&buffer)
	rows := golden_table(t, "shaper-04/shape_random.tsv", 10)
	testing.expect_value(t, len(rows), 28)
	for row in rows {
		font := font_cache_get(t, &fonts, row[1])
		if font == nil {
			continue
		}
		shaper_font := shaper_font_with_scale(shaper_font_make(font), SDF_FONT_SIZE * 64)
		rng := Xor_Shift{u64(golden_int(t, row[5]))}
		ranges := make([dynamic][2]u32, context.temp_allocator)
		for r in strings.split(row[6], ",", context.temp_allocator) {
			dash := strings.index_byte(r, '-')
			append(&ranges, [2]u32{parse_hex(t, r[:dash]), parse_hex(t, r[dash + 1:])})
		}
		max_len, runs_per_chunk := u64(golden_int(t, row[7])), golden_int(t, row[8])
		for want, chunk in strings.fields(row[9], context.temp_allocator) {
			hash := FNV_OFFSET
			for _ in 0 ..< runs_per_chunk {
				text := random_run(ranges[:], max_len, &rng)
				hash_run(&hash, golden_shape(t, font, &shaper_font, &buffer, text, row[2], row[3], row[4]))
			}
			got := fmt.tprintf("%016x", hash)
			testing.expectf(
				t,
				got == want,
				"%s chunk %d: hash %s, want %s (dump with the oracle's dump-random)",
				row[0],
				chunk,
				got,
				want,
			)
		}
	}
}

// Damaged fonts (testdata/corrupt/README.md)

// The tables that get damaged; the first `DAMAGED_LAYOUT_TABLES` are layout
// tables, which get most of the edits.
DAMAGED_TABLES :: "GSUBGPOSGDEFmorxmortkerxkernankrfeatltagtrakcmaphmtxhheavmtxvheamaxpglyflocaheadHVARfvaravar"
DAMAGED_LAYOUT_TABLES :: 11
DAMAGED_RUNS_PER_FONT :: 4
DAMAGED_FONTS_PER_CHUNK :: 8

damage_read_u16 :: proc(data: []u8, at: int) -> int {
	return int(data[at]) << 8 | int(data[at + 1])
}

damage_read_u32 :: proc(data: []u8, at: int) -> int {
	return damage_read_u16(data, at) << 16 | damage_read_u16(data, at + 2)
}

// Damages the font at `index` of the file with one to six edits, the same ones
// as the oracle's from the same `rng`.
damage_font :: proc(data: []u8, index: u32, rng: ^Xor_Shift) {
	below :: proc(rng: ^Xor_Shift, n: int) -> int {
		return int(xor_shift_next(rng) % u64(n))
	}
	directory := damage_read_u32(data, 12 + 4 * int(index)) if string(data[:4]) == "ttcf" else 0
	records := make([dynamic]int, context.temp_allocator)
	layout := 0
	tables := DAMAGED_TABLES
	for i in 0 ..< len(tables) / 4 {
		tag := tables[4 * i:4 * i + 4]
		for record in 0 ..< damage_read_u16(data, directory + 4) {
			at := directory + 12 + 16 * record
			if string(data[at:at + 4]) == tag && damage_read_u32(data, at + 12) > 1 {
				append(&records, at)
				if i < DAMAGED_LAYOUT_TABLES {
					layout += 1
				}
			}
		}
	}
	edits := 1 + below(rng, 6)
	for _ in 0 ..< edits {
		among := layout if layout > 0 && below(rng, 4) != 0 else len(records)
		record := records[below(rng, among)]
		offset := damage_read_u32(data, record + 8)
		length := damage_read_u32(data, record + 12)
		if length < 2 {
			continue
		}
		kind := below(rng, 16)
		if kind == 0 {
			cut := below(rng, length)
			data[record + 12] = u8(cut >> 24)
			data[record + 13] = u8(cut >> 16)
			data[record + 14] = u8(cut >> 8)
			data[record + 15] = u8(cut)
			continue
		}
		span := min(length, 256) if below(rng, 2) == 0 else length
		at := below(rng, span - 1)
		value := 0
		switch kind % 5 {
		case 0:
			value = below(rng, 0x1_0000)
		case 1:
			value = 0
		case 2:
			value = 0xffff
		case 3:
			value = below(rng, 64)
		case 4:
			value = damage_read_u16(data, offset + below(rng, length - 1))
		}
		if below(rng, 8) != 0 {
			at &= ~int(1)
		}
		data[offset + at] = u8(value >> 8)
		data[offset + at + 1] = u8(value)
	}
}

// Shapes with the damaged fonts of corrupt.tsv's rows whose number is
// `part` modulo `DAMAGED_PARTS`.
DAMAGED_PARTS :: 4
golden_damaged_fonts :: proc(t: ^testing.T, part: int) {
	entries := make(map[string]Golden_Font, context.temp_allocator)
	for row in golden_table(t, "corrupt/fonts.tsv", 6) {
		entries[row[0]] = Golden_Font {
			name   = row[0],
			source = row[1],
			dir    = row[2],
			path   = row[3],
			index  = u32(golden_int(t, row[4])),
			sha256 = row[5],
		}
	}
	rows := golden_table(t, "corrupt/corrupt.tsv", 8)
	testing.expect_value(t, len(rows), len(entries))
	buffer := buffer_make()
	defer buffer_destroy(&buffer)
	for row, r in rows {
		if r % DAMAGED_PARTS != part {
			continue
		}
		entry, known := entries[row[0]]
		if !testing.expectf(t, known, "corrupt/fonts.tsv has no %s", row[0]) {
			continue
		}
		whole := golden_read_font(t, entry) or_continue
		defer delete(whole)
		rng := Xor_Shift{u64(golden_int(t, row[4]))}
		ranges := make([dynamic][2]u32, context.temp_allocator)
		for bounds in strings.split(row[5], ",", context.temp_allocator) {
			dash := strings.index_byte(bounds, '-')
			append(&ranges, [2]u32{parse_hex(t, bounds[:dash]), parse_hex(t, bounds[dash + 1:])})
		}
		max_len := u64(golden_int(t, row[6]))
		for want, chunk in strings.fields(row[7], context.temp_allocator) {
			hash := FNV_OFFSET
			for _ in 0 ..< DAMAGED_FONTS_PER_CHUNK {
				data := slice.clone_to_dynamic(whole)
				damage_font(data[:], entry.index, &rng)
				font, made := read_fonts.font_make(
					read_fonts.source_from_blob(read_fonts.blob_from_dynamic(data)),
					entry.index,
				)
				defer if made {
					read_fonts.font_destroy(&font)
				}
				shaper_font: Shaper_Font
				if made {
					font = golden_with_variations(font, 700, false)
					shaper_font = shaper_font_with_scale(shaper_font_make(&font), SDF_FONT_SIZE * 64)
				}
				for _ in 0 ..< DAMAGED_RUNS_PER_FONT {
					text := random_run(ranges[:], max_len, &rng)
					glyphs: []Golden_Glyph
					if made {
						glyphs = golden_shape(t, &font, &shaper_font, &buffer, text, row[1], row[2], row[3])
					}
					hash_run(&hash, glyphs)
				}
			}
			got := fmt.tprintf("%016x", hash)
			testing.expectf(
				t,
				got == want,
				"%s chunk %d: hash %s, want %s (dump its fonts with the oracle's dump %s %s <nth>)",
				row[0],
				chunk,
				got,
				want,
				row[0],
				row[4],
			)
		}
	}
}

@(test)
port__shape__golden_damaged_fonts__part_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_damaged_fonts(t, 0)
}

@(test)
port__shape__golden_damaged_fonts__part_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_damaged_fonts(t, 1)
}

@(test)
port__shape__golden_damaged_fonts__part_3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_damaged_fonts(t, 2)
}

@(test)
port__shape__golden_damaged_fonts__part_4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_damaged_fonts(t, 3)
}

// Fonts made to reach the limits of shaping: a count of ligature components
// past 255, marks of two components, nesting and operation budgets, the longest
// buffer, match positions that nested lookups move, and attachments farther
// than an `i16`.
@(test)
port__shape__golden_crafted_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	buffer := buffer_make()
	defer buffer_destroy(&buffer)
	for row in golden_table(t, "corrupt/crafted.tsv", 6) {
		path := testkit.package_file(fmt.tprintf("testdata/corrupt/fonts/%s.ttf", row[0]))
		data, err := os.read_entire_file(path, context.allocator)
		if !testing.expectf(t, err == nil, "%s: %s", path, os.error_string(err)) {
			continue
		}
		font, made := read_fonts.font_make(
			read_fonts.source_from_blob(read_fonts.blob_from_dynamic(slice.clone_to_dynamic(data))),
			0,
		)
		delete(data)
		if !testing.expectf(t, made, "%s: not a font", path) {
			continue
		}
		defer read_fonts.font_destroy(&font)
		shaper_font := shaper_font_with_scale(shaper_font_make(&font), SDF_FONT_SIZE * 64)
		text := make([dynamic]rune, context.temp_allocator)
		for word in strings.split(row[3], " ", context.temp_allocator) {
			count := golden_int(t, word[1:]) if len(word) > 1 else 1
			for _ in 0 ..< count {
				append(&text, 0x2044 if word[0] == '|' else rune(word[0]))
			}
		}
		glyphs := golden_shape(t, &font, &shaper_font, &buffer, text[:], row[1], row[2], "-")
		hash := FNV_OFFSET
		hash_run(&hash, glyphs)
		got := fmt.tprintf("%d\t%016x", len(glyphs), hash)
		want := fmt.tprintf("%s\t%s", row[4], row[5])
		testing.expectf(t, got == want, "%v: got %s, want %s", row[:4], got, want)
	}
}

// ---- Damaged and hostile fonts ----
//
// What bounds their work, and the machines and caches of `morx`, `kern` and
// `kerx`.

LIMITS_KERX_LONG_LIST :: #load("testdata/limits-01/fonts/kerx-long-list-64.ttf")
LIMITS_KERX_STREAM :: #load("testdata/limits-01/fonts/kerx-stream-20.ttf")
LIMITS_KERN_FORMAT1 :: #load("testdata/limits-01/fonts/kern-format1.ttf")
LIMITS_LATIN :: #load("testdata/limits-01/fonts/e671efb00d233d04699b796e0495015fa4e73335.ttf")

// What the table function of `replaced_table_font` captures.
Replaced_Table_Env :: struct {
	source: []u8, // The font file. Borrowed; must outlive the font.
	tag:    font_types.Tag,
	table:  []u8, // Owned.
}

replaced_table_env_destroy :: proc(self: ^Replaced_Table_Env) {
	delete(self.table)
}

replaced_table_env_table :: proc(env: rawptr, tag: font_types.Tag) -> (blob: read_fonts.Blob, ok: bool) {
	self := (^Replaced_Table_Env)(env)
	if tag == self.tag {
		return read_fonts.blob_from_dynamic(slice.clone_to_dynamic(self.table)), true
	}
	source, err := read_fonts.font_ref_make(self.source)
	if err != nil {
		return {}, false
	}
	data := read_fonts.font_ref_data_for_tag(&source, tag) or_return
	return read_fonts.blob_from_dynamic(slice.clone_to_dynamic(data.bytes)), true
}

// The font of the file `source` with the table `tag` replaced by, or extended
// with, a copy of `table`. Free it with `read_fonts.font_destroy`.
replaced_table_font :: proc(
	t: ^testing.T,
	source: []u8,
	tag: font_types.Tag,
	table: []u8,
	loc := #caller_location,
) -> read_fonts.Font {
	font, ok := read_fonts.font_make(
		read_fonts.source_from_arc(
			support.arc_closure_create(
				Replaced_Table_Env{source, tag, slice.clone(table)},
				read_fonts.Table_Fn(replaced_table_env_table),
				replaced_table_env_destroy,
			),
		),
		0,
	)
	testing.expect(t, ok, "not a font", loc = loc)
	return font
}

// `words` as big-endian bytes, in temp memory; a word is taken modulo 65536.
be_words :: proc(words: []int) -> [dynamic]u8 {
	bytes_ := make([dynamic]u8, 0, 2 * len(words), context.temp_allocator)
	for word in words {
		append(&bytes_, u8(word >> 8), u8(word))
	}
	return bytes_
}

// Free it with `read_fonts.u32_set_destroy`.
glyph_set_make :: proc(glyphs: []u32) -> read_fonts.U32_Set {
	set := read_fonts.u32_set_empty()
	read_fonts.u32_set_extend_unsorted(&set, glyphs)
	return set
}

// The members of `set`, in temp memory.
set_glyphs :: proc(set: ^read_fonts.U32_Set) -> []u32 {
	glyphs := make([dynamic]u32, context.temp_allocator)
	iter := read_fonts.u32_set_iter(set)
	for glyph in read_fonts.u32_set_iter_next(&iter) {
		append(&glyphs, glyph)
	}
	return glyphs[:]
}

expect_slice :: proc(t: ^testing.T, got, want: []$T, loc := #caller_location) {
	testing.expectf(t, slice.equal(got, want), "got %v, want %v", got, want, loc = loc)
}

// ---- aat_common_2.odin ----

// The cells of `completer_machine`: class 4 reaches state 2; class 5
// completes it. State 1 is unreachable and has actions even on
// end-of-text/out-of-bounds.
completer_machine_data :: proc() -> [dynamic]u8 {
	//odinfmt: disable
	return be_words({
		0, 7, 0, 16, 0, 28, 0, 70, // extended header
		8, 1, 3, 4, 5, 6, // lookup: glyphs 1, 2, 3 -> classes 4, 5, 6
		0, 0, 0, 0, 1, 0, 0, // state 0
		2, 2, 2, 2, 2, 2, 2, // state 1 (unreachable)
		0, 0, 0, 0, 1, 2, 0, // state 2
		0, 0, // entry 0: return to start, no action
		2, 0, // entry 1: enter/stay in state 2, no action
		2, 1, // entry 2: action, stay in state 2
	})
	//odinfmt: enable
}

Completer_Machine :: read_fonts.Extended_State_Table(read_fonts.No_Payload)

completer_machine :: proc(t: ^testing.T, data: []u8, loc := #caller_location) -> Completer_Machine {
	machine, err := read_fonts.extended_state_table_read_with_args(Completer_Machine, {data}, {})
	testing.expectf(t, err == nil, "%v", err, loc = loc)
	return machine
}

completer_acts :: proc(entry: ^read_fonts.State_Entry(read_fonts.No_Payload)) -> bool {
	return entry.flags != 0
}

@(test)
port__aat__common__tests__state_machine_can_spend_its_last_operation_without_advancing :: proc(t: ^testing.T) {
	testkit.begin(t)
	buffer := buffer_make()
	defer buffer_destroy(&buffer)
	push_str(&buffer, "ab")
	buffer.max_ops = 1
	testing.expect(t, advance_state_machine(&buffer, false))
	testing.expect_value(t, buffer.idx, 0)
	testing.expect_value(t, buffer.max_ops, 0)
	testing.expect(t, advance_state_machine(&buffer, true))
	testing.expect_value(t, buffer.idx, 1)
	testing.expect_value(t, buffer.max_ops, 0)
	testing.expect(t, !advance_state_machine(&buffer, false))
	testing.expect(t, !buffer.successful)
}

@(test)
port__aat__common__tests__second_glyphs_follow_only_reachable_states :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := completer_machine_data()
	machine := completer_machine(t, data[:])
	glyphs, ok := collect_second_glyphs(&machine, 4, completer_acts)
	defer read_fonts.u32_set_destroy(&glyphs)
	testing.expect(t, ok)
	expect_slice(t, set_glyphs(&glyphs), []u32{2})

	// A machine with no actions can always be skipped.
	none, none_ok := collect_second_glyphs(
		&machine,
		4,
		proc(_: ^read_fonts.State_Entry(read_fonts.No_Payload)) -> bool {return false},
	)
	defer read_fonts.u32_set_destroy(&none)
	testing.expect(t, none_ok)
	testing.expect(t, read_fonts.u32_set_is_empty(&none))
}

@(test)
port__aat__common__tests__second_glyphs_handle_reserved_classes :: proc(t: ^testing.T) {
	testkit.begin(t)
	for class in ([]u8{read_fonts.CLASS_END_OF_TEXT, read_fonts.CLASS_OUT_OF_BOUNDS, read_fonts.CLASS_DELETED_GLYPH}) {
		data := completer_machine_data()
		put16(data[:], 28 + (2 * 7 + int(class)) * 2, 2)
		machine := completer_machine(t, data[:])
		glyphs, ok := collect_second_glyphs(&machine, 4, completer_acts)
		defer read_fonts.u32_set_destroy(&glyphs)
		if class == read_fonts.CLASS_DELETED_GLYPH {
			testing.expect(t, ok)
			expect_slice(t, set_glyphs(&glyphs), []u32{2, DELETED_GLYPH})
		} else {
			testing.expectf(t, !ok, "class %d", class)
		}
	}
}

@(test)
port__aat__common__tests__second_glyphs_leave_malformed_or_large_machines_ungated :: proc(t: ^testing.T) {
	testkit.begin(t)
	for n_classes in ([]int{0, 1, 3, 513, 0xffff_ffff}) {
		data := completer_machine_data()
		put32(data[:], 0, n_classes)
		machine := completer_machine(t, data[:])
		glyphs, ok := collect_second_glyphs(&machine, 4, completer_acts)
		defer read_fonts.u32_set_destroy(&glyphs)
		testing.expectf(t, !ok, "%d classes", n_classes)
	}
	data := completer_machine_data()
	// A reachable transition names a state beyond the state array.
	put16(data[:], 74, 0xffff)
	machine := completer_machine(t, data[:])
	glyphs, ok := collect_second_glyphs(&machine, 4, completer_acts)
	defer read_fonts.u32_set_destroy(&glyphs)
	testing.expect(t, !ok)
}

@(test)
port__aat__common__tests__second_gate_uses_live_glyphs_in_short_and_cached_buffers :: proc(t: ^testing.T) {
	testkit.begin(t)
	font := aat_test_font(t, AAT_TEST_MORX_ONE)
	defer read_fonts.font_destroy(&font)
	shaper_font := shaper_font_make(&font)
	plan := shape_plan_make(&font, .Left_To_Right, nil, nil, nil)
	defer shape_plan_destroy(&plan)
	second_set := glyph_set_make({2})
	defer read_fonts.u32_set_destroy(&second_set)
	empty_set := read_fonts.u32_set_empty()
	for count in ([]int{1, 3, 4, 8}) {
		buffer := buffer_make()
		defer buffer_destroy(&buffer)
		for i in 0 ..< count {
			buffer_push(&buffer, 1, u32(i))
		}
		c_ := aat_apply_context_make(&plan, shaper_font_layout(&shaper_font), SCALE_DEFAULT, &buffer)
		aat_apply_context_setup_buffer_glyph_set(&c_)
		c_.second_set = &second_set
		testing.expect(t, aat_apply_context_buffer_intersects_second(&c_)) // Pair/ungateable format.
		c_.second_set_gates = true
		testing.expect(t, !aat_apply_context_buffer_intersects_second(&c_))
		testing.expect(t, aat_apply_context_replace_glyph_inplace(&c_, count - 1, 2))
		testing.expect(t, aat_apply_context_buffer_intersects_second(&c_))
		c_.second_set = &empty_set
		testing.expect(t, !aat_apply_context_buffer_intersects_second(&c_))
	}
}

@(test)
port__aat__common__tests__safe_to_break_distinguishes_signed_states_and_advance :: proc(t: ^testing.T) {
	testkit.begin(t)
	for state in ([]i32{-65535, -1, 0, 32767, 32768, 65535}) {
		for advance in ([]bool{false, true}) {
			wouldbe := [2]i32{pack_wouldbe(state, advance), WOULDBE_NONE}
			safe := Safe_To_Break {
				n_classes = 2,
				wouldbe   = wouldbe[:],
			}
			testing.expect(t, safe_to_break_wouldbe_matches(&safe, 0, state, advance))
			testing.expect(t, !safe_to_break_wouldbe_matches(&safe, 0, state, !advance))
			testing.expect(t, !safe_to_break_wouldbe_matches(&safe, 0, state ~ 0x8000, advance))
			testing.expect(t, !safe_to_break_wouldbe_matches(&safe, 1, state, advance))
		}
	}
}

@(test)
port__aat__common__tests__set_heap_bytes_counts_each_page_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	set := read_fonts.u32_set_empty()
	defer read_fonts.u32_set_destroy(&set)
	testing.expect_value(t, set_heap_bytes(&set), 0)
	read_fonts.u32_set_extend_unsorted(&set, {1, 3, 511, 512, 2000})
	page_bytes := set_heap_bytes(&set) / 3
	testing.expect_value(t, set_heap_bytes(&set), 3 * page_bytes)
	testing.expect(t, page_bytes >= 512 / 8)
	read_fonts.u32_set_insert_range(&set, 0, 0xfffe)
	testing.expect_value(t, set_heap_bytes(&set), 128 * page_bytes)
}

@(test)
port__aat__common__tests__safe_to_break_table_is_bounded_by_the_state_array :: proc(t: ^testing.T) {
	testkit.begin(t)
	//odinfmt: disable
	data := []u8{
		0, 1, 0, 0, // nClasses: 65536
		0, 0, 0, 16, // classTableOffset
		0, 0, 0, 24, // stateArrayOffset
		0, 0, 0, 34, // entryTableOffset
		0, 8, 0, 1, 0, 1, 0, 4, // lookup format 8: glyph 1 is class 4
		0, 0, 0, 0, 0, 0, 0, 0, 0, 0, // five cells, followed by the entry
		0, 0, 0, 0, 0xFF, 0xFF, // entry 0
	}
	//odinfmt: enable
	Payload :: font_types.Big_Endian(u16)
	machine, err := read_fonts.extended_state_table_read_with_args(
		read_fonts.Extended_State_Table(Payload),
		{data},
		{},
	)
	testing.expectf(t, err == nil, "%v", err)
	// The state array is read to the end of the data: 8 cells.
	testing.expect_value(t, extended_class_count(machine.n_classes, data), 8)
	accel := safe_to_break_accel_default()
	defer safe_to_break_accel_destroy(&accel)
	subtable := safe_to_break_accel_build_extended(
		&accel,
		&machine,
		data,
		proc(_: ^read_fonts.State_Entry(Payload)) -> bool {return false},
		proc(_: ^read_fonts.State_Entry(Payload)) -> bool {return true},
	)
	testing.expect_value(t, len(accel.wouldbe), 8)
	view, ok := safe_to_break_accel_subtable(&accel, subtable)
	testing.expect(t, ok)
	testing.expect(t, safe_to_break_wouldbe_matches(&view, 4, 0, true))
}

aat_lookup_from_words :: proc(t: ^testing.T, words: []int, loc := #caller_location) -> read_fonts.Aat_Lookup {
	data := be_words(words)
	lookup, err := read_fonts.aat_lookup_read_with_args(read_fonts.Aat_Lookup, {data[:]}, {})
	testing.expectf(t, err == nil, "%v", err, loc = loc)
	return lookup
}

@(test)
port__aat__common__tests__lookup2_merges_accepted_overlapping_and_unordered_ranges :: proc(t: ^testing.T) {
	testkit.begin(t)
	words := slice.clone_to_dynamic([]int{2, 6, 5, 0, 0, 0}, context.temp_allocator)
	for range in ([][3]int{{100, 199, 1}, {0, 99, 1}, {50, 149, 1}, {300, 399, 0}, {500, 499, 1}}) {
		append(&words, range[1], range[0], range[2])
	}
	lookup := aat_lookup_from_words(t, words[:])
	classes := glyph_set_make({1})
	defer read_fonts.u32_set_destroy(&classes)
	set := read_fonts.u32_set_empty()
	defer read_fonts.u32_set_destroy(&set)
	aat_lookup_collect_glyphs_filtered(&lookup, u16, &set, 600, class_in_set, &classes)
	testing.expect_value(t, len(set_glyphs(&set)), 200)
	testing.expect_value(t, slice.last(set_glyphs(&set)), 199)
	testing.expect(t, !read_fonts.u32_set_contains(&set, 300))
}

@(test)
port__aat__common__tests__lookup4_overlapping_segments_are_walked_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A format 4 lookup with 100 segments that all cover glyphs 0..=999
	// and share one value array, followed by one well-formed segment.
	N_SEGMENTS :: 101
	VALUES_OFFSET :: 12 + 6 * N_SEGMENTS
	words := slice.clone_to_dynamic([]int{4, 6, N_SEGMENTS, 0, 0, 0}, context.temp_allocator)
	for _ in 0 ..< 100 {
		append(&words, 999, 0, VALUES_OFFSET)
	}
	append(&words, 1999, 1000, VALUES_OFFSET)
	for _ in 0 ..< 1000 {
		append(&words, 1)
	}
	lookup := aat_lookup_from_words(t, words[:])
	classes := glyph_set_make({1})
	defer read_fonts.u32_set_destroy(&classes)
	set := read_fonts.u32_set_empty()
	defer read_fonts.u32_set_destroy(&set)
	aat_lookup_collect_glyphs_filtered(&lookup, u16, &set, 2000, class_in_set, &classes)
	testing.expect_value(t, len(set_glyphs(&set)), 2000)
	testing.expect(t, !read_fonts.u32_set_contains(&set, 2000))
}

// ---- aat_kern_2.odin ----

@(test)
port__aat__kern__tests__legacy_kern_class_does_not_truncate_glyph_ids :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Class table covers only glyph 2, which is class 4. A 32-bit id that
	// truncates to 2 or to 0xFFFF must be out of bounds, not that class
	// and not the deleted-glyph class.
	//odinfmt: disable
	data := []u8{
		0x00, 0x01, // stateSize
		0x00, 0x0A, // class table offset
		0x00, 0x0F, // state array offset
		0x00, 0x10, // entry table offset
		0x00, 0x10, // values offset
		0x00, 0x02, // firstGlyph
		0x00, 0x01, // nGlyphs
		0x04, // glyph 2 -> class 4
		0x00, // state array
		0x00, // entry
	}
	//odinfmt: enable
	machine, err := read_fonts.state_table_read({data})
	testing.expectf(t, err == nil, "%v", err)
	for c_ in ([][2]u32{{2, 4}, {65_538, 1}, {0x1_FFFF, 1}}) {
		cache := cache_make(16, 8, 256, u16) // Class_Cache's parameters
		testing.expect_value(t, u32(kern_get_class(&machine, font_types.Glyph_Id(c_[0]), &cache)), c_[1])
	}
}

// ---- aat_kerx_2.odin ----

@(test)
port__aat__kerx__tests__machine_caches_collect_completers_unless_end_of_text_can_act :: proc(t: ^testing.T) {
	testkit.begin(t)
	for format in ([]int{1, 4}) {
		for end_of_text_action in ([]bool{false, true}) {
					//odinfmt: disable
			words := []int{
				0, 6, 0, 20, 0, 30, 0, 54, // extended header
				0, 72, // value offset (format 1) / action flags (format 4)
				8, 1, 2, 4, 5, // glyphs 1, 2 -> classes 4, 5
				0, 0, 0, 0, 1, 0, // state 0
				0, 0, 0, 0, 1, 2, // state 1
				0, 0, 0xFFFF, // entry 0: no action
				1, 0x8000, 0xFFFF, // entry 1: push/mark
				0, 0, 0, // entry 2: action index 0
				0, 0, 0, 0, // kerning values / control point coordinates
			}
			//odinfmt: enable
			if format == 4 {
				words[8] = 0x8000 // Coordinate actions.
			}
			if end_of_text_action {
				words[21] = 2 // State 1's end-of-text cell.
			}
			bytes_ := make([dynamic]u8, context.temp_allocator)
			append_u32s(&bytes_, 12 + 2 * len(words), format, 0) // Length, coverage, tuple count.
			append_u16s(&bytes_, ..words)
			subtable, err := read_fonts.font_read_read(read_fonts.Kerx_Subtable, {bytes_[:]})
			testing.expectf(t, err == nil, "%v", err)
			accel := safe_to_break_accel_default()
			defer safe_to_break_accel_destroy(&accel)
			cache := kerx_subtable_cache_make(&subtable, 4, &accel)
			defer kerx_subtable_cache_destroy(&cache)
			testing.expect(t, cache.kind != nil)
			testing.expect_value(t, cache.second_set_gates, !end_of_text_action)
			if !end_of_text_action {
				expect_slice(t, set_glyphs(&cache.second_set), []u32{2})
			}
		}
	}
}

@(test)
port__aat__kerx__tests__format1_action_lists_respect_operation_budget :: proc(t: ^testing.T) {
	testkit.begin(t)
	source, err := read_fonts.font_ref_make(LIMITS_KERX_LONG_LIST)
	testing.expectf(t, err == nil, "%v", err)
	original, found := read_fonts.font_ref_data_for_tag(&source, {'k', 'e', 'r', 'x'})
	if !testing.expect(t, found) {
		return
	}
	values_offset := 20 + int((^u32be)(raw_data(original.bytes[36:]))^)
	for terminated in ([]bool{false, true}) {
		kerx := make([dynamic]u8, context.temp_allocator)
		append(&kerx, ..original.bytes[:values_offset])
		// One glyph has a budget of 524288 operations. Reusing its history
		// must not make a longer action list exempt from that budget.
		for _ in 0 ..< 524_289 {
			append(&kerx, 0, 1)
		}
		if terminated {
			append(&kerx, 0xFF, 0xFF)
		}
		put32(kerx[:], 8, len(kerx) - 8)
		font := replaced_table_font(t, LIMITS_KERX_LONG_LIST, {'k', 'e', 'r', 'x'}, kerx[:])
		defer read_fonts.font_destroy(&font)
		shaper := shaper_font_make(&font)
		buffer, shape_err := aat_shape_text(&shaper, "a", nil)
		defer buffer_destroy(&buffer)
		testing.expectf(t, shape_err == nil, "shape: %v", shape_err)
		testing.expect(t, !buffer.successful)
	}
}

// An extended state table whose glyph 1 is class 65535, the only class with an
// action, with the machine's `entries` at 24 and its states at `states`.
highest_class_machine :: proc(entries: []u8, states: int) -> []u8 {
	data := make([]u8, states + (1 << 16) * 2, context.temp_allocator)
	put32(data, 4, 16) // Class table offset.
	put32(data, 8, states) // State array offset.
	put32(data, 12, 24) // Entry table offset.
	copy(data[16:], []u8{0, 8, 0, 1, 0, 1, 0xFF, 0xFF}) // lookup format 8: glyph 1 -> class 65535
	copy(data[24:], entries)
	// Only the highest reachable class uses entry 1.
	data[len(data) - 1] = 1
	return data
}

@(test)
port__aat__kerx__tests__collect_initial_glyphs_bounds_extended_classes :: proc(t: ^testing.T) {
	testkit.begin(t)
	//odinfmt: disable
	data := highest_class_machine({
		0, 0, 0, 0, 0xFF, 0xFF, // entry 0: no action
		0, 0, 0x80, 0, 0xFF, 0xFF, // entry 1: push/mark
	}, 36)
	//odinfmt: enable
	for n_classes in ([]int{1 << 16, 0xffff_ffff}) {
		put32(data, 0, n_classes)
		machine, err := read_fonts.extended_state_table_read_with_args(Kerx_State_Table, {data}, {})
		testing.expectf(t, err == nil, "%v", err)
		glyphs := read_fonts.u32_set_empty()
		defer read_fonts.u32_set_destroy(&glyphs)
		kerx_collect_initial_glyphs(&machine, data, &glyphs, 2)
		expect_slice(t, set_glyphs(&glyphs), []u32{1})
	}
}

// ---- aat_2.odin ----

@(test)
port__aat__tests__advancing_kerning_transitions_preserve_the_budget :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		data:   []u8,
		budget: i32,
	}
	// Allow for marking unsafe breaks and, in kerx, reading the action
	// values. All transitions in these two runs advance.
	for c_ in ([]Case{{LIMITS_KERN_FORMAT1, 2}, {LIMITS_KERX_STREAM, 8}}) {
		font := aat_test_font(t, c_.data)
		defer read_fonts.font_destroy(&font)
		shaper := shaper_font_make(&font)
		plan := aat_plan_for_text(&font, "ab")
		defer shape_plan_destroy(&plan)
		buffer := buffer_make()
		defer buffer_destroy(&buffer)
		// Glyph 0 takes the start-state fast path. Glyphs 1 and 2
		// exercise the ordinary transitions and their kerning actions.
		for glyph, i in ([]u32{0, 0, 1, 2}) {
			buffer_push(&buffer, glyph, u32(i))
		}
		buffer_set_direction(&buffer, .Left_To_Right)
		buffer_clear_positions(&buffer)
		for &glyph in buffer.info {
			glyph.mask = plan.kern_mask
		}
		buffer.max_ops = c_.budget
		if plan.apply_kerx {
			layout_position(&plan, shaper_font_layout(&shaper), shaper.scale, &buffer)
		} else {
			testing.expect(t, plan.apply_kern)
			testing.expect(t, kern_apply(&plan, shaper_font_layout(&shaper), shaper.scale, &buffer))
		}
		testing.expect(t, buffer.successful)
		testing.expect_value(t, buffer.max_ops, 0)
		moved := false
		for position in buffer_glyph_positions(&buffer) {
			moved ||= position.x_advance != 0
		}
		testing.expect(t, moved)
	}
}

// The glyphs of TestKERNOne.otf for `u` and `T`.
kern_one_glyphs :: proc(t: ^testing.T, loc := #caller_location) -> (u, big_t: u16) {
	font := aat_test_font(t, AAT_TEST_KERN_ONE, loc = loc)
	defer read_fonts.font_destroy(&font)
	charmap := read_fonts.font_charmap(&font)
	u_id, u_ok := read_fonts.charmap_map_unicode(charmap, u32('u'))
	t_id, t_ok := read_fonts.charmap_map_unicode(charmap, u32('T'))
	testing.expect(t, u_ok && t_ok, loc = loc)
	return u16(u_id), u16(t_id)
}

// A `morx` table with one insertion subtable, which inserts the `count` glyphs
// of `list`, from `start`, after each of `glyphs`. In temp memory.
insertion_morx :: proc(glyphs: [2]u16, list: []u16, start: int, count: int) -> []u8 {
	first := int(min(glyphs[0], glyphs[1]))
	last := int(max(glyphs[0], glyphs[1]))
	// A format 8 lookup giving `glyphs` class 4, padded to four bytes.
	classes := make([dynamic]int, context.temp_allocator)
	append(&classes, 8, first, last - first + 1)
	for glyph in first ..= last {
		append(&classes, 4 if glyph == int(glyphs[0]) || glyph == int(glyphs[1]) else 1)
	}
	if len(classes) % 2 != 0 {
		append(&classes, 0)
	}
	states := []int{0, 0, 0, 0, 1, 0, 0, 0, 0, 1}
	entries := []int{0, 0, 0xFFFF, 0xFFFF, 0, count << 5, start, 0xFFFF}
	class_table := 20
	state_array := class_table + 2 * len(classes)
	entry_table := state_array + 2 * len(states)
	insertion_action := entry_table + 2 * len(entries)
	subtable_len := 12 + insertion_action + 2 * len(list)
	morx := make([dynamic]u8, context.temp_allocator)
	// version 2, one chain of one subtable, an insertion in every direction
	append_u32s(&morx, 0x0002_0000, 1, 1, 16 + subtable_len, 0, 1, subtable_len, 0x2000_0005, 1)
	append_u32s(&morx, 5, class_table, state_array, entry_table, insertion_action)
	append_u16s(&morx, ..classes[:])
	append_u16s(&morx, ..states)
	append_u16s(&morx, ..entries)
	for glyph in list {
		append_u16s(&morx, int(glyph))
	}
	return morx[:]
}

@(test)
port__aat__tests__morx_insertion_index_past_u16 :: proc(t: ^testing.T) {
	testkit.begin(t)
	u, big_t := kern_one_glyphs(t)
	shape_with :: proc(t: ^testing.T, glyphs: [2]u16, list: []u16, start: int, count: int) -> []u32 {
		font := replaced_table_font(
			t,
			AAT_TEST_KERN_ONE,
			{'m', 'o', 'r', 'x'},
			insertion_morx(glyphs, list, start, count),
		)
		defer read_fonts.font_destroy(&font)
		shaper := shaper_font_make(&font)
		plan := aat_plan_for_text(&font, "uT")
		defer shape_plan_destroy(&plan)
		buffer, err := aat_shape_text(&shaper, "uT", &plan)
		defer buffer_destroy(&buffer)
		testing.expectf(t, err == nil, "shape: %v", err)
		return buffer_glyph_ids(&buffer)
	}
	// 65,536 glyphs, the first different from the rest.
	long := make([]u16, 0x1_0000, context.temp_allocator)
	slice.fill(long, u)
	long[0] = big_t
	short := []u16{big_t, u, u, u}
	glyphs := [2]u16{u, big_t}
	in_range := shape_with(t, glyphs, short, 2, 2)
	expect_slice(t, in_range, []u32{u32(u), u32(u), u32(u), u32(big_t), u32(u), u32(u)})
	expect_slice(t, shape_with(t, glyphs, long, 0xFFFE, 2), in_range)
	// The third glyph's index is past the end of either list.
	expect_slice(t, shape_with(t, glyphs, long, 0xFFFE, 3), shape_with(t, glyphs, short, 2, 3))
}

// In temp memory.
buffer_glyph_ids :: proc(buffer: ^Buffer) -> []u32 {
	infos := buffer_glyph_infos(buffer)
	glyphs := make([]u32, len(infos), context.temp_allocator)
	for info, i in infos {
		glyphs[i] = info.glyph_id
	}
	return glyphs
}

@(test)
port__aat__tests__kerx_format4_leaves_distant_glyphs_unattached :: proc(t: ^testing.T) {
	testkit.begin(t)
	base, attached := kern_one_glyphs(t)
	classes := [2][2]int{{int(base), 4}, {int(attached), 5}}
	if base > attached {
		classes[0], classes[1] = classes[1], classes[0]
	}
	// A format-4 kerx subtable that marks `base` and attaches every
	// following `attached` glyph to it.
	kerx := make([dynamic]u8, context.temp_allocator)
	//odinfmt: disable
	append(&kerx,
		0, 2, 0, 0, // version 2, padding
		0, 0, 0, 1, // nTables
		0, 0, 0, 102, // subtable length
		0, 0, 0, 4, // coverage: horizontal, format 4
		0, 0, 0, 0, // tupleCount
		0, 0, 0, 6, // nClasses
		0, 0, 0, 20, // classTableOffset
		0, 0, 0, 40, // stateArrayOffset
		0, 0, 0, 64, // entryTableOffset
		0x80, 0, 0, 82, // flags: control point coordinates, action offset
		0, 6, 0, 4, 0, 2, 0, 0, 0, 0, 0, 0, // lookup format 6, two units
	)
	append_u16s(&kerx, classes[0][0], classes[0][1], classes[1][0], classes[1][1])
	append(&kerx,
		0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, // state 0: class 4 takes entry 1
		0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 2, // state 1: class 5 takes entry 2
		0, 0, 0, 0, 0xFF, 0xFF, // entry 0: no action
		0, 1, 0x80, 0, 0xFF, 0xFF, // entry 1: mark, go to state 1
		0, 1, 0, 0, 0, 0, // entry 2: action 0, stay in state 1
		0, 0, 0, 0, 0, 0, 0, 0, // action 0: both points at the origin
	)
	//odinfmt: enable
	font := replaced_table_font(t, AAT_TEST_KERN_ONE, {'k', 'e', 'r', 'x'}, kerx[:])
	defer read_fonts.font_destroy(&font)
	shaper := shaper_font_make(&font)
	text := strings.concatenate({"u", strings.repeat("T", 40000, context.temp_allocator)}, context.temp_allocator)
	plan := aat_plan_for_text(&font, text)
	defer shape_plan_destroy(&plan)
	testing.expect(t, plan.apply_kerx)

	buffer, err := aat_shape_text(&shaper, text, &plan)
	defer buffer_destroy(&buffer)
	testing.expectf(t, err == nil, "shape: %v", err)
	positions := buffer_glyph_positions(&buffer)
	base_advance := shaper_font_glyph_h_advance(&shaper, font_types.Glyph_Id(base))
	testing.expect_value(t, positions[1].x_offset, -base_advance)
	testing.expect(t, positions[32768].x_offset != 0)
	// 32769 glyphs do not fit the 16-bit attachment chain.
	testing.expect_value(t, positions[32769].x_offset, 0)
}

@(test)
port__aat__tests__morx_cache_stops_at_the_preprocessing_allowance :: proc(t: ^testing.T) {
	testkit.begin(t)
	N_SUBTABLES :: 8
	data := make([dynamic]u8, context.temp_allocator)
	// version 2, nChains, defaultFlags, chainLength, nFeatureEntries, nSubtables
	append_u32s(&data, 0x2_0000, 1, 1, 16 + 30 * N_SUBTABLES, 0, N_SUBTABLES)
	for _ in 0 ..< N_SUBTABLES {
		// A non-contextual subtable whose single format 2 segment maps the
		// whole glyph space to glyph 1: 30 bytes of font, 128 set pages.
			//odinfmt: disable
		append(&data,
			0, 0, 0, 30, // length
			0, 0, 0, 4, // coverage: non-contextual
			0, 0, 0, 1, // subFeatureFlags
			0, 2, 0, 6, 0, 1, // lookup format 2, unitSize, nUnits
			0, 6, 0, 0, 0, 0, // searchRange, entrySelector, rangeShift
			0xFF, 0xFE, 0, 0, 0, 1, // lastGlyph, firstGlyph, value
		)
		//odinfmt: enable
	}
	morx, err := read_fonts.font_read_read(read_fonts.Morx, {data[:]})
	testing.expectf(t, err == nil, "%v", err)

	budget := budget_for_table_bytes(len(data))
	cache := morph_table_cache_make_morx(&morx, 4, &budget)
	defer morph_table_cache_destroy(&cache)
	testing.expect_value(t, len(cache.subtables), N_SUBTABLES)
	entry_bytes := morph_subtable_cache_retained_bytes(&cache.subtables[0])
	testing.expect(t, entry_bytes > 128 * 80)
	_, left := budget_remaining(&budget)
	testing.expect(t, left <= (4 << 20) - N_SUBTABLES * entry_bytes)

	small := budget_make(max(int), 3 * entry_bytes)
	partial := morph_table_cache_make_morx(&morx, 4, &small)
	defer morph_table_cache_destroy(&partial)
	testing.expect_value(t, len(partial.subtables), 3)
	testing.expect_value(t, len(partial.descriptors), 3)
	_, left = budget_remaining(&small)
	testing.expect_value(t, left, 0)
}

// ---- aat_morx_2.odin ----

@(test)
port__aat__morx__tests__non_advancing_machine_fails_the_buffer_when_the_budget_is_spent :: proc(t: ^testing.T) {
	testkit.begin(t)
	// One Contextual subtable. On `a`, glyph 1, its machine replaces the
	// glyph by itself and goes from the start state back to the start
	// state without advancing: a loop that only the buffer's work budget
	// ends. `b`, glyph 2, is out of the machine's classes.
	//odinfmt: disable
	morx := []u8{
		0, 2, 0, 0,  0, 0, 0, 1, // version 2, one chain
		0, 0, 0, 1,  0, 0, 0, 104,  0, 0, 0, 0,  0, 0, 0, 1, // default flags, length, no features, one subtable
		0, 0, 0, 88,  0x20, 0, 0, 1,  0, 0, 0, 1, // length, Contextual in any direction, flags
		0, 0, 0, 5,  0, 0, 0, 20,  0, 0, 0, 28,  0, 0, 0, 48, // nClasses, class, state, entry offsets
		0, 0, 0, 64, // substitution tables at 64
		0, 8,  0, 1,  0, 1,  0, 4, // class lookup format 8: glyph 1 is class 4
		0, 0,  0, 0,  0, 0,  0, 0,  0, 1, // state 0: class 4 takes entry 1
		0, 0,  0, 0,  0, 0,  0, 0,  0, 1, // state 1: class 4 takes entry 1
		0, 0,  0x00, 0,  0xFF, 0xFF,  0xFF, 0xFF, // entry 0: to state 0
		0, 0,  0x40, 0,  0xFF, 0xFF,  0, 0, // entry 1: to state 0, DontAdvance, substitute current by table 0
		0, 0, 0, 4, // substitution table 0 at 4
		0, 8,  0, 1,  0, 1,  0, 1, // lookup format 8: glyph 1 becomes glyph 1
	}
	//odinfmt: enable
	// Glyphs .notdef, a, b, c, d.
	font := replaced_table_font(t, LIMITS_LATIN, {'m', 'o', 'r', 'x'}, morx)
	defer read_fonts.font_destroy(&font)
	shaper := shaper_font_make(&font)
	Case :: struct {
		text:       string,
		successful: bool,
	}
	for c_ in ([]Case{{"b", true}, {"ab", false}}) {
		buffer, _ := aat_shape_text(&shaper, c_.text, nil)
		defer buffer_destroy(&buffer)
		testing.expectf(t, buffer.successful == c_.successful, "%s", c_.text)
	}
}

@(test)
port__aat__morx__tests__second_gate_skips_incomplete_rearrangements_and_preserves_output :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes_ := make([dynamic]u8, context.temp_allocator)
	append_u32s(&bytes_, 12 + 60, 0, 1) // Length, Rearrangement coverage, feature flags.
	//odinfmt: disable
	append_u16s(&bytes_,
		0, 6, 0, 16, 0, 26, 0, 50, // extended header
		8, 1, 2, 4, 5, // glyphs 1, 2 -> classes 4, 5
		0, 0, 0, 0, 1, 0, // state 0
		0, 0, 0, 0, 1, 2, // state 1
		0, 0, // entry 0: return to start
		1, 0x8000, // entry 1: mark first
		0, 0x2003, // entry 2: mark last, swap first and last
	)
	//odinfmt: enable
	put32(bytes_[:], 0, len(bytes_))
	subtable, err := read_fonts.font_read_read(read_fonts.Morx_Subtable, {bytes_[:]})
	testing.expectf(t, err == nil, "%v", err)
	accel := safe_to_break_accel_default()
	defer safe_to_break_accel_destroy(&accel)
	caches := [1]Morph_Subtable_Cache{morph_subtable_cache_make_morx(&subtable, 4, &accel)}
	defer morph_subtable_cache_destroy(&caches[0])
	second_set, has_second_set := &caches[0].second_set.?
	if !testing.expect(t, has_second_set) {
		return
	}
	expect_slice(t, set_glyphs(second_set), []u32{2})
	descriptors := []Morph_Subtable_Descriptor{morph_subtable_cache_descriptor_morx(0, &subtable)}
	map_ := aat_map_default()
	defer aat_map_destroy(&map_)
	append(&map_.chain_flags, slice.clone_to_dynamic([]Range_Flags{{1, 0, max(u32)}}))

	font := aat_test_font(t, AAT_TEST_MORX_ONE)
	defer read_fonts.font_destroy(&font)
	shaper_font := shaper_font_make(&font)
	plan := shape_plan_make(&font, .Left_To_Right, nil, nil, nil)
	defer shape_plan_destroy(&plan)
	Output :: struct {
		glyph_id, cluster: u32,
		flags:             Glyph_Flags,
	}
	gated_outputs: [4][]Output
	for gated in ([]bool{true, false}) {
		if !gated {
			read_fonts.u32_set_destroy(second_set)
			caches[0].second_set = nil
		}
		for glyphs, case_index in ([][]u32{{1, 3}, {1, 3, 3, 3}, {1, 2}, {1, 2, 3, 3}}) {
			buffer := buffer_make()
			defer buffer_destroy(&buffer)
			for glyph, i in glyphs {
				buffer_push(&buffer, glyph, u32(i))
			}
			buffer_set_direction(&buffer, .Left_To_Right)
			buffer.flags = {.Produce_Unsafe_To_Concat}
			buffer_unsafe_to_concat(&buffer, nil, nil)
			c_ := aat_apply_context_make(&plan, shaper_font_layout(&shaper_font), SCALE_DEFAULT, &buffer)
			aat_apply_context_setup_buffer_glyph_set(&c_)
			testing.expect(t, apply_table(&c_, &map_, &accel, caches[:], descriptors))
			acts := slice.contains(glyphs, 2)
			testing.expect_value(t, buffer.idx, 0 if gated && !acts else len(glyphs))
			output := make([]Output, len(buffer_glyph_infos(&buffer)), context.temp_allocator)
			for info, i in buffer_glyph_infos(&buffer) {
				output[i] = {info.glyph_id, info.cluster, transmute(Glyph_Flags)info.mask & GLYPH_FLAGS_ALL}
			}
			if acts {
				testing.expect_value(t, output[0].glyph_id, 2)
				testing.expect_value(t, output[1].glyph_id, 1)
			}
			if gated {
				gated_outputs[case_index] = output
			} else {
				expect_slice(t, gated_outputs[case_index], output)
			}
		}
	}
}

@(test)
port__aat__morx__tests__legacy_negative_states_rearrange_and_check_end_of_text :: proc(t: ^testing.T) {
	testkit.begin(t)
	font := aat_test_font(t, AAT_TEST_MORX_ONE)
	defer read_fonts.font_destroy(&font)
	shaper_font := shaper_font_make(&font)
	plan := shape_plan_make(&font, .Left_To_Right, nil, nil, nil)
	defer shape_plan_destroy(&plan)
	for eot_entry in ([]u8{0, 2}) {
			//odinfmt: disable
		data := []u8{
			0, 6, 0, 8, 0, 20, 0, 26, // classes, class/state/entry offsets
			0, 1, 0, 2, 4, 5, // glyphs 1 and 2 have classes 4 and 5
			eot_entry, 0, 0, 0, 0, 2, // state -1, before the initial state
			0, 0, 0, 0, 1, 0, // state 0
			0, 20, 0, 0, // entry 0: return to state 0, no action
			0, 14, 0x80, 0, // entry 1: mark first, transition to state -1
			0, 14, 0x20, 3, // entry 2: swap first/last, stay in state -1
		}
		//odinfmt: enable
		machine, err := read_fonts.font_read_read(read_fonts.State_Table(read_fonts.No_Payload), {data})
		testing.expectf(t, err == nil, "%v", err)
		_, gated := morph_state_table_collect_second_glyphs(&machine, 4, rearrangement_entry_acts)
		testing.expect(t, !gated)
		accel := safe_to_break_accel_default()
		defer safe_to_break_accel_destroy(&accel)
		subtable := safe_to_break_accel_build_legacy(
			&accel,
			&machine,
			rearrangement_entry_acts,
			proc(entry: ^read_fonts.State_Entry(read_fonts.No_Payload)) -> bool {
				return driver_context_can_advance(Rearrangement_Ctx, entry)
			},
		)
		class_cache := cache_make(16, 8, 256, u16) // Class_Cache's parameters
		buffer := buffer_make()
		defer buffer_destroy(&buffer)
		for glyph in u32(1) ..= 3 {
			buffer_push(&buffer, glyph, glyph - 1)
		}
		ac := aat_apply_context_make(&plan, shaper_font_layout(&shaper_font), SCALE_DEFAULT, &buffer)
		ac.machine_class_cache = &class_cache
		ac.start_end_safe_to_break = morph_collect_start_end_safe_to_break(Rearrangement_Ctx, &machine)
		safe, safe_ok := safe_to_break_accel_subtable(&accel, subtable)
		testing.expect(t, safe_ok)
		ac.safe_to_break = safe

		ctx: Rearrangement_Ctx
		testing.expect(t, drive(&machine, &ctx, &ac))
		expect_slice(t, buffer_glyph_ids(&buffer), []u32{2, 1, 3})
		// Breaking before glyph 3 is unsafe only when the negative
		// state's end-of-text transition would rearrange the prefix.
		infos := buffer_glyph_infos(&buffer)
		testing.expect_value(t, .Unsafe_To_Break in transmute(Glyph_Flags)infos[2].mask, eot_entry == 2)
	}
}

rearrangement_entry_acts :: proc(entry: ^read_fonts.State_Entry(read_fonts.No_Payload)) -> bool {
	return driver_context_is_actionable(Rearrangement_Ctx, entry)
}

@(test)
port__aat__morx__tests__noncontextual_caches_collect_overlapping_lookup_segments :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The caches of `morx` and `mort` use the unfiltered collector. All 4096
	// segments cover the same range and share the value array.
	COUNT :: 4096
	VALUES_OFFSET :: 12 + 6 * COUNT
	lookup :: proc(last_glyph: int) -> [dynamic]u8 {
		bytes_ := make([dynamic]u8, context.temp_allocator)
		append_u16s(&bytes_, 4, 6, COUNT, 0, 0, 0)
		for _ in 0 ..< COUNT {
			append_u16s(&bytes_, last_glyph, 0, VALUES_OFFSET)
		}
		for _ in 0 ..= last_glyph {
			append_u16s(&bytes_, 1)
		}
		return bytes_
	}
	accel := safe_to_break_accel_default()
	defer safe_to_break_accel_destroy(&accel)

	table := lookup(65534)
	bytes_ := make([dynamic]u8, context.temp_allocator)
	append_u32s(&bytes_, 12 + len(table), 4, 0) // Non-contextual coverage.
	append(&bytes_, ..table[:])
	subtable, err := read_fonts.font_read_read(read_fonts.Morx_Subtable, {bytes_[:]})
	testing.expectf(t, err == nil, "%v", err)
	cache := morph_subtable_cache_make_morx(&subtable, 65535, &accel)
	defer morph_subtable_cache_destroy(&cache)
	testing.expect(t, cache.second_set == nil)
	testing.expect_value(t, cache.glyph_set.length, 65535)
	testing.expect(t, read_fonts.u32_set_contains(&cache.glyph_set, 0))
	testing.expect(t, read_fonts.u32_set_contains(&cache.glyph_set, 65534))
	testing.expect(t, !read_fonts.u32_set_contains(&cache.glyph_set, 65535))

	// Legacy mort uses a 16-bit subtable length, so use the same segment
	// pattern over a smaller glyph range and value array.
	legacy_table := lookup(999)
	legacy_bytes := make([dynamic]u8, context.temp_allocator)
	append_u16s(&legacy_bytes, 8 + len(legacy_table), 4, 0, 0)
	append(&legacy_bytes, ..legacy_table[:])
	legacy_subtable, legacy_err := read_fonts.font_read_read(read_fonts.Mort_Subtable, {legacy_bytes[:]})
	testing.expectf(t, legacy_err == nil, "%v", legacy_err)
	legacy_cache := morph_subtable_cache_make_mort(&legacy_subtable, 1000, &accel)
	defer morph_subtable_cache_destroy(&legacy_cache)
	testing.expect(t, legacy_cache.second_set == nil)
	testing.expect_value(t, legacy_cache.glyph_set.length, 1000)
	glyphs := set_glyphs(&legacy_cache.glyph_set)
	testing.expect_value(t, glyphs[0], 0)
	testing.expect_value(t, slice.last(glyphs), 999)
}

@(test)
port__aat__morx__tests__collect_initial_glyphs_bounds_extended_classes :: proc(t: ^testing.T) {
	testkit.begin(t)
	//odinfmt: disable
	data := highest_class_machine({
		0, 0, 0, 0, // entry 0: no action
		0, 0, 0x80, 0, // entry 1: mark first
	}, 32)
	//odinfmt: enable
	for n_classes in ([]int{1 << 16, 0xffff_ffff}) {
		put32(data, 0, n_classes)
		machine, err := read_fonts.font_read_read(read_fonts.Extended_State_Table(read_fonts.No_Payload), {data})
		testing.expectf(t, err == nil, "%v", err)
		glyphs := read_fonts.u32_set_empty()
		defer read_fonts.u32_set_destroy(&glyphs)
		collect_initial_glyphs(Rearrangement_Ctx, &machine, data, &glyphs, 2)
		expect_slice(t, set_glyphs(&glyphs), []u32{1})
	}
}

@(test)
port__aat__morx__tests__range_for_cluster_from_any_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Ranges of one, two, ... clusters; the last one runs to the end.
	ranges: [20]Range_Flags
	for &range, index in ranges {
		i := u32(index)
		range = {0, i * (i + 1) / 2, (i + 1) * (i + 2) / 2 - 1}
	}
	ranges[len(ranges) - 1].cluster_last = FEATURE_GLOBAL_END
	for last_range in 0 ..< len(ranges) {
		for flags, range in ranges {
			for cluster in ([]u32{flags.cluster_first, flags.cluster_last}) {
				testing.expect_value(t, range_for_cluster(ranges[:], last_range, cluster), range)
			}
		}
	}
}

// An `Aat_Map` for the given `morx` table, with a `liga` range for each of
// `length` clusters, on when `i % period != 0`. Free it with `aat_map_destroy`.
compile_liga_ranges :: proc(t: ^testing.T, morx_bytes: []u8, length: u32, period: u32) -> Aat_Map {
	// A `feat` table exposing feature type 1 (ligatures) with settings 2 (on)
	// and 3 (off), so `liga` ranges can be added to a map builder.
	//odinfmt: disable
	feat_bytes := []u8{
		0, 1, 0, 0,   0, 1,   0, 0,   0, 0, 0, 0,        // version 1.0, one feature name
		0, 1,   0, 2,   0, 0, 0, 0x18,   0, 0,   1, 0,  // feature 1, 2 settings at offset 24
		0, 2, 1, 0,   0, 3, 1, 0,                    // settings 2 and 3
	}
	//odinfmt: enable
	morx, morx_err := read_fonts.font_read_read(read_fonts.Morx, {morx_bytes})
	testing.expectf(t, morx_err == nil, "%v", morx_err)
	feat, feat_err := read_fonts.font_read_read(read_fonts.Feat, {feat_bytes})
	testing.expectf(t, feat_err == nil, "%v", feat_err)
	tables := Cached_Aat_Tables {
		morx = morx,
		feat = feat,
	}
	aat := Aat_Data{nil, &tables}
	builder := aat_map_builder_make(nil)
	defer aat_map_builder_destroy(&builder)
	for i in 0 ..< length {
		feature := Feature {
			tag   = {'l', 'i', 'g', 'a'},
			value = u32(i % period != 0),
			start = i,
			end   = i + 1,
		}
		aat_map_builder_add_feature(&builder, &aat, &feature)
	}
	map_ := aat_map_default()
	aat_map_builder_compile(&builder, &aat, &map_)
	return map_
}

// An `Aat_Map` for a `morx` table with one chain that turns glyph 1 into glyph
// 2 when common ligatures are on (off by default), followed by `empty_chains`
// chains that react to no feature. Free it with `aat_map_destroy`.
compile_ranged_liga_map :: proc(t: ^testing.T, empty_chains: int, length: u32, period: u32) -> Aat_Map {
	morx := make([dynamic]u8, context.temp_allocator)
	append_u32s(&morx, 0x2_0000, 1 + empty_chains) // version 2, chain count
	//odinfmt: disable
	append(&morx,
		0, 0, 0, 0, // defaultFlags = 0
		0, 0, 0, 0x3C, // chainLength = 60
		0, 0, 0, 2, // nFeatureEntries = 2
		0, 0, 0, 1, // nSubtables = 1
		0, 1, 0, 2, 0, 0, 0, 1, 0xFF, 0xFF, 0xFF, 0xFF, // type 1, setting 2 (on)
		0, 1, 0, 3, 0, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFE, // type 1, setting 3 (off)
		0, 0, 0, 0x14, // subtable length = 20
		0x20, 0, 0, 4, // coverage: all directions, noncontextual
		0, 0, 0, 1, // subFeatureFlags = 1
		0, 8, 0, 1, 0, 1, 0, 2, // lookup format 8: glyph 1 -> glyph 2
	)
	//odinfmt: enable
	for _ in 0 ..< empty_chains {
		// defaultFlags 0, chainLength 16, 0 feature entries, 0 subtables.
		append_u32s(&morx, 0, 16, 0, 0)
	}
	return compile_liga_ranges(t, morx[:], length, period)
}

@(test)
port__aat__morx__tests__equal_flag_ranges_merge_per_chain :: proc(t: ^testing.T) {
	testkit.begin(t)
	LENGTH :: 100
	PERIOD :: 3
	EMPTY_CHAINS :: 5
	map_ := compile_ranged_liga_map(t, EMPTY_CHAINS, LENGTH, PERIOD)
	defer aat_map_destroy(&map_)
	if !testing.expect_value(t, len(map_.chain_flags), 1 + EMPTY_CHAINS) {
		return
	}
	// Chains that react to nothing collapse to a single entry spanning the
	// whole text, instead of one entry per feature range.
	for chain in map_.chain_flags[1:] {
		if testing.expect_value(t, len(chain), 1) {
			testing.expect_value(t, chain[0].cluster_first, 0)
			testing.expect_value(t, chain[0].cluster_last, FEATURE_GLOBAL_END)
		}
	}
	// The reacting chain keeps distinct ranges but still merges equal-flag
	// neighbours, so it has more than one entry and fewer than one per range.
	reacting := map_.chain_flags[0][:]
	testing.expect(t, len(reacting) > 1)
	testing.expect(t, len(reacting) < LENGTH)
	testing.expect_value(t, slice.last(reacting).cluster_last, FEATURE_GLOBAL_END)
	// The flag seen at every cluster matches the feature the caller set there.
	range := 0
	for i in u32(0) ..< LENGTH {
		range = range_for_cluster(reacting, range, i)
		testing.expect_value(t, reacting[range].flags != 0, i % PERIOD != 0)
	}
	// Well within budget.
	testing.expect(t, map_.budget >= 0)
	// The empty chains do not perturb the reacting chain's compiled ranges.
	baseline := compile_ranged_liga_map(t, 0, LENGTH, PERIOD)
	defer aat_map_destroy(&baseline)
	expect_slice(t, baseline.chain_flags[0][:], reacting)
}

@(test)
port__aat__morx__tests__budget_bounds_chains_times_ranges :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The product of chains and ranges is what must not be paid in full,
	// in time or memory.
	LENGTH :: 2000
	PERIOD :: 2
	EMPTY_CHAINS :: 20_000
	map_ := compile_ranged_liga_map(t, EMPTY_CHAINS, LENGTH, PERIOD)
	defer aat_map_destroy(&map_)
	if !testing.expect_value(t, len(map_.chain_flags), 1 + EMPTY_CHAINS) {
		return
	}
	// The budget was exhausted, so compilation stopped before the last
	// ranges and the reacting chain holds fewer entries than there are
	// ranges.
	reacting := map_.chain_flags[0][:]
	testing.expect(t, map_.budget < 0)
	testing.expect(t, len(reacting) < LENGTH)
	// The ranges compiled before the budget ran out are still correct, and
	// the last one extends to the end of the text.
	testing.expect_value(t, slice.last(reacting).cluster_last, FEATURE_GLOBAL_END)
	range := 0
	for i in u32(0) ..< 100 {
		range = range_for_cluster(reacting, range, i)
		testing.expect_value(t, reacting[range].flags != 0, i % PERIOD != 0)
	}
	// Empty chains still collapse to a single entry, however many ranges.
	testing.expect_value(t, len(map_.chain_flags[1]), 1)
}

@(test)
port__aat__morx__tests__budget_bounds_unparseable_chains :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A morx whose chains are all too short to parse (chainLength 4): the
	// chain iterator advances four bytes and yields an error for each. They
	// compile nothing, but are still visited once per range, so they must be
	// charged or compilation is quadratic in the number of ranges at no cost.
	N_CHAINS :: 20_000
	morx := make([dynamic]u8, context.temp_allocator)
	append_u32s(&morx, 0x2_0000, N_CHAINS) // version 2, chain count
	// Every four-byte word reads as 4, so each chain's length field (the
	// u32 after its four-byte defaultFlags) is 4. A couple of extra words
	// keep the final length read in bounds.
	for _ in 0 ..< N_CHAINS + 2 {
		append_u32s(&morx, 4)
	}
	map_ := compile_liga_ranges(t, morx[:], 2000, 2)
	defer aat_map_destroy(&map_)
	// The unparseable chains were visited and charged, exhausting the
	// budget before all ranges were compiled.
	testing.expect(t, len(map_.chain_flags) > 1000)
	testing.expect(t, map_.budget < 0)
	// None of them store any range, so the map stays empty.
	for chain in map_.chain_flags {
		testing.expect_value(t, len(chain), 0)
	}
}

// ---- buffer_2.odin ----

// A buffer of `count` glyphs 0 at cluster 0, with positions. Free it with
// `buffer_destroy`.
buffer_of_length :: proc(count: int) -> Buffer {
	buffer := buffer_make()
	resize(&buffer.info, count)
	resize(&buffer.pos, count)
	buffer.len = count
	return buffer
}

@(test)
port__buffer__tests__ascii_props_match_the_unicode_backend :: proc(t: ^testing.T) {
	testkit.begin(t)
	for glyph_id in u32(0) ..< 128 {
		info := Glyph_Info {
			glyph_id = glyph_id,
		}
		flags: Scratch_Flags
		glyph_info_init_unicode_props(&info, &flags)
		testing.expect_value(t, glyph_info_unicode_props(&info), u16(general_category_for(glyph_id)))
		testing.expect_value(t, flags, Scratch_Flags{})
	}
}

@(test)
port__buffer__tests__flag_ranges_follow_cluster_monotonicity :: proc(t: ^testing.T) {
	testkit.begin(t)
	FEATURE :: Mask(0x100)
	flag := transmute(Mask)Glyph_Flags{.Unsafe_To_Break}
	for level in Cluster_Level_Code(0) ..= 3 {
		// Both monotone directions remain valid at every level.
		cases := make([dynamic][]u32, context.temp_allocator)
		append(&cases, []u32{1, 1, 2, 3}, []u32{3, 2, 1, 1})
		if !cluster_level_is_monotone(cluster_level_make(level)) {
			// Interior minimum; repeated minima must not stop flagging.
			append(&cases, []u32{3, 1, 2, 4}, []u32{1, 2, 1, 3}, []u32{4, 1, 2, 1})
		}
		for clusters in cases {
			buffer := buffer_of_length(len(clusters))
			defer buffer_destroy(&buffer)
			buffer.cluster_level = level
			for &info, i in buffer.info {
				info.cluster = clusters[i]
				info.mask = FEATURE
			}
			minimum := slice.min(clusters)
			count := len(clusters)
			testing.expect_value(t, buffer_infos_find_min_cluster(&buffer, buffer.info[:], 0, count, nil), minimum)
			// An existing minimum is included, even outside the range.
			testing.expect_value(t, buffer_infos_find_min_cluster(&buffer, buffer.info[:], 0, count, 0), 0)
			buffer_infos_set_glyph_flags(&buffer, false, 0, count, minimum, flag)
			for info in buffer.info {
				testing.expect_value(t, info.mask, FEATURE | (0 if info.cluster == minimum else flag))
			}
			remaining := buffer.max_ops
			testing.expect_value(t, buffer_infos_find_min_cluster(&buffer, buffer.info[:], 2, 2, 7), 7)
			buffer_infos_set_glyph_flags(&buffer, false, 2, 2, minimum, flag)
			testing.expect_value(t, buffer.max_ops, remaining)
		}
	}
}

@(test)
port__buffer__tests__enter_caps_the_work_budget_for_long_inputs :: proc(t: ^testing.T) {
	testkit.begin(t)
	// At this length the uncapped allowance is 2^32.
	buffer := buffer_of_length(1 << 16)
	defer buffer_destroy(&buffer)
	buffer.max_ops = 0
	buffer_enter(&buffer)
	testing.expect_value(t, buffer.max_ops, BUFFER_MAX_OPS_DEFAULT)
}

@(test)
port__buffer__tests__clear_undoes_what_an_unfinished_shape_leaves :: proc(t: ^testing.T) {
	testkit.begin(t)
	buffer := buffer_of_length(4)
	defer buffer_destroy(&buffer)
	// Shaping stopped after `buffer_enter` and a variable allocation, without
	// `buffer_leave`.
	buffer_enter(&buffer)
	buffer_allocate_unicode_vars(&buffer)
	testing.expect(t, buffer.allocated_var_bits != 0)
	testing.expect(t, buffer.max_len < BUFFER_MAX_LEN_DEFAULT)
	testing.expect(t, buffer.max_ops < BUFFER_MAX_OPS_DEFAULT)
	buffer_clear(&buffer)
	testing.expect_value(t, buffer.max_len, BUFFER_MAX_LEN_DEFAULT)
	testing.expect_value(t, buffer.max_ops, BUFFER_MAX_OPS_DEFAULT)
	testing.expect_value(t, buffer.allocated_var_bits, 0)
}

@(test)
port__buffer__tests__set_masks_stops_once_the_operation_limit_is_spent :: proc(t: ^testing.T) {
	testkit.begin(t)
	buffer := buffer_make()
	defer buffer_destroy(&buffer)
	push_str(&buffer, "abcd")
	all_masks :: proc(buffer: ^Buffer, mask: Mask) -> bool {
		for info in buffer_glyph_infos(buffer) {
			if info.mask != mask {
				return false
			}
		}
		return true
	}
	// Room for one full pass; the second one overruns the limit.
	buffer.max_ops = 2 * i32(buffer.len) - 1
	order: Maybe(Cluster_Order)
	buffer_set_masks(&buffer, 1, 1, 0, max(u32), &order)
	testing.expect(t, buffer.successful)
	testing.expect(t, all_masks(&buffer, 1))

	// The pass that spends the limit fails the buffer without scanning...
	buffer_set_masks(&buffer, 2, 2, 1, 2, &order)
	testing.expect(t, !buffer.successful)
	testing.expect(t, all_masks(&buffer, 1))
	spent := buffer.max_ops

	// ...and later passes neither scan nor charge, so `max_ops` cannot
	// keep sinking (and wrapping) under a long list of ranged features.
	for value in ([]Mask{4, 8}) {
		buffer_set_masks(&buffer, value, value, 0, max(u32), &order)
	}
	testing.expect_value(t, buffer.max_ops, spent)
	testing.expect(t, all_masks(&buffer, 1))
}

@(test)
port__buffer__tests__merge_out_clusters_charges_what_it_walks :: proc(t: ^testing.T) {
	testkit.begin(t)
	buffer := buffer_of_length(1000)
	defer buffer_destroy(&buffer)
	for &info, i in buffer.info {
		info.cluster = u32(i / 500)
	}
	buffer.have_output = true
	buffer.idx = buffer.len
	buffer.out_len = buffer.len

	// Merging across the boundary rewrites the whole second half.
	ops := buffer.max_ops
	buffer_merge_out_clusters(&buffer, 499, 501)
	for info in buffer_out_info(&buffer) {
		testing.expect_value(t, info.cluster, 0)
	}
	testing.expect_value(t, buffer.max_ops, ops - 2 - 499)

	// A range already inside the merged cluster is not walked again.
	ops = buffer.max_ops
	buffer_merge_out_clusters(&buffer, 998, 1000)
	testing.expect_value(t, buffer.max_ops, ops - 2)
	testing.expect(t, buffer.successful)
}

@(test)
port__buffer__tests__clear_positions_touches_only_live_items :: proc(t: ^testing.T) {
	testkit.begin(t)
	buffer := buffer_of_length(4)
	defer buffer_destroy(&buffer)
	buffer.pos[3].x_advance = 7
	buffer.pos[0].x_advance = 7
	buffer.len = 1

	buffer_clear_positions(&buffer)

	testing.expect_value(t, buffer.pos[0].x_advance, 0)
	testing.expect_value(t, buffer.pos[3].x_advance, 7)
}

@(test)
port__buffer__tests__glyph_set_holds_wide_glyph_ids_in_any_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	// One glyph per 512-id page, descending, mixed with ordinary ids:
	// the worst order for building the set's sorted page map.
	PAGES :: 4096
	buffer := buffer_of_length(3 * PAGES)
	defer buffer_destroy(&buffer)
	expected := read_fonts.u32_set_empty()
	defer read_fonts.u32_set_destroy(&expected)
	for i in 0 ..< PAGES {
		page := u32(PAGES - i)
		for glyph, j in ([3]u32{page * 512 + 1, page % 3, u32(max(u16))}) {
			buffer.info[3 * i + j].glyph_id = glyph
			read_fonts.u32_set_insert(&expected, glyph)
		}
	}
	buffer_update_glyph_set(&buffer)
	expect_slice(t, set_glyphs(&buffer.glyph_set), set_glyphs(&expected))
	testing.expect(t, read_fonts.u32_set_contains(&buffer.glyph_set, u32(max(u16))))
	testing.expect(t, read_fonts.u32_set_contains(&buffer.glyph_set, PAGES * 512 + 1))
}

// ---- ot_apply_2.odin ----

@(test)
port__ot__apply__tests__skipped_run_charges_do_not_clamp_the_count :: proc(t: ^testing.T) {
	testkit.begin(t)
	LIMIT :: int(max(i32))
	for count in ([]int{1, 31, 32, max(int), 32 * LIMIT, 32 * (LIMIT + 1)}) {
		for budget in ([]i32{max(i32), 0, -1, min(i32) + 1, min(i32)}) {
			for successful in ([]bool{false, true}) {
				buffer := buffer_make()
				defer buffer_destroy(&buffer)
				buffer.max_ops = budget
				buffer.successful = successful
				spend_skip_ops(&buffer, count)
				expected := i32(max(i128(budget) - i128(count / 32), i128(min(i32))))
				testing.expect_value(t, buffer.max_ops, expected)
				testing.expect_value(t, buffer.successful, successful && expected >= 0)
			}
		}
	}
}

@(test)
port__ot__apply__tests__skipping_iterator_preserves_budget_and_unsafe_endpoints :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 2 is an ignorable that fails the predicate; 1 matches and 3 is a
	// visible nonmatch. Try direct matches, skipped runs and both ends.
	for reverse in ([]bool{false, true}) {
		for skips in ([]int{0, 1, 3, 70}) {
			for terminal in ([]u32{1, 3, 0}) { 	// 0 for none
				charge := i32(skips / 32)
				for budget in ([]i32{0, charge, charge - 1, min(i32) + 1}) {
					for successful in ([]bool{false, true}) {
						check_skipping_iterator(t, reverse, skips, terminal, budget, successful)
					}
				}
			}
		}
	}
}

check_skipping_iterator :: proc(
	t: ^testing.T,
	reverse: bool,
	skips: int,
	terminal: u32,
	budget: i32,
	successful: bool,
) {
	glyphs := make([dynamic]u32, context.temp_allocator)
	append(&glyphs, 0)
	for _ in 0 ..< skips {
		append(&glyphs, 2)
	}
	if terminal != 0 {
		// Leave unvisited glyphs beyond the result so the
		// unsafe endpoint need not be a buffer boundary.
		append(&glyphs, terminal, 3, 3)
	}
	if reverse {
		slice.reverse(glyphs[:])
	}
	buffer := buffer_of_length(len(glyphs))
	defer buffer_destroy(&buffer)
	for &info, i in buffer.info {
		info.glyph_id = glyphs[i]
		info.mask = 1
		if glyphs[i] == 2 {
			glyph_info_set_default_ignorable(&info)
		}
	}
	buffer.max_ops = budget
	buffer.successful = successful
	if reverse {
		buffer.have_output = true
		buffer.out_len = buffer.len
	}
	layout := Layout_Data {
		ot           = &empty_ot_data,
		aat          = &empty_aat_data,
		units_per_em = 1000,
	}
	ctx := apply_context_make(.Gsub, layout, SCALE_DEFAULT, &buffer)
	ctx.matcher.mask = 1
	matches_one :: proc(env: rawptr, info: ^Glyph_Info, value: u32) -> bool {
		return value == 9 && info.glyph_id == 1
	}
	iter := skipping_iterator_with_match_fn(&ctx, false, Match_Func{call = matches_one})
	iter.buf_idx = iter.buf_len - 1 if reverse else 0
	unsafe_end := max(int)
	matched: bool
	if reverse {
		matched = skipping_iterator_prev(&iter, &unsafe_end, 9)
	} else {
		matched = skipping_iterator_next(&iter, &unsafe_end, 9)
	}
	testing.expect_value(t, matched, terminal == 1)
	walked := skips + int(terminal != 0)
	expected_index := iter.buf_len - 1 - walked if reverse else walked
	testing.expect_value(t, iter.buf_idx, expected_index)
	expected_end := max(int)
	if !matched {
		expected_end = max(expected_index, 1) - 1 if reverse else expected_index + 1
	}
	testing.expect_value(t, unsafe_end, expected_end)
	remaining := i32(max(i64(budget) - i64(skips / 32), i64(min(i32))))
	testing.expect_value(t, buffer.max_ops, remaining)
	// Only a run of skipped glyphs is charged, and only then is the budget looked at.
	testing.expect_value(t, buffer.successful, successful && (skips == 0 || remaining >= 0))
}

// ---- ot_gpos.odin ----

@(test)
port__ot__gpos__tests__cursive_only_attachments_do_not_allocate_advance_sums :: proc(t: ^testing.T) {
	testkit.begin(t)
	pos: [2]Glyph_Position
	pos[0].y_offset = 20
	pos[1].y_offset = 10
	glyph_position_set_attach_type(&pos[1], ATTACH_TYPE_CURSIVE)
	glyph_position_set_attach_chain(&pos[1], -1)
	sums := advance_sums(pos[:])
	testing.expect(t, sums == nil)
	propagate_attachment_offsets(pos[:], sums, 2, 1, .Left_To_Right, MAX_NESTING_LEVEL)
	testing.expect_value(t, pos[1].y_offset, 30)
}

@(test)
port__ot__gpos__tests__mark_advance_correction_saturates_the_exact_mixed_sign_sum :: proc(t: ^testing.T) {
	testkit.begin(t)
	pos: [3]Glyph_Position
	pos[0].x_advance = 1
	pos[1].x_advance = -1
	pos[2].x_offset = min(i32)
	glyph_position_set_attach_type(&pos[2], ATTACH_TYPE_MARK)
	glyph_position_set_attach_chain(&pos[2], -2)
	sums := advance_sums(pos[:], context.temp_allocator)
	propagate_attachment_offsets(pos[:], sums, 3, 2, .Left_To_Right, MAX_NESTING_LEVEL)
	// The exact net advance is zero. Per-step saturation would instead
	// lose the first subtraction's underflow and produce `min(i32) + 1`.
	testing.expect_value(t, pos[2].x_offset, min(i32))
}

@(test)
port__ot__gpos__tests__propagate_attachment_offsets_undoes_advances_between_mark_and_base :: proc(t: ^testing.T) {
	testkit.begin(t)
	// One base followed by three marks, or preceded by them as `kerx` can
	// produce, with distinct advances so that each range of the advance sums
	// is pinned.
	mark_offsets :: proc(direction: Direction, marks_first: bool) -> [4]i32 {
		pos: [4]Glyph_Position
		base := 3 if marks_first else 0
		for &p, i in pos {
			p.x_advance = 100 * (i32(i) + 1)
			if i != base {
				glyph_position_set_attach_type(&p, ATTACH_TYPE_MARK)
				glyph_position_set_attach_chain(&p, i16(base - i))
			}
		}
		sums := advance_sums(pos[:], context.temp_allocator)
		for i in 0 ..< len(pos) {
			if glyph_position_attach_chain(&pos[i]) != 0 {
				propagate_attachment_offsets(pos[:], sums, len(pos), i, direction, MAX_NESTING_LEVEL)
			}
		}
		return {pos[0].x_offset, pos[1].x_offset, pos[2].x_offset, pos[3].x_offset}
	}
	testing.expect_value(t, mark_offsets(.Left_To_Right, false), [4]i32{0, -100, -300, -600})
	testing.expect_value(t, mark_offsets(.Right_To_Left, false), [4]i32{0, 200, 500, 900})
	testing.expect_value(t, mark_offsets(.Left_To_Right, true), [4]i32{600, 500, 300, 0})
	testing.expect_value(t, mark_offsets(.Right_To_Left, true), [4]i32{-900, -700, -400, 0})
}

// ---- ot_lookup_build_2.odin ----

// Appends `value` `count` times.
append_repeated :: proc(bytes_: ^[dynamic]u8, value: int, count: int) {
	for _ in 0 ..< count {
		append_u16s(bytes_, value)
	}
}

// Whether building the lookup at the start of `data` spends the whole `budget`.
build_exhausts :: proc(data: []u8, budget: Budget, is_subst := true) -> bool {
	budget := budget
	lookup, err := lookup_built(data, is_subst, &budget)
	defer cached_lookup_destroy(&lookup)
	return err == .Exhausted
}

// Expects that the lookup at the start of `data` fits its budget and has one
// subtable.
expect_one_subtable :: proc(t: ^testing.T, data: []u8, loc := #caller_location) {
	budget := budget_for_table_bytes(len(data))
	lookup, err := lookup_built(data, true, &budget)
	defer cached_lookup_destroy(&lookup)
	testing.expect_value(t, err, Build_Error.None, loc = loc)
	testing.expect_value(t, len(lookup.subtables), 1, loc = loc)
}

// A ChainContextFormat1 lookup on glyph 1 whose one rule set, at byte 22,
// lists `rule_count` offsets to a single rule with one input glyph and a
// lookahead of `lookahead_len` glyphs.
aliased_chain_rules :: proc(rule_count: int, lookahead_len: int) -> [dynamic]u8 {
	data := u16s(6, 0, 1, 8) // Lookup.
	append_u16s(&data, 1, 8, 1, 14, 1, 1, 1) // Subtable, coverage.
	append_u16s(&data, rule_count)
	append_repeated(&data, 2 + 2 * rule_count, rule_count)
	append_u16s(&data, 0, 1, lookahead_len)
	append_repeated(&data, 1, lookahead_len)
	append_u16s(&data, 0)
	return data
}

@(test)
port__ot__lookup__build__tests__aliased_chain_rules_are_charged_by_their_length :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Many offsets to one long rule exhaust the budget; one does not.
	data := aliased_chain_rules(1, 2000)
	testing.expect(t, !build_exhausts(data[:], budget_make(1 << 20, 1 << 20)))
	data = aliased_chain_rules(1000, 2000)
	testing.expect(t, build_exhausts(data[:], budget_make(1 << 20, 1 << 20)))
}

@(test)
port__ot__lookup__build__tests__a_readable_first_rule_does_not_exempt_later_rules :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The first rule set offset points to an appended, valid chain rule
	// with one input glyph and no lookahead. The glyph digest gives up
	// on it (no second glyph), which must not stop the remaining aliased
	// rules from being charged.
	data := aliased_chain_rules(1000, 2000)
	put16(data[:], 24, len(data) - 22)
	append_u16s(&data, 1, 2, 1, 0, 0)
	testing.expect(t, build_exhausts(data[:], budget_make(1 << 20, 1 << 20)))
}

@(test)
port__ot__lookup__build__tests__an_unreadable_first_rule_does_not_exempt_later_rules :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := aliased_chain_rules(1000, 2000)
	put16(data[:], 24, int(max(u16)))
	testing.expect(t, build_exhausts(data[:], budget_make(1 << 20, 1 << 20)))
}

@(test)
port__ot__lookup__build__tests__absent_input_classes_do_not_exempt_the_rules :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A missing input class definition makes the class digest give up at
	// once, before it walks any rule. The rules must be charged anyway.
	for rule_count in ([]int{1, 1000}) {
		// A ChainContextFormat2 lookup on glyph 1 with no input class
		// definition, whose one rule set lists the offsets to a single
		// class rule with a lookahead of 2000 classes.
		data := u16s(6, 0, 1, 8) // Lookup.
		// Format 2 subtable: coverage at 14, no class defs, rule set at 20.
		append_u16s(&data, 2, 14, 0, 0, 0, 1, 20)
		append_u16s(&data, 1, 1, 1) // Coverage of glyph 1.
		append_u16s(&data, rule_count)
		append_repeated(&data, 2 + 2 * rule_count, rule_count)
		append_u16s(&data, 0, 1, 2000)
		append_repeated(&data, 1, 2000)
		append_u16s(&data, 0)
		testing.expect_value(t, build_exhausts(data[:], budget_make(1 << 20, 1 << 20)), rule_count > 1)
	}
}

// A contextual lookup with a one-glyph input and records whose sequence
// indices fall outside that input. No record reaches the runtime recursion
// charge, so construction must account for them.
context_with_skipped_records :: proc(chained: bool, format: int, count: int) -> [dynamic]u8 {
	data := u16s(6 if chained else 5, 0, 1, 8)
	switch format {
	case 1:
		append_u16s(&data, 1, 8, 1, 14)
	case 2:
		if chained {
			append_u16s(&data, 2, 14, 0, 0, 0, 1, 20)
		} else {
			append_u16s(&data, 2, 10, 0, 1, 16)
		}
	case 3:
		if chained {
			append_u16s(&data, 3, 0, 1, 12 + 4 * count, 0, count)
		} else {
			append_u16s(&data, 3, 1, count, 8 + 4 * count)
		}
	}
	if format != 3 {
		append_u16s(&data, 1, 1, 1) // Coverage of glyph 1.
		append_u16s(&data, 1, 4) // One rule at offset 4.
		if chained {
			append_u16s(&data, 0, 1, 0, count)
		} else {
			append_u16s(&data, 1, count)
		}
	}
	for _ in 0 ..< count {
		append_u16s(&data, 1, 0)
	}
	if format == 3 {
		append_u16s(&data, 1, 1, 1) // Input coverage.
	}
	return data
}

@(test)
port__ot__lookup__build__tests__context_lookup_records_are_charged_on_every_build :: proc(t: ^testing.T) {
	testkit.begin(t)
	for chained in ([]bool{false, true}) {
		for format in 1 ..= 3 {
			for is_subst in ([]bool{false, true}) {
				data := context_with_skipped_records(chained, format, 1000)
				if !is_subst {
					// GPOS context lookup types are two above GSUB's.
					data[1] += 2
				}
				budget := budget_make(1 << 20, max(int))
				builds := 0
				// Distinct lookup-list entries can alias this lookup.
				// One build fits; 4 MB of repeated record visits don't.
				for ; builds < 1000; builds += 1 {
					lookup, err := lookup_built(data[:], is_subst, &budget)
					defer cached_lookup_destroy(&lookup)
					if err == .Exhausted {
						break
					}
					testing.expect_value(t, len(lookup.subtables), 1)
				}
				testing.expectf(
					t,
					builds >= 1 && builds < 1000,
					"chained %v, format %d, subst %v: %d builds",
					chained,
					format,
					is_subst,
					builds,
				)
				work, _ := budget_remaining(&budget)
				testing.expect(t, work < 8192)
			}
		}
	}
}

@(test)
port__ot__lookup__build__tests__plain_context_input_arrays_are_charged :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Many rule offsets alias one long input, with no lookup records.
	RULE_COUNT :: 1000
	INPUT_COUNT :: 2000
	data := u16s(5, 0, 1, 8, 1, 8, 1, 14, 1, 1, 1)
	append_u16s(&data, RULE_COUNT)
	append_repeated(&data, 2 + 2 * RULE_COUNT, RULE_COUNT)
	append_u16s(&data, INPUT_COUNT, 0)
	append_repeated(&data, 1, INPUT_COUNT - 1)
	testing.expect(t, build_exhausts(data[:], budget_make(1 << 20, 1 << 20)))
}

// A GSUB ChainContextFormat3 lookup whose `subtable_count` offsets all
// alias one subtable with a one-glyph input and `lookahead_len`
// lookahead coverage offsets, all aliasing one coverage (glyph 1).
aliased_lookahead_context :: proc(subtable_count: int, lookahead_len: int) -> [dynamic]u8 {
	data := u16s(6, 0, subtable_count)
	append_repeated(&data, 6 + 2 * subtable_count, subtable_count)
	// Format 3: no backtrack, one input, `lookahead_len` lookahead, no
	// records. One coverage follows.
	coverage := 12 + 2 * lookahead_len
	append_u16s(&data, 3, 0, 1, coverage, lookahead_len)
	append_repeated(&data, coverage, lookahead_len)
	append_u16s(&data, 0, 1, 1, 1)
	return data
}

// As `aliased_lookahead_context`, with a ReverseChainSingleSubstFormat1
// subtable of one substitute.
aliased_lookahead_reverse :: proc(subtable_count: int, lookahead_len: int) -> [dynamic]u8 {
	data := u16s(8, 0, subtable_count)
	append_repeated(&data, 6 + 2 * subtable_count, subtable_count)
	coverage := 12 + 2 * lookahead_len
	append_u16s(&data, 1, coverage, 0, lookahead_len)
	append_repeated(&data, coverage, lookahead_len)
	append_u16s(&data, 1, 2) // One substitute glyph.
	append_u16s(&data, 1, 1, 1) // Coverage of glyph 1.
	return data
}

@(test)
port__ot__lookup__build__tests__long_coverage_arrays_are_charged_even_when_read_lazily :: proc(t: ^testing.T) {
	testkit.begin(t)
	// One subtable with a long lookahead is accepted and retained, which
	// also confirms the bytes reach the lazy-coverage path.
	expect_one_subtable(t, aliased_lookahead_context(1, 2000)[:])
	expect_one_subtable(t, aliased_lookahead_reverse(1, 2000)[:])
	// Thousands of subtables aliasing that lookahead overrun the budget,
	// although the array is read lazily and never cached.
	for data in ([][dynamic]u8{aliased_lookahead_context(3000, 2000), aliased_lookahead_reverse(3000, 2000)}) {
		testing.expect(t, build_exhausts(data[:], budget_for_table_bytes(len(data))))
	}
}

// The start of a GSUB ligature lookup of `set_count` glyphs from 1, whose set
// offsets, at byte 14, are still to be written.
ligature_lookup_header :: proc(set_count: int) -> [dynamic]u8 {
	data := u16s(4, 0, 1, 8, 1, 0, set_count)
	append_repeated(&data, 0, set_count)
	// A range coverage avoids a large glyph array.
	put16(data[:], 10, len(data) - 8)
	append_u16s(&data, 2, 1, 1, set_count, 0)
	return data
}

@(test)
port__ot__lookup__build__tests__aliased_ligature_components_are_charged :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The lookup's set offsets all alias one set, whose ligature offsets all
	// alias one ligature of `component_count` glyphs.
	aliased :: proc(set_count: int, ligature_count: int, component_count: int) -> [dynamic]u8 {
		data := ligature_lookup_header(set_count)
		// Ligature offsets are relative to the set, not the subtable.
		set_offset := len(data) - 8
		append_u16s(&data, ligature_count)
		append_repeated(&data, 2 + 2 * ligature_count, ligature_count)
		// The ligature: its glyph, its count, and `component_count - 1`
		// stored components.
		append_u16s(&data, 9, component_count)
		append_repeated(&data, 1, component_count - 1)
		for i in 0 ..< set_count {
			put16(data[:], 14 + 2 * i, set_offset)
		}
		return data
	}
	// A single long ligature is accepted, so one legitimate ligature is not
	// over-charged.
	expect_one_subtable(t, aliased(1, 1, 64)[:])
	// Thousands of sets aliasing one set whose offsets all alias one long
	// ligature overrun the budget, although the set and offset counts
	// alone would not.
	data := aliased(1000, 1000, 64)
	testing.expect(t, build_exhausts(data[:], budget_for_table_bytes(len(data))))
}

@(test)
port__ot__lookup__build__tests__a_singleton_ligature_does_not_exempt_later_sets :: proc(t: ^testing.T) {
	testkit.begin(t)
	SET_COUNT :: 2000
	LIGATURE_COUNT :: 3000
	data := ligature_lookup_header(SET_COUNT)
	singleton_offset := len(data) - 8
	append_u16s(&data, 1, 4, 3, 1) // Set and singleton ligature.
	large_set_offset := len(data) - 8
	append_u16s(&data, LIGATURE_COUNT)
	append_repeated(&data, 2 + 2 * LIGATURE_COUNT, LIGATURE_COUNT)
	append_u16s(&data, 3, 3, 2, 3) // A three-component ligature.
	for i in 0 ..< SET_COUNT {
		put16(data[:], 14 + 2 * i, large_set_offset)
	}
	// All sets are large: the walk exhausts its budget.
	testing.expect(t, build_exhausts(data[:], budget_for_table_bytes(len(data))))
	// Giving up on the digest in the first set must not bypass that work.
	put16(data[:], 14, singleton_offset)
	testing.expect(t, build_exhausts(data[:], budget_for_table_bytes(len(data))))
}

@(test)
port__ot__lookup__build__tests__extension_subtables_against_the_lookup_direction_are_skipped :: proc(t: ^testing.T) {
	testkit.begin(t)
	// An extension lookup over a SingleSubst of glyph 3 and a
	// ReverseChainSingleSubst of glyph 1. Each subtable is followed by its
	// coverage.
	single := []int{1, 6, 1, 1, 1, 3}
	reverse := []int{1, 12, 0, 0, 1, 1, 1, 1, 1}
	for reverse_first in ([]bool{false, true}) {
		first, first_type, second, second_type := single, 1, reverse, 8
		if reverse_first {
			first, first_type, second, second_type = second, second_type, first, first_type
		}
		// Lookup table with the two ExtensionSubstFormat1 subtables at 10
		// and 18, which point at the subtables that follow them.
		data := u16s(7, 0, 2, 10, 18)
		append_u16s(&data, 1, first_type, 0, 16)
		append_u16s(&data, 1, second_type, 0, 8 + 2 * len(first))
		append_u16s(&data, ..first)
		append_u16s(&data, ..second)
		budget := budget_for_table_bytes(len(data))
		lookup, err := lookup_built(data[:], true, &budget)
		defer cached_lookup_destroy(&lookup)
		testing.expect_value(t, err, Build_Error.None)
		// A reverse chain walked forward would never advance; the
		// single substitution walked backward has no output buffer.
		testing.expect_value(t, lookup.is_reversed, reverse_first)
		if testing.expect_value(t, len(lookup.subtables), 1) {
			testing.expect(t, coverage_covers(&lookup.subtables[0].coverage, 1 if reverse_first else 3))
		}
	}
}

// A context lookup, chained or not, whose `subtable_count` offsets alias one
// format 3 subtable with `coverage` as its one input coverage.
first_coverage_lookup :: proc(is_subst, chained: bool, subtable_count: int, coverage: []int) -> [dynamic]u8 {
	data := u16s((6 if chained else 5) + (0 if is_subst else 2), 0, subtable_count)
	append_repeated(&data, 6 + 2 * subtable_count, subtable_count)
	if chained {
		// No backtrack/lookahead, one input, no actions.
		append_u16s(&data, 3, 0, 1, 12, 0, 0)
	} else {
		append_u16s(&data, 3, 1, 0, 8)
	}
	append_u16s(&data, ..coverage)
	return data
}

@(test)
port__ot__lookup__build__tests__coverage_cache_only_chains_with_four_records_in_first_eight_positions :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	for is_subst in ([]bool{false, true}) {
		for chained in ([]bool{false, true}) {
			for records in ([]int{3, 4}) {
				for ranges in ([]bool{false, true}) {
					coverage := make([dynamic]int, context.temp_allocator)
					append(&coverage, 2 if ranges else 1, records)
					for index in 0 ..< records {
						if ranges {
							// Three large ranges still get no cache: record
							// count, not covered glyph population, matters.
							append(&coverage, index * 100, index * 100 + 9, index * 10)
						} else {
							append(&coverage, index + 1)
						}
					}
					data := first_coverage_lookup(is_subst, chained, 9, coverage[:])
					budget := budget_for_table_bytes(len(data))
					lookup, err := lookup_built(data[:], is_subst, &budget)
					defer cached_lookup_destroy(&lookup)
					testing.expect_value(t, err, Build_Error.None)
					testing.expect_value(t, len(lookup.subtables), 9)
					for &subtable, position in lookup.subtables {
						cached := chained && records >= 4 && position < 8
						_, is_binary := subtable.coverage_cache.(^Binary_Cache)
						testing.expect_value(t, subtable.coverage_cache != nil, cached)
						testing.expect_value(t, is_binary, cached)
						glyph := u32(4 if ranges else records)
						expected, covered := coverage_get(&subtable.coverage, font_types.Glyph_Id(glyph))
						testing.expect(t, covered)
						index, found := cached_subtable_coverage_index(&subtable, glyph)
						testing.expect(t, found)
						testing.expect_value(t, index, 0 if cached else expected)
						_, found = cached_subtable_coverage_index(&subtable, 99)
						testing.expect(t, !found)
					}
				}
			}
		}
	}
	// An invalid original position still consumes one of the eight slots.
	data := first_coverage_lookup(true, true, 9, {1, 4, 1, 2, 3, 4})
	put16(data[:], 6, 0)
	budget := budget_for_table_bytes(len(data))
	lookup, err := lookup_built(data[:], true, &budget)
	defer cached_lookup_destroy(&lookup)
	testing.expect_value(t, err, Build_Error.None)
	testing.expect_value(t, len(lookup.subtables), 8)
	cached := 0
	for subtable in lookup.subtables {
		cached += int(subtable.coverage_cache != nil)
	}
	testing.expect_value(t, cached, 7)
}

// ---- ot_lookup_coverage_2.odin ----

@(test)
port__ot__lookup__coverage__tests__long_arrays_are_charged_before_being_left_uncached :: proc(t: ^testing.T) {
	testkit.begin(t)
	// An array longer than MAX_CONTEXT_LENGTH is read on demand, but the
	// matchers still walk it, so building it must charge its length even
	// though it is never cached.
	COUNT :: MAX_CONTEXT_LENGTH + 1
	offsets: [COUNT]Maybe(u16)
	slice.fill(offsets[:], 0)
	bytes_ := offsets_then(offsets[:], {0, 1, 0, 1, 0, 42})
	// One unit short of the offset count is not enough.
	small := budget_make(COUNT - 1, max(int))
	_, err := coverage_array_make(offsets_make({bytes_[:]}, {0, COUNT * 2}, 2), &small)
	testing.expect_value(t, err, Exhausted.Exhausted)
	// With exactly the offset count it stays uncached, spending the work
	// allowance but allocating nothing from the byte allowance.
	budget := budget_make(COUNT, 0)
	coverages := coverage_array_of(t, bytes_[:], COUNT, &budget)
	defer coverage_array_destroy(&coverages)
	_, uncached := coverages.(Coverage_Array_Uncached)
	testing.expect(t, uncached)
	work, bytes_left := budget_remaining(&budget)
	testing.expect_value(t, work, 0)
	testing.expect_value(t, bytes_left, 0)
}

// ---- ot_lookup_2.odin ----

@(test)
port__ot__lookup__tests__would_apply_charges_aliased_rules_to_max_ops :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A context lookup covering glyph 1, whose rule set lists one
	// two-glyph rule (second glyph 2) many times over.
	RULE_COUNT :: 1000
	data := u16s(5, 0, 1, 8, 1, 8, 1, 14, 1, 1, 1, RULE_COUNT)
	append_repeated(&data, 2 + 2 * RULE_COUNT, RULE_COUNT)
	append_u16s(&data, 2, 0, 2)
	budget := budget_for_table_bytes(len(data))
	lookup, err := lookup_built(data[:], true, &budget)
	defer cached_lookup_destroy(&lookup)
	testing.expect_value(t, err, Build_Error.None)
	max_ops := max(i32)
	ctx := Would_Apply_Context {
		glyphs       = {1, 2},
		zero_context = true,
		max_ops      = &max_ops,
	}
	applies, ok := cached_lookup_would_apply(&lookup, &ctx)
	testing.expect(t, ok && applies)
	testing.expect(t, max_ops <= max(i32) - RULE_COUNT)
	// With fewer operations left than rules, the walk does not run.
	max_ops = RULE_COUNT - 1
	applies, ok = cached_lookup_would_apply(&lookup, &ctx)
	testing.expect(t, !(ok && applies))
	testing.expect(t, max_ops < 0)
}

// ---- The budget of applying a lookup ----

@(test)
port__ot__lookup__extended_tests__cursive_pos_leaves_glyph_unattached_when_reversed_chain_overflows :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	//odinfmt: disable
	subtable := []u8{
		0, 1, 0, 14, 0, 2, // Header and two records.
		0, 0, 0, 22, // First glyph's exit anchor.
		0, 28, 0, 0, // Second glyph's entry anchor.
		0, 1, 0, 2, 0, 1, 0, 2, // Coverage.
		0, 1, 0, 100, 0, 50, // Exit anchor.
		0, 1, 0, 20, 0, 10, // Entry anchor.
	}
	//odinfmt: enable
	Case :: struct {
		marks: int,
		chain: i16,
	}
	// Left to right the child follows its parent across the skipped marks.
	// A chain of -32768 fits the field but its reverse doesn't.
	for c_ in ([]Case{{32766, -32767}, {32767, 0}}) {
		glyphs := make([]u32, c_.marks + 2, context.temp_allocator)
		slice.fill(glyphs, 3)
		glyphs[0] = 1
		glyphs[c_.marks + 1] = 2
		output := apply_subtable(t, 3, false, subtable, glyphs, proc(ctx: ^Apply_Context, marks: int) {
				ctx.lookup_props |= u32(LOOKUP_FLAGS_IGNORE_MARKS)
				for &info in buffer_glyph_infos(ctx.buffer)[1:marks + 1] {
					ext_set_props(&info, {.Mark})
				}
			}, c_.marks)
		defer buffer_destroy(&output)
		expect_attach_chain(t, &output, c_.marks + 1, c_.chain)
	}
}

@(test)
port__ot__lookup__extended_tests__variation_deltas_are_charged_to_max_ops :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A GDEF whose variation store has one axis, one region peaking at 1,
	// and a delta set of 640 indices naming it, each with a delta of 1:
	// a delta costs 640 region evaluations, so 10 operations.
	REGIONS :: 640
	gdef := make([dynamic]u8, context.temp_allocator)
	append(&gdef, 0, 1, 0, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 18)
	append(&gdef, 0, 1, 0, 0, 0, 12, 0, 1, 0, 0, 0, 22)
	append(&gdef, 0, 1, 0, 1, 0, 0, 0x40, 0, 0x40, 0)
	append(&gdef, 0, 1, 0, 0)
	append_u16s(&gdef, REGIONS)
	append_repeated(&gdef, 0, REGIONS)
	for _ in 0 ..< REGIONS {
		append(&gdef, 1)
	}
	// Lookup 0 is a cursive lookup whose exit anchor varies x and y, and
	// whose entry anchor varies x: three deltas per attachment. Lookup 1 is
	// a single adjustment varying both placements: two deltas. All of them
	// use that delta set.
	gpos := make([dynamic]u8, context.temp_allocator)
	//odinfmt: disable
	append(&gpos,
		0, 1, 0, 0, 0, 0, 0, 0, 0, 10, 0, 2, 0, 6, 0, 74,
		0, 3, 0, 0, 0, 1, 0, 8, // Lookup 0.
		0, 1, 0, 14, 0, 2, // Header and two records.
		0, 0, 0, 22, // First glyph's exit anchor.
		0, 44, 0, 0, // Second glyph's entry anchor.
		0, 1, 0, 2, 0, 1, 0, 2, // Coverage.
		0, 3, 0, 100, 0, 50, 0, 10, 0, 16, // Exit anchor.
		0, 0, 0, 0, 0x80, 0, 0, 0, 0, 0, 0x80, 0, // Its variation indices.
		0, 3, 0, 20, 0, 10, 0, 10, 0, 0, // Entry anchor.
		0, 0, 0, 0, 0x80, 0, // Its variation index.
		0, 1, 0, 0, 0, 1, 0, 8, // Lookup 1.
		0, 1, 0, 10, 0, 0x30, 0, 16, 0, 22, // Header and value record.
		0, 1, 0, 1, 0, 1, // Coverage.
		0, 0, 0, 0, 0x80, 0, 0, 0, 0, 0, 0x80, 0, // Variation indices.
	)
	//odinfmt: enable
	tables, tables_ok := read_fonts.font_make(
		read_fonts.source_from_arc(
			support.arc_closure_create(
				Layout_Tables_Env{slice.clone(gdef[:]), slice.clone(gpos[:])},
				read_fonts.Table_Fn(layout_tables_env_table),
				layout_tables_env_destroy,
			),
		),
		0,
	)
	defer read_fonts.font_destroy(&tables)
	testing.expect(t, tables_ok, "not a font")
	cache := layout_cache_make(&tables)
	defer layout_cache_destroy(&cache)
	ot := ot_data_make(&cache.ot, {font_types.f2_dot14_from_f32(1)}, read_fonts.Selected_Feature_Variations{})
	gpos_table, has_gpos := ot_data_gpos(&ot)
	if !testing.expect(t, has_gpos) {
		return
	}
	layout := golden_layout()
	layout.ot = &ot
	apply_with :: proc(
		t: ^testing.T,
		lookups: ^Lookup_Cache,
		layout: Layout_Data,
		index: u16,
		glyphs: []u32,
		max_ops: i32,
	) -> Buffer {
		lookup := lookup_cache_get(lookups, index)
		return apply_lookup_configured(t, lookup, layout, glyphs, false, proc(ctx: ^Apply_Context, max_ops: i32) {
				ctx.buffer.max_ops = max_ops
			}, max_ops)
	}
	{
		// Three variation deltas cost 30 operations, and marking the pair unsafe
		// to break two more.
		output := apply_with(t, gpos_table.lookups, layout, 0, {1, 2}, 32)
		defer buffer_destroy(&output)
		testing.expect(t, output.successful)
		testing.expect_value(t, output.max_ops, 0)
		expect_x_advance(t, &output, 0, 740)
		expect_offsets(t, &output, 1, {-660, 680})
		expect_attach_chain(t, &output, 1, -1)
	}
	{
		// One operation short fails shaping after the attachment.
		output := apply_with(t, gpos_table.lookups, layout, 0, {1, 2}, 31)
		defer buffer_destroy(&output)
		testing.expect(t, !output.successful)
	}
	{
		// Short of the deltas, it fails before the positions change.
		output := apply_with(t, gpos_table.lookups, layout, 0, {1, 2}, 29)
		defer buffer_destroy(&output)
		testing.expect(t, !output.successful)
		expect_x_advance(t, &output, 0, 0)
		expect_attach_chain(t, &output, 1, 0)
	}
	{
		output := apply_with(t, gpos_table.lookups, layout, 1, {1}, 20)
		defer buffer_destroy(&output)
		testing.expect(t, output.successful)
		testing.expect_value(t, output.max_ops, 0)
		expect_offsets(t, &output, 0, {640, 640})
	}
	{
		output := apply_with(t, gpos_table.lookups, layout, 1, {1}, 19)
		defer buffer_destroy(&output)
		testing.expect(t, !output.successful)
		expect_offsets(t, &output, 0, {640, 0})
	}
}

// The GDEF and GPOS tables of a font that has no other.
Layout_Tables_Env :: struct {
	gdef, gpos: []u8, // Owned.
}

layout_tables_env_destroy :: proc(self: ^Layout_Tables_Env) {
	delete(self.gdef)
	delete(self.gpos)
}

layout_tables_env_table :: proc(env: rawptr, tag: font_types.Tag) -> (blob: read_fonts.Blob, ok: bool) {
	self := (^Layout_Tables_Env)(env)
	switch tag {
	case {'G', 'D', 'E', 'F'}:
		return read_fonts.blob_from_dynamic(slice.clone_to_dynamic(self.gdef)), true
	case {'G', 'P', 'O', 'S'}:
		return read_fonts.blob_from_dynamic(slice.clone_to_dynamic(self.gpos)), true
	}
	return {}, false
}

// Expects that applying the GSUB lookup of `data` to a string of `glyphs` runs
// out of its `max_ops`, and stops a bounded step past zero. `configure` sets up
// each glyph.
expect_string_exhausts :: proc(
	t: ^testing.T,
	data: []u8,
	glyphs: []u32,
	max_ops: i32,
	configure: proc(info: ^Glyph_Info, is_last: bool),
	loc := #caller_location,
) {
	budget := budget_make(1 << 20, 16 << 20)
	lookup, err := lookup_built(data, true, &budget)
	defer cached_lookup_destroy(&lookup)
	testing.expect_value(t, err, Build_Error.None, loc = loc)
	buffer := buffer_of_length(len(glyphs))
	defer buffer_destroy(&buffer)
	buffer_set_direction(&buffer, .Left_To_Right)
	buffer_allocate_gsubgpos_vars(&buffer)
	for &info, i in buffer.info {
		info.glyph_id = glyphs[i]
		info.mask = 1
		configure(&info, i == len(glyphs) - 1)
	}
	buffer_enter(&buffer)
	buffer.max_ops = max_ops
	ctx := apply_context_make(.Gsub, golden_layout(), SCALE_DEFAULT, &buffer)
	apply_string(Gsub_Table, &ctx, &lookup)
	testing.expect(t, !buffer.successful, loc = loc)
	testing.expectf(t, buffer.max_ops < 0 && buffer.max_ops > -4096, "%d operations left", buffer.max_ops, loc = loc)
}

// `expect_string_exhausts` with glyphs 1 that are all default-ignorable, so that
// the skipping iterator skips rather than stops.
expect_ignorables_exhaust :: proc(t: ^testing.T, data: []u8, count: int, max_ops: i32, loc := #caller_location) {
	glyphs := make([]u32, count, context.temp_allocator)
	slice.fill(glyphs, 1)
	expect_string_exhausts(t, data, glyphs, max_ops, proc(info: ^Glyph_Info, _: bool) {
			glyph_info_set_default_ignorable(info)
		}, loc)
}

// A GSUB ligature lookup: coverage of glyph `coverage`, one ligature set whose
// `ligature_count` offsets all alias one two-component ligature whose second
// component is `second`.
aliased_ligature :: proc(ligature_count: int, coverage: int, second: int) -> [dynamic]u8 {
	data := u16s(4, 0, 1, 8)
	// LigatureSubstFormat1: format, coverageOffset, ligSetCount, ligSetOffset.
	append_u16s(&data, 1, 8, 1, 14)
	append_u16s(&data, 1, 1, coverage)
	append_u16s(&data, ligature_count)
	append_repeated(&data, 2 + 2 * ligature_count, ligature_count)
	// Ligature: glyph 9, two components.
	append_u16s(&data, 9, 2, second)
	return data
}

@(test)
port__ot__lookup__extended_tests__skip_walk_exhaustion_stops_forward_matching :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 256 aliased ligatures, each walking up to 63 default-ignorables per
	// position, skip ~500k glyphs. Runs of 32 or more cost a unit each, ~8k in
	// all; the allowance is 4096. The skip charge must stop the retries, not
	// merely decrement past zero.
	expect_ignorables_exhaust(t, aliased_ligature(256, 1, 2)[:], 64, 4096)
}

@(test)
port__ot__lookup__extended_tests__skip_walk_exhaustion_stops_reverse_matching :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 256 offsets that alias one ReverseChainSingleSubstFormat1 subtable. Each
	// walks the backtrack for the absent glyph 2.
	data := u16s(8, 0, 256)
	append_repeated(&data, 6 + 2 * 256, 256)
	//odinfmt: disable
	append_u16s(&data,
		1, 14, // format, coverageOffset
		1, 20, // backtrackCount, backtrackCoverageOffset[0]
		0,  // lookaheadCount
		1, 3, // substituteCount, substitute[0]
		1, 1, 1, // coverage of glyph 1 (byte 14)
		1, 1, 2, // coverage of glyph 2 (byte 20)
	)
	//odinfmt: enable
	expect_ignorables_exhaust(t, data[:], 64, 4096)
}

@(test)
port__ot__lookup__extended_tests__ligature_base_walk_exhaustion_stops_candidate_retries :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 8192 aliased ligatures each re-scan the 32-glyph prefix, ~262k ops; the
	// allowance is ~139k. The ligature-base charge must stop the retries.
	glyphs := make([]u32, 34, context.temp_allocator)
	slice.fill(glyphs, 1)
	glyphs[32], glyphs[33] = 10, 11
	// One ligature base: the prefix and the first input glyph are component
	// 1 (non-zero, so the walk never finds the base and scans to the start);
	// the second input glyph is component 2, which triggers the walk.
	expect_string_exhausts(
		t,
		aliased_ligature(8192, 10, 11)[:],
		glyphs,
		34 * 4096,
		proc(info: ^Glyph_Info, is_last: bool) {
			glyph_info_set_lig_props_for_mark(info, 1, 2 if is_last else 1)
		},
	)
}

@(test)
port__ot__lookup__extended_tests__subtable_retry_stops_at_shared_guard :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 16384 aliased chain-context format-3 subtables: no backtrack, one input
	// coverage (glyph 1), one lookahead coverage (glyph 2), no records. Each
	// rescans the lookahead for the absent glyph 2. No per-rule guard covers
	// this path, so only the shared subtable loop bounds the repetition.
	COUNT :: 16384
	data := u16s(6, 0, COUNT)
	append_repeated(&data, 6 + 2 * COUNT, COUNT)
	append_u16s(&data, 3, 0, 1, 14, 1, 20, 0, 1, 1, 1, 1, 1, 2)
	expect_ignorables_exhaust(t, data[:], 513, 513 * 4096)
}

// ---- ot_lookup_gpos_2.odin ----

@(test)
port__ot__lookup__gpos__tests__cross_offset_bounds_a_looping_chain_by_the_glyph_count :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Two cursive lookups with different flags can link glyphs into a
	// ring, 0 -> 2 -> 1 -> 0, that no walk escapes. The walk follows at
	// most len - 1 links.
	buffer := buffer_of_length(4)
	defer buffer_destroy(&buffer)
	buffer.direction = .Left_To_Right
	for link, i in ([]i16{2, -1, -1}) {
		buffer.pos[i].y_offset = 10
		glyph_position_set_attach_type(&buffer.pos[i], ATTACH_TYPE_CURSIVE)
		glyph_position_set_attach_chain(&buffer.pos[i], link)
	}
	offset, ok := cross_offset(&buffer, 2, false)
	testing.expect(t, ok)
	testing.expect_value(t, offset, 40)

	// A chain that ends is summed once per link.
	glyph_position_set_attach_chain(&buffer.pos[0], 0)
	offset, ok = cross_offset(&buffer, 2, false)
	testing.expect(t, ok)
	testing.expect_value(t, offset, 30)

	// AAT stores attachment chains in the original buffer order.
	slice.reverse(buffer.pos[:])
	offset, ok = cross_offset(&buffer, 1, true)
	testing.expect(t, ok)
	testing.expect_value(t, offset, 30)
}

@(test)
port__ot__lookup__gpos__tests__reverse_cursive_minor_offset_stops_at_the_nesting_limit :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The first MAX_NESTING_LEVEL + 1 links of a long chain are reversed and
	// the rest are left as they were.
	pos := make([]Glyph_Position, 1 << 20, context.temp_allocator)
	for &glyph in pos[:len(pos) - 1] {
		glyph_position_set_attach_type(&glyph, ATTACH_TYPE_CURSIVE)
		glyph_position_set_attach_chain(&glyph, 1)
	}
	reverse_cursive_minor_offset(pos, 0, .Left_To_Right, max(int))
	REVERSED :: MAX_NESTING_LEVEL + 1
	testing.expect_value(t, glyph_position_attach_chain(&pos[0]), 0)
	wrong := 0
	for &glyph, i in pos[1:len(pos) - 1] {
		wrong += int(glyph_position_attach_chain(&glyph) != (-1 if i < REVERSED else 1))
	}
	testing.expect_value(t, wrong, 0)
}

// ---- ot_lookup_variations_2.odin ----

@(test)
port__ot__lookup_variations_tests__overlapping_lookup_index_lists_are_bounded :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Each record reads its list one byte further into a run of 0x01 bytes:
	// 257 indices of lookup 257, which does not exist, from an 8-byte record.
	// Past 65536 indices in all, the feature keeps its own lookups.
	for count in ([]int{255, 256}) {
		conditional := make([dynamic]u8, 10 + count * 8, context.temp_allocator)
		put16(conditional[:], 0, 1)
		put32(conditional[:], 6, count)
		lists := len(conditional)
		for index in 0 ..< count {
			put32(conditional[:], 14 + index * 8, lists + index)
		}
		append_repeated(&conditional, 0x0101, (count + 2 + 257 * 2 + 1) / 2)
		resize(&conditional, lists + count + 2 + 257 * 2)
		for kind in Layout_Table_Kind {
			font := variation_font(t, kind, variation_table(conditional[:], false)[:])
			defer read_fonts.font_destroy(&font)
			expect_lookups(t, plan_lookups(&font, kind), {} if count == 255 else {0})
		}
	}
}

// ---- ot_map_2.odin ----

// A GSUB whose DFLT script lists `indices` of `features` in its default
// language system, with no lookups.
language_system_gsub :: proc(features: []font_types.Tag, indices: []int) -> [dynamic]u8 {
	feature_list := 10 + 8 + 4 + 6 + 2 * len(indices)
	lookup_list := feature_list + 2 + 6 * len(features) + 4 * len(features)
	data := u16s(1, 0, 10, feature_list, lookup_list)
	// DFLT script, with a default language system and no others.
	append_u16s(&data, 1, 0x4446, 0x4C54, 8, 4, 0)
	append_u16s(&data, 0, 0xFFFF, len(indices))
	append_u16s(&data, ..indices)
	append_u16s(&data, len(features))
	for tag, index in features {
		tag := ([4]u8)(tag)
		append(&data, ..tag[:])
		append_u16s(&data, 2 + 6 * len(features) + 4 * index)
	}
	for _ in features {
		append_u16s(&data, 0, 0)
	}
	append_u16s(&data, 0)
	return data
}

// Expects the GSUB feature index that a plan for `font` resolves `tag` to, or
// none for -1.
expect_feature_index :: proc(
	t: ^testing.T,
	font: ^read_fonts.Font,
	user_features: []Feature,
	tag: font_types.Tag,
	want: int,
	loc := #caller_location,
) {
	plan := shape_plan_make(font, .Left_To_Right, nil, nil, user_features)
	defer shape_plan_destroy(&plan)
	index, ok := ot_map_get_feature_index(&plan.ot_map, .Gsub, tag)
	testing.expect_value(t, int(index) if ok else -1, want, loc = loc)
}

@(test)
port__ot__map__tests__language_features_resolve_like_a_search_of_the_language_system :: proc(t: ^testing.T) {
	testkit.begin(t)
	LIGA :: font_types.Tag{'l', 'i', 'g', 'a'}
	SS01 :: font_types.Tag{'s', 's', '0', '1'}
	KERN :: font_types.Tag{'k', 'e', 'r', 'n'}
	CALT :: font_types.Tag{'c', 'a', 'l', 't'}
	// Index 9 is beyond the feature list, `calt` is not listed, and the
	// `liga` listed first is not the lower index.
	gsub := language_system_gsub({LIGA, LIGA, SS01, KERN, CALT}, {9, 2, 1, 0, 3})
	font := replaced_table_font(t, LIMITS_LATIN, {'G', 'S', 'U', 'B'}, gsub[:])
	defer read_fonts.font_destroy(&font)
	ss01 := []Feature{{SS01, 1, FEATURE_GLOBAL_START, FEATURE_GLOBAL_END}}
	expect_feature_index(t, &font, nil, LIGA, 1)
	expect_feature_index(t, &font, nil, KERN, 3)
	expect_feature_index(t, &font, nil, CALT, -1)
	expect_feature_index(t, &font, nil, SS01, -1)
	expect_feature_index(t, &font, ss01, SS01, 2)
	expect_feature_index(t, &font, ss01, LIGA, 1)
}

@(test)
port__ot__map__tests__empty_language_system_finds_no_features :: proc(t: ^testing.T) {
	testkit.begin(t)
	gsub := language_system_gsub({{'l', 'i', 'g', 'a'}}, {})
	font := replaced_table_font(t, LIMITS_LATIN, {'G', 'S', 'U', 'B'}, gsub[:])
	defer read_fonts.font_destroy(&font)
	expect_feature_index(t, &font, nil, {'l', 'i', 'g', 'a'}, -1)
}

@(test)
port__ot__map__tests__shared_feature_tables_do_not_multiply_lookups :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Features the default shaper enables, and ones the user requests.
	features := make([dynamic]font_types.Tag, context.temp_allocator)
	append(&features, font_types.Tag{'c', 'c', 'm', 'p'}, font_types.Tag{'l', 'o', 'c', 'l'})
	append(&features, font_types.Tag{'c', 'a', 'l', 't'}, font_types.Tag{'l', 'i', 'g', 'a'})
	user_features: [20]Feature
	for &feature, i in user_features {
		n := u8(i) + 1
		feature = {{'s', 's', '0' + n / 10, '0' + n % 10}, 1, FEATURE_GLOBAL_START, FEATURE_GLOBAL_END}
		append(&features, feature.tag)
	}
	// Two lookups, and features that all share one Feature table listing
	// lookup 0 many times and then lookup 1.
	REPEATS :: 4096
	count := len(features)
	data := u16s(1, 0, 10, 0, 0)
	// DFLT script whose default language system uses every feature.
	append_u16s(&data, 1, 0x4446, 0x4C54, 8, 4, 0, 0, 0xFFFF, count)
	for index in 0 ..< count {
		append_u16s(&data, index)
	}
	put16(data[:], 6, len(data))
	append_u16s(&data, count)
	for tag in features {
		tag := ([4]u8)(tag)
		append(&data, ..tag[:])
		append_u16s(&data, 2 + 6 * count)
	}
	append_u16s(&data, 0, REPEATS + 1)
	append_repeated(&data, 0, REPEATS)
	append_u16s(&data, 1)
	put16(data[:], 8, len(data))
	// Two single substitutions with empty coverage.
	append_u16s(&data, 2, 6, 24)
	for _ in 0 ..< 2 {
		append_u16s(&data, 1, 0, 1, 8, 1, 6, 0, 1, 0)
	}
	font := replaced_table_font(t, LIMITS_LATIN, {'G', 'S', 'U', 'B'}, data[:])
	defer read_fonts.font_destroy(&font)
	plan := shape_plan_make(&font, .Left_To_Right, nil, nil, user_features[:])
	defer shape_plan_destroy(&plan)
	// Each lookup once, merged from every feature as it was added: the
	// list never holds (features x listed lookups) entries.
	lookups := plan.ot_map.lookups[.Gsub]
	if testing.expect_value(t, len(lookups), 2) {
		testing.expect_value(t, lookups[0].index, 0)
		testing.expect_value(t, lookups[1].index, 1)
	}
	for lookup in lookups {
		testing.expect(t, lookup.mask & GLOBAL_BIT_MASK != 0)
	}
	testing.expect(t, cap(lookups) < REPEATS)
}

// ---- The shapers ----

// The category of `glyph` in each of the shapers' syllable machines is one
// variable. Free the buffer with `buffer_destroy`.
buffer_with_categories :: proc(glyph: u32, categories: []u8) -> Buffer {
	buffer := buffer_make()
	for category, i in categories {
		buffer_push(&buffer, glyph, u32(i))
		glyph_info_set_ot_shaper_var_u8_category(&buffer.info[i], category)
	}
	return buffer
}

// `count` of `category` after `first`, in temp memory.
category_run :: proc(first: []u8, category: u8, count: int, last: []u8 = nil) -> []u8 {
	categories := make([dynamic]u8, context.temp_allocator)
	append(&categories, ..first)
	for _ in 0 ..< count {
		append(&categories, category)
	}
	append(&categories, ..last)
	return categories[:]
}

// Expects that all glyphs are in one syllable of type `type`.
expect_one_syllable :: proc(t: ^testing.T, buffer: ^Buffer, type: u8, loc := #caller_location) {
	syllable := glyph_info_syllable(&buffer.info[0])
	testing.expect_value(t, syllable & 0x0F, type, loc = loc)
	others := 0
	for &info in buffer_glyph_infos(buffer) {
		others += int(glyph_info_syllable(&info) != syllable)
	}
	testing.expect_value(t, others, 0, loc = loc)
}

@(test)
port__ot__shaper__indic__tests__joiner_run_is_scanned_in_linear_time :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The scanner may look for the matra of a consonant and a long run of
	// joiners only once, not again at every joiner.
	buffer := buffer_with_categories(0x0915, category_run({INDIC_CATEGORY_OT_C}, INDIC_CATEGORY_OT_ZWJ, 100_000))
	defer buffer_destroy(&buffer)
	find_syllables_indic(&buffer)
	first := glyph_info_syllable(&buffer.info[0])
	testing.expect_value(t, first & 0x0F, u8(Indic_Machine_Syllable_Type.Consonant_Syllable))
	testing.expect_value(t, glyph_info_syllable(&buffer.info[1]), first)
	testing.expect_value(
		t,
		glyph_info_syllable(&buffer.info[2]) & 0x0F,
		u8(Indic_Machine_Syllable_Type.Non_Indic_Cluster),
	)
}

@(test)
port__ot__shaper__indic__tests__short_joiner_run_before_matra_stays_in_the_syllable :: proc(t: ^testing.T) {
	testkit.begin(t)
	buffer := buffer_with_categories(
		0x0915,
		{
			INDIC_CATEGORY_OT_C,
			INDIC_CATEGORY_OT_ZWJ,
			INDIC_CATEGORY_OT_ZWNJ,
			INDIC_CATEGORY_OT_ZWJ,
			INDIC_CATEGORY_OT_M,
		},
	)
	defer buffer_destroy(&buffer)
	find_syllables_indic(&buffer)
	expect_one_syllable(t, &buffer, u8(Indic_Machine_Syllable_Type.Consonant_Syllable))
}

@(test)
port__ot__shaper__indic__tests__long_joiner_run_before_matra_stays_in_the_syllable :: proc(t: ^testing.T) {
	testkit.begin(t)
	// What bounds the scanner's work must not split a long but valid syllable.
	buffer := buffer_with_categories(
		0x0915,
		category_run({INDIC_CATEGORY_OT_C}, INDIC_CATEGORY_OT_ZWJ, 1_000, {INDIC_CATEGORY_OT_M}),
	)
	defer buffer_destroy(&buffer)
	find_syllables_indic(&buffer)
	expect_one_syllable(t, &buffer, u8(Indic_Machine_Syllable_Type.Consonant_Syllable))
}

@(test)
port__ot__shaper__khmer__tests__joiner_run_is_scanned_in_linear_time :: proc(t: ^testing.T) {
	testkit.begin(t)
	buffer := buffer_with_categories(0x1780, category_run({INDIC_CATEGORY_OT_C}, INDIC_CATEGORY_OT_ZWJ, 100_000))
	defer buffer_destroy(&buffer)
	testing.expect(t, find_syllables_khmer(&buffer))
	testing.expect_value(
		t,
		glyph_info_syllable(&buffer.info[0]) & 0x0F,
		u8(Khmer_Machine_Syllable_Type.Consonant_Syllable),
	)
	testing.expect_value(
		t,
		glyph_info_syllable(&buffer.info[1]) & 0x0F,
		u8(Khmer_Machine_Syllable_Type.Non_Khmer_Cluster),
	)
}

@(test)
port__ot__shaper__use___tests__segment_begin_run_is_scanned_in_linear_time :: proc(t: ^testing.T) {
	testkit.begin(t)
	buffer := buffer_with_categories(0x13437, category_run({}, USE_CATEGORY_SB, 100_000))
	defer buffer_destroy(&buffer)
	testing.expect(t, find_syllables(&buffer))
	first := glyph_info_syllable(&buffer.info[0])
	testing.expect_value(t, first & 0x0F, u8(Use_Machine_Syllable_Type.Symbol_Cluster))
	testing.expect(t, glyph_info_syllable(&buffer.info[1]) != first)
}

@(test)
port__ot__shaper__use___tests__long_segment_begin_run_before_hieroglyph_stays_one_cluster :: proc(t: ^testing.T) {
	testkit.begin(t)
	buffer := buffer_with_categories(0x13437, category_run({}, USE_CATEGORY_SB, 1_000, {USE_CATEGORY_G}))
	defer buffer_destroy(&buffer)
	testing.expect(t, find_syllables(&buffer))
	expect_one_syllable(t, &buffer, u8(Use_Machine_Syllable_Type.Hieroglyph_Cluster))
}

// ---- ot_shaper_syllabic.odin ----

Syllable_Run :: struct {
	syllable: u8,
	count:    int,
}

// A buffer whose glyphs each have their own cluster. Free it with
// `buffer_destroy`.
buffer_with_syllables :: proc(runs: []Syllable_Run) -> Buffer {
	buffer := buffer_make()
	for run in runs {
		for _ in 0 ..< run.count {
			buffer_push(&buffer, 0, u32(buffer.len))
			glyph_info_set_syllable(&buffer.info[buffer.len - 1], run.syllable)
		}
	}
	return buffer
}

// The syllable and the cluster of each item, those past the end included, in
// temp memory.
syllables_and_clusters :: proc(buffer: ^Buffer) -> [][2]u32 {
	pairs := make([][2]u32, len(buffer.info), context.temp_allocator)
	for &info, i in buffer.info {
		pairs[i] = {u32(glyph_info_syllable(&info)), info.cluster}
	}
	return pairs
}

record_all_syllable_cuts :: proc(buffer: ^Buffer) {
	for start, end := 0, 0; start < buffer.len; start = end {
		end = buffer_next_syllable(buffer, start)
		record_syllable_cut(buffer, start, end)
	}
}

@(test)
port__ot__shaper__syllabic__tests__uncut_syllables_keep_their_serials_and_clusters :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Include serial wraparound, an exact-limit syllable followed by a
	// different one, and an exact-limit syllable at the live buffer end.
	buffer := buffer_with_syllables({{0xF1, 63}, {0x12, 64}, {0x23, 64}})
	defer buffer_destroy(&buffer)
	// Items past the end must not turn the last syllable into a cut.
	for i in buffer.len - 8 ..< buffer.len {
		append(&buffer.info, buffer.info[i])
	}
	before := syllables_and_clusters(&buffer)
	record_all_syllable_cuts(&buffer)
	testing.expect(t, buffer.successful)
	expect_slice(t, syllables_and_clusters(&buffer), before)
}

@(test)
port__ot__shaper__syllabic__tests__cut_pieces_stay_distinct_from_each_other_and_their_neighbours :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	for count in ([]int{65, 127, 128, 129, 192, 193, 302}) {
		// Zero tests a cut at the start of the buffer. The other values
		// exercise every possible preceding and original serial.
		for prev_serial in u8(0) ..< 16 {
			for serial in u8(1) ..< 16 {
				check_syllable_cut(t, count, prev_serial, serial)
			}
		}
	}
}

check_syllable_cut :: proc(t: ^testing.T, count: int, prev_serial: u8, serial: u8) {
	start := int(prev_serial != 0)
	syllable := serial << 4 | 7
	buffer := buffer_with_syllables({{prev_serial << 4 | 6, start}, {syllable, count}, {0x18, 1}})
	defer buffer_destroy(&buffer)
	before := syllables_and_clusters(&buffer)
	syllable_end := start + count
	record_syllable_cut(&buffer, start, start + MAX_SYLLABLE_LENGTH)

	testing.expect(t, buffer.successful)
	recorded := syllables_and_clusters(&buffer)
	expect_slice(t, recorded[:start], before[:start])
	expect_slice(t, recorded[syllable_end:], before[syllable_end:])
	testing.expect_value(t, recorded[syllable_end - 1][0], u32(syllable))
	for pair in recorded[start:syllable_end] {
		testing.expect(t, pair[0] & 0x0F == 7 && pair[1] == u32(start))
	}
	previous := prev_serial
	for piece_start, end := start, 0; piece_start < syllable_end; piece_start = end {
		end = buffer_next_syllable(&buffer, piece_start)
		piece_serial := glyph_info_syllable(&buffer.info[piece_start]) >> 4
		testing.expect(t, piece_serial != previous && piece_serial != 0)
		testing.expect(t, end <= syllable_end && end - piece_start <= MAX_SYLLABLE_LENGTH)
		previous = piece_serial
	}
	// All cuts were recorded by the first call. Another full pass changes
	// nothing.
	record_all_syllable_cuts(&buffer)
	expect_slice(t, syllables_and_clusters(&buffer), recorded)
}

@(test)
port__ot__shaper__syllabic__tests__substitutions_that_shorten_pieces_preserve_the_cuts :: proc(t: ^testing.T) {
	testkit.begin(t)
	buffer := buffer_with_syllables({{0xF7, 129}})
	defer buffer_destroy(&buffer)
	record_syllable_cut(&buffer, 0, MAX_SYLLABLE_LENGTH)
	// Substitutions that replace each piece with a single glyph, which
	// inherits its syllable.
	buffer.info[1] = buffer.info[64]
	buffer.info[2] = buffer.info[128]
	resize(&buffer.info, 3)
	buffer.len = 3
	for start in 0 ..< 3 {
		testing.expect_value(t, buffer_next_syllable(&buffer, start), start + 1)
		testing.expect_value(t, buffer.info[start].cluster, 0)
	}
}

// ---- scale.odin ----

@(test)
port__scale__tests__fractional_scaling_rounds_halves_towards_positive_infinity :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		value: f32,
		want:  i32,
	}
	for c_ in ([]Case{{-2.5, -2}, {-1.5, -1}, {-0.5, 0}, {0, 0}, {0.5, 1}, {1.5, 2}, {2.5, 3}}) {
		for factor in ([]i32{-2, -1, 0, 1, 2}) {
			scale := scale_make([2]i32{factor * 1000, -factor * 1000}, 1000)
			// Divide the input by the factor so both axes encounter the
			// same halfway cases at positive and negative font scales.
			input := c_.value / f32(factor) if factor != 0 else c_.value
			want := c_.want if factor != 0 else 0
			testing.expect_value(t, scale_x_f(&scale, input), want)
			testing.expect_value(t, scale_y_f(&scale, -input), want)
		}
	}
}

@(test)
port__scale__tests__fractional_scaling_preserves_precision_when_rounding :: proc(t: ^testing.T) {
	testkit.begin(t)
	scale := SCALE_DEFAULT
	Case :: struct {
		value: f32,
		want:  i32,
	}
	for c_ in ([]Case{{transmute(f32)(transmute(u32)f32(0.5) - 1), 0}, {transmute(f32)(transmute(u32)f32(-0.5) + 1), -1}, {8_388_609, 8_388_609}, {-8_388_609, -8_388_609}}) {
		testing.expect_value(t, scale_x_f(&scale, c_.value), c_.want)
		testing.expect_value(t, scale_y_f(&scale, c_.value), c_.want)
	}
}

@(test)
port__scale__tests__font_metrics_and_rectangles_use_the_same_rounding :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixed :: font_types.f48_dot16_from_f64
	halved := scale_make([2]i32{500, -500}, 1000)
	testing.expect_value(t, scale_type.scale_x(&halved, fixed(-5)), -2)
	testing.expect_value(t, scale_type.scale_y(&halved, fixed(5)), -2)
	scale := SCALE_DEFAULT
	testing.expect_value(t, scale_type.scale_x(&scale, fixed(-2.5)), -2)
	testing.expect_value(t, scale_type.scale_y(&scale, fixed(-2.5)), -2)
	testing.expect_value(
		t,
		scale_type.scale_rect(
			&scale,
			{x_min = fixed(-2.5), y_min = fixed(-1.5), x_max = fixed(0.5), y_max = fixed(2.5)},
		),
		font_types.Bounding_Box(i32){x_min = -2, y_min = -1, x_max = 1, y_max = 3},
	)
}

// ---- shaper_font_2.odin ----

@(test)
port__shaper_font__tests__legacy_arabic_default_uvs_uses_the_nominal_mapping :: proc(t: ^testing.T) {
	testkit.begin(t)
	//odinfmt: disable
	dmap := []u8{
		0, 0, 0, 1, 0, 0, 0, 5, 0, 0, 0, 12, // One Unicode UVS subtable.
		0, 14, 0, 0, 0, 38, 0, 0, 0, 1, // Format 14, one selector.
		0, 0xFE, 0, 0, 0, 0, 21, 0, 0, 0, 29, // FE00, both mapping offsets.
		0, 0, 0, 1, 0, 6, 0x27, 0, // Default: U+0627.
		0, 0, 0, 1, 0, 6, 0x28, 0, 5, // Non-default: U+0628 -> glyph 5.
	}
	//odinfmt: enable
	font := replaced_table_font(t, #load("testdata/font-01/fonts/SimpArabicTest.ttf"), {'D', 'M', 'A', 'P'}, dmap)
	defer read_fonts.font_destroy(&font)
	shaper := shaper_font_make(&font)
	glyph, ok := shaper_font_variation_glyph(&shaper, 0x0627, 0xFE00)
	testing.expect(t, ok)
	testing.expect_value(t, glyph, font_types.Glyph_Id(45))
	glyph, ok = shaper_font_variation_glyph(&shaper, 0x0628, 0xFE00)
	testing.expect(t, ok)
	testing.expect_value(t, glyph, font_types.Glyph_Id(5))
	_, ok = shaper_font_variation_glyph(&shaper, 0x0627, 0xFE01)
	testing.expect(t, !ok)
}

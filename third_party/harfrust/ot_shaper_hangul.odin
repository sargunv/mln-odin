package mln_third_party_harfrust

// The shaper of Hangul: it composes jamo to syllables or decomposes syllables
// to jamo, as far as the font has the glyphs, and gives the jamo that stay
// their features.

import "core:slice"
import "mln:support"
import font_types "mln:third_party/font_types"

@(private = "file")
LJMO :: u8(1)
@(private = "file")
VJMO :: u8(2)
@(private = "file")
TJMO :: u8(3)

@(private)
GLYPH_INFO_HANGUL_SHAPING_FEATURE_VAR :: GLYPH_INFO_OT_SHAPER_VAR_U8_AUXILIARY_VAR

@(private)
glyph_info_hangul_shaping_feature :: #force_inline proc "contextless" (self: ^Glyph_Info) -> u8 {
	return glyph_info_ot_shaper_var_u8_auxiliary(self)
}

@(private)
glyph_info_set_hangul_shaping_feature :: #force_inline proc "contextless" (self: ^Glyph_Info, value: u8) {
	glyph_info_set_ot_shaper_var_u8_auxiliary(self, value)
}

@(private = "file")
collect_features_hangul :: proc(planner: ^Shape_Planner) {
	ot_map_builder_add_feature(&planner.ot_map, font_types.Tag{'l', 'j', 'm', 'o'}, {}, 1)
	ot_map_builder_add_feature(&planner.ot_map, font_types.Tag{'v', 'j', 'm', 'o'}, {}, 1)
	ot_map_builder_add_feature(&planner.ot_map, font_types.Tag{'t', 'j', 'm', 'o'}, {}, 1)
}

@(private = "file")
override_features_hangul :: proc(planner: ^Shape_Planner) {
	// Uniscribe does not apply 'calt' for Hangul, and certain fonts
	// (Noto Sans CJK, Source Han Sans, etc) apply all of jamo lookups
	// in calt, which is not desirable.
	//
	// Rather than disabling 'calt' for the entire run, which also turns
	// it off for any other characters in the run, allocate a mask for it
	// and clear that mask on jamo only (in setup_masks_hangul). That
	// keeps jamo out of reach of such lookups while letting the rest of
	// the run shape with 'calt' as usual.
	//
	// https://github.com/harfbuzz/harfbuzz/discussions/4853
	ot_map_builder_add_feature(&planner.ot_map, font_types.Tag{'c', 'a', 'l', 't'}, {}, 1)
}

// The shaper's plan data.
@(private = "file")
Hangul_Shape_Plan :: struct {
	mask_array: [4]Mask,
	calt_mask:  Mask,
}

@(private = "file")
data_create_hangul :: proc(map_: ^Ot_Map) -> Hangul_Shape_Plan {
	return Hangul_Shape_Plan {
		mask_array = {
			0,
			ot_map_get_1_mask(map_, font_types.Tag{'l', 'j', 'm', 'o'}),
			ot_map_get_1_mask(map_, font_types.Tag{'v', 'j', 'm', 'o'}),
			ot_map_get_1_mask(map_, font_types.Tag{'t', 'j', 'm', 'o'}),
		},
		calt_mask = ot_map_get_1_mask(map_, font_types.Tag{'c', 'a', 'l', 't'}),
	}
}

@(private = "file")
L_BASE :: u32(0x1100)
@(private = "file")
V_BASE :: u32(0x1161)
@(private = "file")
T_BASE :: u32(0x11A7)
@(private = "file")
L_COUNT :: u32(19)
@(private = "file")
V_COUNT :: u32(21)
@(private = "file")
T_COUNT :: u32(28)
@(private = "file")
N_COUNT :: V_COUNT * T_COUNT
@(private = "file")
S_COUNT :: L_COUNT * N_COUNT
@(private = "file")
S_BASE :: u32(0xAC00)

@(private = "file")
is_combining_l :: proc(u: u32) -> bool {
	return L_BASE <= u && u < L_BASE + L_COUNT
}

@(private = "file")
is_combining_v :: proc(u: u32) -> bool {
	return V_BASE <= u && u < V_BASE + V_COUNT
}

@(private = "file")
is_combining_t :: proc(u: u32) -> bool {
	return T_BASE + 1 <= u && u < T_BASE + T_COUNT
}

@(private = "file")
is_combined_s :: proc(u: u32) -> bool {
	return S_BASE <= u && u < S_BASE + S_COUNT
}

@(private = "file")
is_l :: proc(u: u32) -> bool {
	return (0x1100 <= u && u <= 0x115F) || (0xA960 <= u && u <= 0xA97C)
}

@(private = "file")
is_v :: proc(u: u32) -> bool {
	return (0x1160 <= u && u <= 0x11A7) || (0xD7B0 <= u && u <= 0xD7C6)
}

@(private = "file")
is_t :: proc(u: u32) -> bool {
	return (0x11A8 <= u && u <= 0x11FF) || (0xD7CB <= u && u <= 0xD7FB)
}

@(private = "file")
is_hangul_tone :: proc(u: u32) -> bool {
	return 0x302E <= u && u <= 0x302F
}

@(private = "file")
is_zero_width_char :: proc(font: ^Shaper_Font, c_: Codepoint) -> bool {
	glyph := shaper_font_nominal_glyph(font, c_) or_return
	return shaper_font_glyph_h_advance(font, glyph) == 0
}

// The character `i` after the current one; `ok` is false when there is none.
@(private = "file")
cur_glyph_id :: #force_inline proc(buffer: ^Buffer, i: int) -> (glyph_id: u32, ok: bool) {
	info := buffer_cur(buffer, i)
	if info == nil {
		return 0, false
	}
	return info.glyph_id, true
}

// Gives the current glyph a feature; `ok` is false when there is no current
// glyph.
@(private = "file")
set_cur_feature :: #force_inline proc(buffer: ^Buffer, feature: u8) -> (ok: bool) {
	info := buffer_cur(buffer, 0)
	if info == nil {
		return false
	}
	glyph_info_set_hangul_shaping_feature(info, feature)
	return true
}

// `ok` is false when an index fell outside the buffer.
@(private = "file")
preprocess_text_hangul :: proc(_: ^Shape_Plan, font: ^Shaper_Font, buffer: ^Buffer) -> (ok: bool) {
	buffer_allocate_var(buffer, GLYPH_INFO_HANGUL_SHAPING_FEATURE_VAR)

	// Only jamo are given a feature below; everything else must read as
	// "none", not as whatever an earlier shaping of this buffer (by the
	// Arabic, Indic or Myanmar shaper, say) left in the shared variable.
	for &info in buffer_info_slice(buffer) {
		glyph_info_set_hangul_shaping_feature(&info, 0)
	}

	// Hangul syllables come in two shapes: LV, and LVT.  Of those:
	//
	//   - LV can be precomposed, or decomposed.  Lets call those
	//     <LV> and <L,V>,
	//   - LVT can be fully precomposed, partially precomposed, or
	//     fully decomposed.  Ie. <LVT>, <LV,T>, or <L,V,T>.
	//
	// The composition / decomposition is mechanical.  However, not
	// all <L,V> sequences compose, and not all <LV,T> sequences
	// compose.
	//
	// Here are the specifics:
	//
	//   - <L>: U+1100..115F, U+A960..A97F
	//   - <V>: U+1160..11A7, U+D7B0..D7C7
	//   - <T>: U+11A8..11FF, U+D7CB..D7FB
	//
	//   - Only the <L,V> sequences for some of the U+11xx ranges combine.
	//   - Only <LV,T> sequences for some of the Ts in U+11xx range combine.
	//
	// Here is what we want to accomplish in this shaper:
	//
	//   - If the whole syllable can be precomposed, do that,
	//   - Otherwise, fully decompose and apply ljmo/vjmo/tjmo features.
	//   - If a valid syllable is followed by a Hangul tone mark, reorder the tone
	//     mark to precede the whole syllable - unless it is a zero-width glyph, in
	//     which case we leave it untouched, assuming it's designed to overstrike.
	//
	// That is, of the different possible syllables:
	//
	//   <L>
	//   <L,V>
	//   <L,V,T>
	//   <LV>
	//   <LVT>
	//   <LV, T>
	//
	// - <L> needs no work.
	//
	// - <LV> and <LVT> can stay the way they are if the font supports them, otherwise we
	//   should fully decompose them if font supports.
	//
	// - <L,V> and <L,V,T> we should compose if the whole thing can be composed.
	//
	// - <LV,T> we should compose if the whole thing can be composed, otherwise we should
	//   decompose.

	buffer_clear_output(buffer)
	// Extent of most recently seen syllable; valid only if start < end
	start := 0
	end := 0
	buffer.idx = 0
	for buffer.idx < buffer.len {
		u := cur_glyph_id(buffer, 0) or_return
		c_ := Codepoint(u)

		if is_hangul_tone(u) {
			// We could cache the width of the tone marks and the existence of dotted-circle,
			// but the use of the Hangul tone mark characters seems to be rare enough that
			// I didn't bother for now.
			if start < end && end == buffer.out_len {
				// Tone mark follows a valid syllable; move it in front, unless it's zero width.
				buffer_unsafe_to_break_from_outbuffer(buffer, start, buffer.idx)
				buffer_next_glyph(buffer)
				if !is_zero_width_char(font, c_) {
					buffer_merge_out_clusters(buffer, start, end + 1)
					if out_info := buffer_out_info(buffer); end < len(out_info) {
						slice.rotate_right(out_info[start:end + 1], 1)
					}
				}
			} else {
				// No valid syllable as base for tone mark; try to insert dotted circle.
				if .Do_Not_Insert_Dotted_Circle not_in buffer.flags && shaper_font_has_glyph(font, 0x25CC) {
					chars := [2]u32{0x25CC, u} if is_zero_width_char(font, c_) else [2]u32{u, 0x25CC}

					buffer_replace_glyphs(buffer, 1, 2, chars[:])
					if !buffer.successful {
						break
					}
					dotted_circle := buffer.out_len - (2 if chars[0] == 0x25CC else 1)
					out_info := buffer_out_info(buffer)
					if dotted_circle < 0 || dotted_circle >= len(out_info) {
						return false
					}
					glyph_info_init_unicode_props(&out_info[dotted_circle], &buffer.scratch_flags)
				} else {
					// No dotted circle available in the font; just leave tone mark untouched.
					buffer_next_glyph(buffer)
				}
			}

			start = buffer.out_len
			end = buffer.out_len
			continue
		}

		// Remember current position as a potential syllable start;
		// will only be used if we set end to a later position.
		start = buffer.out_len

		if is_l(u) && buffer.idx + 1 < buffer.len {
			l := u
			v := cur_glyph_id(buffer, 1) or_return
			if is_v(v) {
				// Have <L,V> or <L,V,T>.
				t: u32
				tindex: u32
				if buffer.idx + 2 < buffer.len {
					t = cur_glyph_id(buffer, 2) or_return
					if is_t(t) {
						// Only used if isCombiningT (t); otherwise invalid.
						tindex = t - T_BASE
					} else {
						// The next character was not a trailing jamo.
						t = 0
					}
				}

				offset := 3 if t != 0 else 2
				buffer_unsafe_to_break(buffer, buffer.idx, buffer.idx + offset)

				// We've got a syllable <L,V,T?>; see if it can potentially be composed.
				if is_combining_l(l) && is_combining_v(v) && (t == 0 || is_combining_t(t)) {
					// Try to compose; if this succeeds, end is set to start+1.
					s := S_BASE + (l - L_BASE) * N_COUNT + (v - V_BASE) * T_COUNT + tindex
					if shaper_font_has_glyph(font, s) {
						n := 3 if t != 0 else 2
						buffer_replace_glyphs(buffer, n, 1, {s})
						end = start + 1
						continue
					}
				}

				// We didn't compose, either because it's an Old Hangul syllable without a
				// precomposed character in Unicode, or because the font didn't support the
				// necessary precomposed glyph.
				// Set jamo features on the individual glyphs, and advance past them.
				set_cur_feature(buffer, LJMO) or_return
				buffer_next_glyph(buffer)
				set_cur_feature(buffer, VJMO) or_return
				buffer_next_glyph(buffer)
				if t != 0 {
					set_cur_feature(buffer, TJMO) or_return
					buffer_next_glyph(buffer)
					end = start + 3
				} else {
					end = start + 2
				}

				buffer_merge_out_grapheme_clusters(buffer, start, end)

				continue
			}
		} else if is_combined_s(u) {
			// Have <LV>, <LVT>, or <LV,T>
			s := u
			has_glyph := shaper_font_has_glyph(font, s)

			lindex := (s - S_BASE) / N_COUNT
			nindex := (s - S_BASE) % N_COUNT
			vindex := nindex / T_COUNT
			tindex := nindex % T_COUNT

			if tindex == 0 && buffer.idx + 1 < buffer.len && is_combining_t(cur_glyph_id(buffer, 1) or_return) {
				// <LV,T>, try to combine.
				new_tindex := (cur_glyph_id(buffer, 1) or_return) - T_BASE
				new_s := s + new_tindex

				if shaper_font_has_glyph(font, new_s) {
					buffer_replace_glyphs(buffer, 2, 1, {new_s})
					end = start + 1
					continue
				}
				// Mark unsafe between LV and T.
				buffer_unsafe_to_break(buffer, buffer.idx, buffer.idx + 2)
			}

			// Otherwise, decompose if font doesn't support <LV> or <LVT>,
			// or if having non-combining <LV,T>.  Note that we already handled
			// combining <LV,T> above.
			if !has_glyph || (tindex == 0 && buffer.idx + 1 < buffer.len && is_t(cur_glyph_id(buffer, 1) or_return)) {
				decomposed := [3]u32{L_BASE + lindex, V_BASE + vindex, T_BASE + tindex}
				if shaper_font_has_glyph(font, decomposed[0]) &&
				   shaper_font_has_glyph(font, decomposed[1]) &&
				   (tindex == 0 || shaper_font_has_glyph(font, decomposed[2])) {
					s_len := 3 if tindex != 0 else 2
					buffer_replace_glyphs(buffer, 1, s_len, decomposed[:])

					// If we decomposed an LV because of a non-combining T following,
					// we want to include this T in the syllable.
					if has_glyph && tindex == 0 {
						buffer_next_glyph(buffer)
						s_len += 1
					}

					// We decomposed S: apply jamo features to the individual glyphs
					// that are now in `buffer.out_info`.
					end = start + s_len

					if out_info := buffer_out_info(buffer); end <= len(out_info) {
						features := [3]u8{LJMO, VJMO, TJMO}
						for &info, i in out_info[start:end] {
							glyph_info_set_hangul_shaping_feature(&info, features[i])
						}
					}

					buffer_merge_out_grapheme_clusters(buffer, start, end)

					continue
				} else if tindex == 0 && buffer.idx + 1 > buffer.len && is_t(cur_glyph_id(buffer, 1) or_return) {
					// Mark unsafe between LV and T.
					buffer_unsafe_to_break(buffer, buffer.idx, buffer.idx + 2)
				}
			}

			if has_glyph {
				// We didn't decompose the S, so just advance past it.
				end = start + 1
				buffer_next_glyph(buffer)
				continue
			}
		} else if u == 0x25CC {
			// An existing dotted circle is a placeholder base for a tone mark.
			end = start + 1
		}

		// Didn't find a recognizable syllable, so we leave end <= start;
		// this will prevent tone-mark reordering happening.
		buffer_next_glyph(buffer)
	}

	buffer_sync(buffer)
	return true
}

@(private = "file")
setup_masks_hangul :: proc(plan: ^Shape_Plan, _: ^Shaper_Font, buffer: ^Buffer) {
	hangul_plan, ok := shape_plan_data(plan, Hangul_Shape_Plan)
	assert(ok) // the shaper made the data
	for &info in buffer_info_slice(buffer) {
		info.mask |= hangul_plan.mask_array[glyph_info_hangul_shaping_feature(&info)] // preprocess_text_hangul set it

		// Keep 'calt' away from jamo; see override_features_hangul().
		u := info.glyph_id
		if is_l(u) || is_v(u) || is_t(u) {
			info.mask &= ~hangul_plan.calt_mask
		}
	}

	buffer_deallocate_var(buffer, GLYPH_INFO_HANGUL_SHAPING_FEATURE_VAR)
}

@(private = "file")
create_data :: proc(plan: ^Shape_Plan) -> support.Erased {
	return support.erased_make(data_create_hangul(&plan.ot_map), nil, plan.allocator)
}

@(private, rodata)
hangul_shaper := Ot_Shaper {
	collect_features         = collect_features_hangul,
	override_features        = override_features_hangul,
	create_data              = create_data,
	preprocess_text          = preprocess_text_hangul,
	normalization_preference = .None,
	setup_masks              = setup_masks_hangul,
	zero_width_marks         = .None,
	fallback_position        = true,
}

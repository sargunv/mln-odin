package mln_third_party_unicode_bidi

// 3.3.4 - 3.3.6. Resolve implicit levels and types.

import "core:slice"
import "core:unicode/utf8"

// 3.3.4 Resolving Weak Types
//
// <http://www.unicode.org/reports/tr9/#Resolving_Weak_Types>
@(private)
resolve_weak :: proc(text: string, sequence: ^Isolating_Run_Sequence, processing_classes: []Bidi_Class) {
	// Note: The spec treats these steps as individual passes that are applied one after the other
	// on the entire isolating run sequence at once. We instead collapse it into a single iteration,
	// which is straightforward for rules that are based on the state of the current character, but not
	// for rules that care about surrounding characters. To deal with them, we retain additional state
	// about previous character classes that may have since been changed by later rules.

	// The previous class for the purposes of rule W4/W6, not tracking changes made after or during W4.
	prev_class_before_w4 := sequence.sos
	// The previous class for the purposes of rule W5.
	prev_class_before_w5 := sequence.sos
	// The previous class for the purposes of rule W1, not tracking changes from any other rules.
	prev_class_before_w1 := sequence.sos
	last_strong_is_al := false
	et_run_indices := make([dynamic]int, context.temp_allocator) // for W5
	bn_run_indices := make([dynamic]int, context.temp_allocator) // for W5 +  <https://www.unicode.org/reports/tr9/#Retaining_Explicit_Formatting_Characters>

	for level_run, run_index in sequence.runs {
		for i in level_run.start ..< level_run.end {
			if processing_classes[i] == .BN {
				// <https://www.unicode.org/reports/tr9/#Retaining_Explicit_Formatting_Characters>
				// Keeps track of bn runs for W5 in case we see an ET.
				append(&bn_run_indices, i)
				// BNs aren't real, skip over them.
				continue
			}

			// Store the processing class of all rules before W2/W1.
			// Used to keep track of the last strong character for W2. W3 is able to insert new strong
			// characters, so we don't want to be misled by it.
			w2_processing_class := processing_classes[i]

			// <http://www.unicode.org/reports/tr9/#W1>
			if processing_classes[i] == .NSM {
				#partial switch prev_class_before_w1 {
				case .RLI, .LRI, .FSI, .PDI:
					processing_classes[i] = .ON
				case:
					processing_classes[i] = prev_class_before_w1
				}
				// W1 occurs before W2, update this.
				w2_processing_class = processing_classes[i]
			}

			prev_class_before_w1 = processing_classes[i]

			// <http://www.unicode.org/reports/tr9/#W2>
			// <http://www.unicode.org/reports/tr9/#W3>
			//
			#partial switch processing_classes[i] {
			case .EN:
				if last_strong_is_al {
					// W2. If previous strong char was AL, change EN to AN.
					processing_classes[i] = .AN
				}
			// W3.
			case .AL:
				processing_classes[i] = .R
			}

			// update last_strong_is_al.
			#partial switch w2_processing_class {
			case .L, .R:
				last_strong_is_al = false
			case .AL:
				last_strong_is_al = true
			}

			class_before_w456 := processing_classes[i]

			// <http://www.unicode.org/reports/tr9/#W4>
			// <http://www.unicode.org/reports/tr9/#W5>
			// <http://www.unicode.org/reports/tr9/#W6> (separators only)
			// (see below for W6 terminator code)
			//
			#partial switch processing_classes[i] {
			// <http://www.unicode.org/reports/tr9/#W6>
			case .EN:
				// W5. If a run of ETs is adjacent to an EN, change the ETs to EN.
				for j in et_run_indices {
					processing_classes[j] = .EN
				}
				clear(&et_run_indices)

			// <http://www.unicode.org/reports/tr9/#W4>
			// <http://www.unicode.org/reports/tr9/#W6>
			case .ES, .CS:
				// See https://github.com/servo/unicode-bidi/issues/86 for improving this.
				// We want to make sure we check the correct next character by skipping past the rest
				// of this one.
				if char_len, ok := char_len_at(text, i); ok {
					next_class := sequence.eos
					following := forward_iter(sequence, i + char_len, run_index)
					for j in forward_iter_next(&following) {
						if not_removed_by_x9(processing_classes[j]) {
							next_class = processing_classes[j]
							break
						}
					}
					if next_class == .EN && last_strong_is_al {
						// Apply W2 to next_class. We know that last_strong_is_al
						// has no chance of changing on this character so we can still assume its value
						// will be the same by the time we get to it.
						next_class = .AN
					}
					if prev_class_before_w4 == .EN && next_class == .EN {
						// W4
						processing_classes[i] = .EN
					} else if prev_class_before_w4 == .AN && processing_classes[i] == .CS && next_class == .AN {
						// W4
						processing_classes[i] = .AN
					} else {
						// W6 (separators only)
						processing_classes[i] = .ON
					}

					// W6 + <https://www.unicode.org/reports/tr9/#Retaining_Explicit_Formatting_Characters>
					// We have to do this before W5 gets its grubby hands on these characters and thinks
					// they're part of an ET run.
					// We check for ON to ensure that we had hit the W6 branch above, since this
					// case handles both W4 and W6.
					if processing_classes[i] == .ON {
						backwards := backward_iter(sequence, i, run_index)
						for idx in backward_iter_next(&backwards) {
							if processing_classes[idx] != .BN {
								break
							}
							processing_classes[idx] = .ON
						}
						forwards := forward_iter(sequence, i + char_len, run_index)
						for idx in forward_iter_next(&forwards) {
							if processing_classes[idx] != .BN {
								break
							}
							processing_classes[idx] = .ON
						}
					}
				} else {
					// We're in the middle of a character, copy over work done for previous bytes
					// since it's going to be the same answer.
					processing_classes[i] = processing_classes[i - 1]
				}
			// <http://www.unicode.org/reports/tr9/#W5>
			case .ET:
				if prev_class_before_w5 == .EN {
					processing_classes[i] = .EN
				} else {
					// <https://www.unicode.org/reports/tr9/#Retaining_Explicit_Formatting_Characters>
					// If there was a BN run before this, that's now a part of this ET run.
					append(&et_run_indices, ..bn_run_indices[:])

					// In case this is followed by an EN.
					append(&et_run_indices, i)
				}
			}

			// Common loop iteration code
			//

			// <https://www.unicode.org/reports/tr9/#Retaining_Explicit_Formatting_Characters>
			// BN runs would have already continued the loop, clear them before we get to the next one.
			clear(&bn_run_indices)

			// W6 above only deals with separators, so it doesn't change anything W5 cares about,
			// so we still can update this after running that part of W6.
			prev_class_before_w5 = processing_classes[i]

			// <http://www.unicode.org/reports/tr9/#W6> (terminators only)
			// (see above for W6 separator code)
			//
			if prev_class_before_w5 != .ET {
				// W6. If we didn't find an adjacent EN, turn any ETs into ON instead.
				for j in et_run_indices {
					processing_classes[j] = .ON
				}
				clear(&et_run_indices)
			}

			// We stashed this before W4/5/6 could get their grubby hands on it, and it's not
			// used in the W6 terminator code below so we can update it now.
			prev_class_before_w4 = class_before_w456
		}
	}
	// Rerun this check in case we ended with a sequence of BNs (i.e., we'd never
	// hit the end of the for loop above).
	// W6. If we didn't find an adjacent EN, turn any ETs into ON instead.
	for j in et_run_indices {
		processing_classes[j] = .ON
	}

	// W7. If the previous strong char was L, change EN to L.
	last_strong_is_l := sequence.sos == .L
	for run in sequence.runs {
		for i in run.start ..< run.end {
			#partial switch processing_classes[i] {
			case .EN:
				if last_strong_is_l {
					processing_classes[i] = .L
				}
			case .L:
				last_strong_is_l = true
			case .R, .AL:
				last_strong_is_l = false
			// <https://www.unicode.org/reports/tr9/#Retaining_Explicit_Formatting_Characters>
			// Already scanning past BN here.
			}
		}
	}
}

// 3.3.5 Resolving Neutral Types
//
// <http://www.unicode.org/reports/tr9/#Resolving_Neutral_Types>
@(private)
resolve_neutral :: proc(
	text: string,
	sequence: ^Isolating_Run_Sequence,
	levels: []Level,
	original_classes: []Bidi_Class,
	processing_classes: []Bidi_Class,
) {
	// e = embedding direction
	e := level_bidi_class(levels[sequence.runs[0].start])
	not_e: Bidi_Class = .R if e == .L else .L
	// N0. Process bracket pairs.

	// > Identify the bracket pairs in the current isolating run sequence according to BD16.
	// We use processing_classes, not original_classes, due to BD14/BD15
	bracket_pairs := identify_bracket_pairs(text, sequence, processing_classes, context.temp_allocator)

	// > For each bracket-pair element in the list of pairs of text positions
	for pair in bracket_pairs {
		assert(pair.start < len(processing_classes), "identify_bracket_pairs returned a range that is out of bounds!")
		assert(pair.end < len(processing_classes), "identify_bracket_pairs returned a range that is out of bounds!")
		found_e := false
		found_not_e := false

		_, start_char_len := utf8.decode_rune_in_string(text[pair.start:pair.end])
		// > Inspect the bidirectional types of the characters enclosed within the bracket pair.
		//
		// The walk ends before the closing bracket.
		enclosed := forward_iter(sequence, pair.start + start_char_len, pair.start_run)
		for enclosed_i in forward_iter_next(&enclosed) {
			if enclosed_i >= pair.end {
				assert(enclosed_i == pair.end, "If we skipped past this, the iterator is broken")
				break
			}
			class := processing_classes[enclosed_i]
			if class == e {
				found_e = true
			} else if class == not_e {
				found_not_e = true
			} else if class == .EN || class == .AN {
				// > Within this scope, bidirectional types EN and AN are treated as R.
				if e == .L {
					found_not_e = true
				} else {
					found_e = true
				}
			}

			// If we have found a character with the class of the embedding direction
			// we can bail early.
			if found_e {
				break
			}
		}
		// > Otherwise, there are no strong types within the bracket pair
		// > Therefore, do not set the type for that bracket pair
		if !found_e && !found_not_e {
			continue
		}

		// > If any strong type (either L or R) matching the embedding direction is found
		// > .. set the type for both brackets in the pair to match the embedding direction
		bracket_class := e
		// > Otherwise, if there is a strong type it must be opposite the embedding direction
		if !found_e {
			// > Therefore, test for an established context with a preceding strong type by
			// > checking backwards before the opening paired bracket
			// > until the first strong type (L, R, or sos) is found.
			// (see note above about processing_classes and character boundaries)
			previous_strong := sequence.sos
			preceding := backward_iter(sequence, pair.start, pair.start_run)
			for i in backward_iter_next(&preceding) {
				class := processing_classes[i]
				if class == .L || class == .R || class == .EN || class == .AN {
					previous_strong = class
					break
				}
			}

			// > Within this scope, bidirectional types EN and AN are treated as R.
			if previous_strong == .EN || previous_strong == .AN {
				previous_strong = .R
			}

			// > If the preceding strong type is also opposite the embedding direction,
			// > context is established,
			// > so set the type for both brackets in the pair to that direction.
			// AND
			// > Otherwise set the type for both brackets in the pair to the embedding direction.
			// > Either way it gets set to previous_strong
			//
			// Both branches amount to setting the type to the strong type.
			bracket_class = previous_strong
		}

		// Update all processing classes corresponding to the start and end elements, as requested.
		// We should include all bytes of the character, not the first one.
		_, end_char_len := utf8.decode_rune_in_string(text[pair.end:])
		slice.fill(processing_classes[pair.start:][:start_char_len], bracket_class)
		slice.fill(processing_classes[pair.end:][:end_char_len], bracket_class)
		// <https://www.unicode.org/reports/tr9/#Retaining_Explicit_Formatting_Characters>
		preceding := backward_iter(sequence, pair.start, pair.start_run)
		for idx in backward_iter_next(&preceding) {
			if processing_classes[idx] != .BN {
				break
			}
			processing_classes[idx] = bracket_class
		}
		// > Any number of characters that had original bidirectional character type NSM prior to the application of
		// > W1 that immediately follow a paired bracket which changed to L or R under N0 should change to match the type of their preceding bracket.

		// This rule deals with sequences of NSMs, so we can just update them all at once, we don't need to worry
		// about character boundaries. We do need to be careful to skip the full set of bytes for the parentheses characters.
		nsm_start := pair.start + start_char_len
		after_start := forward_iter(sequence, nsm_start, pair.start_run)
		for idx in forward_iter_next(&after_start) {
			if original_classes[idx] != .NSM && processing_classes[idx] != .BN {
				break
			}
			processing_classes[idx] = bracket_class
		}
		nsm_end := pair.end + end_char_len
		after_end := forward_iter(sequence, nsm_end, pair.end_run)
		for idx in forward_iter_next(&after_end) {
			if original_classes[idx] != .NSM && processing_classes[idx] != .BN {
				break
			}
			processing_classes[idx] = bracket_class
		}
	}

	// N1 and N2.
	// The positions of every byte in this isolating run sequence.
	indices := forward_iter(sequence, sequence.runs[0].start, 0)
	prev_class := sequence.sos
	ni_run := make([dynamic]int, context.temp_allocator)
	for {
		i := forward_iter_next(&indices) or_break
		// Process sequences of NI characters.
		// The BN is for <https://www.unicode.org/reports/tr9/#Retaining_Explicit_Formatting_Characters>
		if is_NI(processing_classes[i]) || processing_classes[i] == .BN {
			// Consume a run of consecutive NI characters.
			append(&ni_run, i)
			next_class := sequence.eos
			for j in forward_iter_next(&indices) {
				i = j
				class := processing_classes[j]
				// The BN is for <https://www.unicode.org/reports/tr9/#Retaining_Explicit_Formatting_Characters>
				if !is_NI(class) && class != .BN {
					next_class = class
					break
				}
				append(&ni_run, j)
			}
			// N1-N2.
			//
			// <http://www.unicode.org/reports/tr9/#N1>
			// <http://www.unicode.org/reports/tr9/#N2>
			new_class := e
			if prev_class == .L && next_class == .L {
				new_class = .L
			} else if (prev_class == .R || prev_class == .AN || prev_class == .EN) &&
			   (next_class == .R || next_class == .AN || next_class == .EN) {
				new_class = .R
			}
			for j in ni_run {
				processing_classes[j] = new_class
			}
			clear(&ni_run)
		}
		prev_class = processing_classes[i]
	}
}

@(private = "file")
Bracket_Pair :: struct {
	// The text-relative index of the opening bracket.
	start:     int,
	// The text-relative index of the closing bracket.
	end:       int,
	// The index of the run (in the run sequence) that the opening bracket is in.
	start_run: int,
	// The index of the run (in the run sequence) that the closing bracket is in.
	end_run:   int,
}

// An opening bracket, normalized, that waits for its closing one: its text
// position and the index of its run in the sequence.
@(private = "file")
Open_Bracket :: struct {
	opening: rune,
	index:   int,
	run:     int,
}

// 3.1.3 Identifying Bracket Pairs
//
// Returns all paired brackets in the source, as indices into the
// text source, in memory from `allocator`.
//
// <https://www.unicode.org/reports/tr9/#BD16>
@(private = "file")
identify_bracket_pairs :: proc(
	text: string,
	run_sequence: ^Isolating_Run_Sequence,
	original_classes: []Bidi_Class,
	allocator := context.allocator,
) -> []Bracket_Pair {
	stack := make([dynamic]Open_Bracket, context.temp_allocator)
	bracket_pairs := make([dynamic]Bracket_Pair, allocator)

	for level_run, run_index in run_sequence.runs {
		for ch, i in text[level_run.start:level_run.end] {
			actual_index := level_run.start + i

			// All paren characters are ON.
			// From BidiBrackets.txt:
			// > The Unicode property value stability policy guarantees that characters
			// > which have bpt=o or bpt=c also have bc=ON and Bidi_M=Y
			if original_classes[actual_index] != .ON {
				continue
			}

			if matched, ok := bidi_matched_opening_bracket(ch); ok {
				if matched.is_open {
					// > If an opening paired bracket is found ...

					// > ... and there is no room in the stack,
					// > stop processing BD16 for the remainder of the isolating run sequence.
					// (This leaves only the current level run.)
					if len(stack) >= 63 {
						break
					}
					// > ... push its Bidi_Paired_Bracket property value and its text position onto the stack
					append(&stack, Open_Bracket{matched.opening, actual_index, run_index})
				} else {
					// > If a closing paired bracket is found, do the following

					// > Declare a variable that holds a reference to the current stack element
					// > and initialize it with the top element of the stack.
					// AND
					// > Else, if the current stack element is not at the bottom of the stack
					for stack_index := len(stack) - 1; stack_index >= 0; stack_index -= 1 {
						element := stack[stack_index]
						// > Compare the closing paired bracket being inspected or its canonical
						// > equivalent to the bracket in the current stack element.
						if element.opening == matched.opening {
							// > If the values match, meaning the two characters form a bracket pair, then

							// > Append the text position in the current stack element together with the
							// > text position of the closing paired bracket to the list.
							pair := Bracket_Pair {
								start     = element.index,
								end       = actual_index,
								start_run = element.run,
								end_run   = run_index,
							}
							append(&bracket_pairs, pair)

							// > Pop the stack through the current stack element inclusively.
							resize(&stack, stack_index)
							break
						}
					}
				}
			}
		}
	}
	// > Sort the list of pairs of text positions in ascending order based on
	// > the text position of the opening paired bracket.
	slice.sort_by_key(bracket_pairs[:], proc(r: Bracket_Pair) -> int {return r.start})
	return bracket_pairs[:]
}

// 3.3.6 Resolving Implicit Levels
//
// Returns the maximum embedding level in the paragraph.
//
// <http://www.unicode.org/reports/tr9/#Resolving_Implicit_Levels>
//
// `ok` is false when `processing_classes` and `levels` differ in length, or when
// a level would pass `MAX_IMPLICIT_DEPTH`, which no level of the explicit stage
// does; the levels before it are resolved.
@(private)
resolve_levels :: proc(processing_classes: []Bidi_Class, levels: []Level) -> (max_level: Level, ok: bool) {
	if len(processing_classes) != len(levels) {
		return LTR_LEVEL, false
	}
	for &level, i in levels {
		rtl := level_is_rtl(level)
		class := processing_classes[i]
		err := Error.None
		if !rtl && (class == .AN || class == .EN) {
			err = level_raise(&level, 2)
		} else if !rtl && class == .R || rtl && (class == .L || class == .EN || class == .AN) {
			err = level_raise(&level, 1)
		}
		// <https://www.unicode.org/reports/tr9/#Retaining_Explicit_Formatting_Characters> handled here
		if err != .None {
			return max_level, false
		}
		max_level = max(max_level, level)
	}

	return max_level, true
}

// Neutral or Isolate formatting character (B, S, WS, ON, FSI, LRI, RLI, PDI)
//
// <http://www.unicode.org/reports/tr9/#NI>
@(private = "file")
is_NI :: proc(class: Bidi_Class) -> bool {
	return class in bit_set[Bidi_Class]{.B, .S, .WS, .ON, .FSI, .LRI, .RLI, .PDI}
}

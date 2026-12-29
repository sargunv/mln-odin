package mln_third_party_unicode_bidi

// 3.3.2 Explicit Levels and Directions
//
// <http://www.unicode.org/reports/tr9/#Explicit_Levels_and_Directions>

// Compute explicit embedding levels for one paragraph of text (X1-X8), and identify
// level runs (BD7) for use when determining Isolating Run Sequences (X10).
//
// `processing_classes[i]` must contain the `BidiClass` of the char at byte index `i`,
// for each char in `text`.
//
// `runs` are the level runs (BD7) of the text, in memory from `allocator`.
//
// `ok` is false, and nothing is computed, when `original_classes` is not as
// long as `text`, or `levels` or `processing_classes` is shorter.
@(private)
compute :: proc(
	text: string,
	para_level: Level,
	original_classes: []Bidi_Class,
	levels: []Level,
	processing_classes: []Bidi_Class,
	allocator := context.temp_allocator,
) -> (
	runs: [dynamic]Level_Run,
	ok: bool,
) {
	if len(text) != len(original_classes) || len(levels) < len(text) || len(processing_classes) < len(text) {
		return
	}
	runs = make([dynamic]Level_Run, allocator)

	// <http://www.unicode.org/reports/tr9/#X1>
	stack := make([dynamic]Status, context.temp_allocator)
	append(&stack, Status{level = para_level, status = .Neutral})

	overflow_isolate_count := 0
	overflow_embedding_count := 0
	valid_isolate_count := 0

	current_run_level := LTR_LEVEL
	current_run_start := 0

	it := Utf8_Index_Len_Iter {
		text = text,
	}
	for i, size in utf8_index_len_iter_next(&it) {
		class := original_classes[i]
		// The stack keeps its first entry: PDI pops only above a valid
		// isolate's entry, PDF only while two entries are left.
		last := stack[len(stack) - 1]

		switch class {
		// Rules X2-X5c
		case .RLE, .LRE, .RLO, .LRO, .RLI, .LRI, .FSI:
			// <https://www.unicode.org/reports/tr9/#Retaining_Explicit_Formatting_Characters>
			levels[i] = last.level

			// X5a-X5c: Isolate initiators get the level of the last entry on the stack.
			is_isolate := class == .RLI || class == .LRI || class == .FSI
			if is_isolate {
				processing_classes[i] = overridden_class(last.status, processing_classes[i])
			}

			new_level: Level
			err: Error
			if is_rtl(class) {
				new_level, err = level_explicit_next_rtl(last.level)
			} else {
				new_level, err = level_explicit_next_ltr(last.level)
			}

			if err == .None && overflow_isolate_count == 0 && overflow_embedding_count == 0 {
				append(&stack, Status{level = new_level, status = override_status(class)})

				if is_isolate {
					valid_isolate_count += 1
				} else {
					// The spec doesn't explicitly mention this step, but it is necessary.
					// See the reference implementations for comparison.
					levels[i] = new_level
				}
			} else if is_isolate {
				overflow_isolate_count += 1
			} else if overflow_isolate_count == 0 {
				overflow_embedding_count += 1
			}

			if !is_isolate {
				// X9 +
				// <https://www.unicode.org/reports/tr9/#Retaining_Explicit_Formatting_Characters>
				// (PDF handled below)
				processing_classes[i] = .BN
			}

		// <http://www.unicode.org/reports/tr9/#X6a>
		case .PDI:
			if overflow_isolate_count > 0 {
				overflow_isolate_count -= 1
			} else if valid_isolate_count > 0 {
				overflow_embedding_count = 0

				for {
					popped := pop_safe(&stack) or_break
					if popped.status == .Isolate {
						break
					}
				}

				valid_isolate_count -= 1
			}

			last = stack[len(stack) - 1]
			levels[i] = last.level

			processing_classes[i] = overridden_class(last.status, processing_classes[i])

		// <http://www.unicode.org/reports/tr9/#X7>
		case .PDF:
			if overflow_isolate_count > 0 {
				// do nothing
			} else if overflow_embedding_count > 0 {
				overflow_embedding_count -= 1
			} else if last.status != .Isolate && len(stack) >= 2 {
				pop(&stack)
			}

			// <https://www.unicode.org/reports/tr9/#Retaining_Explicit_Formatting_Characters>
			levels[i] = stack[len(stack) - 1].level
			// X9 part of retaining explicit formatting characters.
			processing_classes[i] = .BN

		// Nothing.
		// BN case moved down to X6, see <https://www.unicode.org/reports/tr9/#Retaining_Explicit_Formatting_Characters>
		case .B:

		// <http://www.unicode.org/reports/tr9/#X6>
		case .AL, .AN, .BN, .CS, .EN, .ES, .ET, .L, .NSM, .ON, .R, .S, .WS:
			levels[i] = last.level

			// This condition is not in the spec, but I am pretty sure that is a spec bug.
			// https://www.unicode.org/L2/L2023/23014-amd-to-uax9.pdf
			if class != .BN {
				processing_classes[i] = overridden_class(last.status, processing_classes[i])
			}
		}

		// Handle multi-byte characters.
		for j in 1 ..< size {
			levels[i + j] = levels[i]
			processing_classes[i + j] = processing_classes[i]
		}

		// Identify level runs to be passed to prepare::isolating_run_sequences().
		if i == 0 {
			// Initialize for the first (or only) run.
			current_run_level = levels[i]
		} else if !removed_by_x9(class) && levels[i] != current_run_level {
			// End the last run and start a new one.
			// <https://www.unicode.org/reports/tr9/#BD7>
			append(&runs, Level_Run{current_run_start, i})
			current_run_level = levels[i]
			current_run_start = i
		}
	}

	// Append the trailing level run, if non-empty.
	if len(levels) > current_run_start {
		append(&runs, Level_Run{current_run_start, len(levels)})
	}
	return runs, true
}

// Entries in the directional status stack:
@(private = "file")
Status :: struct {
	level:  Level,
	status: Override_Status,
}

@(private = "file")
Override_Status :: enum {
	Neutral,
	RTL,
	LTR,
	Isolate,
}

// The status of the entry that an initiator of `class` pushes.
@(private = "file")
override_status :: proc(class: Bidi_Class) -> Override_Status {
	#partial switch class {
	case .RLO:
		return .RTL
	case .LRO:
		return .LTR
	case .RLI, .LRI, .FSI:
		return .Isolate
	case:
		return .Neutral
	}
}

// `class` as the status of the stack's last entry overrides it.
@(private = "file")
overridden_class :: proc(status: Override_Status, class: Bidi_Class) -> Bidi_Class {
	switch status {
	case .RTL:
		return .R
	case .LTR:
		return .L
	case .Neutral, .Isolate:
	}
	return class
}

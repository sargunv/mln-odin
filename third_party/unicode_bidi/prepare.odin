package mln_third_party_unicode_bidi

import "core:slice"

// 3.3.3 Preparations for Implicit Processing
//
// <http://www.unicode.org/reports/tr9/#Preparations_for_Implicit_Processing>

// Output of `isolating_run_sequences` (steps X9-X10)
@(private)
Isolating_Run_Sequence :: struct {
	runs: [dynamic]Level_Run, // Owned.
	sos:  Bidi_Class, // Start-of-sequence type.
	eos:  Bidi_Class, // End-of-sequence type.
}

// Frees what `self` owns.
@(private)
isolating_run_sequence_destroy :: proc(self: ^Isolating_Run_Sequence) {
	delete(self.runs)
	self^ = {}
}

@(private)
isolating_run_sequence_equal :: proc(a, b: Isolating_Run_Sequence) -> bool {
	return slice.equal(a.runs[:], b.runs[:]) && a.sos == b.sos && a.eos == b.eos
}

// Compute the set of isolating run sequences.
//
// An isolating run sequence is a maximal sequence of level runs such that for all level runs
// except the last one in the sequence, the last character of the run is an isolate initiator
// whose matching PDI is the first character of the next level run in the sequence.
//
// Note: This function does *not* return the sequences in order by their first characters.
//
// The sequences and their runs are in memory from `allocator`; free each
// sequence with `isolating_run_sequence_destroy`. An empty run belongs to no
// sequence.
@(private)
isolating_run_sequences :: proc(
	para_level: Level,
	original_classes: []Bidi_Class,
	levels: []Level,
	runs: []Level_Run,
	has_isolate_controls: bool,
	allocator := context.allocator,
) -> [dynamic]Isolating_Run_Sequence {
	// Per http://www.unicode.org/reports/tr9/#BD13:
	// "In the absence of isolate initiators, each isolating run sequence in a paragraph
	//  consists of exactly one level run, and each level run constitutes a separate
	//  isolating run sequence."
	// We can take a simplified path to handle this case.
	if !has_isolate_controls {
		sequences := make([dynamic]Isolating_Run_Sequence, 0, len(runs), allocator)
		for run in runs {
			// Determine the `sos` and `eos` class for the sequence.
			// <http://www.unicode.org/reports/tr9/#X10>
			run_levels := levels[run.start:run.end]
			run_classes := original_classes[run.start:run.end]
			first := slice.linear_search_proc(run_classes, not_removed_by_x9) or_else 0
			last := slice.linear_search_reverse_proc(run_classes, not_removed_by_x9) or_else len(run_classes) - 1
			pred_level := level_before(run.start, original_classes, levels, para_level)
			succ_level := level_after(run.end, original_classes, levels, para_level)

			sequence_runs := make([dynamic]Level_Run, 0, 1, allocator)
			append(&sequence_runs, run)
			append(
				&sequences,
				Isolating_Run_Sequence {
					runs = sequence_runs,
					sos = level_bidi_class(max(run_levels[first], pred_level)),
					eos = level_bidi_class(max(run_levels[last], succ_level)),
				},
			)
		}
		return sequences
	}

	// Compute the set of isolating run sequences.
	// <http://www.unicode.org/reports/tr9/#BD13>
	sequences := make([dynamic]Isolating_Run_Sequence, 0, len(runs), allocator)

	// When we encounter an isolate initiator, we push the current sequence onto the
	// stack so we can resume it after the matching PDI.
	stack := make([dynamic][dynamic]Level_Run, context.temp_allocator)
	append(&stack, make([dynamic]Level_Run, allocator))

	for run in runs {
		if run.start >= run.end {
			continue
		}

		start_class := original_classes[run.start]
		// > In rule X10, [..] skip over any BNs when [..].
		// > Do the same when determining if the last character of the sequence is an isolate initiator.
		//
		// <https://www.unicode.org/reports/tr9/#Retaining_Explicit_Formatting_Characters>
		end_class := last_not_removed(original_classes[run.start:run.end]) or_else start_class

		sequence: [dynamic]Level_Run
		if start_class == .PDI && len(stack) > 1 {
			// Continue a previous sequence interrupted by an isolate.
			sequence = pop(&stack)
		} else {
			// Start a new sequence.
			sequence = make([dynamic]Level_Run, allocator)
		}

		append(&sequence, run)

		if end_class == .RLI || end_class == .LRI || end_class == .FSI {
			// Resume this sequence after the isolate.
			append(&stack, sequence)
		} else {
			// This sequence is finished.
			append(&sequences, Isolating_Run_Sequence{runs = sequence})
		}
	}
	// Pop any remaining sequences off the stack.
	#reverse for sequence in stack {
		if len(sequence) > 0 {
			append(&sequences, Isolating_Run_Sequence{runs = sequence})
		} else {
			delete(sequence)
		}
	}

	// Determine the `sos` and `eos` class for each sequence.
	// <http://www.unicode.org/reports/tr9/#X10>
	for &sequence in sequences {
		start_of_seq := sequence.runs[0].start
		last_run := len(sequence.runs) - 1
		end_of_seq := sequence.runs[last_run].end

		// > (not counting characters removed by X9)
		seq_index := start_of_seq
		forwards := forward_iter(&sequence, start_of_seq, 0)
		for i in forward_iter_next(&forwards) {
			if not_removed_by_x9(original_classes[i]) {
				seq_index = i
				break
			}
		}
		seq_level := levels[seq_index]

		// XXXManishearth the spec talks of a start and end level,
		// but for a given IRS the two should be equivalent, yes?
		end_index := end_of_seq - 1
		backwards := backward_iter(&sequence, end_of_seq, last_run)
		for i in backward_iter_next(&backwards) {
			if not_removed_by_x9(original_classes[i]) {
				end_index = i
				break
			}
		}
		end_level := levels[end_index]

		when ODIN_TEST {
			for run in sequence.runs {
				for i in run.start ..< run.end {
					if not_removed_by_x9(original_classes[i]) {
						assert(seq_level == levels[i])
					}
				}
			}
		}

		pred_level := level_before(start_of_seq, original_classes, levels, para_level)

		// Get the last non-removed character to check if it is an isolate initiator.
		// The spec calls for an unmatched one, but matched isolate initiators
		// will never be at the end of a level run (otherwise there would be more to the run).
		// BN, the class of removed characters, passes the check.
		succ_level := para_level
		last_class := last_not_removed(original_classes[:end_of_seq]) or_else .BN
		if last_class != .RLI && last_class != .LRI && last_class != .FSI {
			succ_level = level_after(end_of_seq, original_classes, levels, para_level)
		}

		sequence.sos = level_bidi_class(max(seq_level, pred_level))
		sequence.eos = level_bidi_class(max(end_level, succ_level))
	}
	return sequences
}

// The class of the last character that rule X9 keeps.
@(private = "file")
last_not_removed :: proc(classes: []Bidi_Class) -> (class: Bidi_Class, ok: bool) {
	i := slice.linear_search_reverse_proc(classes, not_removed_by_x9) or_return
	return classes[i], true
}

// The level of the last character before `pos` that rule X9 keeps, else
// `para_level`.
@(private = "file")
level_before :: proc(pos: int, classes: []Bidi_Class, levels: []Level, para_level: Level) -> Level {
	i, ok := slice.linear_search_reverse_proc(classes[:pos], not_removed_by_x9)
	return levels[i] if ok else para_level
}

// The level of the first character from `pos` on that rule X9 keeps, else
// `para_level`.
@(private = "file")
level_after :: proc(pos: int, classes: []Bidi_Class, levels: []Level, para_level: Level) -> Level {
	i, ok := slice.linear_search_proc(classes[pos:], not_removed_by_x9)
	return levels[pos + i] if ok else para_level
}

// The text positions from a position to the end of its level run, then those of
// every later run of the sequence.
@(private)
Forward_Iter :: struct {
	// The next position of the current run, and its end.
	pos:  int,
	end:  int,
	// The runs after the current one.
	rest: []Level_Run, // Borrowed: valid until the sequence's runs change.
}

// Given a text-relative position `pos` and an index of the level run it is in,
// iterates over the positions from `pos` on that are in this run sequence.
@(private)
forward_iter :: proc(self: ^Isolating_Run_Sequence, pos: int, level_run_index: int) -> Forward_Iter {
	runs := self.runs[level_run_index:]

	// `pos` may be the run's end.
	assert(runs[0].start <= pos && pos <= runs[0].end)

	return {pos = pos, end = runs[0].end, rest = runs[1:]}
}

// The next position; false after the sequence's last.
@(private)
forward_iter_next :: proc(self: ^Forward_Iter) -> (pos: int, ok: bool) {
	for self.pos >= self.end {
		if len(self.rest) == 0 {
			return
		}
		self.pos = self.rest[0].start
		self.end = self.rest[0].end
		self.rest = self.rest[1:]
	}
	pos = self.pos
	self.pos += 1
	return pos, true
}

// The text positions before a position in its level run, downwards, then each
// earlier run of the sequence, the last first, each run's positions upwards.
@(private)
Backward_Iter :: struct {
	// The current run's start, and the position after the next one.
	start:     int,
	pos:       int,
	// The earlier runs not yet walked; the last is next.
	prev_runs: []Level_Run, // Borrowed: valid until the sequence's runs change.
	// The next position of the earlier run being walked, and its end.
	run_pos:   int,
	run_end:   int,
}

// Given a text-relative position `pos` and an index of the level run it is in,
// iterates over the positions before `pos` that are in this run sequence.
@(private)
backward_iter :: proc(self: ^Isolating_Run_Sequence, pos: int, level_run_index: int) -> Backward_Iter {
	current := self.runs[level_run_index]

	// `pos` may be the run's end.
	assert(current.start <= pos && pos <= current.end)

	return {start = current.start, pos = pos, prev_runs = self.runs[:level_run_index]}
}

// The next position; false after the sequence's first run.
@(private)
backward_iter_next :: proc(self: ^Backward_Iter) -> (pos: int, ok: bool) {
	if self.pos > self.start {
		self.pos -= 1
		return self.pos, true
	}
	for self.run_pos >= self.run_end {
		if len(self.prev_runs) == 0 {
			return
		}
		run := self.prev_runs[len(self.prev_runs) - 1]
		self.prev_runs = self.prev_runs[:len(self.prev_runs) - 1]
		self.run_pos = run.start
		self.run_end = run.end
	}
	pos = self.run_pos
	self.run_pos += 1
	return pos, true
}

// Should this character be ignored in steps after X9?
//
// <http://www.unicode.org/reports/tr9/#X9>
@(private)
removed_by_x9 :: proc(class: Bidi_Class) -> bool {
	return class == .RLE || class == .LRE || class == .RLO || class == .LRO || class == .PDF || class == .BN
}

@(private)
not_removed_by_x9 :: proc(class: Bidi_Class) -> bool {
	return !removed_by_x9(class)
}

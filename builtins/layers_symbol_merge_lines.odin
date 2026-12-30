package mln_builtins

import "core:slice"
import mln_style "mln:style"

// A line's end: the index of its feature's text among the distinct texts,
// whether its coordinates are in ancestor tile units, and the end point.
//
// A map key, made only by `end`, whose whole literal leaves its padding zero.
@(private = "file")
End :: struct {
	text:              int,
	in_ancestor_units: bool,
	x:                 i16,
	y:                 i16,
}

@(private = "file", require_results)
end :: proc(text: int, in_ancestor_units: bool, point: mln_style.Geometry_Coordinate) -> End {
	return {text = text, in_ancestor_units = in_ancestor_units, x = point.x, y = point.y}
}

// The index of each feature's text among the distinct texts, by their
// characters and language, if it has one. Returns memory from `allocator`; free it with `delete`.
@(private = "file", require_results)
text_ids :: proc(features: []Symbol_Feature, allocator := context.allocator) -> []Maybe(int) {
	result := make([]Maybe(int), len(features), allocator)
	Text :: struct {
		// The bytes of the text's characters, which a slice of them can't key.
		text:     string, // Borrowed: the feature has it, as the language.
		language: Maybe(string), // Borrowed.
	}
	ids := make(map[Text]int)
	defer delete(ids)
	for &feature, i in features {
		formatted_text := (&feature.formatted_text.?) or_continue
		text := Text{string(slice.reinterpret([]u8, formatted_text.styled_text.text[:])), feature.text_language}
		id, known := ids[text]
		if !known {
			id = len(ids)
			ids[text] = id
		}
		result[i] = id
	}
	return result
}

// The first line of `features[index]`. Borrowed: valid until the feature
// changes.
@(private = "file", require_results)
first_line :: proc(features: []Symbol_Feature, index: int) -> ^mln_style.Geometry_Coordinates {
	return &features[index].geometry.rings[0]
}

// Takes the first line of `features[index]`, which it leaves empty. The caller
// owns the line.
@(private = "file", require_results)
take_first_line :: proc(features: []Symbol_Feature, index: int) -> mln_style.Geometry_Coordinates {
	line := first_line(features, index)
	taken := line^
	line^ = make(mln_style.Geometry_Coordinates, taken.allocator)
	return taken
}

// Moves the first line of `features[from]` onto the end of the one of
// `features[to]`, which ends where it starts.
@(private = "file")
append_ :: proc(features: []Symbol_Feature, to, from: int) {
	tail := take_first_line(features, from)
	defer delete(tail)
	line := first_line(features, to)
	pop_safe(line)
	append(line, ..tail[:])
}

// Moves the first line of `features[from]` onto the start of the one of
// `features[to]`, which starts where it ends.
@(private = "file")
prepend :: proc(features: []Symbol_Feature, to, from: int) {
	head := take_first_line(features, from)
	defer delete(head)
	pop_safe(&head)
	inject_at(first_line(features, to), 0, ..head[:])
}

// Joins the first lines of features whose labels have the same text and
// language where one ends and another starts. The joined line takes the place of one of them, and the
// others are left empty. Returns the feature that holds each feature's
// line, in memory from `allocator`: free it with `delete`.
@(private, require_results)
merge_lines :: proc(features: []Symbol_Feature, allocator := context.allocator) -> []int {
	text_ids_ := text_ids(features)
	defer delete(text_ids_, context.allocator)
	// The feature each feature's line moved to, until one that holds it.
	moved_to := make([]int, len(features))
	defer delete(moved_to)
	for &holder, k in moved_to {
		holder = k
	}
	// The features whose lines start, and end, at an end.
	by_start := make(map[End]int)
	defer delete(by_start)
	by_end := make(map[End]int)
	defer delete(by_end)

	for text_, k in text_ids_ {
		// TODO: the key should include the text's formatting, so that lines
		// whose text is formatted differently don't merge.
		text := text_.? or_continue
		in_ancestor_units := features[k].in_ancestor_units
		rings := features[k].geometry.rings[:]
		if len(rings) == 0 || len(rings[0]) == 0 {
			continue
		}
		first, last := rings[0][0], rings[0][len(rings[0]) - 1]
		start, finish := end(text, in_ancestor_units, first), end(text, in_ancestor_units, last)

		before, has_before := by_end[start]
		after, has_after := by_start[finish]
		switch {
		case has_before && has_after && before != after:
			// The line joins two others: join all three into the one
			// before.
			prepend(features, after, k)
			append_(features, before, after)
			moved_to[k], moved_to[after] = after, before
			delete_key(&by_end, start)
			delete_key(&by_start, finish)
			joined := features[before].geometry.rings[0][:]
			if len(joined) > 0 {
				by_end[end(text, in_ancestor_units, joined[len(joined) - 1])] = before
			}
		case has_before:
			append_(features, before, k)
			moved_to[k] = before
			delete_key(&by_end, start)
			by_end[finish] = before
		case has_after:
			prepend(features, after, k)
			moved_to[k] = after
			delete_key(&by_start, finish)
			by_start[start] = after
		case:
			by_start[start] = k
			by_end[finish] = k
		}
	}
	holders := make([]int, len(features), allocator)
	for &holder, k in holders {
		holder = k
		for moved_to[holder] != holder {
			holder = moved_to[holder]
		}
	}
	return holders
}

// Merges the lines of `features` and `joining`, features beyond the tile
// whose lines only join those of `features`, as `merge_lines` does, and
// gives a joined line that a joining feature holds to the first of
// `features` that it holds.
//
// Takes ownership of `joining`.
@(private)
merge_joined_lines :: proc(features: ^[dynamic]Symbol_Feature, joining: [dynamic]Symbol_Feature) {
	in_tile := len(features)
	append(features, ..joining[:])
	delete(joining)
	holders := merge_lines(features[:])
	defer delete(holders, context.allocator)
	for holder, feature in holders[:in_tile] {
		if holder >= in_tile {
			line := take_first_line(features[:], holder)
			if len(line) > 0 {
				held := first_line(features[:], feature)
				delete(held^)
				held^ = line
			} else {
				delete(line)
			}
		}
	}
	for &feature in features[in_tile:] {
		symbol_feature_destroy(&feature)
	}
	resize(features, in_tile)
}

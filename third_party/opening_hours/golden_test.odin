#+test
#+private file
// Compares the package with the oracle's results (testdata/README.md), and
// tests the calendars' lookups.
package mln_third_party_opening_hours

import "core:container/queue"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:time/datetime"

import "mln:support/testkit"
import opening_hours_syntax "mln:third_party/opening_hours_syntax"

// Reports at most this many mismatches of one test, then only counts them.
MAX_REPORTED :: 20

// The grid's evaluation runs in this many tests, each over every PARTS-th
// expression.
PARTS :: 8

// Reads `testdata/<name>` and returns its lines without the final empty one,
// in temp memory; `ok` false (the test failed) when it cannot be read.
read_lines :: proc(t: ^testing.T, name: string) -> (lines: []string, ok: bool) {
	path := testkit.package_file(name)
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "cannot read %s: %v", path, err)
		return nil, false
	}
	return strings.split_lines(strings.trim_suffix(string(data), "\n"), context.temp_allocator), true
}

// Undoes the corpus escaping: `\\` is a backslash and `\xHH` the byte HH.
unescape :: proc(line: string) -> string {
	if strings.index_byte(line, '\\') < 0 {
		return line
	}
	b := strings.builder_make(context.temp_allocator)
	for i := 0; i < len(line); {
		if line[i] != '\\' {
			strings.write_byte(&b, line[i])
			i += 1
		} else if line[i + 1] == '\\' {
			strings.write_byte(&b, '\\')
			i += 2
		} else {
			value, _ := strconv.parse_u64_of_base(line[i + 2:i + 4], 16)
			strings.write_byte(&b, u8(value))
			i += 4
		}
	}
	return strings.to_string(b)
}

// Parses `YYYY-MM-DD HH:MM` (a year of four or more digits).
parse_instant :: proc(s: string) -> (dt: datetime.DateTime, ok: bool) {
	date_part, _, time_part := strings.partition(s, " ")
	parts := strings.split(date_part, "-", context.temp_allocator)
	if len(parts) != 3 {
		return {}, false
	}
	year := strconv.parse_i64(parts[0]) or_return
	month := strconv.parse_i64(parts[1]) or_return
	day := strconv.parse_i64(parts[2]) or_return
	hour_s, _, minute_s := strings.partition(time_part, ":")
	hour := strconv.parse_i64(hour_s) or_return
	minute := strconv.parse_i64(minute_s) or_return
	return datetime.DateTime{date = {year, i8(month), i8(day)}, time = {i8(hour), i8(minute), 0, 0}}, true
}

// The kind letter of the goldens.
kind_char :: proc(kind: opening_hours_syntax.Rule_Kind) -> u8 {
	switch kind {
	case .Open:
		return 'O'
	case .Closed:
		return 'C'
	case .Unknown:
		return 'U'
	}
	return '?'
}

// One expected state of the grid: a kind letter and the index of the
// comment in the line's table, -1 for none.
Expected :: struct {
	kind:    u8,
	comment: int,
}

// Expands a line's runs (`<count><kind><comment index or ->`).
expand_runs :: proc(runs: string) -> (states: []Expected, ok: bool) {
	list := make([dynamic]Expected, context.temp_allocator)
	for token in strings.split(runs, " ", context.temp_allocator) {
		i := 0
		for i < len(token) && token[i] >= '0' && token[i] <= '9' {
			i += 1
		}
		if i == 0 || i + 2 > len(token) {
			return list[:], false
		}
		count := strconv.parse_int(token[:i]) or_return
		comment := -1
		if token[i + 1:] != "-" {
			comment = strconv.parse_int(token[i + 1:]) or_return
		}
		for _ in 0 ..< count {
			append(&list, Expected{token[i], comment})
		}
	}
	return list[:], true
}

// Checks `opening_hours_state` and `opening_hours_is_open` of every
// `part`-th expression of eval.txt over the instant grid.
state_and_is_open_part :: proc(t: ^testing.T, part: int) {
	instant_lines, instants_ok := read_lines(t, "testdata/instants.txt")
	all_lines, lines_ok := read_lines(t, "testdata/eval.txt")
	if !instants_ok || !lines_ok {
		return
	}
	instants := make([]datetime.DateTime, len(instant_lines))
	defer delete(instants)
	instant_names := make([]string, len(instant_lines))
	defer delete(instant_names)
	for line, i in instant_lines {
		ok: bool
		instants[i], ok = parse_instant(line)
		testing.expectf(t, ok, "bad instant %q", line)
		instant_names[i] = strings.clone(line)
	}
	defer for name in instant_names {
		delete(name)
	}
	lines := make([dynamic]string)
	defer {
		for line in lines {
			delete(line)
		}
		delete(lines)
	}
	for line, line_index in all_lines {
		if line_index % PARTS == part {
			append(&lines, strings.clone(line))
		}
	}
	free_all(context.temp_allocator)

	failures := 0
	for line in lines {
		defer free_all(context.temp_allocator)
		fields := strings.split(line, "\t", context.temp_allocator)
		expr := unescape(fields[0])
		comments := fields[2:]
		expected, runs_ok := expand_runs(fields[1])
		if !runs_ok || len(expected) != len(instants) {
			testing.expectf(t, false, "%q: bad runs in eval.txt", expr)
			continue
		}

		oh, err := opening_hours_from_str(expr)
		if err != nil {
			testing.expectf(t, false, "%q does not parse", expr)
			continue
		}
		defer opening_hours_destroy(&oh)

		for instant, i in instants {
			kind, comment := opening_hours_state(&oh, instant)
			is_open := opening_hours_is_open(&oh, instant)
			want := expected[i]
			want_comment := "" if want.comment < 0 else unescape(comments[want.comment])
			if kind_char(kind) != want.kind || comment != want_comment || is_open != (want.kind == 'O') {
				failures += 1
				if failures <= MAX_REPORTED {
					testing.expectf(
						t,
						false,
						"%q at %s: got (%v, %q) is_open %v, want (%c, %q)",
						expr,
						instant_names[i],
						kind,
						comment,
						is_open,
						want.kind,
						want_comment,
					)
				}
			}
			comment_delete(comment)
		}
	}
	testing.expectf(t, failures == 0, "%d mismatches", failures)
	testing.expect(t, len(lines) > 0)
}

@(test)
port__golden__state_and_is_open__part_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	state_and_is_open_part(t, 0)
}

@(test)
port__golden__state_and_is_open__part_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	state_and_is_open_part(t, 1)
}

@(test)
port__golden__state_and_is_open__part_3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	state_and_is_open_part(t, 2)
}

@(test)
port__golden__state_and_is_open__part_4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	state_and_is_open_part(t, 3)
}

@(test)
port__golden__state_and_is_open__part_5 :: proc(t: ^testing.T) {
	testkit.begin(t)
	state_and_is_open_part(t, 4)
}

@(test)
port__golden__state_and_is_open__part_6 :: proc(t: ^testing.T) {
	testkit.begin(t)
	state_and_is_open_part(t, 5)
}

@(test)
port__golden__state_and_is_open__part_7 :: proc(t: ^testing.T) {
	testkit.begin(t)
	state_and_is_open_part(t, 6)
}

@(test)
port__golden__state_and_is_open__part_8 :: proc(t: ^testing.T) {
	testkit.begin(t)
	state_and_is_open_part(t, 7)
}

// The dates of the instant grid, in order (instants.txt has 96 instants per
// date).
grid_dates :: proc(t: ^testing.T) -> (dates: []datetime.Date, ok: bool) {
	instant_lines := read_lines(t, "testdata/instants.txt") or_return
	list := make([dynamic]datetime.Date, context.temp_allocator)
	for i := 0; i < len(instant_lines); i += 96 {
		instant := parse_instant(instant_lines[i]) or_return
		append(&list, instant.date)
	}
	return list[:], true
}

// Writes a schedule's ranges as schedules.txt does, numbering its comments
// in `comments`.
write_schedule :: proc(b: ^strings.Builder, schedule: Schedule, comments: ^[dynamic]string) {
	it := schedule_into_iter(schedule)
	defer schedule_into_iter_destroy(&it)
	first := true
	for {
		tr := schedule_into_iter_next(&it) or_break
		if !first {
			strings.write_byte(b, ',')
		}
		first = false
		fmt.sbprintf(
			b,
			"%02d:%02d-%02d:%02d%c",
			tr.range.start.hour,
			tr.range.start.minute,
			tr.range.end.hour,
			tr.range.end.minute,
			kind_char(tr.kind),
		)
		if len(tr.comment) == 0 {
			strings.write_byte(b, '-')
		} else {
			index := -1
			for c, i in comments {
				if c == tr.comment {
					index = i
					break
				}
			}
			if index < 0 {
				append(comments, strings.clone(tr.comment, context.temp_allocator))
				index = len(comments) - 1
			}
			fmt.sbprintf(b, "%d", index)
		}
		time_range_destroy(&tr, schedule.inner.allocator)
	}
	if first {
		strings.write_byte(b, '_')
	}
}

// Checks `opening_hours_schedule_at` (through `schedule_into_iter`) of every
// expression of schedules.txt on each date of the grid.
@(test)
port__golden__schedule_at :: proc(t: ^testing.T) {
	testkit.begin(t)
	dates, dates_ok := grid_dates(t)
	lines, lines_ok := read_lines(t, "testdata/schedules.txt")
	if !dates_ok || !lines_ok {
		return
	}

	failures := 0
	for line in lines {
		fields := strings.split(line, "\t", context.temp_allocator)
		expr := unescape(fields[0])
		want_days := strings.split(fields[1], " ", context.temp_allocator)
		want_comments := fields[2:]
		testing.expect_value(t, len(want_days), len(dates))

		oh, err := opening_hours_from_str(expr)
		if err != nil {
			testing.expectf(t, false, "%q does not parse", expr)
			continue
		}
		defer opening_hours_destroy(&oh)

		comments := make([dynamic]string, context.temp_allocator)
		for date, i in dates {
			b := strings.builder_make(context.temp_allocator)
			write_schedule(&b, opening_hours_schedule_at(&oh, date), &comments)
			got := strings.to_string(b)
			if i < len(want_days) && got != want_days[i] {
				failures += 1
				if failures <= MAX_REPORTED {
					testing.expectf(t, false, "%q on %v: got %s, want %s", expr, date, got, want_days[i])
				}
			}
		}
		testing.expectf(
			t,
			len(comments) == len(want_comments),
			"%q: %d comments, want %d",
			expr,
			len(comments),
			len(want_comments),
		)
		for c, i in comments {
			if i < len(want_comments) {
				testing.expectf(
					t,
					c == unescape(want_comments[i]),
					"%q: comment %d is %q, want %q",
					expr,
					i,
					c,
					unescape(want_comments[i]),
				)
			}
		}
	}
	testing.expectf(t, failures == 0, "%d mismatches", failures)
}

// Checks `opening_hours_state` and `opening_hours_is_open` at the instant of
// each case of cases.txt.
@(test)
port__golden__eval_state_cases :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines, lines_ok := read_lines(t, "testdata/cases.txt")
	if !lines_ok {
		return
	}
	testing.expect(t, len(lines) > 0)
	for line in lines {
		fields := strings.split(line, "\t", context.temp_allocator)
		instant, instant_ok := parse_instant(fields[0])
		testing.expectf(t, instant_ok, "bad instant %q", fields[0])
		expr := unescape(fields[1])
		want_kind := fields[2]
		want_comment := unescape(fields[3])
		want_is_open := fields[4] == "1"

		oh, err := opening_hours_from_str(expr)
		if err != nil {
			testing.expectf(t, false, "%q does not parse", expr)
			continue
		}
		defer opening_hours_destroy(&oh)

		kind, comment := opening_hours_state(&oh, instant)
		defer comment_delete(comment)
		testing.expectf(
			t,
			kind_char(kind) == want_kind[0] && comment == want_comment,
			"%q at %s: got (%v, %q), want (%s, %q)",
			expr,
			fields[0],
			kind,
			comment,
			want_kind,
			want_comment,
		)
		testing.expectf(t, opening_hours_is_open(&oh, instant) == want_is_open, "%q at %s: is_open", expr, fields[0])
	}
}

// `Context`'s default holds empty calendars, shared by its clones.
@(test)
port__golden__context_default_holidays_are_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	ctx := context_default()
	defer context_destroy(&ctx)
	clone := context_clone(&ctx)
	defer context_destroy(&clone)

	day := datetime.Date{2024, 12, 25}
	testing.expect(t, !compact_calendar_contains(&ctx.holidays.public.compact_calendar, day))
	testing.expect(t, !compact_calendar_contains(&ctx.holidays.school.compact_calendar, day))
	testing.expect(
		t,
		testkit.maybe(
			compact_calendar_first_after(context_holidays_get_for_kind(&ctx.holidays_unknown, .Public), day),
		) ==
		nil,
	)
	testing.expect(t, ctx.approx_bound_interval_size == nil)
	testing.expect(t, clone.holidays.public == ctx.holidays.public)
	testing.expect(t, clone.holidays_unknown.school == ctx.holidays_unknown.school)
}

// Adds `date` to the calendar, whose years it extends as needed; false when the
// date was in it.
insert :: proc(cal: ^Compact_Calendar, date: datetime.Date) -> bool {
	year := compact_calendar_year_for(cal, date)
	if year == nil {
		y := i32(date.year)
		if queue.len(cal.calendar) == 0 {
			cal.first_year = y
			queue.push_back(&cal.calendar, Compact_Year{})
			year = queue.back_ptr(&cal.calendar)
		} else if y < cal.first_year {
			for _ in y ..< cal.first_year {
				queue.push_front(&cal.calendar, Compact_Year{})
			}
			cal.first_year = y
			year = queue.front_ptr(&cal.calendar)
		} else {
			last_year := cal.first_year + i32(queue.len(cal.calendar)) - 1
			for _ in last_year ..< y {
				queue.push_back(&cal.calendar, Compact_Year{})
			}
			year = queue.back_ptr(&cal.calendar)
		}
	}
	return year_insert(year, u32(date.month), u32(date.day))
}

year_insert :: proc(year: ^Compact_Year, month: u32, day: u32) -> bool {
	return month_insert(&year[month - 1], day)
}

month_insert :: proc(month: ^Compact_Month, day: u32) -> bool {
	if compact_month_contains(month^, day) {
		return false
	}
	month^ |= 1 << (day - 1)
	return true
}

@(test)
port__compact_calendar__year_for :: proc(t: ^testing.T) {
	testkit.begin(t)
	day1 := datetime.Date{2013, 11, 3}
	day2 := datetime.Date{2055, 3, 5}

	cal := compact_calendar_default()
	defer compact_calendar_destroy(&cal)
	insert(&cal, day1)

	year := compact_calendar_year_for(&cal, day1)
	testing.expect(t, year != nil && compact_year_contains(year, 11, 3))
	testing.expect(t, compact_calendar_year_for(&cal, day2) == nil)
}

@(test)
port__compact_calendar__contains :: proc(t: ^testing.T) {
	testkit.begin(t)
	day1 := datetime.Date{2013, 11, 3}
	day2 := datetime.Date{2022, 3, 5}
	day3 := datetime.Date{2022, 8, 12}

	cal := compact_calendar_default()
	defer compact_calendar_destroy(&cal)
	insert(&cal, day1)
	insert(&cal, day2)

	testing.expect(t, compact_calendar_contains(&cal, day1))
	testing.expect(t, compact_calendar_contains(&cal, day2))
	testing.expect(t, !compact_calendar_contains(&cal, day3))
}

@(test)
port__compact_calendar__first_after :: proc(t: ^testing.T) {
	testkit.begin(t)
	day0 := datetime.Date{2010, 1, 1}
	day1 := datetime.Date{2013, 11, 3}
	day2 := datetime.Date{2022, 3, 5}
	day3 := datetime.Date{2022, 8, 12}

	cal := compact_calendar_default()
	defer compact_calendar_destroy(&cal)
	insert(&cal, day1)
	insert(&cal, day2)
	insert(&cal, day3)

	testing.expect_value(t, testkit.maybe(compact_calendar_first_after(&cal, day0)), Maybe(datetime.Date)(day1))
	testing.expect_value(t, testkit.maybe(compact_calendar_first_after(&cal, day2)), Maybe(datetime.Date)(day3))
	testing.expect_value(t, testkit.maybe(compact_calendar_first_after(&cal, day3)), Maybe(datetime.Date)(nil))
}

@(test)
port__compact_year__contains :: proc(t: ^testing.T) {
	testkit.begin(t)
	year: Compact_Year
	year_insert(&year, 3, 1)
	year_insert(&year, 9, 5)

	testing.expect(t, compact_year_contains(&year, 3, 1))
	testing.expect(t, compact_year_contains(&year, 9, 5))
	testing.expect(t, !compact_year_contains(&year, 7, 14))
}

@(test)
port__compact_year__first :: proc(t: ^testing.T) {
	testkit.begin(t)
	year: Compact_Year
	_, _, ok := compact_year_first(&year)
	testing.expect(t, !ok)

	year_insert(&year, 12, 31)
	month, day, ok_1 := compact_year_first(&year)
	testing.expect(t, ok_1 && month == 12 && day == 31)

	year_insert(&year, 5, 8)
	month, day, ok_1 = compact_year_first(&year)
	testing.expect(t, ok_1 && month == 5 && day == 8)
}

@(test)
port__compact_year__first_after :: proc(t: ^testing.T) {
	testkit.begin(t)
	year: Compact_Year
	year_insert(&year, 3, 15)
	year_insert(&year, 10, 9)
	year_insert(&year, 2, 7)

	month, day, ok := compact_year_first_after(&year, 2, 2)
	testing.expect(t, ok && month == 2 && day == 7)
	month, day, ok = compact_year_first_after(&year, 2, 7)
	testing.expect(t, ok && month == 3 && day == 15)
	_, _, ok = compact_year_first_after(&year, 11, 1)
	testing.expect(t, !ok)
}

@(test)
port__compact_month__contains :: proc(t: ^testing.T) {
	testkit.begin(t)
	month: Compact_Month
	month_insert(&month, 1)
	month_insert(&month, 18)

	testing.expect(t, compact_month_contains(month, 1))
	testing.expect(t, compact_month_contains(month, 18))
	testing.expect(t, !compact_month_contains(month, 5))
}

@(test)
port__compact_month__first :: proc(t: ^testing.T) {
	testkit.begin(t)
	month: Compact_Month
	testing.expect_value(t, testkit.maybe(compact_month_first(month)), Maybe(u32)(nil))

	month_insert(&month, 31)
	testing.expect_value(t, testkit.maybe(compact_month_first(month)), Maybe(u32)(31))

	month_insert(&month, 8)
	testing.expect_value(t, testkit.maybe(compact_month_first(month)), Maybe(u32)(8))
}

@(test)
port__compact_month__first_after :: proc(t: ^testing.T) {
	testkit.begin(t)
	month: Compact_Month
	month_insert(&month, 4)
	month_insert(&month, 17)

	testing.expect_value(t, testkit.maybe(compact_month_first_after(month, 2)), Maybe(u32)(4))
	testing.expect_value(t, testkit.maybe(compact_month_first_after(month, 4)), Maybe(u32)(17))
	testing.expect_value(t, testkit.maybe(compact_month_first_after(month, 17)), Maybe(u32)(nil))
}

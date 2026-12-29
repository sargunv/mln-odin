#+test
#+private file
// Also compares the date and time filters and this file's helpers with the
// oracle's results (testdata/filter/README.md).
package mln_third_party_opening_hours

// Also compares the date and time filters (filter_date_filter.odin,
// filter_time_filter.odin) and utils_dates.odin with the oracle's results
// (testdata/filter/README.md).

import "core:container/queue"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:time/datetime"

import "mln:support"
import "mln:support/testkit"
import opening_hours_syntax "mln:third_party/opening_hours_syntax"

@(test)
port__utils__dates__test__test_easter :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, testkit.maybe(easter(opening_hours_syntax.Year(min(i32)))), nil)
	testing.expect_value(t, testkit.maybe(easter(opening_hours_syntax.Year(max(i32)))), nil)
	testing.expect_value(
		t,
		testkit.maybe(easter(opening_hours_syntax.Year(1901))),
		Maybe(datetime.Date)(datetime.Date{1901, 4, 7}),
	)
	testing.expect_value(
		t,
		testkit.maybe(easter(opening_hours_syntax.Year(1961))),
		Maybe(datetime.Date)(datetime.Date{1961, 4, 2}),
	)
	testing.expect_value(
		t,
		testkit.maybe(easter(opening_hours_syntax.Year(2024))),
		Maybe(datetime.Date)(datetime.Date{2024, 3, 31}),
	)
	testing.expect_value(
		t,
		testkit.maybe(easter(opening_hours_syntax.Year(2025))),
		Maybe(datetime.Date)(datetime.Date{2025, 4, 20}),
	)
	testing.expect_value(
		t,
		testkit.maybe(easter(opening_hours_syntax.Year(2050))),
		Maybe(datetime.Date)(datetime.Date{2050, 4, 10}),
	)
	testing.expect_value(
		t,
		testkit.maybe(easter(opening_hours_syntax.Year(2106))),
		Maybe(datetime.Date)(datetime.Date{2106, 4, 18}),
	)
	testing.expect_value(
		t,
		testkit.maybe(easter(opening_hours_syntax.Year(2200))),
		Maybe(datetime.Date)(datetime.Date{2200, 4, 6}),
	)
	testing.expect_value(
		t,
		testkit.maybe(easter(opening_hours_syntax.Year(3000))),
		Maybe(datetime.Date)(datetime.Date{3000, 4, 13}),
	)
}

// Comparisons with the oracle

// Reports at most this many mismatches of one test, then only counts them.
MAX_REPORTED :: 20

// Reads `testdata/filter/<name>` and returns its lines without the final
// empty one, in temp memory; `ok` false (the test failed) when it cannot be
// read.
read_lines :: proc(t: ^testing.T, name: string) -> (lines: []string, ok: bool) {
	path := testkit.package_file(strings.concatenate({"testdata/filter/", name}, context.temp_allocator))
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

// Parses `<year>-MM-DD`, the year in plain decimal (possibly negative).
parse_date :: proc(s: string) -> (date: datetime.Date, ok: bool) {
	if len(s) < 7 || s[len(s) - 6] != '-' || s[len(s) - 3] != '-' {
		return {}, false
	}
	year := strconv.parse_i64(s[:len(s) - 6]) or_return
	month := strconv.parse_i64(s[len(s) - 5:len(s) - 3]) or_return
	day := strconv.parse_i64(s[len(s) - 2:]) or_return
	return datetime.Date{year, i8(month), i8(day)}, true
}

// Parses one date per line.
parse_dates :: proc(t: ^testing.T, name: string) -> (dates: []datetime.Date, ok: bool) {
	lines := read_lines(t, name) or_return
	list := make([dynamic]datetime.Date, context.temp_allocator)
	for line in lines {
		date, date_ok := parse_date(line)
		if !date_ok {
			testing.expectf(t, false, "bad date %q in %s", line, name)
			return list[:], false
		}
		append(&list, date)
	}
	return list[:], true
}

write_date :: proc(b: ^strings.Builder, d: datetime.Date) {
	fmt.sbprintf(b, "%d-%02d-%02d", d.year, d.month, d.day)
}

write_hint :: proc(b: ^strings.Builder, hint: Maybe(datetime.Date)) {
	if d, ok := hint.?; ok {
		write_date(b, d)
	} else {
		strings.write_byte(b, '-')
	}
}

write_ranges :: proc(b: ^strings.Builder, ranges: []support.Range(opening_hours_syntax.Extended_Time)) {
	if len(ranges) == 0 {
		strings.write_byte(b, '_')
	}
	for r, i in ranges {
		if i > 0 {
			strings.write_byte(b, ',')
		}
		fmt.sbprintf(b, "%02d:%02d-%02d:%02d", r.start.hour, r.start.minute, r.end.hour, r.end.minute)
	}
}

// A calendar holding `dates`, with the years from the earliest to the latest.
build_calendar :: proc(dates: []datetime.Date) -> Compact_Calendar {
	cal := compact_calendar_default()
	if len(dates) == 0 {
		return cal
	}
	first, last := dates[0].year, dates[0].year
	for d in dates {
		first = min(first, d.year)
		last = max(last, d.year)
	}
	cal.first_year = i32(first)
	for _ in first ..= last {
		queue.push_back(&cal.calendar, Compact_Year{})
	}
	for d in dates {
		year := queue.get_ptr(&cal.calendar, int(d.year - first))
		year[d.month - 1] |= Compact_Month(1) << u32(d.day - 1)
	}
	return cal
}

// The context of holidays.txt. Free with `context_destroy`.
holidays_context :: proc(t: ^testing.T) -> (ctx: Context, ok: bool) {
	lines := read_lines(t, "holidays.txt") or_return
	calendars: [4]^Shared_Compact_Calendar
	names := [4]string{"public", "school", "unknown_public", "unknown_school"}
	for name, i in names {
		dates := make([dynamic]datetime.Date, context.temp_allocator)
		for line in lines {
			line_name, _, list := strings.partition(line, "\t")
			if line_name != name {
				continue
			}
			for s in strings.split(list, " ", context.temp_allocator) {
				date := parse_date(s) or_return
				append(&dates, date)
			}
		}
		testing.expectf(t, len(dates) > 0, "no %s holidays", name)
		calendars[i] = shared_compact_calendar_create(build_calendar(dates[:]))
	}
	ctx = Context {
		holidays = Context_Holidays{public = calendars[0], school = calendars[1]},
		holidays_unknown = Context_Holidays{public = calendars[2], school = calendars[3]},
	}
	return ctx, true
}

// One date filter's answers on every date: `<filter><overrides>:<hint>`,
// space-separated.
date_filter_tokens :: proc(b: ^strings.Builder, selector: ^$T, dates: []datetime.Date, ctx: ^Context) {
	for date, i in dates {
		if i > 0 {
			strings.write_byte(b, ' ')
		}
		filter := date_filter_filter(selector, date, ctx)
		overrides := date_filter_overrides_kind_to_unknown(selector, date, ctx)
		hint := date_filter_next_change_hint(selector, date, ctx)
		fmt.sbprintf(b, "%d%d:", int(filter), int(overrides))
		write_hint(b, hint)
	}
}

// Parses the expression of a golden line; the test fails when it does not
// parse. Free with `opening_hours_expression_destroy`.
parse_expression :: proc(
	t: ^testing.T,
	raw: string,
) -> (
	expr: opening_hours_syntax.Opening_Hours_Expression,
	ok: bool,
) {
	err: opening_hours_syntax.Error
	expr, err = opening_hours_syntax.parse(raw)
	if err != nil {
		testing.expectf(t, false, "%q does not parse", raw)
		return expr, false
	}
	return expr, true
}

@(test)
port__filter__date_filter__golden :: proc(t: ^testing.T) {
	testkit.begin(t)
	dates, dates_ok := parse_dates(t, "filter_dates.txt")
	lines, lines_ok := read_lines(t, "date_filters.txt")
	if !dates_ok || !lines_ok {
		return
	}
	ctx, ctx_ok := holidays_context(t)
	if !ctx_ok {
		return
	}
	defer context_destroy(&ctx)
	testing.expect(t, len(lines) > 0)

	failures := 0
	for line in lines {
		fields := strings.split(line, "\t", context.temp_allocator)
		if len(fields) != 4 {
			testing.expectf(t, false, "bad line %q", line)
			continue
		}
		raw := unescape(fields[0])
		rule_index, rule_ok := strconv.parse_int(fields[1])
		expr, expr_ok := parse_expression(t, raw)
		defer opening_hours_syntax.opening_hours_expression_destroy(&expr)
		if !expr_ok || !rule_ok || rule_index >= len(expr.rules) {
			testing.expectf(t, false, "bad rule %s of %q", fields[1], raw)
			continue
		}
		ds := &expr.rules[rule_index].day_selector

		b := strings.builder_make(context.temp_allocator)
		kind, _, index_text := strings.partition(fields[2], ".")
		index, index_ok := strconv.parse_int(index_text)
		switch {
		case kind == "day":
			date_filter_tokens(&b, ds, dates, &ctx)
		case kind == "year" && index_ok && index < len(ds.year):
			date_filter_tokens(&b, &ds.year[index], dates, &ctx)
		case kind == "monthday" && index_ok && index < len(ds.monthday):
			date_filter_tokens(&b, &ds.monthday[index], dates, &ctx)
		case kind == "week" && index_ok && index < len(ds.week):
			date_filter_tokens(&b, &ds.week[index], dates, &ctx)
		case kind == "weekday" && index_ok && index < len(ds.weekday):
			date_filter_tokens(&b, &ds.weekday[index], dates, &ctx)
		case:
			testing.expectf(t, false, "bad selector %s of %q", fields[2], raw)
			continue
		}

		got := strings.to_string(b)
		if got != fields[3] {
			failures += 1
			if failures <= MAX_REPORTED {
				testing.expectf(
					t,
					false,
					"%q rule %d %s:\n got  %s\n want %s",
					raw,
					rule_index,
					fields[2],
					got,
					fields[3],
				)
			}
		}
	}
	testing.expectf(t, failures == 0, "%d of %d selectors differ", failures, len(lines))
}

@(test)
port__filter__time_filter__golden :: proc(t: ^testing.T) {
	testkit.begin(t)
	dates, dates_ok := parse_dates(t, "time_dates.txt")
	lines, lines_ok := read_lines(t, "time_filters.txt")
	if !dates_ok || !lines_ok {
		return
	}
	ctx := context_default()
	defer context_destroy(&ctx)
	testing.expect(t, len(lines) > 0)

	failures := 0
	for line in lines {
		fields := strings.split(line, "\t", context.temp_allocator)
		if len(fields) != 4 {
			testing.expectf(t, false, "bad line %q", line)
			continue
		}
		raw := unescape(fields[0])
		rule_index, rule_ok := strconv.parse_int(fields[1])
		expr, expr_ok := parse_expression(t, raw)
		defer opening_hours_syntax.opening_hours_expression_destroy(&expr)
		if !expr_ok || !rule_ok || rule_index >= len(expr.rules) {
			testing.expectf(t, false, "bad rule %s of %q", fields[1], raw)
			continue
		}
		ts := &expr.rules[rule_index].time_selector

		immutable := time_filter_is_immutable_full_day(ts)
		got_immutable := "1" if immutable else "0"
		if got_immutable != fields[2] {
			failures += 1
			if failures <= MAX_REPORTED {
				testing.expectf(
					t,
					false,
					"%q rule %d: is_immutable_full_day %s, want %s",
					raw,
					rule_index,
					got_immutable,
					fields[2],
				)
			}
		}

		b := strings.builder_make(context.temp_allocator)
		for date, i in dates {
			if i > 0 {
				strings.write_byte(&b, ' ')
			}
			naive := make([dynamic]support.Range(opening_hours_syntax.Extended_Time), context.temp_allocator)
			it := time_filter_as_naive(ts, &ctx, date)
			for range in naive_time_selector_iterator_next(&it) {
				append(&naive, range)
			}
			write_ranges(&b, naive[:])
			strings.write_byte(&b, '|')
			today := time_selector_intervals_at(&ctx, ts, date)
			write_ranges(&b, today)
			delete(today, context.allocator)
			strings.write_byte(&b, '|')
			next_day := time_selector_intervals_at_next_day(&ctx, ts, date)
			write_ranges(&b, next_day)
			delete(next_day, context.allocator)
		}

		got := strings.to_string(b)
		if got != fields[3] {
			failures += 1
			if failures <= MAX_REPORTED {
				testing.expectf(t, false, "%q rule %d:\n got  %s\n want %s", raw, rule_index, got, fields[3])
			}
		}
	}
	testing.expectf(t, failures == 0, "%d of %d time selectors differ", failures, len(lines))
}

@(test)
port__utils__dates__golden_easter :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines, lines_ok := read_lines(t, "easter.txt")
	if !lines_ok {
		return
	}
	testing.expect(t, len(lines) > 0)
	for line in lines {
		year_text, _, want := strings.partition(line, "\t")
		year, year_ok := strconv.parse_i64(year_text)
		if !year_ok || year < i64(min(i32)) || year > i64(max(i32)) {
			testing.expectf(t, false, "bad line %q", line)
			continue
		}
		b := strings.builder_make(context.temp_allocator)
		write_hint(&b, testkit.maybe(easter(opening_hours_syntax.Year(i32(year)))))
		// The oracle writes `!` for a year without an answer.
		if want == "!" {
			want = "-"
		}
		testing.expectf(t, strings.to_string(b) == want, "easter(%d) = %s, want %s", year, strings.to_string(b), want)
	}
}

@(test)
port__utils__dates__golden_count_days_in_month :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines, lines_ok := read_lines(t, "days_in_month.txt")
	if !lines_ok {
		return
	}
	testing.expect(t, len(lines) > 0)
	for line in lines {
		date_text, _, want_text := strings.partition(line, "\t")
		date, date_ok := parse_date(date_text)
		want, want_ok := strconv.parse_int(want_text)
		if !date_ok || !want_ok {
			testing.expectf(t, false, "bad line %q", line)
			continue
		}
		got := count_days_in_month(date)
		testing.expectf(t, int(got) == want, "count_days_in_month(%s) = %d, want %d", date_text, got, want)
	}
}

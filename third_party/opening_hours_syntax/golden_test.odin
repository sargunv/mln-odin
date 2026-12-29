#+test
#+private file
// Compares the package with the oracle's results (testdata/README.md).
package mln_third_party_opening_hours_syntax

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:time/datetime"

import "mln:support"
import "mln:support/testkit"

// Reports at most this many mismatches of one test, then only counts them.
MAX_REPORTED :: 20

Golden :: struct {
	inputs:   []string, // One unescaped expression per line.
	pairs:    []string, // pairs.txt without its `rules` header.
	expected: []string,
	data:     [3][]byte,
}

golden_load :: proc(t: ^testing.T) -> (g: Golden, ok: bool) {
	names := [3]string{"testdata/inputs.txt", "testdata/pairs.txt", "testdata/expected.txt"}
	for name, i in names {
		path := testkit.package_file(name)
		data, err := os.read_entire_file(path, context.allocator)
		if err != nil {
			testing.expectf(t, false, "cannot read %s: %v", path, err)
			golden_destroy(&g)
			return {}, false
		}
		g.data[i] = data
	}
	g.inputs = split_lines(string(g.data[0]))
	for &line in g.inputs {
		line = unescape(line)
	}
	all_pairs := split_lines(string(g.data[1]))
	g.pairs = all_pairs[1:]
	g.expected = split_lines(string(g.data[2]))
	testing.expect_value(t, len(g.pairs), len(g.inputs))
	testing.expect_value(t, len(g.expected), len(g.inputs))
	return g, len(g.pairs) == len(g.inputs) && len(g.expected) == len(g.inputs)
}

golden_destroy :: proc(g: ^Golden) {
	for d in g.data {
		delete(d)
	}
}

// The lines of `s` without the final empty one, in temp memory.
split_lines :: proc(s: string) -> []string {
	return strings.split_lines(strings.trim_suffix(s, "\n"), context.temp_allocator)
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

// `s` quoted and escaped, as the oracle writes it.
debug_quoted :: proc(s: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	support.write_rust_debug_str(&b, s)
	return strings.to_string(b)
}

rule_from_name :: proc(name: string) -> (rule: Rule, ok: bool) {
	for r in Rule {
		if rule_debug_names[r] == name {
			return r, true
		}
	}
	return {}, false
}

rule_list :: proc(s: string) -> (rules: []Rule, ok: bool) {
	if s == "" {
		return {}, true
	}
	names := strings.split(s, ",", context.temp_allocator)
	rules = make([]Rule, len(names), context.temp_allocator)
	for name, i in names {
		rules[i] = rule_from_name(name) or_return
	}
	return rules, true
}

// Rebuilds the recognizer's token queue from the oracle's pre-order dump of
// its pairs (`depth,rule,start,end` per pair), in temp memory.
build_queue :: proc(dump: string) -> (queue_: []Queueable_Token, ok: bool) {
	Open :: struct {
		index: int,
		rule:  Rule,
		end:   int,
	}
	tokens := make([dynamic]Queueable_Token, context.temp_allocator)
	stack := make([dynamic]Open, context.temp_allocator)
	close :: proc(tokens: ^[dynamic]Queueable_Token, stack: ^[dynamic]Open) {
		top := pop(stack)
		start := &tokens[top.index].(Queueable_Token_Start)
		start.end_token_index = len(tokens)
		append(tokens, Queueable_Token_End{start_token_index = top.index, rule = top.rule, input_pos = top.end})
	}
	for entry in strings.split(dump, " ", context.temp_allocator) {
		fields := strings.split(entry, ",", context.temp_allocator)
		if len(fields) != 4 {
			return nil, false
		}
		depth := strconv.parse_int(fields[0]) or_return
		rule := rule_from_name(fields[1]) or_return
		start := strconv.parse_int(fields[2]) or_return
		end := strconv.parse_int(fields[3]) or_return
		for len(stack) > depth {
			close(&tokens, &stack)
		}
		append(&stack, Open{index = len(tokens), rule = rule, end = end})
		append(&tokens, Queueable_Token_Start{input_pos = start})
	}
	for len(stack) > 0 {
		close(&tokens, &stack)
	}
	return tokens[:], true
}

// Writes an expression with all its fields, as the oracle does.
debug_expression :: proc(b: ^strings.Builder, e: ^Opening_Hours_Expression) {
	strings.write_string(b, "OpeningHoursExpression { rules: [")
	for &rule, i in e.rules {
		if i > 0 {
			strings.write_string(b, ", ")
		}
		debug_rule_sequence(b, &rule)
	}
	strings.write_string(b, "] }")
}

debug_rule_sequence :: proc(b: ^strings.Builder, r: ^Rule_Sequence) {
	strings.write_string(b, "RuleSequence { day_selector: DaySelector { year: [")
	for y, i in r.day_selector.year {
		if i > 0 {
			strings.write_string(b, ", ")
		}
		range, step := year_range_into_parts(y)
		fmt.sbprintf(b, "YearRange {{ range: Year(%d)..=Year(%d), step: %d }", i32(range.start), i32(range.end), step)
	}
	strings.write_string(b, "], monthday: [")
	for m, i in r.day_selector.monthday {
		if i > 0 {
			strings.write_string(b, ", ")
		}
		debug_monthday_range(b, m)
	}
	strings.write_string(b, "], week: [")
	for w, i in r.day_selector.week {
		if i > 0 {
			strings.write_string(b, ", ")
		}
		range, step := week_range_into_parts(w)
		fmt.sbprintf(
			b,
			"WeekRange {{ range: WeekNum(%d)..=WeekNum(%d), step: %d }",
			u8(range.start),
			u8(range.end),
			step,
		)
	}
	strings.write_string(b, "], weekday: [")
	for w, i in r.day_selector.weekday {
		if i > 0 {
			strings.write_string(b, ", ")
		}
		debug_week_day_range(b, w)
	}
	strings.write_string(b, "] }, time_selector: TimeSelector { spans: [")
	for span, i in r.time_selector.spans {
		if i > 0 {
			strings.write_string(b, ", ")
		}
		debug_time_span(b, span)
	}
	fmt.sbprintf(
		b,
		"] }, kind: %s, operator: %s, comment: ",
		rule_kind_debug_names[r.kind],
		rule_operator_debug_names[r.operator],
	)
	support.write_rust_debug_str(b, r.comment)
	strings.write_string(b, " }")
}

debug_maybe_year :: proc(b: ^strings.Builder, year: Maybe(Year)) {
	if y, ok := year.?; ok {
		fmt.sbprintf(b, "Some(Year(%d))", i32(y))
	} else {
		strings.write_string(b, "None")
	}
}

debug_monthday_range :: proc(b: ^strings.Builder, m: Monthday_Range) {
	switch v in m {
	case Monthday_Range_Month:
		fmt.sbprintf(
			b,
			"Month {{ range: %s..=%s, year: ",
			month_debug_names[v.range.start],
			month_debug_names[v.range.end],
		)
		debug_maybe_year(b, v.year)
		strings.write_string(b, " }")
	case Monthday_Range_Date:
		strings.write_string(b, "Date { start: (")
		debug_date(b, v.start.date)
		strings.write_string(b, ", ")
		debug_date_offset(b, v.start.offset)
		strings.write_string(b, "), end: (")
		debug_date(b, v.end.date)
		strings.write_string(b, ", ")
		debug_date_offset(b, v.end.offset)
		strings.write_string(b, ") }")
	}
}

debug_date :: proc(b: ^strings.Builder, d: Date) {
	switch v in d {
	case Date_Fixed:
		strings.write_string(b, "Fixed { year: ")
		debug_maybe_year(b, v.year)
		fmt.sbprintf(b, ", month: %s, day: %d }", month_debug_names[v.month], v.day)
	case Date_Weekday:
		strings.write_string(b, "Weekday { year: ")
		debug_maybe_year(b, v.year)
		fmt.sbprintf(
			b,
			", month: %s, wday: %s, nth: %d }",
			month_debug_names[v.month],
			weekday_debug_names[v.wday],
			v.nth,
		)
	case Date_Easter:
		strings.write_string(b, "Easter { year: ")
		debug_maybe_year(b, v.year)
		strings.write_string(b, " }")
	}
}

debug_date_offset :: proc(b: ^strings.Builder, o: Date_Offset) {
	strings.write_string(b, "DateOffset { wday_offset: ")
	switch v in o.wday_offset {
	case Week_Day_Offset_None:
		strings.write_string(b, "None")
	case Week_Day_Offset_Next:
		fmt.sbprintf(b, "Next(%s)", weekday_debug_names[Weekday(v)])
	case Week_Day_Offset_Prev:
		fmt.sbprintf(b, "Prev(%s)", weekday_debug_names[Weekday(v)])
	}
	fmt.sbprintf(b, ", day_offset: %d }", o.day_offset)
}

debug_bools :: proc(b: ^strings.Builder, a: [5]bool) {
	strings.write_byte(b, '[')
	for v, i in a {
		if i > 0 {
			strings.write_string(b, ", ")
		}
		strings.write_string(b, "true" if v else "false")
	}
	strings.write_byte(b, ']')
}

debug_week_day_range :: proc(b: ^strings.Builder, w: Week_Day_Range) {
	switch v in w {
	case Week_Day_Range_Fixed:
		fmt.sbprintf(
			b,
			"Fixed {{ range: %s..=%s, offset: %d, nth_from_start: ",
			weekday_debug_names[v.range.start],
			weekday_debug_names[v.range.end],
			v.offset,
		)
		debug_bools(b, v.nth_from_start)
		strings.write_string(b, ", nth_from_end: ")
		debug_bools(b, v.nth_from_end)
		strings.write_string(b, " }")
	case Week_Day_Range_Holiday:
		fmt.sbprintf(b, "Holiday {{ kind: %s, offset: %d }", holiday_kind_debug_names[v.kind], v.offset)
	}
}

debug_time :: proc(b: ^strings.Builder, time_: Time) {
	switch v in time_ {
	case Extended_Time:
		fmt.sbprintf(b, "Fixed(ExtendedTime {{ hour: %d, minute: %d })", v.hour, v.minute)
	case Variable_Time:
		fmt.sbprintf(b, "Variable(VariableTime {{ event: %s, offset: %d })", time_event_debug_names[v.event], v.offset)
	}
}

debug_time_span :: proc(b: ^strings.Builder, span: Time_Span) {
	strings.write_string(b, "TimeSpan { range: ")
	debug_time(b, span.range.start)
	strings.write_string(b, "..")
	debug_time(b, span.range.end)
	fmt.sbprintf(b, ", open_end: %s, repeats: ", "true" if span.open_end else "false")
	if r, ok := span.repeats.?; ok {
		fmt.sbprintf(b, "Some(TimeDelta {{ secs: %d, nanos: 0 })", i64(r))
	} else {
		strings.write_string(b, "None")
	}
	strings.write_string(b, " }")
}

// Compares one result with an expected.txt line:
// `ok\t<is_constant>\t<expression>` or `err\t<is_implementation_error>\t<debug
// text>\t<text>`, the texts quoted. Returns a description of the first
// difference, or "" when they agree.
compare_result :: proc(expr: ^Opening_Hours_Expression, err: Error, expected: string) -> string {
	fields := strings.split(expected, "\t", context.temp_allocator)
	b := strings.builder_make(context.temp_allocator)
	if fields[0] == "ok" {
		if err != nil {
			error_debug_format(&b, err)
			return fmt.tprintf("expected Ok, got Err(%s)", strings.to_string(b))
		}
		is_constant := "1" if opening_hours_expression_is_constant(expr) else "0"
		if is_constant != fields[1] {
			return fmt.tprintf("is_constant: got %s, want %s", is_constant, fields[1])
		}
		debug_expression(&b, expr)
		if strings.to_string(b) != fields[2] {
			return fmt.tprintf("Debug:\n got: %s\nwant: %s", strings.to_string(b), fields[2])
		}
		return ""
	}
	if err == nil {
		return fmt.tprintf("expected Err %s, got Ok", fields[2])
	}
	is_impl := "1" if error_is_implementation_error(err) else "0"
	if is_impl != fields[1] {
		return fmt.tprintf("is_implementation_error: got %s, want %s", is_impl, fields[1])
	}
	error_debug_format(&b, err)
	if got := debug_quoted(strings.to_string(b)); got != fields[2] {
		return fmt.tprintf("Debug:\n got: %s\nwant: %s", got, fields[2])
	}
	strings.builder_reset(&b)
	error_format(&b, err)
	if got := debug_quoted(strings.to_string(b)); got != fields[3] {
		return fmt.tprintf("Display:\n got: %s\nwant: %s", got, fields[3])
	}
	return ""
}

report :: proc(t: ^testing.T, failures: ^int, line: int, input: string, what: string) {
	failures^ += 1
	if failures^ <= MAX_REPORTED {
		testing.expectf(t, false, "line %d %q: %s", line, input, what)
	}
}

finish :: proc(t: ^testing.T, failures: int, cases: int) {
	testing.expectf(t, failures == 0, "%d of %d cases differ from the oracle", failures, cases)
	testing.expectf(t, cases > 0, "no cases ran")
}

@(test)
port__parser__golden_rule_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/pairs.txt")
	data, err := os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, err == nil, "cannot read %s: %v", path, err) {
		return
	}
	defer delete(data)
	header, _, _ := strings.partition(string(data), "\n")
	names := strings.split(strings.trim_prefix(header, "rules\t"), ",", context.temp_allocator)
	if !testing.expect_value(t, len(names), len(Rule)) {
		return
	}
	for name, i in names {
		testing.expect_value(t, rule_debug_names[Rule(i)], name)
	}
}

// Builds every expression the grammar accepts from the oracle's pairs and
// compares it, or the builder's error, with the oracle's result.
@(test)
port__parser__golden_build :: proc(t: ^testing.T) {
	testkit.begin(t)
	g, ok := golden_load(t)
	defer golden_destroy(&g)
	if !ok {
		return
	}

	failures, cases := 0, 0
	for input, i in g.inputs {
		if !strings.has_prefix(g.pairs[i], "ok\t") {
			continue
		}
		dump := g.pairs[i][len("ok\t"):]
		cases += 1
		queue, queue_ok := build_queue(dump)
		if !queue_ok {
			report(t, &failures, i + 1, input, "bad pairs.txt line")
			continue
		}
		pairs := Pairs {
			queue = queue,
			input = input,
			start = 0,
			end   = len(queue),
		}
		pair, pair_ok := pairs_next(&pairs)
		if !pair_ok {
			report(t, &failures, i + 1, input, "no pair")
			continue
		}
		rules, err := build_opening_hours(pair)
		expr := Opening_Hours_Expression {
			rules = rules,
		}
		if what := compare_result(&expr, err, g.expected[i]); what != "" {
			report(t, &failures, i + 1, input, what)
		}
		if err == nil {
			opening_hours_expression_destroy(&expr)
		}
	}
	finish(t, failures, cases)
}

// Rebuilds every syntax error the recognizer reports from its position and
// rules, and compares its texts with the oracle's.
@(test)
port__pest_error__golden_syntax_errors :: proc(t: ^testing.T) {
	testkit.begin(t)
	g, ok := golden_load(t)
	defer golden_destroy(&g)
	if !ok {
		return
	}

	failures, cases := 0, 0
	for input, i in g.inputs {
		if !strings.has_prefix(g.pairs[i], "err\t") {
			continue
		}
		cases += 1
		fields := strings.split(g.pairs[i], "\t", context.temp_allocator)
		pos, pos_ok := strconv.parse_int(fields[1])
		positives, positives_ok := rule_list(fields[2])
		negatives, negatives_ok := rule_list(fields[3])
		if !pos_ok || !positives_ok || !negatives_ok {
			report(t, &failures, i + 1, input, "bad pairs.txt line")
			continue
		}
		position, position_ok := position_make(input, pos)
		if !position_ok {
			report(t, &failures, i + 1, input, "position out of the input")
			continue
		}
		pest_err := pest_error_make_from_pos(
			Pest_Error_Variant_Parsing_Error{positives = positives, negatives = negatives},
			position,
		)
		b := strings.builder_make(context.temp_allocator)
		pest_error_format(&b, pest_err)
		if got := debug_quoted(strings.to_string(b)); got != fields[4] {
			report(t, &failures, i + 1, input, fmt.tprintf("pest Display:\n got: %s\nwant: %s", got, fields[4]))
			continue
		}
		if what := compare_result(nil, Error_Syntax(pest_err), g.expected[i]); what != "" {
			report(t, &failures, i + 1, input, what)
		}
	}
	finish(t, failures, cases)
}

// Parses every expression of the corpus end to end. The expressions the oracle
// rejects with an implementation error are left to `golden_build`: `parse`
// asserts it never returns one.
@(test)
port__parser__golden_parse :: proc(t: ^testing.T) {
	testkit.begin(t)
	g, ok := golden_load(t)
	defer golden_destroy(&g)
	if !ok {
		return
	}

	failures, cases := 0, 0
	for input, i in g.inputs {
		if strings.has_prefix(g.expected[i], "err\t1\t") {
			continue
		}
		cases += 1
		expr, err := parse(input)
		if what := compare_result(&expr, err, g.expected[i]); what != "" {
			report(t, &failures, i + 1, input, what)
		}
		if err == nil {
			opening_hours_expression_destroy(&expr)
		}
	}
	finish(t, failures, cases)
}

// ops.txt: dates, extended times, months, ranges and variable times

Args :: struct {
	fields: []string,
	next:   int,
	ok:     bool,
}

arg :: proc(a: ^Args) -> string {
	if a.next >= len(a.fields) {
		a.ok = false
		return ""
	}
	a.next += 1
	return a.fields[a.next - 1]
}

arg_int :: proc(a: ^Args) -> i64 {
	v, ok := strconv.parse_i64(arg(a))
	a.ok &&= ok
	return v
}

arg_weekday :: proc(a: ^Args) -> Weekday {
	name := arg(a)
	for w in Weekday {
		if weekday_debug_names[w] == name {
			return w
		}
	}
	a.ok = false
	return {}
}

arg_event :: proc(a: ^Args) -> Time_Event {
	name := arg(a)
	for e in Time_Event {
		if time_event_debug_names[e] == name {
			return e
		}
	}
	a.ok = false
	return {}
}

arg_date :: proc(a: ^Args) -> datetime.Date {
	y, m, d := arg_int(a), arg_int(a), arg_int(a)
	date, ok := naive_date_from_ymd_opt(i32(y), u32(m), u32(d))
	a.ok &&= ok
	return date
}

write_date :: proc(b: ^strings.Builder, d: datetime.Date) {
	fmt.sbprintf(b, "%d-%d-%d", i32(d.year), u32(d.month), u32(d.day))
}

write_maybe_date :: proc(b: ^strings.Builder, d: datetime.Date, ok: bool) {
	if ok {
		write_date(b, d)
	} else {
		strings.write_string(b, "none")
	}
}

write_datetime :: proc(b: ^strings.Builder, d: datetime.DateTime) {
	write_date(b, d.date)
	fmt.sbprintf(b, " %d:%d:%d", d.time.hour, d.time.minute, d.time.second)
}

write_maybe_extended_time :: proc(b: ^strings.Builder, t: Extended_Time, ok: bool) {
	if ok {
		extended_time_format(b, t)
	} else {
		strings.write_string(b, "none")
	}
}

ordering_names := [3]string{"Less", "Equal", "Greater"}

ordering_name :: proc(o: int) -> string {
	return ordering_names[o + 1]
}

// Computes one ops.txt operation; `ok` is false for a malformed line.
run_op :: proc(b: ^strings.Builder, op: string, a: ^Args) {
	switch op {
	case "ymd":
		y, m, d := arg_int(a), arg_int(a), arg_int(a)
		v, ok := naive_date_from_ymd_opt(i32(y), u32(m), u32(d))
		if !ok {
			strings.write_string(b, "none")
			return
		}
		iso := naive_date_iso_week(v)
		write_date(b, v)
		fmt.sbprintf(b, "|%s|%d-%d|", weekday_debug_names[naive_date_weekday(v)], iso.year, iso.week)
		write_maybe_date(b, naive_date_succ_opt(v))
		strings.write_byte(b, '|')
		write_maybe_date(b, naive_date_pred_opt(v))
	case "with_day":
		v := arg_date(a)
		write_maybe_date(b, naive_date_with_day(v, u32(arg_int(a))))
	case "add_months":
		v := arg_date(a)
		write_maybe_date(b, naive_date_checked_add_months(v, Months(arg_int(a))))
	case "sub_months":
		v := arg_date(a)
		write_maybe_date(b, naive_date_checked_sub_months(v, Months(arg_int(a))))
	case "add_days":
		v := arg_date(a)
		delta, ok := time_delta_try_days(arg_int(a))
		if !ok {
			strings.write_string(b, "delta-none")
			return
		}
		write_maybe_date(b, naive_date_checked_add_signed(v, delta))
	case "since":
		v := arg_date(a)
		w := arg_date(a)
		fmt.sbprintf(b, "%d", time_delta_num_days(naive_date_signed_duration_since(v, w)))
	case "date_offset":
		v := arg_date(a)
		kind := arg(a)
		wday := arg_weekday(a)
		offset := Date_Offset {
			day_offset = i16(arg_int(a)),
		}
		switch kind {
		case "none":
			offset.wday_offset = Week_Day_Offset_None{}
		case "next":
			offset.wday_offset = Week_Day_Offset_Next(wday)
		case "prev":
			offset.wday_offset = Week_Day_Offset_Prev(wday)
		case:
			a.ok = false
		}
		write_date(b, date_offset_apply(offset, v))
	case "dt_add_minutes":
		v := arg_date(a)
		h, mi, s := arg_int(a), arg_int(a), arg_int(a)
		time, time_ok := naive_time_from_hms_opt(u32(h), u32(mi), u32(s))
		a.ok &&= time_ok
		dt := datetime.DateTime {
			date = v,
			time = time,
		}
		if r, ok := naive_date_time_checked_add_signed(dt, time_delta_minutes(arg_int(a))); ok {
			write_datetime(b, r)
		} else {
			strings.write_string(b, "none")
		}
	case "weekday_of_month":
		y, m := arg_int(a), arg_int(a)
		wday := arg_weekday(a)
		write_maybe_date(b, naive_date_from_weekday_of_month_opt(i32(y), u32(m), wday, u8(arg_int(a))))
	case "isoywd":
		y, w := arg_int(a), arg_int(a)
		write_maybe_date(b, naive_date_from_isoywd_opt(i32(y), u32(w), arg_weekday(a)))
	case "from_timestamp":
		if r, ok := date_time_from_timestamp(arg_int(a), 0); ok {
			write_datetime(b, r)
		} else {
			strings.write_string(b, "none")
		}
	case "weekday":
		w := arg_weekday(a)
		fmt.sbprintf(
			b,
			"%s %s %d %d ",
			weekday_debug_names[weekday_succ(w)],
			weekday_debug_names[weekday_pred(w)],
			weekday_num_days_from_monday(w),
			weekday_number_from_monday(w),
		)
		for other, i in Weekday {
			if i > 0 {
				strings.write_byte(b, ',')
			}
			fmt.sbprintf(b, "%d", weekday_days_since(w, other))
		}
	case "time_delta":
		n := arg_int(a)
		m, h, d := time_delta_minutes(n), time_delta_hours(n), time_delta_days(n)
		fmt.sbprintf(
			b,
			"%d %d %d %d %d %d %d %d",
			time_delta_num_minutes(m),
			time_delta_num_hours(m),
			time_delta_num_days(m),
			time_delta_num_minutes(h),
			time_delta_num_days(h),
			time_delta_num_minutes(d),
			time_delta_num_days(d),
			time_delta_num_minutes(m + h - d),
		)
	case "extended_time":
		h, mi := arg_int(a), arg_int(a)
		v, ok := extended_time_make(u8(h), u8(mi))
		if !ok {
			strings.write_string(b, "none")
			return
		}
		extended_time_format(b, v)
		fmt.sbprintf(b, " %d %d %d ", v.hour, v.minute, extended_time_mins_from_midnight(v))
		if naive, naive_ok := naive_time_try_from_extended_time(v); naive_ok {
			extended_time_format(b, extended_time_from_naive_time(naive))
		} else {
			strings.write_string(b, "none")
		}
	case "add_minutes":
		h, mi := arg_int(a), arg_int(a)
		v, ok := extended_time_make(u8(h), u8(mi))
		a.ok &&= ok
		write_maybe_extended_time(b, extended_time_add_minutes(v, i16(arg_int(a))))
	case "add_hours":
		h, mi := arg_int(a), arg_int(a)
		v, ok := extended_time_make(u8(h), u8(mi))
		a.ok &&= ok
		write_maybe_extended_time(b, extended_time_add_hours(v, i8(arg_int(a))))
	case "from_mins":
		write_maybe_extended_time(b, extended_time_from_mins_from_midnight(u16(arg_int(a))))
	case "month":
		m, err := month_try_from_integer(arg_int(a))
		if err != .None {
			strings.write_string(b, "none")
			return
		}
		fmt.sbprintf(
			b,
			"%s %s %s %s %d",
			month_debug_names[m],
			month_debug_names[month_next(m)],
			month_debug_names[month_prev(m)],
			month_as_str(m),
			u32(m),
		)
	case "year_range":
		start, end, step := arg_int(a), arg_int(a), arg_int(a)
		r, ok := year_range_make({Year(start), Year(end)}, u16(step))
		if !ok {
			strings.write_string(b, "none")
			return
		}
		range, s := year_range_into_parts(r)
		fmt.sbprintf(b, "%d %d %d", i32(range.start), i32(range.end), s)
	case "week_range":
		start, end, step := arg_int(a), arg_int(a), arg_int(a)
		r, ok := week_range_make({Week_Num(start), Week_Num(end)}, u8(step))
		if !ok {
			strings.write_string(b, "none")
			return
		}
		range, s := week_range_into_parts(r)
		fmt.sbprintf(b, "%d %d %d", u8(range.start), u8(range.end), s)
	case "variable_time":
		x := Variable_Time {
			event = arg_event(a),
		}
		x.offset = i16(arg_int(a))
		y := Variable_Time {
			event = arg_event(a),
		}
		y.offset = i16(arg_int(a))
		if o, ok := variable_time_stable_partial_ord(x, y); ok {
			fmt.sbprintf(b, "Some(%s)", ordering_name(int(o)))
		} else {
			strings.write_string(b, "None")
		}
		fmt.sbprintf(
			b,
			" %s %s",
			"true" if variable_time_is_before(x, y) else "false",
			ordering_name(int(variable_time_cmp(x, y))),
		)
	case:
		a.ok = false
	}
}

@(test)
port__golden__ops :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/ops.txt")
	data, err := os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, err == nil, "cannot read %s: %v", path, err) {
		return
	}
	defer delete(data)

	failures, cases := 0, 0
	for line, i in split_lines(string(data)) {
		cases += 1
		fields := strings.split(line, "\t", context.temp_allocator)
		if len(fields) != 3 {
			report(t, &failures, i + 1, line, "bad ops.txt line")
			continue
		}
		args := Args {
			fields = strings.split(fields[1], " ", context.temp_allocator),
			ok     = true,
		}
		b := strings.builder_make(context.temp_allocator)
		run_op(&b, fields[0], &args)
		if !args.ok || args.next != len(args.fields) {
			report(t, &failures, i + 1, line, "bad ops.txt arguments")
			continue
		}
		if got := strings.to_string(b); got != fields[2] {
			report(t, &failures, i + 1, line, fmt.tprintf("got %s", got))
		}
	}
	finish(t, failures, cases)
}

// The recognizer (grammar.odin, pest_parser_state.odin) against the oracle
// (testdata/grammar/README.md)

write_rule_list :: proc(b: ^strings.Builder, rules: []Rule) {
	for rule, i in rules {
		if i > 0 {
			strings.write_byte(b, ',')
		}
		strings.write_string(b, rule_debug_names[rule])
	}
}

// The oracle's pre-order dump of `pairs`: `depth,rule,start,end` per pair.
write_pairs :: proc(b: ^strings.Builder, pairs: Pairs, depth: int, first: ^bool) {
	pairs := pairs
	for pair in pairs_next(&pairs) {
		if !first^ {
			strings.write_byte(b, ' ')
		}
		first^ = false
		start := pair_start_pos(pair)
		end := start + len(pair_as_str(pair))
		fmt.sbprintf(b, "%d,%s,%d,%d", depth, rule_debug_names[pair_as_rule(pair)], start, end)
		write_pairs(b, pair_into_inner(pair), depth + 1, first)
	}
}

// The byte offset in the input where `pair` starts.
pair_start_pos :: proc(pair: Pair) -> int {
	switch token in pair.queue[pair.start] {
	case Queueable_Token_Start:
		return token.input_pos
	case Queueable_Token_End:
		return token.input_pos
	}
	return 0
}

// `rule`'s result on `input` in the oracle's format: `ok` and the pairs, or
// `err`, the position, the positive and negative rules and the quoted error
// text. In temp memory.
recognize :: proc(rule: Rule, input: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	pairs, err := grammar_parse(rule, input)
	if err == nil {
		defer delete(pairs.queue)
		strings.write_string(&b, "ok\t")
		first := true
		write_pairs(&b, pairs, 0, &first)
	} else {
		variant, _ := err.variant.(Pest_Error_Variant_Parsing_Error)
		pos, _ := err.location.(Pest_Input_Location_Pos)
		fmt.sbprintf(&b, "err\t%d\t", int(pos))
		write_rule_list(&b, variant.positives)
		strings.write_byte(&b, '\t')
		write_rule_list(&b, variant.negatives)
		strings.write_byte(&b, '\t')
		text := strings.builder_make(context.temp_allocator)
		pest_error_format(&text, err)
		support.write_rust_debug_str(&b, strings.to_string(text))
	}
	return strings.to_string(b)
}

read_package_file :: proc(t: ^testing.T, name: string) -> (data: []byte, ok: bool) {
	path := testkit.package_file(name)
	err: os.Error
	data, err = os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "cannot read %s: %v", path, err)
		return nil, false
	}
	return data, true
}

// Recognizes every expression of the corpus from `input_opening_hours`, as
// `parse` does, and compares the pairs or the error with the oracle's.
@(test)
port__grammar__golden_input_opening_hours :: proc(t: ^testing.T) {
	testkit.begin(t)
	inputs_data, inputs_ok := read_package_file(t, "testdata/inputs.txt")
	if !inputs_ok {
		return
	}
	defer delete(inputs_data)
	pairs_data, pairs_ok := read_package_file(t, "testdata/pairs.txt")
	if !pairs_ok {
		return
	}
	defer delete(pairs_data)

	inputs := split_lines(string(inputs_data))
	expected := split_lines(string(pairs_data))[1:]
	if !testing.expect_value(t, len(expected), len(inputs)) {
		return
	}

	failures := 0
	for line, i in inputs {
		input := unescape(line)
		if got := recognize(.Input_Opening_Hours, input); got != expected[i] {
			report(t, &failures, i + 1, input, fmt.tprintf("pairs:\n got: %s\nwant: %s", got, expected[i]))
		}
	}
	finish(t, failures, len(inputs))
}

// Recognizes substrings of the corpus and other inputs from every rule of the
// grammar as the start rule, and compares the pairs or the error with the
// oracle's.
@(test)
port__grammar__golden_rules :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, ok := read_package_file(t, "testdata/grammar/rules.txt")
	if !ok {
		return
	}
	defer delete(data)

	failures, cases := 0, 0
	started: [Rule]bool
	for line, i in split_lines(string(data)) {
		rule_name, _, rest := strings.partition(line, "\t")
		escaped, _, want := strings.partition(rest, "\t")
		rule, rule_ok := rule_from_name(rule_name)
		if !rule_ok {
			testing.expectf(t, false, "line %d: unknown rule %q", i + 1, rule_name)
			continue
		}
		started[rule] = true
		cases += 1
		input := unescape(escaped)
		if got := recognize(rule, input); got != want {
			report(t, &failures, i + 1, input, fmt.tprintf("pairs:\n got: %s\nwant: %s", got, want))
		}
	}
	finish(t, failures, cases)
	for rule in Rule {
		testing.expectf(t, started[rule], "no case starts from %s", rule_debug_names[rule])
	}
}

// The examples of pest_parser_state.odin's comments

// Counts the pairs `state` returns and frees them.
count_pairs :: proc(t: ^testing.T, input: string, f: Parser_Fn) -> int {
	pairs, err := state(input, f)
	testing.expect(t, err == nil)
	defer delete(pairs.queue)
	count := 0
	for {
		pairs_next(&pairs) or_break
		count += 1
	}
	return count
}

new_state :: proc(input: string) -> ^Parser_State {
	return new_clone(parser_state_make(input))
}

free_state :: proc(s: ^Parser_State) {
	parser_state_destroy(s)
	free(s)
}

@(test)
port__parser_state__state :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := ""
	pairs, err := state(input, proc(state: ^Parser_State) -> bool {return true})
	testing.expect(t, err == nil)
	delete(pairs.queue)
}

@(test)
port__parser_state__new :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := ""
	s := new_state(input)
	free_state(s)
}

@(test)
port__parser_state__position :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := "ab"
	s := new_state(input)
	defer free_state(s)
	position := &s.position
	testing.expect_value(t, position^.pos, 0)
}

@(test)
port__parser_state__atomicity :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := "ab"
	s := new_state(input)
	defer free_state(s)
	atomicity := s.atomicity
	testing.expect_value(t, atomicity, Atomicity.Non_Atomic)
}

@(test)
port__parser_state__rule :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := "a"
	n := count_pairs(t, input, proc(state: ^Parser_State) -> bool {
		return parser_state_rule(state, .Opening_Hours, proc(state: ^Parser_State) -> bool {return true})
	})
	testing.expect_value(t, n, 1)
}

@(test)
port__parser_state__sequence :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := "a"
	n := count_pairs(t, input, proc(state: ^Parser_State) -> bool {
		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return(
					parser_state_rule(state, .Opening_Hours, proc(state: ^Parser_State) -> bool {return true}) &&
					parser_state_match_string(state, "b") \
				)
			}) || true
	})
	testing.expect_value(t, n, 0)
}

@(test)
port__parser_state__repeat :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := "aab"
	s := new_state(input)
	result := parser_state_repeat(s, proc(state: ^Parser_State) -> bool {
		return parser_state_match_string(state, "a")
	})
	testing.expect(t, result)
	testing.expect_value(t, s.position.pos, 2)
	free_state(s)

	s = new_state(input)
	result = parser_state_repeat(s, proc(state: ^Parser_State) -> bool {
		return parser_state_match_string(state, "b")
	})
	testing.expect(t, result)
	testing.expect_value(t, s.position.pos, 0)
	free_state(s)
}

@(test)
port__parser_state__optional :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := "ab"
	s := new_state(input)
	result := parser_state_optional(s, proc(state: ^Parser_State) -> bool {
		return parser_state_match_string(state, "ab")
	})
	testing.expect(t, result)
	free_state(s)

	s = new_state(input)
	result = parser_state_optional(s, proc(state: ^Parser_State) -> bool {
		return parser_state_match_string(state, "ac")
	})
	testing.expect(t, result)
	free_state(s)
}

@(test)
port__parser_state__match_string :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := "ab"
	s := new_state(input)
	result := parser_state_match_string(s, "ab")
	testing.expect(t, result)
	testing.expect_value(t, s.position.pos, 2)
	free_state(s)

	s = new_state(input)
	result = parser_state_match_string(s, "ac")
	testing.expect(t, !result)
	testing.expect_value(t, s.position.pos, 0)
	free_state(s)
}

@(test)
port__parser_state__match_insensitive :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := "ab"
	s := new_state(input)
	result := parser_state_match_insensitive(s, "AB")
	testing.expect(t, result)
	testing.expect_value(t, s.position.pos, 2)
	free_state(s)

	s = new_state(input)
	result = parser_state_match_insensitive(s, "AC")
	testing.expect(t, !result)
	testing.expect_value(t, s.position.pos, 0)
	free_state(s)
}

@(test)
port__parser_state__match_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := "ab"
	s := new_state(input)
	result := parser_state_match_range(s, 'a', 'z')
	testing.expect(t, result)
	testing.expect_value(t, s.position.pos, 1)
	free_state(s)

	s = new_state(input)
	result = parser_state_match_range(s, 'A', 'Z')
	testing.expect(t, !result)
	testing.expect_value(t, s.position.pos, 0)
	free_state(s)
}

@(test)
port__parser_state__skip :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := "ab"
	s := new_state(input)
	result := parser_state_skip(s, 1)
	testing.expect(t, result)
	testing.expect_value(t, s.position.pos, 1)
	free_state(s)

	s = new_state(input)
	result = parser_state_skip(s, 3)
	testing.expect(t, !result)
	testing.expect_value(t, s.position.pos, 0)
	free_state(s)
}

@(test)
port__parser_state__start_of_input :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := "ab"
	s := new_state(input)
	result := parser_state_start_of_input(s)
	testing.expect(t, result)
	free_state(s)

	s = new_state(input)
	testing.expect(t, parser_state_match_string(s, "ab"))
	result = parser_state_start_of_input(s)
	testing.expect(t, !result)
	free_state(s)
}

@(test)
port__parser_state__end_of_input :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := "ab"
	s := new_state(input)
	result := parser_state_end_of_input(s)
	testing.expect(t, !result)
	free_state(s)

	s = new_state(input)
	testing.expect(t, parser_state_match_string(s, "ab"))
	result = parser_state_end_of_input(s)
	testing.expect(t, result)
	free_state(s)
}

@(test)
port__parser_state__lookahead :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := "a"
	n := count_pairs(t, input, proc(state: ^Parser_State) -> bool {
		return parser_state_lookahead(state, true, proc(state: ^Parser_State) -> bool {
			return parser_state_rule(state, .Opening_Hours, proc(state: ^Parser_State) -> bool {return true})
		})
	})
	testing.expect_value(t, n, 0)
}

@(test)
port__parser_state__atomic :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := "a"
	n := count_pairs(t, input, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_rule(state, .Opening_Hours, proc(state: ^Parser_State) -> bool {return true})
		})
	})
	testing.expect_value(t, n, 0)
}

// The recognizer's error and its pairs leave nothing behind (the run fails
// on a leak): a match returns the queue, a failure frees it.
@(test)
port__grammar__frees_the_queue_on_failure :: proc(t: ^testing.T) {
	testkit.begin(t)
	pairs, err := grammar_parse(.Input_Opening_Hours, "Mo-Fr 08:00-18:00")
	testing.expect(t, err == nil)
	testing.expect(t, len(pairs.queue) > 0)
	delete(pairs.queue)

	pairs, err = grammar_parse(.Input_Opening_Hours, "Mo-Fr 08:00-18:00; Sa 10:00-")
	testing.expect(t, err != nil)
	testing.expect_value(t, len(pairs.queue), 0)
}

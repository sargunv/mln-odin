// Package opening_hours_syntax parses `opening_hours` values of OpenStreetMap,
// such as `Mo-Fr 09:00-18:00; PH off`, into a tree of rules. It has the code of
// the crates opening-hours-syntax 2.1.6, pest 2.9.7 and chrono 0.4.45 (all MIT
// or Apache-2.0).
//
// `parse` returns an `Opening_Hours_Expression`, a list of `Rule_Sequence`s:
// when each applies (`Day_Selector`, `Time_Selector`), the state it gives
// (`Rule_Kind`) and how it combines with those before it (`Rule_Operator`).
// chrono.odin has the arithmetic of dates that evaluating them takes. The
// evaluation itself is in opening_hours.
package mln_third_party_opening_hours_syntax

// The parser builds the rule tree from the pairs that the recognizer
// (grammar.odin) matched.

import "base:intrinsics"
import "core:slice"
import "core:strings"
import "mln:support"

// The rules of the grammar, in its order after `EOI`. The `debug` markers give
// a rule's name in syntax errors (`rule_debug_names`).
// derive(Debug)
Rule :: enum u8 {
	EOI,
	Input_Opening_Hours, // debug:"input_opening_hours"
	Opening_Hours, // debug:"opening_hours"
	Rule_Sequence, // debug:"rule_sequence"
	Any_Rule_Separator, // debug:"any_rule_separator"
	Normal_Rule_Separator, // debug:"normal_rule_separator"
	Additional_Rule_Separator, // debug:"additional_rule_separator"
	Fallback_Rule_Separator, // debug:"fallback_rule_separator"
	Rules_Modifier, // debug:"rules_modifier"
	Rules_Modifier_Enum, // debug:"rules_modifier_enum"
	Rules_Modifier_Enum_Closed, // debug:"rules_modifier_enum_closed"
	Rules_Modifier_Enum_Open, // debug:"rules_modifier_enum_open"
	Rules_Modifier_Enum_Unknown, // debug:"rules_modifier_enum_unknown"
	Selector_Sequence, // debug:"selector_sequence"
	Always_Open, // debug:"always_open"
	Wide_Range_Selectors, // debug:"wide_range_selectors"
	Small_Range_Selectors, // debug:"small_range_selectors"
	Separator_For_Readability, // debug:"separator_for_readability"
	Time_Selector, // debug:"time_selector"
	Timespan, // debug:"timespan"
	Timespan_Plus, // debug:"timespan_plus"
	Time, // debug:"time"
	Extended_Time, // debug:"extended_time"
	Variable_Time, // debug:"variable_time"
	Event, // debug:"event"
	Dawn, // debug:"dawn"
	Sunrise, // debug:"sunrise"
	Sunset, // debug:"sunset"
	Dusk, // debug:"dusk"
	Weekday_Selector, // debug:"weekday_selector"
	Weekday_Sequence, // debug:"weekday_sequence"
	Weekday_Range, // debug:"weekday_range"
	Holiday_Sequence, // debug:"holiday_sequence"
	Holiday, // debug:"holiday"
	Public_Holiday, // debug:"public_holiday"
	School_Holiday, // debug:"school_holiday"
	Nth_Entry, // debug:"nth_entry"
	Nth, // debug:"nth"
	Nth_Minus, // debug:"nth_minus"
	Day_Offset, // debug:"day_offset"
	Week_Selector, // debug:"week_selector"
	Week, // debug:"week"
	Monthday_Selector, // debug:"monthday_selector"
	Monthday_Range, // debug:"monthday_range"
	Monthday_Range_Plus, // debug:"monthday_range_plus"
	Date_Offset, // debug:"date_offset"
	Date_From, // debug:"date_from"
	Date_To, // debug:"date_to"
	Variable_Date, // debug:"variable_date"
	Year_Selector, // debug:"year_selector"
	Year_Range, // debug:"year_range"
	Year_Range_Plus, // debug:"year_range_plus"
	Plus_Or_Minus, // debug:"plus_or_minus"
	Plus, // debug:"plus"
	Minus, // debug:"minus"
	Hour, // debug:"hour"
	Extended_Hour, // debug:"extended_hour"
	Minute, // debug:"minute"
	Hour_Minutes, // debug:"hour_minutes"
	Extended_Hour_Minutes, // debug:"extended_hour_minutes"
	Wday, // debug:"wday"
	Sunday, // debug:"sunday"
	Monday, // debug:"monday"
	Tuesday, // debug:"tuesday"
	Wednesday, // debug:"wednesday"
	Thursday, // debug:"thursday"
	Friday, // debug:"friday"
	Saturday, // debug:"saturday"
	Daynum, // debug:"daynum"
	Daynum_Digits, // debug:"daynum_digits"
	Weeknum, // debug:"weeknum"
	Month, // debug:"month"
	January, // debug:"january"
	February, // debug:"february"
	March, // debug:"march"
	April, // debug:"april"
	May, // debug:"may"
	June, // debug:"june"
	July, // debug:"july"
	August, // debug:"august"
	September, // debug:"september"
	October, // debug:"october"
	November, // debug:"november"
	December, // debug:"december"
	Year, // debug:"year"
	Positive_Number, // debug:"positive_number"
	Comment, // debug:"comment"
	Comment_Delimiter, // debug:"comment_delimiter"
	Comment_Inner, // debug:"comment_inner"
	Comment_Character, // debug:"comment_character"
	Space, // debug:"space"
}

// Parses an opening hours expression. `data` must be valid UTF-8.
//
// Returns memory from `allocator`; free with
// `opening_hours_expression_destroy`. An error's data lives in temp memory.
parse :: proc(data: string, allocator := context.allocator) -> (expr: Opening_Hours_Expression, err: Error) {
	// The recognizer's token queue lives in temp memory: the tree built from it
	// copies what it keeps.
	pairs, pest_err := grammar_parse(.Input_Opening_Hours, data, context.temp_allocator)
	if pest_err != nil {
		err = Error_Syntax(pest_err)
	} else if pair, ok := pairs_next(&pairs); !ok {
		err = Error_Grammar_Logic {
			rule      = .Input_Opening_Hours,
			invariant = "cannot be missing",
		}
	} else {
		rules: [dynamic]Rule_Sequence
		rules, err = build_opening_hours(pair, allocator)
		if err == nil {
			expr = {rules}
		}
	}

	if err != nil {
		assert(!error_is_implementation_error(err), "parser implementation error")
	}
	return
}

@(private)
build_opening_hours :: proc(
	pair: Pair,
	allocator := context.allocator,
) -> (
	rules: [dynamic]Rule_Sequence,
	err: Error,
) {
	assert(pair_as_rule(pair) == .Opening_Hours)
	pairs := pair_into_inner(pair)
	rules = make([dynamic]Rule_Sequence, allocator)
	defer if err != nil {
		support.destroy_list(&rules, rule_sequence_destroy, allocator)
	}

	for child in pairs_next(&pairs) {
		rule: Rule_Sequence
		#partial switch unexpected := pair_as_rule(child); unexpected {
		case .Rule_Sequence:
			rule = build_rule_sequence(child, .Normal, allocator) or_return
		case .Any_Rule_Separator:
			separator := build_any_rule_separator(child) or_return

			next, next_ok := pairs_next(&pairs)
			if !next_ok {
				err = Error_Grammar_Logic {
					rule      = .Opening_Hours,
					invariant = "a separator is always followed by a rule",
				}
				return
			}
			rule = build_rule_sequence(next, separator, allocator) or_return
		case:
			err = Error_Grammar_Unexpected_Token {
				rule       = .Opening_Hours,
				unexpected = unexpected,
			}
			return
		}
		append(&rules, rule)
	}

	return
}

@(private)
build_rule_sequence :: proc(
	pair: Pair,
	operator: Rule_Operator,
	allocator := context.allocator,
) -> (
	rule: Rule_Sequence,
	err: Error,
) {
	assert(pair_as_rule(pair) == .Rule_Sequence)
	pairs := pair_into_inner(pair)
	root_pair, root_ok := pairs_next(&pairs)
	if !root_ok {
		return {}, err_empty(.Rule_Sequence)
	}
	day_selector, time_selector, extra_comment := build_selector_sequence(root_pair, allocator) or_return

	kind := Rule_Kind.Open
	comment: Maybe(string)
	if p, ok := pairs_next(&pairs); ok {
		kind, comment, err = build_rules_modifier(p, allocator)
		if err != nil {
			day_selector_destroy(&day_selector)
			time_selector_destroy(&time_selector)
			if c, has_comment := extra_comment.?; has_comment {
				delete(c, allocator)
			}
			return
		}
	}

	// The modifier's comment, else the selectors', else "".
	final_comment := ""
	if c, ok := comment.?; ok {
		final_comment = c
		if e, has_extra := extra_comment.?; has_extra {
			delete(e, allocator)
		}
	} else if e, has_extra := extra_comment.?; has_extra {
		final_comment = e
	}

	return {
			day_selector = day_selector,
			time_selector = time_selector,
			kind = kind,
			operator = operator,
			comment = final_comment,
		},
		nil
}

@(private)
build_any_rule_separator :: proc(pair: Pair) -> (operator: Rule_Operator, err: Error) {
	assert(pair_as_rule(pair) == .Any_Rule_Separator)

	inner := pair_into_inner(pair)
	root_pair, ok := pairs_next(&inner)
	if !ok {
		return {}, err_empty(.Any_Rule_Separator)
	}

	#partial switch unexpected := pair_as_rule(root_pair); unexpected {
	case .Normal_Rule_Separator:
		return .Normal, nil
	case .Additional_Rule_Separator:
		return .Additional, nil
	case .Fallback_Rule_Separator:
		return .Fallback, nil
	case:
		return {}, Error_Grammar_Unexpected_Token{rule = .Any_Rule_Separator, unexpected = unexpected}
	}
}

// Rule modifier

@(private)
build_rules_modifier :: proc(
	pair: Pair,
	allocator := context.allocator,
) -> (
	kind: Rule_Kind,
	comment: Maybe(string),
	err: Error,
) {
	assert(pair_as_rule(pair) == .Rules_Modifier)
	pairs := pair_into_inner(pair)

	kind = .Open
	if p, ok := pairs_next_if_rule(&pairs, .Rules_Modifier_Enum); ok {
		kind = build_rules_modifier_enum(p) or_return
	}

	if p, ok := pairs_next(&pairs); ok {
		comment = build_comment(p, allocator) or_return
	}
	return kind, comment, nil
}

@(private)
build_rules_modifier_enum :: proc(pair: Pair) -> (kind: Rule_Kind, err: Error) {
	assert(pair_as_rule(pair) == .Rules_Modifier_Enum)

	inner := pair_into_inner(pair)
	child, ok := pairs_next(&inner)
	if !ok {
		return {}, err_empty(.Rules_Modifier_Enum)
	}

	#partial switch unexpected := pair_as_rule(child); unexpected {
	case .Rules_Modifier_Enum_Closed:
		return .Closed, nil
	case .Rules_Modifier_Enum_Open:
		return .Open, nil
	case .Rules_Modifier_Enum_Unknown:
		return .Unknown, nil
	case:
		return {}, Error_Grammar_Unexpected_Token{rule = .Rules_Modifier_Enum, unexpected = unexpected}
	}
}

// Selectors

@(private)
build_selector_sequence :: proc(
	pair: Pair,
	allocator := context.allocator,
) -> (
	day_selector: Day_Selector,
	time_selector: Time_Selector,
	comment: Maybe(string),
	err: Error,
) {
	assert(pair_as_rule(pair) == .Selector_Sequence)
	pairs := pair_into_inner(pair)

	if _, ok := pairs_next_if_rule(&pairs, .Always_Open); ok {
		return day_selector_default(allocator), time_selector_default(allocator), nil, nil
	}

	year := make([dynamic]Year_Range, allocator)
	monthday := make([dynamic]Monthday_Range, allocator)
	week := make([dynamic]Week_Range, allocator)
	if p, ok := pairs_next_if_rule(&pairs, .Wide_Range_Selectors); ok {
		year, monthday, week, comment = build_wide_range_selectors(p, allocator) or_return
	}

	weekday := make([dynamic]Week_Day_Range, allocator)
	time := make([dynamic]Time_Span, allocator)
	if p, ok := pairs_next(&pairs); ok {
		weekday, time, err = build_small_range_selectors(p, allocator)
		if err != nil {
			delete(year)
			delete(monthday)
			delete(week)
			if c, has_comment := comment.?; has_comment {
				delete(c, allocator)
			}
			return {}, {}, nil, err
		}
	}

	return {year = year, monthday = monthday, week = week, weekday = weekday},
		time_selector_make(time, allocator),
		comment,
		nil
}

@(private)
build_wide_range_selectors :: proc(
	pair: Pair,
	allocator := context.allocator,
) -> (
	year_selector: [dynamic]Year_Range,
	monthday_selector: [dynamic]Monthday_Range,
	week_selector: [dynamic]Week_Range,
	comment: Maybe(string),
	err: Error,
) {
	assert(pair_as_rule(pair) == .Wide_Range_Selectors)

	year_selector = make([dynamic]Year_Range, allocator)
	monthday_selector = make([dynamic]Monthday_Range, allocator)
	week_selector = make([dynamic]Week_Range, allocator)
	defer if err != nil {
		delete(year_selector)
		delete(monthday_selector)
		delete(week_selector)
		if c, ok := comment.?; ok {
			delete(c, allocator)
		}
		year_selector, monthday_selector, week_selector, comment = nil, nil, nil, nil
	}

	pairs := pair_into_inner(pair)
	for child in pairs_next(&pairs) {
		#partial switch unexpected := pair_as_rule(child); unexpected {
		case .Year_Selector:
			selector := build_year_selector(child, allocator) or_return
			delete(year_selector)
			year_selector = selector
		case .Monthday_Selector:
			selector := build_monthday_selector(child, allocator) or_return
			delete(monthday_selector)
			monthday_selector = selector
		case .Week_Selector:
			selector := build_week_selector(child, allocator) or_return
			delete(week_selector)
			week_selector = selector
		case .Comment:
			c := build_comment(child, allocator) or_return
			if old, ok := comment.?; ok {
				delete(old, allocator)
			}
			comment = c
		case:
			err = Error_Grammar_Unexpected_Token {
				rule       = .Wide_Range_Selectors,
				unexpected = unexpected,
			}
			return
		}
	}

	return
}

@(private)
build_small_range_selectors :: proc(
	pair: Pair,
	allocator := context.allocator,
) -> (
	weekday_selector: [dynamic]Week_Day_Range,
	time_selector: [dynamic]Time_Span,
	err: Error,
) {
	assert(pair_as_rule(pair) == .Small_Range_Selectors)

	weekday_selector = make([dynamic]Week_Day_Range, allocator)
	time_selector = make([dynamic]Time_Span, allocator)
	defer if err != nil {
		delete(weekday_selector)
		delete(time_selector)
		weekday_selector, time_selector = nil, nil
	}

	pairs := pair_into_inner(pair)
	for child in pairs_next(&pairs) {
		#partial switch unexpected := pair_as_rule(child); unexpected {
		case .Weekday_Selector:
			selector := build_weekday_selector(child, allocator) or_return
			delete(weekday_selector)
			weekday_selector = selector
		case .Time_Selector:
			selector := build_time_selector(child, allocator) or_return
			delete(time_selector)
			time_selector = selector
		case:
			err = Error_Grammar_Unexpected_Token {
				rule       = .Wide_Range_Selectors,
				unexpected = unexpected,
			}
			return
		}
	}

	return
}

// Time selector

@(private)
build_time_selector :: proc(pair: Pair, allocator := context.allocator) -> (spans: [dynamic]Time_Span, err: Error) {
	assert(pair_as_rule(pair) == .Time_Selector)
	spans = make([dynamic]Time_Span, allocator)
	pairs := pair_into_inner(pair)
	for p in pairs_next(&pairs) {
		span: Time_Span
		span, err = build_timespan(p)
		if err != nil {
			delete(spans)
			return nil, err
		}
		append(&spans, span)
	}
	return spans, nil
}

@(private)
build_timespan :: proc(pair: Pair) -> (span: Time_Span, err: Error) {
	assert(pair_as_rule(pair) == .Timespan)
	pairs := pair_into_inner(pair)
	repeats: Maybe(Time_Delta)
	start_pair, start_ok := pairs_next(&pairs)
	if !start_ok {
		return {}, err_empty(.Timespan)
	}
	start := build_time(start_pair) or_return

	end_pair, end_ok := pairs_next(&pairs)
	if !end_ok {
		return {}, Error_Unsupported("point in time")
	}
	// TODO: opening_hours.js handles an open end better: it will set the
	//       state to unknown and add a warning comment.
	open_end := pair_as_rule(end_pair) == .Timespan_Plus
	end := Time(EXTENDED_TIME_MIDNIGHT_24)
	if !open_end {
		end = build_extended_time(end_pair) or_return
	}

	if pair_repetition, ok := pairs_next(&pairs); ok {
		#partial switch unexpected := pair_as_rule(pair_repetition); unexpected {
		case .Timespan_Plus:
			open_end = true
		case .Minute:
			repeats = build_minute(pair_repetition) or_return
		case .Hour_Minutes:
			repeats = build_hour_minutes_as_duration(pair_repetition) or_return
		case:
			return {}, Error_Grammar_Unexpected_Token{rule = .Timespan, unexpected = unexpected}
		}
	}

	_, more := pairs_next(&pairs)
	assert(!more)
	return {range = {start, end}, repeats = repeats, open_end = open_end}, nil
}

@(private)
build_time :: proc(pair: Pair) -> (time_: Time, err: Error) {
	assert(pair_as_rule(pair) == .Time)
	inner := pair_into_inner(pair)
	root_pair, ok := pairs_next(&inner)
	if !ok {
		return {}, err_empty(.Time)
	}

	#partial switch unexpected := pair_as_rule(root_pair); unexpected {
	case .Hour_Minutes:
		return build_hour_minutes(root_pair) or_return, nil
	case .Variable_Time:
		return build_variable_time(root_pair) or_return, nil
	case:
		return {}, Error_Grammar_Unexpected_Token{rule = .Time, unexpected = unexpected}
	}
}

@(private)
build_extended_time :: proc(pair: Pair) -> (time_: Time, err: Error) {
	assert(pair_as_rule(pair) == .Extended_Time)

	inner := pair_into_inner(pair)
	root_pair, ok := pairs_next(&inner)
	if !ok {
		return {}, err_empty(.Extended_Time)
	}

	#partial switch unexpected := pair_as_rule(root_pair); unexpected {
	case .Extended_Hour_Minutes:
		return build_extended_hour_minutes(root_pair) or_return, nil
	case .Variable_Time:
		return build_variable_time(root_pair) or_return, nil
	case:
		return {}, Error_Grammar_Unexpected_Token{rule = .Extended_Time, unexpected = unexpected}
	}
}

@(private)
build_variable_time :: proc(pair: Pair) -> (time_: Variable_Time, err: Error) {
	assert(pair_as_rule(pair) == .Variable_Time)
	pairs := pair_into_inner(pair)
	event_pair, event_ok := pairs_next(&pairs)
	if !event_ok {
		return {}, err_empty(.Variable_Time)
	}
	event := build_event(event_pair) or_return

	offset: i16
	if sign_pair, ok := pairs_next(&pairs); ok {
		sign := build_plus_or_minus(sign_pair) or_return

		hour_minutes_pair, hm_ok := pairs_next(&pairs)
		if !hm_ok {
			return {}, Error_Grammar_Logic{rule = .Variable_Time, invariant = "a sign is always followed by hours and minutes"}
		}

		minutes := extended_time_mins_from_midnight(build_hour_minutes(hour_minutes_pair) or_return)
		if minutes > u16(max(i16)) {
			return {}, Error_Grammar_Logic{rule = .Variable_Time, invariant = "daily number of minutes fits in an i16"}
		}
		offset = -i16(minutes) if sign == .Neg else i16(minutes)
	}

	return {event = event, offset = offset}, nil
}

@(private)
build_event :: proc(pair: Pair) -> (event: Time_Event, err: Error) {
	assert(pair_as_rule(pair) == .Event)

	inner := pair_into_inner(pair)
	child, ok := pairs_next(&inner)
	if !ok {
		return {}, err_empty(.Event)
	}

	#partial switch unexpected := pair_as_rule(child); unexpected {
	case .Dawn:
		return .Dawn, nil
	case .Sunrise:
		return .Sunrise, nil
	case .Sunset:
		return .Sunset, nil
	case .Dusk:
		return .Dusk, nil
	case:
		return {}, Error_Grammar_Unexpected_Token{rule = .Event, unexpected = unexpected}
	}
}

// Weekday selector

@(private)
build_weekday_selector :: proc(
	pair: Pair,
	allocator := context.allocator,
) -> (
	ranges: [dynamic]Week_Day_Range,
	err: Error,
) {
	assert(pair_as_rule(pair) == .Weekday_Selector)
	ranges = make([dynamic]Week_Day_Range, allocator)
	defer if err != nil {
		delete(ranges)
		ranges = nil
	}

	pairs := pair_into_inner(pair)
	for child in pairs_next(&pairs) {
		#partial switch unexpected := pair_as_rule(child); unexpected {
		case .Weekday_Sequence:
			inner := pair_into_inner(child)
			for range_pair in pairs_next(&inner) {
				append(&ranges, build_weekday_range(range_pair) or_return)
			}
		case .Holiday_Sequence:
			inner := pair_into_inner(child)
			for holiday_pair in pairs_next(&inner) {
				append(&ranges, build_holiday(holiday_pair) or_return)
			}
		case:
			err = Error_Grammar_Unexpected_Token {
				rule       = .Weekday_Selector,
				unexpected = unexpected,
			}
			return
		}
	}

	return
}

@(private)
build_weekday_range :: proc(pair: Pair) -> (range: Week_Day_Range, err: Error) {
	assert(pair_as_rule(pair) == .Weekday_Range)
	pairs := pair_into_inner(pair)
	start_pair, start_ok := pairs_next(&pairs)
	if !start_ok {
		return {}, err_empty(.Weekday_Range)
	}
	start := build_wday(start_pair) or_return

	end := start
	if p, ok := pairs_next_if_rule(&pairs, .Wday); ok {
		end = build_wday(p) or_return
	}

	nth_from_start: [5]bool
	nth_from_end: [5]bool

	for pair_nth_entry in pairs_next_if_rule(&pairs, .Nth_Entry) {
		sign, indices := build_nth_entry(pair_nth_entry) or_return

		nth_array := &nth_from_end if sign == .Neg else &nth_from_start
		for i in int(indices.start) ..= int(indices.end) {
			nth_array[i - 1] = true
		}
	}

	if !slice.contains(nth_from_start[:], true) && !slice.contains(nth_from_end[:], true) {
		nth_from_start = {true, true, true, true, true}
		nth_from_end = {true, true, true, true, true}
	}

	offset: i16
	if p, ok := pairs_next(&pairs); ok {
		offset = build_day_offset(p) or_return
	}

	return Week_Day_Range_Fixed {
			range = {start, end},
			offset = offset,
			nth_from_start = nth_from_start,
			nth_from_end = nth_from_end,
		},
		nil
}

@(private)
build_holiday :: proc(pair: Pair) -> (range: Week_Day_Range, err: Error) {
	assert(pair_as_rule(pair) == .Holiday)
	pairs := pair_into_inner(pair)

	first, first_ok := pairs_next(&pairs)
	if !first_ok {
		return {}, err_empty(.Holiday)
	}
	kind: Holiday_Kind
	#partial switch unexpected := pair_as_rule(first); unexpected {
	case .Public_Holiday:
		kind = .Public
	case .School_Holiday:
		kind = .School
	case:
		return {}, Error_Grammar_Unexpected_Token{rule = .Holiday, unexpected = unexpected}
	}

	offset: i16
	if p, ok := pairs_next(&pairs); ok {
		offset = build_day_offset(p) or_return
	}

	return Week_Day_Range_Holiday{kind = kind, offset = offset}, nil
}

@(private)
build_nth_entry :: proc(pair: Pair) -> (sign: Sign, indices: support.Range_Inclusive(u8), err: Error) {
	assert(pair_as_rule(pair) == .Nth_Entry)
	pairs := pair_into_inner(pair)

	_, from_end := pairs_next_if_rule(&pairs, .Nth_Minus)
	sign = .Neg if from_end else .Pos

	start_pair, start_ok := pairs_next(&pairs)
	if !start_ok {
		return {}, {}, Error_Grammar_Logic{rule = .Nth_Entry, invariant = "a sign is always followed by a number"}
	}
	start := build_nth(start_pair) or_return

	end := start
	if p, ok := pairs_next(&pairs); ok {
		end = build_nth(p) or_return
	}

	return sign, {start, end}, nil
}

@(private)
build_nth :: proc(pair: Pair) -> (nth: u8, err: Error) {
	assert(pair_as_rule(pair) == .Nth)

	value, ok := parse_int(u8, pair_as_str(pair))
	if !ok {
		return 0, Error_Grammar_Logic{rule = .Nth, invariant = "must be valid number for 1 to 5"}
	}
	return value, nil
}

@(private)
build_day_offset :: proc(pair: Pair) -> (offset: i16, err: Error) {
	assert(pair_as_rule(pair) == .Day_Offset)
	pairs := pair_into_inner(pair)
	sign_pair, sign_ok := pairs_next(&pairs)
	if !sign_ok {
		return 0, err_empty(.Day_Offset)
	}
	sign := build_plus_or_minus(sign_pair) or_return

	number_pair, number_ok := pairs_next(&pairs)
	if !number_ok {
		return 0, Error_Grammar_Logic{rule = .Day_Offset, invariant = "a sign is always followed by a number"}
	}
	val_abs := build_positive_number(number_pair) or_return

	return -val_abs if sign == .Neg else val_abs, nil
}

// Week selector

@(private)
build_week_selector :: proc(pair: Pair, allocator := context.allocator) -> (weeks: [dynamic]Week_Range, err: Error) {
	assert(pair_as_rule(pair) == .Week_Selector)
	weeks = make([dynamic]Week_Range, allocator)
	pairs := pair_into_inner(pair)
	for p in pairs_next(&pairs) {
		week: Week_Range
		week, err = build_week(p)
		if err != nil {
			delete(weeks)
			return nil, err
		}
		append(&weeks, week)
	}
	return weeks, nil
}

@(private)
build_week :: proc(pair: Pair) -> (week: Week_Range, err: Error) {
	assert(pair_as_rule(pair) == .Week)
	rules := pair_into_inner(pair)
	start_pair, start_ok := pairs_next(&rules)
	if !start_ok {
		return {}, err_empty(.Week)
	}
	start := build_weeknum(start_pair) or_return

	end := start
	if p, ok := pairs_next(&rules); ok {
		end = build_weeknum(p) or_return
	}

	step_number: i16 = 1
	if p, ok := pairs_next(&rules); ok {
		step_number = build_positive_number(p) or_return
	}

	if step_number < 0 || step_number > i16(max(u8)) {
		return {}, Error_Overflow{value = step_number, expected_bounds = {0, 255}}
	}
	step := u8(step_number)

	range, ok := week_range_make({start, end}, step)
	if !ok {
		return {}, Error_Inverted_Week_Range{start = start, end = end, step = step}
	}
	return range, nil
}

// Month selector

@(private)
build_monthday_selector :: proc(
	pair: Pair,
	allocator := context.allocator,
) -> (
	ranges: [dynamic]Monthday_Range,
	err: Error,
) {
	assert(pair_as_rule(pair) == .Monthday_Selector)

	ranges = make([dynamic]Monthday_Range, allocator)
	pairs := pair_into_inner(pair)
	for p in pairs_next(&pairs) {
		range: Monthday_Range
		range, err = build_monthday_range(p)
		if err != nil {
			delete(ranges)
			return nil, err
		}
		append(&ranges, range)
	}
	return ranges, nil
}

@(private)
build_monthday_range :: proc(pair: Pair) -> (range: Monthday_Range, err: Error) {
	assert(pair_as_rule(pair) == .Monthday_Range)
	pairs := pair_into_inner(pair)
	first_pair, first_ok := pairs_next(&pairs)
	if !first_ok {
		return {}, err_empty(.Monthday_Range)
	}

	year: Maybe(Year)
	if pair_as_rule(first_pair) == .Year {
		year = build_year(first_pair) or_return

		next_ok: bool
		first_pair, next_ok = pairs_next(&pairs)
		if !next_ok {
			return {}, Error_Grammar_Logic{rule = .Monthday_Range, invariant = "cannot contain just a year"}
		}
	}

	#partial switch unexpected := pair_as_rule(first_pair); unexpected {
	case .Month:
		start := build_month(first_pair) or_return

		end := start
		if p, ok := pairs_next(&pairs); ok {
			end = build_month(p) or_return
		}

		return Monthday_Range_Month{year = year, range = {start, end}}, nil
	case .Date_From:
		start := build_date_from(first_pair) or_return

		start_offset: Date_Offset
		if p, ok := pairs_next_if_rule(&pairs, .Date_Offset); ok {
			start_offset = build_date_offset(p) or_return
		}

		pair_end, end_ok := pairs_next(&pairs)
		if !end_ok {
			return Monthday_Range_Date{start = {start, start_offset}, end = {start, start_offset}}, nil
		}

		end: Date
		#partial switch unexpected_end := pair_as_rule(pair_end); unexpected_end {
		case .Date_To:
			end = build_date_to(pair_end, start) or_return
		case .Monthday_Range_Plus:
			if _, ok := date_year(start); ok {
				end = date_ymd(31, .December, Year(9999))
			} else {
				end = date_md(31, .December)
			}
		case:
			return {}, Error_Grammar_Unexpected_Token{rule = .Monthday_Range, unexpected = unexpected_end}
		}

		end_offset: Date_Offset
		if p, ok := pairs_next(&pairs); ok {
			end_offset = build_date_offset(p) or_return
		}

		return Monthday_Range_Date{start = {start, start_offset}, end = {end, end_offset}}, nil
	case:
		return {}, Error_Grammar_Unexpected_Token{rule = .Monthday_Range, unexpected = unexpected}
	}
}

@(private)
build_date_offset :: proc(pair: Pair) -> (offset: Date_Offset, err: Error) {
	assert(pair_as_rule(pair) == .Date_Offset)
	pairs := pair_into_inner(pair)

	wday_offset: Week_Day_Offset
	if pair_sign, ok := pairs_next_if_rule(&pairs, .Plus_Or_Minus); ok {
		sign := build_plus_or_minus(pair_sign) or_return

		wday_pair, wday_ok := pairs_next(&pairs)
		if !wday_ok {
			return {}, Error_Grammar_Logic{rule = .Date_Offset, invariant = "a sign is always followed by a wday"}
		}
		wday := build_wday(wday_pair) or_return

		switch sign {
		case .Pos:
			wday_offset = Week_Day_Offset_Next(wday)
		case .Neg:
			wday_offset = Week_Day_Offset_Prev(wday)
		}
	}

	day_offset: i16
	if p, ok := pairs_next(&pairs); ok {
		day_offset = build_day_offset(p) or_return
	}
	return {wday_offset = wday_offset, day_offset = day_offset}, nil
}

@(private)
build_date_from :: proc(pair: Pair) -> (date: Date, err: Error) {
	assert(pair_as_rule(pair) == .Date_From)
	pairs := pair_into_inner(pair)
	year: Maybe(Year)
	if p, ok := pairs_next_if_rule(&pairs, .Year); ok {
		year = build_year(p) or_return
	}

	pair_month_or_variable, month_ok := pairs_next(&pairs)
	if !month_ok {
		return {}, Error_Grammar_Logic{rule = .Date_From, invariant = "must have a month component"}
	}

	if pair_as_rule(pair_month_or_variable) == .Variable_Date {

		return Date_Easter{year = year}, nil
	}

	month := build_month(pair_month_or_variable) or_return

	pair_day, day_ok := pairs_next(&pairs)
	if !day_ok {
		return {}, Error_Grammar_Logic{rule = .Date_From, invariant = "must have a daynum or wday component"}
	}

	#partial switch unexpected := pair_as_rule(pair_day); unexpected {
	case .Daynum:
		day := build_daynum(pair_day) or_return
		return Date_Fixed{year = year, month = month, day = day}, nil
	case .Wday:
		weekday := build_wday(pair_day) or_return

		_, from_end := pairs_next_if_rule(&pairs, .Nth_Minus)

		nth_pair, nth_ok := pairs_next(&pairs)
		if !nth_ok {
			return {}, Error_Grammar_Logic{rule = .Date_From, invariant = "a sign is always followed by a number"}
		}
		nth_number := build_nth(nth_pair) or_return
		if nth_number > u8(max(i8)) {
			return {}, Error_Grammar_Logic{rule = .Date_From, invariant = "must be a valid number between 1 and 5"}
		}
		nth := i8(nth_number)

		return Date_Weekday{year = year, month = month, wday = weekday, nth = -nth if from_end else nth}, nil
	case:
		return {}, Error_Grammar_Unexpected_Token{rule = .Date_From, unexpected = unexpected}
	}
}

@(private)
build_date_to :: proc(pair: Pair, from: Date) -> (date: Date, err: Error) {
	assert(pair_as_rule(pair) == .Date_To)
	inner := pair_into_inner(pair)
	child, ok := pairs_next(&inner)
	if !ok {
		return {}, err_empty(.Date_To)
	}

	#partial switch unexpected := pair_as_rule(child); unexpected {
	case .Date_From:
		return build_date_from(child)
	case .Daynum:
		daynum := build_daynum(child) or_return

		switch f in from {
		case Date_Easter:
			// NOTE: the specification has no such constraint, but the end's
			// month would vary with the date of Easter.
			return {}, Error_Unsupported("Easter followed by a day number")
		case Date_Weekday:
			return Date_Fixed{year = f.year, month = f.month, day = daynum}, nil
		case Date_Fixed:
			year, month := f.year, f.month
			if f.day > daynum {
				month = month_next(month)

				if month == .January {
					if x, has_year := year.?; has_year {
						year = x + 1
					}
				}
			}

			return Date_Fixed{year = year, month = month, day = daynum}, nil
		}
		return {}, nil
	case:
		return {}, Error_Grammar_Unexpected_Token{rule = .Date_To, unexpected = unexpected}
	}
}

// Year selector

@(private)
build_year_selector :: proc(pair: Pair, allocator := context.allocator) -> (ranges: [dynamic]Year_Range, err: Error) {
	assert(pair_as_rule(pair) == .Year_Selector)
	ranges = make([dynamic]Year_Range, allocator)
	pairs := pair_into_inner(pair)
	for p in pairs_next(&pairs) {
		range: Year_Range
		range, err = build_year_range(p)
		if err != nil {
			delete(ranges)
			return nil, err
		}
		append(&ranges, range)
	}
	return ranges, nil
}

@(private)
build_year_range :: proc(pair: Pair) -> (range: Year_Range, err: Error) {
	assert(pair_as_rule(pair) == .Year_Range)
	rules := pair_into_inner(pair)
	start_pair, start_ok := pairs_next(&rules)
	if !start_ok {
		return {}, err_empty(.Year_Range)
	}
	start := build_year(start_pair) or_return

	end := start
	if child, ok := pairs_next(&rules); ok {
		#partial switch unexpected := pair_as_rule(child); unexpected {
		case .Year:
			end = build_year(child) or_return
		case .Year_Range_Plus:
			end = Year(9999)
		case:
			return {}, Error_Grammar_Unexpected_Token{rule = .Year_Range, unexpected = unexpected}
		}
	}

	step_number: i16 = 1
	if p, ok := pairs_next(&rules); ok {
		step_number = build_positive_number(p) or_return
	}
	step := u16(step_number) if step_number >= 0 else u16(-i32(step_number))

	year_range, ok := year_range_make({start, end}, step)
	if !ok {
		return {}, Error_Inverted_Year_Range{start = start, end = end, step = step}
	}
	return year_range, nil
}

// Basic elements

@(private)
build_plus_or_minus :: proc(pair: Pair) -> (sign: Sign, err: Error) {
	assert(pair_as_rule(pair) == .Plus_Or_Minus)

	inner := pair_into_inner(pair)
	child, ok := pairs_next(&inner)
	if !ok {
		return {}, err_empty(.Plus_Or_Minus)
	}

	#partial switch unexpected := pair_as_rule(child); unexpected {
	case .Plus:
		return .Pos, nil
	case .Minus:
		return .Neg, nil
	case:
		return {}, Error_Grammar_Unexpected_Token{rule = .Plus_Or_Minus, unexpected = unexpected}
	}
}

@(private)
build_minute :: proc(pair: Pair) -> (duration: Time_Delta, err: Error) {
	assert(pair_as_rule(pair) == .Minute)

	minutes, ok := parse_int(i64, pair_as_str(pair))
	if !ok {
		return 0, Error_Grammar_Logic{rule = .Minute, invariant = "must be a valid number"}
	}
	return time_delta_minutes(minutes), nil
}

@(private)
build_hour_minutes :: proc(pair: Pair) -> (time_: Extended_Time, err: Error) {
	assert(pair_as_rule(pair) == .Hour_Minutes)
	pairs := pair_into_inner(pair)

	hour_rule, hour_ok := pairs_next(&pairs)
	if !hour_ok {
		return EXTENDED_TIME_MIDNIGHT_24, nil
	}

	hour, hour_parsed := parse_int(u8, pair_as_str(hour_rule))
	if !hour_parsed {
		return {}, Error_Grammar_Logic{rule = .Hour, invariant = "must be a valid number"}
	}

	minutes_pair, minutes_ok := pairs_next(&pairs)
	if !minutes_ok {
		return {}, Error_Grammar_Logic{rule = .Hour_Minutes, invariant = "hour must be followed by minutes"}
	}
	minutes, minutes_parsed := parse_int(u8, pair_as_str(minutes_pair))
	if !minutes_parsed {
		return {}, Error_Grammar_Logic{rule = .Minute, invariant = "must be a valid number"}
	}

	t, ok := extended_time_make(hour, minutes)
	if !ok {
		return {}, Error_Invalid_Extended_Time{hour = hour, minutes = minutes}
	}
	return t, nil
}

@(private)
build_extended_hour_minutes :: proc(pair: Pair) -> (time_: Extended_Time, err: Error) {
	assert(pair_as_rule(pair) == .Extended_Hour_Minutes)
	pairs := pair_into_inner(pair)

	hour_pair, hour_ok := pairs_next(&pairs)
	if !hour_ok {
		return {}, err_empty(.Extended_Hour_Minutes)
	}
	hour, hour_parsed := parse_int(u8, pair_as_str(hour_pair))
	if !hour_parsed {
		return {}, Error_Grammar_Logic{rule = .Extended_Hour, invariant = "must be a valid number"}
	}

	minutes_pair, minutes_ok := pairs_next(&pairs)
	if !minutes_ok {
		return {}, Error_Grammar_Logic{rule = .Extended_Hour_Minutes, invariant = "hour must be followed by minutes"}
	}
	minutes, minutes_parsed := parse_int(u8, pair_as_str(minutes_pair))
	if !minutes_parsed {
		return {}, Error_Grammar_Logic{rule = .Minute, invariant = "must be a valid number"}
	}

	t, ok := extended_time_make(hour, minutes)
	if !ok {
		return {}, Error_Invalid_Extended_Time{hour = hour, minutes = minutes}
	}
	return t, nil
}

@(private)
build_hour_minutes_as_duration :: proc(pair: Pair) -> (duration: Time_Delta, err: Error) {
	assert(pair_as_rule(pair) == .Hour_Minutes)
	pairs := pair_into_inner(pair)

	hour_pair, hour_ok := pairs_next(&pairs)
	if !hour_ok {
		return 0, err_empty(.Hour_Minutes)
	}
	hour, hour_parsed := parse_int(i64, pair_as_str(hour_pair))
	if !hour_parsed {
		return 0, Error_Grammar_Logic{rule = .Hour, invariant = "must be a valid number"}
	}

	minutes_pair, minutes_ok := pairs_next(&pairs)
	if !minutes_ok {
		return 0, Error_Grammar_Logic{rule = .Hour_Minutes, invariant = "hour must be followed by minutes"}
	}
	minutes, minutes_parsed := parse_int(i64, pair_as_str(minutes_pair))
	if !minutes_parsed {
		return 0, Error_Grammar_Logic{rule = .Minute, invariant = "must be a valid number"}
	}

	return time_delta_hours(hour) + time_delta_minutes(minutes), nil
}

@(private)
build_wday :: proc(pair: Pair) -> (wday: Weekday, err: Error) {
	assert(pair_as_rule(pair) == .Wday)

	inner := pair_into_inner(pair)
	child, ok := pairs_next(&inner)
	if !ok {
		return {}, err_empty(.Wday)
	}

	#partial switch unexpected := pair_as_rule(child); unexpected {
	case .Sunday:
		return .Sun, nil
	case .Monday:
		return .Mon, nil
	case .Tuesday:
		return .Tue, nil
	case .Wednesday:
		return .Wed, nil
	case .Thursday:
		return .Thu, nil
	case .Friday:
		return .Fri, nil
	case .Saturday:
		return .Sat, nil
	case:
		return {}, Error_Grammar_Unexpected_Token{rule = .Wday, unexpected = unexpected}
	}
}

@(private)
build_daynum :: proc(pair: Pair) -> (daynum: u8, err: Error) {
	assert(pair_as_rule(pair) == .Daynum)

	ok: bool
	daynum, ok = parse_int(u8, pair_as_str(pair))
	if !ok {
		return 0, Error_Grammar_Logic{rule = .Daynum, invariant = "must be a valid number"}
	}

	if daynum < 1 {
		return 0, Error_Grammar_Logic{rule = .Daynum, invariant = "cannot be less than 1"}
	}

	if daynum > 31 {
		return 0, Error_Grammar_Logic{rule = .Daynum, invariant = "cannot be greater than 31"}
	}

	return daynum, nil
}

@(private)
build_weeknum :: proc(pair: Pair) -> (weeknum: Week_Num, err: Error) {
	assert(pair_as_rule(pair) == .Weeknum)

	value, ok := parse_int(u8, pair_as_str(pair))
	if !ok {
		return 0, Error_Grammar_Logic{rule = .Weeknum, invariant = "must be a valid number"}
	}
	return Week_Num(value), nil
}

@(private)
build_month :: proc(pair: Pair) -> (month: Month, err: Error) {
	assert(pair_as_rule(pair) == .Month)

	inner := pair_into_inner(pair)
	child, ok := pairs_next(&inner)
	if !ok {
		return {}, err_empty(.Month)
	}

	#partial switch unexpected := pair_as_rule(child); unexpected {
	case .January:
		return .January, nil
	case .February:
		return .February, nil
	case .March:
		return .March, nil
	case .April:
		return .April, nil
	case .May:
		return .May, nil
	case .June:
		return .June, nil
	case .July:
		return .July, nil
	case .August:
		return .August, nil
	case .September:
		return .September, nil
	case .October:
		return .October, nil
	case .November:
		return .November, nil
	case .December:
		return .December, nil
	case:
		return {}, Error_Grammar_Unexpected_Token{rule = .Month, unexpected = unexpected}
	}
}

@(private)
build_year :: proc(pair: Pair) -> (year: Year, err: Error) {
	assert(pair_as_rule(pair) == .Year)

	value, ok := parse_int(i32, pair_as_str(pair))
	if !ok {
		return 0, Error_Grammar_Logic{rule = .Year, invariant = "must be a valid number"}
	}
	return Year(value), nil
}

@(private)
build_positive_number :: proc(pair: Pair) -> (number: i16, err: Error) {
	assert(pair_as_rule(pair) == .Positive_Number)

	val, ok := parse_int(i16, pair_as_str(pair))
	if !ok {
		return 0, Error_Grammar_Logic{rule = .Positive_Number, invariant = "must be a valid 16 bits number"}
	}

	assert(val >= 0)
	return val, nil
}

@(private)
build_comment :: proc(pair: Pair, allocator := context.allocator) -> (comment: string, err: Error) {
	assert(pair_as_rule(pair) == .Comment)

	inner := pair_into_inner(pair)
	p, ok := pairs_next(&inner)
	if !ok {
		return "", err_empty(.Comment)
	}
	return build_comment_inner(p, allocator), nil
}

@(private)
build_comment_inner :: proc(pair: Pair, allocator := context.allocator) -> string {
	assert(pair_as_rule(pair) == .Comment_Inner)
	return strings.clone(pair_as_str(pair), allocator)
}

// An optional `+` (or `-` for a signed type) and decimal digits, within the
// type's range.
@(private = "file")
parse_int :: proc($T: typeid, s: string) -> (value: T, ok: bool) where intrinsics.type_is_integer(T) {
	if len(s) == 0 {
		return 0, false
	}
	digits := s
	positive := true
	switch s[0] {
	case '+', '-':
		if len(s) == 1 {
			return 0, false
		}
		if s[0] == '-' {
			when !intrinsics.type_is_unsigned(T) {
				positive = false
				digits = s[1:]
			}
		} else {
			digits = s[1:]
		}
	}

	acc: i128
	for c in transmute([]u8)digits {
		if c < '0' || c > '9' {
			return 0, false
		}
		if positive {
			acc = acc * 10 + i128(c - '0')
			if acc > i128(max(T)) {
				return 0, false
			}
		} else {
			acc = acc * 10 - i128(c - '0')
			if acc < i128(min(T)) {
				return 0, false
			}
		}
	}
	return T(acc), true
}

package mln_third_party_opening_hours_syntax

// The recognizer of the grammar of opening hours, after
// <https://wiki.openstreetmap.org/wiki/Key:opening_hours/specification>.
//
// There is one proc per rule, with the rule above it in the notation of pest, a
// parser generator:
//
// - `a ~ b` is a sequence (`&&` inside `parser_state_sequence`), `a | b` an
//   ordered choice (`||`).
// - `a?` and `a*` are `parser_state_optional` and `parser_state_repeat`, `!a`
//   and `&a` a `parser_state_lookahead`.
// - `"x"` matches a string, `^"x"` in any case.
// - `{ .. }` is a `parser_state_rule`; `@{ .. }` also a `parser_state_atomic`,
//   whose inner rules leave no tokens; `_{ .. }` leaves none itself.
//
// Some procs factor out what the choices of their rule begin with, so that they
// don't match it twice.

// Matches `input`, which must be valid UTF-8, against `rule`.
//
// On a match, returns the pairs, whose queue is memory from `allocator`: free
// it with `delete(pairs.queue, allocator)` once no `Pair` or `Pairs` made from
// it is used. Otherwise returns the error at the furthest position a rule was
// attempted, in temp memory.
@(private)
grammar_parse :: proc(rule: Rule, input: string, allocator := context.allocator) -> (pairs: Pairs, err: Pest_Error) {
	return state(input, recognizers[rule], allocator)
}

@(private = "file", rodata)
recognizers := [Rule]Parser_Fn {
	.Input_Opening_Hours         = rules_input_opening_hours,
	.Opening_Hours               = rules_opening_hours,
	.Rule_Sequence               = rules_rule_sequence,
	.Any_Rule_Separator          = rules_any_rule_separator,
	.Normal_Rule_Separator       = rules_normal_rule_separator,
	.Additional_Rule_Separator   = rules_additional_rule_separator,
	.Fallback_Rule_Separator     = rules_fallback_rule_separator,
	.Rules_Modifier              = rules_rules_modifier,
	.Rules_Modifier_Enum         = rules_rules_modifier_enum,
	.Rules_Modifier_Enum_Closed  = rules_rules_modifier_enum_closed,
	.Rules_Modifier_Enum_Open    = rules_rules_modifier_enum_open,
	.Rules_Modifier_Enum_Unknown = rules_rules_modifier_enum_unknown,
	.Selector_Sequence           = rules_selector_sequence,
	.Always_Open                 = rules_always_open,
	.Wide_Range_Selectors        = rules_wide_range_selectors,
	.Small_Range_Selectors       = rules_small_range_selectors,
	.Separator_For_Readability   = rules_separator_for_readability,
	.Time_Selector               = rules_time_selector,
	.Timespan                    = rules_timespan,
	.Timespan_Plus               = rules_timespan_plus,
	.Time                        = rules_time,
	.Extended_Time               = rules_extended_time,
	.Variable_Time               = rules_variable_time,
	.Event                       = rules_event,
	.Dawn                        = rules_dawn,
	.Sunrise                     = rules_sunrise,
	.Sunset                      = rules_sunset,
	.Dusk                        = rules_dusk,
	.Weekday_Selector            = rules_weekday_selector,
	.Weekday_Sequence            = rules_weekday_sequence,
	.Weekday_Range               = rules_weekday_range,
	.Holiday_Sequence            = rules_holiday_sequence,
	.Holiday                     = rules_holiday,
	.Public_Holiday              = rules_public_holiday,
	.School_Holiday              = rules_school_holiday,
	.Nth_Entry                   = rules_nth_entry,
	.Nth                         = rules_nth,
	.Nth_Minus                   = rules_nth_minus,
	.Day_Offset                  = rules_day_offset,
	.Week_Selector               = rules_week_selector,
	.Week                        = rules_week,
	.Monthday_Selector           = rules_monthday_selector,
	.Monthday_Range              = rules_monthday_range,
	.Monthday_Range_Plus         = rules_monthday_range_plus,
	.Date_Offset                 = rules_date_offset,
	.Date_From                   = rules_date_from,
	.Date_To                     = rules_date_to,
	.Variable_Date               = rules_variable_date,
	.Year_Selector               = rules_year_selector,
	.Year_Range                  = rules_year_range,
	.Year_Range_Plus             = rules_year_range_plus,
	.Plus_Or_Minus               = rules_plus_or_minus,
	.Plus                        = rules_plus,
	.Minus                       = rules_minus,
	.Hour                        = rules_hour,
	.Extended_Hour               = rules_extended_hour,
	.Minute                      = rules_minute,
	.Hour_Minutes                = rules_hour_minutes,
	.Extended_Hour_Minutes       = rules_extended_hour_minutes,
	.Wday                        = rules_wday,
	.Sunday                      = rules_sunday,
	.Monday                      = rules_monday,
	.Tuesday                     = rules_tuesday,
	.Wednesday                   = rules_wednesday,
	.Thursday                    = rules_thursday,
	.Friday                      = rules_friday,
	.Saturday                    = rules_saturday,
	.Daynum                      = rules_daynum,
	.Daynum_Digits               = rules_daynum_digits,
	.Weeknum                     = rules_weeknum,
	.Month                       = rules_month,
	.January                     = rules_january,
	.February                    = rules_february,
	.March                       = rules_march,
	.April                       = rules_april,
	.May                         = rules_may,
	.June                        = rules_june,
	.July                        = rules_july,
	.August                      = rules_august,
	.September                   = rules_september,
	.October                     = rules_october,
	.November                    = rules_november,
	.December                    = rules_december,
	.Year                        = rules_year,
	.Positive_Number             = rules_positive_number,
	.Comment                     = rules_comment,
	.Comment_Delimiter           = rules_comment_delimiter,
	.Comment_Inner               = rules_comment_inner,
	.Comment_Character           = rules_comment_character,
	.Space                       = rules_space,
	.EOI                         = rules_EOI,
}

// Time domain

// input_opening_hours = _{ SOI ~ &ANY ~ opening_hours ~ EOI }
@(private = "file")
rules_input_opening_hours :: proc(state: ^Parser_State) -> bool {
	return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
		return(
			parser_state_start_of_input(state) &&
			parser_state_lookahead(state, true, proc(state: ^Parser_State) -> bool {return rules_ANY(state)}) &&
			rules_opening_hours(state) &&
			rules_EOI(state) \
		)
	})
}

// opening_hours = { rule_sequence ~ ( any_rule_separator ~ rule_sequence )* }
@(private = "file")
rules_opening_hours :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Opening_Hours, proc(state: ^Parser_State) -> bool {
		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
			return rules_rule_sequence(state) && parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
					return parser_state_optional(state, proc(state: ^Parser_State) -> bool {
						return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
								return rules_any_rule_separator(state) && rules_rule_sequence(state)
							}) && parser_state_repeat(state, proc(state: ^Parser_State) -> bool {
								return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
									return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
										return rules_any_rule_separator(state) && rules_rule_sequence(state)
									})
								})
							})
					})
				})
		})
	})
}

// NOTE: the specification makes the space mandatory here but it would enforce
//       a double space in some cases.
// NOTE: the specification makes `rules_modifier` mandatory but possibly empty,
//       it is simpler to deal with by simply making it optional.
//
// rule_sequence = { !( space? ~ ( any_rule_separator | EOI ) )  ~ selector_sequence ~ space? ~ rules_modifier? }
@(private = "file")
rules_rule_sequence :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Rule_Sequence, proc(state: ^Parser_State) -> bool {
		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
			return parser_state_lookahead(state, false, proc(state: ^Parser_State) -> bool {
					return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
						return(
							parser_state_optional(state, rules_space) &&
							(rules_any_rule_separator(state) || rules_EOI(state)) \
						)
					})
				}) && rules_selector_sequence(
					state,
				) && parser_state_optional(state, rules_space) && parser_state_optional(state, rules_rules_modifier)
		})
	})
}

// Rule separators

// any_rule_separator = {
//       normal_rule_separator
//     | additional_rule_separator
//     | fallback_rule_separator
// }
@(private = "file")
rules_any_rule_separator :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Any_Rule_Separator, proc(state: ^Parser_State) -> bool {
		return(
			rules_normal_rule_separator(state) ||
			rules_additional_rule_separator(state) ||
			rules_fallback_rule_separator(state) \
		)
	})
}

// Relaxed: the space is normally mandatory
//
// normal_rule_separator = @{ space? ~ ";" ~ space? }
@(private = "file")
rules_normal_rule_separator :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Normal_Rule_Separator, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return(
					parser_state_optional(state, rules_space) &&
					parser_state_match_string(state, ";") &&
					parser_state_optional(state, rules_space) \
				)
			})
		})
	})
}

// additional_rule_separator = @{ space? ~ "," ~ space }
@(private = "file")
rules_additional_rule_separator :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Additional_Rule_Separator, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return(
					parser_state_optional(state, rules_space) &&
					parser_state_match_string(state, ",") &&
					rules_space(state) \
				)
			})
		})
	})
}

// NOTE: the specification actually enforces to prefix this with a space,
//        however it could have been already consumed by `rule_sequence`.
//
// fallback_rule_separator = @{ space? ~ "||" ~ space }
@(private = "file")
rules_fallback_rule_separator :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Fallback_Rule_Separator, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return(
					parser_state_optional(state, rules_space) &&
					parser_state_match_string(state, "||") &&
					rules_space(state) \
				)
			})
		})
	})
}

// Rule modifier

// rules_modifier = {
//       comment
//     | rules_modifier_enum ~ ( space ~ comment )?
// }
@(private = "file")
rules_rules_modifier :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Rules_Modifier, proc(state: ^Parser_State) -> bool {
		return rules_comment(state) || parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return(
					rules_rules_modifier_enum(state) &&
					parser_state_optional(state, proc(state: ^Parser_State) -> bool {
						return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
							return rules_space(state) && rules_comment(state)
						})
					}) \
				)
			})
	})
}

// rules_modifier_enum = {
//       rules_modifier_enum_closed
//     | rules_modifier_enum_open
//     | rules_modifier_enum_unknown
// }
@(private = "file")
rules_rules_modifier_enum :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Rules_Modifier_Enum, proc(state: ^Parser_State) -> bool {
		return(
			rules_rules_modifier_enum_closed(state) ||
			rules_rules_modifier_enum_open(state) ||
			rules_rules_modifier_enum_unknown(state) \
		)
	})
}

// rules_modifier_enum_closed = @{ ^"closed" | ^"off" }
@(private = "file")
rules_rules_modifier_enum_closed :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Rules_Modifier_Enum_Closed, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_insensitive(state, "closed") || parser_state_match_insensitive(state, "off")
		})
	})
}

// rules_modifier_enum_open = @{ ^"open" }
@(private = "file")
rules_rules_modifier_enum_open :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Rules_Modifier_Enum_Open, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_insensitive(state, "open")
		})
	})
}

// rules_modifier_enum_unknown = @{ ^"unknown" }
@(private = "file")
rules_rules_modifier_enum_unknown :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Rules_Modifier_Enum_Unknown, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_insensitive(state, "unknown")
		})
	})
}

// Selectors

// selector_sequence = {
//       always_open
//     | wide_range_selectors ~ small_range_selectors?
// }
@(private = "file")
rules_selector_sequence :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Selector_Sequence, proc(state: ^Parser_State) -> bool {
		return rules_always_open(state) || parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return rules_wide_range_selectors(state) && parser_state_optional(state, rules_small_range_selectors)
			})
	})
}

// always_open = @{ "24/7" }
@(private = "file")
rules_always_open :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Always_Open, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_string(state, "24/7")
		})
	})
}

// wide_range_selectors = {
//       comment ~ ":"
//     | // The specified grammar is ambiguous: `year_selector` can contain a
//       // single year which could also be the optional prefix of
//       // `monthday_selector`. In such a case `monthday_selector` will be
//       // favored.
//       monthday_selector ~ week_selector? ~ separator_for_readability?
//     | year_selector? ~ space? ~ monthday_selector? ~ space? ~ week_selector? ~
//       separator_for_readability?
// }
@(private = "file")
rules_wide_range_selectors :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Wide_Range_Selectors, proc(state: ^Parser_State) -> bool {
		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return rules_comment(state) && parser_state_match_string(state, ":")
			}) || parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return(
					rules_monthday_selector(state) &&
					parser_state_optional(state, rules_week_selector) &&
					parser_state_optional(state, rules_separator_for_readability) \
				)
			}) || parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return(
					parser_state_optional(state, rules_year_selector) &&
					parser_state_optional(state, rules_space) &&
					parser_state_optional(state, rules_monthday_selector) &&
					parser_state_optional(state, rules_space) &&
					parser_state_optional(state, rules_week_selector) &&
					parser_state_optional(state, rules_separator_for_readability) \
				)
			})
	})
}

// small_range_selectors = {
//       weekday_selector ~ space ~ time_selector
//     | weekday_selector
//     | time_selector
// }
@(private = "file")
rules_small_range_selectors :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Small_Range_Selectors, proc(state: ^Parser_State) -> bool {
		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return rules_weekday_selector(state) && rules_space(state) && rules_time_selector(state)
			}) || rules_weekday_selector(state) || rules_time_selector(state)
	})
}

// Relaxed: only ":" is normally allowed.
//
// separator_for_readability = _{ " " | ": " | ":" }
@(private = "file")
rules_separator_for_readability :: proc(state: ^Parser_State) -> bool {
	return(
		parser_state_match_string(state, " ") ||
		parser_state_match_string(state, ": ") ||
		parser_state_match_string(state, ":") \
	)
}

// Time selector

// Relaxed: space is not allowed in the specification.
//
// time_selector = { timespan ~ ( "," ~ space? ~ timespan )* }
@(private = "file")
rules_time_selector :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Time_Selector, proc(state: ^Parser_State) -> bool {
		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
			return rules_timespan(state) && parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
					return parser_state_optional(state, proc(state: ^Parser_State) -> bool {
						return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
								return(
									parser_state_match_string(state, ",") &&
									parser_state_optional(state, rules_space) &&
									rules_timespan(state) \
								)
							}) && parser_state_repeat(state, proc(state: ^Parser_State) -> bool {
								return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
									return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
										return(
											parser_state_match_string(state, ",") &&
											parser_state_optional(state, rules_space) &&
											rules_timespan(state) \
										)
									})
								})
							})
					})
				})
		})
	})
}

// Relaxed: spaces are normally not allowed.
//
// timespan = {
//       time ~ space? ~ "-" ~ extended_time ~ space? ~ "/" ~ space? ~ hour_minutes
//     | time ~ space? ~ "-" ~ extended_time ~ space? ~ "/" ~ space? ~ minute
//     | time ~ space? ~ "-" ~ space? ~ extended_time ~ timespan_plus
//     | time ~ space? ~ "-" ~ space? ~ extended_time
//     | time ~ timespan_plus
// }
//
// The last two choices are matched as
// `time ~ ( space? ~ "-" ~ space? ~ extended_time | timespan_plus )`.
@(private = "file")
rules_timespan :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Timespan, proc(state: ^Parser_State) -> bool {
		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return(
					rules_time(state) &&
					parser_state_optional(state, rules_space) &&
					parser_state_match_string(state, "-") &&
					rules_extended_time(state) &&
					parser_state_optional(state, rules_space) &&
					parser_state_match_string(state, "/") &&
					parser_state_optional(state, rules_space) &&
					rules_hour_minutes(state) \
				)
			}) || parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return(
					rules_time(state) &&
					parser_state_optional(state, rules_space) &&
					parser_state_match_string(state, "-") &&
					rules_extended_time(state) &&
					parser_state_optional(state, rules_space) &&
					parser_state_match_string(state, "/") &&
					parser_state_optional(state, rules_space) &&
					rules_minute(state) \
				)
			}) || parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return(
					rules_time(state) &&
					parser_state_optional(state, rules_space) &&
					parser_state_match_string(state, "-") &&
					parser_state_optional(state, rules_space) &&
					rules_extended_time(state) &&
					rules_timespan_plus(state) \
				)
			}) || parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return rules_time(state) && (parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
								return(
									parser_state_optional(state, rules_space) &&
									parser_state_match_string(state, "-") &&
									parser_state_optional(state, rules_space) &&
									rules_extended_time(state) \
								)
							}) || rules_timespan_plus(state))
			})
	})
}

// timespan_plus = @{ "+" }
@(private = "file")
rules_timespan_plus :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Timespan_Plus, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_string(state, "+")
		})
	})
}

// time = {
//       !"24:00" ~ hour_minutes
//     | variable_time
// }
@(private = "file")
rules_time :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Time, proc(state: ^Parser_State) -> bool {
		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return parser_state_lookahead(state, false, proc(state: ^Parser_State) -> bool {
						return parser_state_match_string(state, "24:00")
					}) && rules_hour_minutes(state)
			}) || rules_variable_time(state)
	})
}

// extended_time = {
//       extended_hour_minutes
//     | variable_time
// }
@(private = "file")
rules_extended_time :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Extended_Time, proc(state: ^Parser_State) -> bool {
		return rules_extended_hour_minutes(state) || rules_variable_time(state)
	})
}

// variable_time = {
//       "(" ~ event ~ plus_or_minus ~ hour_minutes ~ ")"
//     | event
// }
@(private = "file")
rules_variable_time :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Variable_Time, proc(state: ^Parser_State) -> bool {
		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return(
					parser_state_match_string(state, "(") &&
					rules_event(state) &&
					rules_plus_or_minus(state) &&
					rules_hour_minutes(state) &&
					parser_state_match_string(state, ")") \
				)
			}) || rules_event(state)
	})
}

// event = { dawn | sunrise | sunset | dusk }
@(private = "file")
rules_event :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Event, proc(state: ^Parser_State) -> bool {
		return rules_dawn(state) || rules_sunrise(state) || rules_sunset(state) || rules_dusk(state)
	})
}

// dawn    = @{ ^"dawn" }
@(private = "file")
rules_dawn :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Dawn, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_insensitive(state, "dawn")
		})
	})
}

// sunrise = @{ ^"sunrise" }
@(private = "file")
rules_sunrise :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Sunrise, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_insensitive(state, "sunrise")
		})
	})
}

// sunset  = @{ ^"sunset" }
@(private = "file")
rules_sunset :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Sunset, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_insensitive(state, "sunset")
		})
	})
}

// dusk    = @{ ^"dusk" }
@(private = "file")
rules_dusk :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Dusk, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_insensitive(state, "dusk")
		})
	})
}

// Weekday selector

// weekday_selector = {
//       holiday_sequence ~ ( ( "," | space ) ~ weekday_sequence )?
//     | weekday_sequence ~ ( ( "," | space ) ~ holiday_sequence )?
// }
@(private = "file")
rules_weekday_selector :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Weekday_Selector, proc(state: ^Parser_State) -> bool {
		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return(
					rules_holiday_sequence(state) &&
					parser_state_optional(state, proc(state: ^Parser_State) -> bool {
						return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
							return(
								(parser_state_match_string(state, ",") || rules_space(state)) &&
								rules_weekday_sequence(state) \
							)
						})
					}) \
				)
			}) || parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return(
					rules_weekday_sequence(state) &&
					parser_state_optional(state, proc(state: ^Parser_State) -> bool {
						return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
							return(
								(parser_state_match_string(state, ",") || rules_space(state)) &&
								rules_holiday_sequence(state) \
							)
						})
					}) \
				)
			})
	})
}

// weekday_sequence = { weekday_range ~ ( "," ~ weekday_range )* }
@(private = "file")
rules_weekday_sequence :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Weekday_Sequence, proc(state: ^Parser_State) -> bool {
		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
			return rules_weekday_range(state) && parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
					return parser_state_optional(state, proc(state: ^Parser_State) -> bool {
						return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
								return parser_state_match_string(state, ",") && rules_weekday_range(state)
							}) && parser_state_repeat(state, proc(state: ^Parser_State) -> bool {
								return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
									return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
										return parser_state_match_string(state, ",") && rules_weekday_range(state)
									})
								})
							})
					})
				})
		})
	})
}

// weekday_range = {
//       wday ~ "[" ~ nth_entry ~ ( "," ~ nth_entry )* ~ "]" ~ day_offset?
//     | wday ~ "-" ~ wday
//     | wday
// }
@(private = "file")
rules_weekday_range :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Weekday_Range, proc(state: ^Parser_State) -> bool {
		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return(
					rules_wday(state) &&
					parser_state_match_string(state, "[") &&
					rules_nth_entry(state) &&
					parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
						return parser_state_optional(state, proc(state: ^Parser_State) -> bool {
							return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
									return parser_state_match_string(state, ",") && rules_nth_entry(state)
								}) && parser_state_repeat(state, proc(state: ^Parser_State) -> bool {
									return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
										return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
											return parser_state_match_string(state, ",") && rules_nth_entry(state)
										})
									})
								})
						})
					}) &&
					parser_state_match_string(state, "]") &&
					parser_state_optional(state, rules_day_offset) \
				)
			}) || parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return rules_wday(state) && parser_state_match_string(state, "-") && rules_wday(state)
			}) || rules_wday(state)
	})
}

// holiday_sequence = { holiday ~ ( "," ~ holiday )* }
@(private = "file")
rules_holiday_sequence :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Holiday_Sequence, proc(state: ^Parser_State) -> bool {
		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
			return rules_holiday(state) && parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
					return parser_state_optional(state, proc(state: ^Parser_State) -> bool {
						return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
								return parser_state_match_string(state, ",") && rules_holiday(state)
							}) && parser_state_repeat(state, proc(state: ^Parser_State) -> bool {
								return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
									return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
										return parser_state_match_string(state, ",") && rules_holiday(state)
									})
								})
							})
					})
				})
		})
	})
}

// holiday = {
//       public_holiday ~ day_offset?
//     | school_holiday
// }
@(private = "file")
rules_holiday :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Holiday, proc(state: ^Parser_State) -> bool {
		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return rules_public_holiday(state) && parser_state_optional(state, rules_day_offset)
			}) || rules_school_holiday(state)
	})
}

// public_holiday = @{ "PH" }
@(private = "file")
rules_public_holiday :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Public_Holiday, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_string(state, "PH")
		})
	})
}

// school_holiday = @{ "SH" }
@(private = "file")
rules_school_holiday :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .School_Holiday, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_string(state, "SH")
		})
	})
}

// nth_entry = {
//       nth ~ "-" ~ nth
//     | nth_minus ~ nth
//     | nth
// }
@(private = "file")
rules_nth_entry :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Nth_Entry, proc(state: ^Parser_State) -> bool {
		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return rules_nth(state) && parser_state_match_string(state, "-") && rules_nth(state)
			}) || parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return rules_nth_minus(state) && rules_nth(state)
			}) || rules_nth(state)
	})
}

// nth = { '1'..'5' }
@(private = "file")
rules_nth :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Nth, proc(state: ^Parser_State) -> bool {
		return parser_state_match_range(state, '1', '5')
	})
}

// nth_minus = { "-" }
@(private = "file")
rules_nth_minus :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Nth_Minus, proc(state: ^Parser_State) -> bool {
		return parser_state_match_string(state, "-")
	})
}

// day_offset = { space ~ plus_or_minus ~ positive_number ~ space ~ "day" ~ "s"? }
@(private = "file")
rules_day_offset :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Day_Offset, proc(state: ^Parser_State) -> bool {
		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
			return(
				rules_space(state) &&
				rules_plus_or_minus(state) &&
				rules_positive_number(state) &&
				rules_space(state) &&
				parser_state_match_string(state, "day") &&
				parser_state_optional(state, proc(state: ^Parser_State) -> bool {
					return parser_state_match_string(state, "s")
				}) \
			)
		})
	})
}

// Week selector

// week_selector = {
//     separator_for_readability? // (relaxed)
//     ~ "week" ~ space? ~ week ~ ( "," ~ week )*
// }
@(private = "file")
rules_week_selector :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Week_Selector, proc(state: ^Parser_State) -> bool {
		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
			return(
				parser_state_optional(state, rules_separator_for_readability) &&
				parser_state_match_string(state, "week") &&
				parser_state_optional(state, rules_space) &&
				rules_week(state) &&
				parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
					return parser_state_optional(state, proc(state: ^Parser_State) -> bool {
						return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
								return parser_state_match_string(state, ",") && rules_week(state)
							}) && parser_state_repeat(state, proc(state: ^Parser_State) -> bool {
								return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
									return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
										return parser_state_match_string(state, ",") && rules_week(state)
									})
								})
							})
					})
				}) \
			)
		})
	})
}

// week = { weeknum ~ ( "-" ~ weeknum ~  ( "/" ~ positive_number )? )? }
@(private = "file")
rules_week :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Week, proc(state: ^Parser_State) -> bool {
		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
			return rules_weeknum(state) && parser_state_optional(state, proc(state: ^Parser_State) -> bool {
					return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
						return(
							parser_state_match_string(state, "-") &&
							rules_weeknum(state) &&
							parser_state_optional(state, proc(state: ^Parser_State) -> bool {
								return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
									return parser_state_match_string(state, "/") && rules_positive_number(state)
								})
							}) \
						)
					})
				})
		})
	})
}

// Month selector

// monthday_selector = { monthday_range ~ ( "," ~ monthday_range )* }
@(private = "file")
rules_monthday_selector :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Monthday_Selector, proc(state: ^Parser_State) -> bool {
		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
			return rules_monthday_range(state) && parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
					return parser_state_optional(state, proc(state: ^Parser_State) -> bool {
						return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
								return parser_state_match_string(state, ",") && rules_monthday_range(state)
							}) && parser_state_repeat(state, proc(state: ^Parser_State) -> bool {
								return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
									return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
										return parser_state_match_string(state, ",") && rules_monthday_range(state)
									})
								})
							})
					})
				})
		})
	})
}

// monthday_range = {
//       date_from ~ date_offset? ~ space? ~ "-" ~ space? ~ date_to ~ date_offset?
//     | date_from ~ date_offset ~ monthday_range_plus?
//     | date_from               ~ monthday_range_plus?
//     | year? ~ month ~ ( "-" ~ month )?
// }
@(private = "file")
rules_monthday_range :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Monthday_Range, proc(state: ^Parser_State) -> bool {
		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return(
					rules_date_from(state) &&
					parser_state_optional(state, rules_date_offset) &&
					parser_state_optional(state, rules_space) &&
					parser_state_match_string(state, "-") &&
					parser_state_optional(state, rules_space) &&
					rules_date_to(state) &&
					parser_state_optional(state, rules_date_offset) \
				)
			}) || parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return(
					rules_date_from(state) &&
					rules_date_offset(state) &&
					parser_state_optional(state, rules_monthday_range_plus) \
				)
			}) || parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return rules_date_from(state) && parser_state_optional(state, rules_monthday_range_plus)
			}) || parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return(
					parser_state_optional(state, rules_year) &&
					rules_month(state) &&
					parser_state_optional(state, proc(state: ^Parser_State) -> bool {
						return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
							return parser_state_match_string(state, "-") && rules_month(state)
						})
					}) \
				)
			})
	})
}

// monthday_range_plus = @{ "+" }
@(private = "file")
rules_monthday_range_plus :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Monthday_Range_Plus, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_string(state, "+")
		})
	})
}

// date_offset = {
//       (plus_or_minus ~ wday) ~ day_offset
//     | (plus_or_minus ~ wday)
//     | day_offset
// }
@(private = "file")
rules_date_offset :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Date_Offset, proc(state: ^Parser_State) -> bool {
		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return rules_plus_or_minus(state) && rules_wday(state) && rules_day_offset(state)
			}) || parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return rules_plus_or_minus(state) && rules_wday(state)
			}) || rules_day_offset(state)
	})
}

// NOTE: In specification space separators are not allowed.
//
// date_from = {
//       year? ~ " "? ~ variable_date
//     | (year ~ " "?)? ~ month ~ " "? ~ daynum
//     | (year ~ " "?)? ~ month ~ " " ~ wday ~ "[" ~ nth_minus? ~ nth ~ "]"
//         ~ !( "," ~ !monthday_range )
// }
//
// The last two choices are matched as
// `(year ~ " "?)? ~ month ~ ( " "? ~ daynum | " " ~ wday ~ ... )`.
@(private = "file")
rules_date_from :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Date_From, proc(state: ^Parser_State) -> bool {
		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return(
					parser_state_optional(state, rules_year) &&
					parser_state_optional(state, proc(state: ^Parser_State) -> bool {
						return parser_state_match_string(state, " ")
					}) &&
					rules_variable_date(state) \
				)
			}) || parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return parser_state_optional(state, proc(state: ^Parser_State) -> bool {
						return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
							return(
								rules_year(state) &&
								parser_state_optional(state, proc(state: ^Parser_State) -> bool {
									return parser_state_match_string(state, " ")
								}) \
							)
						})
					}) && rules_month(state) && (parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
								return parser_state_optional(state, proc(state: ^Parser_State) -> bool {
										return parser_state_match_string(state, " ")
									}) && rules_daynum(state)
							}) || parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
								return(
									parser_state_match_string(state, " ") &&
									rules_wday(state) &&
									parser_state_match_string(state, "[") &&
									parser_state_optional(state, rules_nth_minus) &&
									rules_nth(state) &&
									parser_state_match_string(state, "]") &&
									parser_state_lookahead(state, false, proc(state: ^Parser_State) -> bool {
										return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
											return(
												parser_state_match_string(state, ",") &&
												parser_state_lookahead(state, false, rules_monthday_range) \
											)
										})
									}) \
								)
							}))
			})
	})
}

// date_to = {
//       date_from
//     | daynum
// }
@(private = "file")
rules_date_to :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Date_To, proc(state: ^Parser_State) -> bool {
		return rules_date_from(state) || rules_daynum(state)
	})
}

// variable_date = { ^"easter" }
@(private = "file")
rules_variable_date :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Variable_Date, proc(state: ^Parser_State) -> bool {
		return parser_state_match_insensitive(state, "easter")
	})
}

// Year selector

// year_selector = { year_range ~ ( "," ~ year_range )* }
@(private = "file")
rules_year_selector :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Year_Selector, proc(state: ^Parser_State) -> bool {
		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
			return rules_year_range(state) && parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
					return parser_state_optional(state, proc(state: ^Parser_State) -> bool {
						return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
								return parser_state_match_string(state, ",") && rules_year_range(state)
							}) && parser_state_repeat(state, proc(state: ^Parser_State) -> bool {
								return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
									return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
										return parser_state_match_string(state, ",") && rules_year_range(state)
									})
								})
							})
					})
				})
		})
	})
}

// year_range = {
//     year ~ year_range_plus
//   | year ~ ( "-" ~ year ~ ( "/" ~ positive_number )? )?
// }
//
// The two choices are matched as
// `year ~ ( year_range_plus | ( "-" ~ year ~ ( "/" ~ positive_number )? )? )`.
@(private = "file")
rules_year_range :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Year_Range, proc(state: ^Parser_State) -> bool {
		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
			return(
				rules_year(state) &&
				(rules_year_range_plus(state) || parser_state_optional(state, proc(state: ^Parser_State) -> bool {
							return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
								return(
									parser_state_match_string(state, "-") &&
									rules_year(state) &&
									parser_state_optional(state, proc(state: ^Parser_State) -> bool {
										return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
											return(
												parser_state_match_string(state, "/") &&
												rules_positive_number(state) \
											)
										})
									}) \
								)
							})
						})) \
			)
		})
	})
}

// year_range_plus = @{ "+" }
@(private = "file")
rules_year_range_plus :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Year_Range_Plus, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_string(state, "+")
		})
	})
}

// Basic elements

// plus_or_minus = { plus | minus }
@(private = "file")
rules_plus_or_minus :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Plus_Or_Minus, proc(state: ^Parser_State) -> bool {
		return rules_plus(state) || rules_minus(state)
	})
}

// plus = @{ "+" }
@(private = "file")
rules_plus :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Plus, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_string(state, "+")
		})
	})
}

// minus = @{ "-" }
@(private = "file")
rules_minus :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Minus, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_string(state, "-")
		})
	})
}

// Relaxed: single digits are normaly not allowed
//
// hour = @{
//       '0'..'1' ~ '0'..'9'     // 00 -> 19
//     |      "2" ~ '0'..'3'     // 20 -> 23
//     | '0'..'9' ~ !('0'..'9')  // 0 -> 9 (relaxed)
// }
@(private = "file")
rules_hour :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Hour, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
					return parser_state_match_range(state, '0', '1') && parser_state_match_range(state, '0', '9')
				}) || parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
					return parser_state_match_string(state, "2") && parser_state_match_range(state, '0', '3')
				}) || parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
					return(
						parser_state_match_range(state, '0', '9') &&
						parser_state_lookahead(state, false, proc(state: ^Parser_State) -> bool {
							return parser_state_match_range(state, '0', '9')
						}) \
					)
				})
		})
	})
}

// Relaxed: single digits are normaly not allowed
//
// extended_hour = @{
//      '0'..'3' ~ '0'..'9'  // 00 -> 39
//     |     "4" ~ '0'..'8'  // 40 -> 48
//     | '0'..'9' ~ !('0'..'9')  // 0 -> 9 (relaxed)
// }
@(private = "file")
rules_extended_hour :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Extended_Hour, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
					return parser_state_match_range(state, '0', '3') && parser_state_match_range(state, '0', '9')
				}) || parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
					return parser_state_match_string(state, "4") && parser_state_match_range(state, '0', '8')
				}) || parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
					return(
						parser_state_match_range(state, '0', '9') &&
						parser_state_lookahead(state, false, proc(state: ^Parser_State) -> bool {
							return parser_state_match_range(state, '0', '9')
						}) \
					)
				})
		})
	})
}

// minute = @{ '0'..'5' ~ '0'..'9' }
@(private = "file")
rules_minute :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Minute, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return parser_state_match_range(state, '0', '5') && parser_state_match_range(state, '0', '9')
			})
		})
	})
}

// hour_minutes = { hour ~ ":" ~ minute | "24:00" }
@(private = "file")
rules_hour_minutes :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Hour_Minutes, proc(state: ^Parser_State) -> bool {
		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return rules_hour(state) && parser_state_match_string(state, ":") && rules_minute(state)
			}) || parser_state_match_string(state, "24:00")
	})
}

// extended_hour_minutes = { extended_hour ~ ":" ~ minute }
@(private = "file")
rules_extended_hour_minutes :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Extended_Hour_Minutes, proc(state: ^Parser_State) -> bool {
		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
			return rules_extended_hour(state) && parser_state_match_string(state, ":") && rules_minute(state)
		})
	})
}

// wday = {
//   !event  // avoid ambuiguity between sunday and sunrise
//   ~ sunday | monday | tuesday | wednesday | thursday | friday | saturday
// }
//
// `~` binds tighter than `|`: the lookahead guards `sunday` only.
@(private = "file")
rules_wday :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Wday, proc(state: ^Parser_State) -> bool {
		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return parser_state_lookahead(state, false, rules_event) && rules_sunday(state)
			}) || rules_monday(
				state,
			) || rules_tuesday(state) || rules_wednesday(state) || rules_thursday(state) || rules_friday(state) || rules_saturday(state)
	})
}

// Relaxed : case insensitive
//
// sunday    = @{ ^"Su" }
@(private = "file")
rules_sunday :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Sunday, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_insensitive(state, "Su")
		})
	})
}

// monday    = @{ ^"Mo" }
@(private = "file")
rules_monday :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Monday, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_insensitive(state, "Mo")
		})
	})
}

// tuesday   = @{ ^"Tu" }
@(private = "file")
rules_tuesday :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Tuesday, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_insensitive(state, "Tu")
		})
	})
}

// wednesday = @{ ^"We" }
@(private = "file")
rules_wednesday :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Wednesday, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_insensitive(state, "We")
		})
	})
}

// thursday  = @{ ^"Th" }
@(private = "file")
rules_thursday :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Thursday, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_insensitive(state, "Th")
		})
	})
}

// friday    = @{ ^"Fr" }
@(private = "file")
rules_friday :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Friday, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_insensitive(state, "Fr")
		})
	})
}

// saturday  = @{ ^"Sa" }
@(private = "file")
rules_saturday :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Saturday, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_insensitive(state, "Sa")
		})
	})
}

// Ensures that we are not greedily matching the "hour" component from a timespan
//
// daynum = @{ daynum_digits ~ !(":" ~ minute ~ !(":" ~ minute)) }
@(private = "file")
rules_daynum :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Daynum, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return(
					rules_daynum_digits(state) &&
					parser_state_lookahead(state, false, proc(state: ^Parser_State) -> bool {
						return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
							return(
								parser_state_match_string(state, ":") &&
								rules_minute(state) &&
								parser_state_lookahead(state, false, proc(state: ^Parser_State) -> bool {
									return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
										return parser_state_match_string(state, ":") && rules_minute(state)
									})
								}) \
							)
						})
					}) \
				)
			})
		})
	})
}

// NOTE: In specification, single digit numbers are not allowed, but it seems
//       pretty common.
//
// daynum_digits = {
//       '1'..'2' ~ '0'..'9'  // 10 -> 29
//     |      "3" ~ '0'..'1'  // 30 -> 31
//     |     "0"? ~ '1'..'9'  // 01 -> 09
// }
@(private = "file")
rules_daynum_digits :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Daynum_Digits, proc(state: ^Parser_State) -> bool {
		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return parser_state_match_range(state, '1', '2') && parser_state_match_range(state, '0', '9')
			}) || parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return parser_state_match_string(state, "3") && parser_state_match_range(state, '0', '1')
			}) || parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return parser_state_optional(state, proc(state: ^Parser_State) -> bool {
						return parser_state_match_string(state, "0")
					}) && parser_state_match_range(state, '1', '9')
			})
	})
}

// weeknum = @{
//       '1'..'4' ~ '0'..'9'  // 10 -> 49
//     |      "5" ~ '0'..'3'  // 50 -> 53
//     |     "0"? ~ '1'..'9'  // 01 -> 09
// }
@(private = "file")
rules_weeknum :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Weeknum, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
					return parser_state_match_range(state, '1', '4') && parser_state_match_range(state, '0', '9')
				}) || parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
					return parser_state_match_string(state, "5") && parser_state_match_range(state, '0', '3')
				}) || parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
					return parser_state_optional(state, proc(state: ^Parser_State) -> bool {
							return parser_state_match_string(state, "0")
						}) && parser_state_match_range(state, '1', '9')
				})
		})
	})
}

// month = {
//     january | february | march | april | may | june | july | august | september
//     | october | november | december
// }
@(private = "file")
rules_month :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Month, proc(state: ^Parser_State) -> bool {
		return(
			rules_january(state) ||
			rules_february(state) ||
			rules_march(state) ||
			rules_april(state) ||
			rules_may(state) ||
			rules_june(state) ||
			rules_july(state) ||
			rules_august(state) ||
			rules_september(state) ||
			rules_october(state) ||
			rules_november(state) ||
			rules_december(state) \
		)
	})
}

// january   = @{ ^"Jan" }
@(private = "file")
rules_january :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .January, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_insensitive(state, "Jan")
		})
	})
}

// february  = @{ ^"Feb" }
@(private = "file")
rules_february :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .February, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_insensitive(state, "Feb")
		})
	})
}

// march     = @{ ^"Mar" }
@(private = "file")
rules_march :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .March, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_insensitive(state, "Mar")
		})
	})
}

// april     = @{ ^"Apr" }
@(private = "file")
rules_april :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .April, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_insensitive(state, "Apr")
		})
	})
}

// may       = @{ ^"May" }
@(private = "file")
rules_may :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .May, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_insensitive(state, "May")
		})
	})
}

// june      = @{ ^"Jun" }
@(private = "file")
rules_june :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .June, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_insensitive(state, "Jun")
		})
	})
}

// july      = @{ ^"Jul" }
@(private = "file")
rules_july :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .July, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_insensitive(state, "Jul")
		})
	})
}

// august    = @{ ^"Aug" }
@(private = "file")
rules_august :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .August, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_insensitive(state, "Aug")
		})
	})
}

// september = @{ ^"Sep" }
@(private = "file")
rules_september :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .September, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_insensitive(state, "Sep")
		})
	})
}

// october   = @{ ^"Oct" }
@(private = "file")
rules_october :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .October, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_insensitive(state, "Oct")
		})
	})
}

// november  = @{ ^"Nov" }
@(private = "file")
rules_november :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .November, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_insensitive(state, "Nov")
		})
	})
}

// december  = @{ ^"Dec" }
@(private = "file")
rules_december :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .December, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_match_insensitive(state, "Dec")
		})
	})
}

// year = @{
//           ( "19" ~ ASCII_DIGIT{2} )  // 1900 -> 1999
//     | ( '2'..'9' ~ ASCII_DIGIT{3} )  // 2000 -> 9999
// }
@(private = "file")
rules_year :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Year, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
					return(
						parser_state_match_string(state, "19") &&
						rules_ASCII_DIGIT(state) &&
						rules_ASCII_DIGIT(state) \
					)
				}) || parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
					return(
						parser_state_match_range(state, '2', '9') &&
						rules_ASCII_DIGIT(state) &&
						rules_ASCII_DIGIT(state) &&
						rules_ASCII_DIGIT(state) \
					)
				})
		})
	})
}

// positive_number = @{ "0"* ~ ASCII_NONZERO_DIGIT ~ ASCII_DIGIT{,3} }
@(private = "file")
rules_positive_number :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Positive_Number, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return parser_state_repeat(state, proc(state: ^Parser_State) -> bool {
						return parser_state_match_string(state, "0")
					}) && rules_ASCII_NONZERO_DIGIT(
						state,
					) && parser_state_optional(state, rules_ASCII_DIGIT) && parser_state_optional(state, rules_ASCII_DIGIT) && parser_state_optional(state, rules_ASCII_DIGIT)
			})
		})
	})
}

// comment = { comment_delimiter ~ comment_inner ~ comment_delimiter }
@(private = "file")
rules_comment :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Comment, proc(state: ^Parser_State) -> bool {
		return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
			return rules_comment_delimiter(state) && rules_comment_inner(state) && rules_comment_delimiter(state)
		})
	})
}

// comment_delimiter = _{ "\"" }
@(private = "file")
rules_comment_delimiter :: proc(state: ^Parser_State) -> bool {
	return parser_state_match_string(state, "\"")
}

// comment_inner = @{ comment_character+ }
@(private = "file")
rules_comment_inner :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Comment_Inner, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return rules_comment_character(state) && parser_state_repeat(state, rules_comment_character)
			})
		})
	})
}

// comment_character = @{ !comment_delimiter ~ ANY }
@(private = "file")
rules_comment_character :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .Comment_Character, proc(state: ^Parser_State) -> bool {
		return parser_state_atomic(state, .Atomic, proc(state: ^Parser_State) -> bool {
			return parser_state_sequence(state, proc(state: ^Parser_State) -> bool {
				return parser_state_lookahead(state, false, rules_comment_delimiter) && rules_ANY(state)
			})
		})
	})
}

// space = _{ " " }
@(private = "file")
rules_space :: proc(state: ^Parser_State) -> bool {
	return parser_state_match_string(state, " ")
}

// The grammar's builtin rules

@(private = "file")
rules_ANY :: proc(state: ^Parser_State) -> bool {
	return parser_state_skip(state, 1)
}

@(private = "file")
rules_EOI :: proc(state: ^Parser_State) -> bool {
	return parser_state_rule(state, .EOI, proc(state: ^Parser_State) -> bool {
		return parser_state_end_of_input(state)
	})
}

@(private = "file")
rules_ASCII_DIGIT :: proc(state: ^Parser_State) -> bool {
	return parser_state_match_range(state, '0', '9')
}

@(private = "file")
rules_ASCII_NONZERO_DIGIT :: proc(state: ^Parser_State) -> bool {
	return parser_state_match_range(state, '1', '9')
}

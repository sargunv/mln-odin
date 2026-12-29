#+test
#+private file
package mln_style

@(require) import "core:math" // Darwin only
import "core:strings"
import "core:testing"
import "mln:support/testkit"

@(test)
expression__locale__tests__fraction_digits_take_the_defaults :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		digits, err := fraction_digits_make(nil, nil)
		testing.expect_value(t, err, nil)
		min_, max_ := fraction_digits_resolve(digits, nil)
		testing.expect_value(t, [2]u8{min_, max_}, [2]u8{0, 3})
	}
	{
		digits, err := fraction_digits_make(5, nil)
		testing.expect_value(t, err, nil)
		min_, max_ := fraction_digits_resolve(digits, nil)
		testing.expect_value(t, [2]u8{min_, max_}, [2]u8{5, 5})
	}
	{
		digits, err := fraction_digits_make(nil, 1)
		testing.expect_value(t, err, nil)
		min_, max_ := fraction_digits_resolve(digits, 2)
		testing.expect_value(t, [2]u8{min_, max_}, [2]u8{1, 1})
	}
	{
		_, err := fraction_digits_make(4, 2)
		testing.expect(t, err != nil)
	}
	{
		digits, err := fraction_digits_make(2, 2)
		testing.expect_value(t, err, nil)
		min_, max_ := fraction_digits_resolve(digits, nil)
		testing.expect_value(t, [2]u8{min_, max_}, [2]u8{2, 2})
	}
	{
		digits, err := fraction_digits_make(nil, nil)
		testing.expect_value(t, err, nil)
		min_, max_ := fraction_digits_resolve(digits, 0)
		testing.expect_value(t, [2]u8{min_, max_}, [2]u8{0, 0})
	}
	{
		digits, err := fraction_digits_make(3, nil)
		testing.expect_value(t, err, nil)
		min_, max_ := fraction_digits_resolve(digits, 2)
		testing.expect_value(t, [2]u8{min_, max_}, [2]u8{3, 3})
	}
}

@(test)
expression__locale__tests__currency_codes_are_three_letters :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		code, err := currency_code("")
		testing.expect_value(t, err, nil)
		testing.expect_value(t, code, nil)
	}
	{
		code, err := currency_code("usd")
		defer if c, ok := code.?; ok do delete(c)
		testing.expect_value(t, err, nil)
		testing.expect_value(t, code, Maybe(string)("USD"))
	}
	{
		code, err := currency_code("US$")
		defer if c, ok := code.?; ok do delete(c)
		testing.expect(t, err != nil)
	}
	{
		code, err := currency_code("EURO")
		defer if c, ok := code.?; ok do delete(c)
		testing.expect(t, err != nil)
	}
}

@(test)
port__expression__locale__errors_say_what_is_wrong :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, digits_err := fraction_digits_make(3, 1)
	testing.expect_value(
		t,
		digits_err,
		Maybe(string)("min-fraction-digits must be at most max-fraction-digits, but found 3 and 1 instead."),
	)
	for currency in ([]string{"US$", "EURO", "\u00e91"}) {
		_, err := currency_code(currency)
		message := strings.concatenate({currency, " is not an ISO 4217 currency code"}, context.temp_allocator)
		testing.expect_value(t, err, Maybe(string)(message))
	}
	testing.expect_value(t, MAX_FRACTION_DIGITS, 100)
}

when ODIN_OS == .Darwin {
	// Foundation's text of 12.345 in each unit in American English, and which
	// units it lacks.
	@(test)
	port__expression__locale__units_format_as_foundations :: proc(t: ^testing.T) {
		testkit.begin(t)
		cases := [?]struct {
			unit, text: string,
			ok:         bool,
		} {
			{"acre", "12.345 ac", true},
			{"bit", "12.345 bit", true},
			{"byte", "12.345 byte", true},
			{"celsius", "12.345\u00b0C", true},
			{"centimeter", "12.345 cm", true},
			{"day", "Foundation has no unit day", false},
			{"degree", "12.345 deg", true},
			{"fahrenheit", "12.345\u00b0F", true},
			{"fluid-ounce", "12.345 fl oz", true},
			{"foot", "12.345 ft", true},
			{"gallon", "12.345 gal", true},
			{"gigabit", "12.345 Gb", true},
			{"gigabyte", "12.345 GB", true},
			{"gram", "12.345 g", true},
			{"hectare", "12.345 ha", true},
			{"hour", "12.345 hr", true},
			{"inch", "12.345 in", true},
			{"kilobit", "12.345 kb", true},
			{"kilobyte", "12.345 kB", true},
			{"kilogram", "12.345 kg", true},
			{"kilometer", "12.345 km", true},
			{"liter", "12.345 L", true},
			{"megabit", "12.345 Mb", true},
			{"megabyte", "12.345 MB", true},
			{"meter", "12.345 m", true},
			{"microsecond", "12.345 \u03bcs", true},
			{"mile", "12.345 mi", true},
			{"mile-scandinavian", "12.345 smi", true},
			{"milliliter", "12.345 mL", true},
			{"millimeter", "12.345 mm", true},
			{"millisecond", "12.345 ms", true},
			{"minute", "12.345 min", true},
			{"month", "Foundation has no unit month", false},
			{"nanosecond", "12.345 ns", true},
			{"ounce", "12.345 oz", true},
			{"percent", "12.345%", true},
			{"petabyte", "12.345 PB", true},
			{"pound", "12.345 lb", true},
			{"second", "12.345 sec", true},
			{"stone", "12.345 st", true},
			{"terabit", "12.345 Tb", true},
			{"terabyte", "12.345 TB", true},
			{"week", "Foundation has no unit week", false},
			{"yard", "12.345 yd", true},
			{"year", "Foundation has no unit year", false},
			{"kilometer-per-hour", "12.345 km/h", true},
			{"mile-per-hour", "12.345 mph", true},
			{"meter-per-second", "12.345 m/s", true},
			{"liter-per-kilometer", "12.345 L/km", true},
			{"percent-per-hour", "12.345%/hr", true},
			{"meter-per-day", "Foundation has no unit day", false},
			{"day-per-meter", "Foundation has no unit day", false},
			{"mile-scandinavian-per-hour", "12.345 smi/hr", true},
			{"", "12.345", true},
			{"Meter", "Meter is not a unit that number-format supports", false},
			{"meter-per", "meter-per is not a unit that number-format supports", false},
			{"per-meter", "per-meter is not a unit that number-format supports", false},
			{
				"kilometer-per-hour-per-second",
				"kilometer-per-hour-per-second is not a unit that number-format supports",
				false,
			},
			{"a%sb", "a%sb is not a unit that number-format supports", false},
		}
		for c in cases {
			unit, unit_err := unit_parse(c.unit)
			if message, failed := unit_err.?; failed {
				testing.expectf(t, !c.ok && message == c.text, "%s: %s", c.unit, message)
				continue
			}
			style: Locale_Style = Locale_Style_Decimal{}
			if named, ok := unit.?; ok {
				style = named
			}
			text, err := platform_format_number(12.345, "en-US", style, {})
			defer delete(text)
			testing.expectf(t, (err == nil) == c.ok, "%s: %v", c.unit, err)
			testing.expectf(t, (text if c.ok else err.? or_else "") == c.text, "%s: %s %v", c.unit, text, err)
		}
	}

	@(test)
	port__expression__locale__numbers_format_as_foundations :: proc(t: ^testing.T) {
		testkit.begin(t)
		inf := math.inf_f64(1)
		cases := [?]struct {
			number:        f64,
			tag, currency: string,
			min, max:      Maybe(u8),
			text:          string,
		} {
			{1234567.891, "de-DE", "", nil, nil, "1.234.567,891"},
			{1234567.891, "de-DE", "", 4, nil, "1.234.567,8910"},
			{1234567.891, "de-DE", "", nil, 0, "1.234.568"},
			{1234567.891, "hi-IN", "", 2, 100, "12,34,567.891"},
			{1234567.891, "de-DE", "EUR", nil, nil, "1.234.567,89\u00a0\u20ac"},
			{1234567.891, "de-DE", "JPY", nil, nil, "1.234.568\u00a0\u00a5"},
			{1234567.891, "de-DE", "JPY", 4, nil, "1.234.567,8910\u00a0\u00a5"},
			{12.345, "en-US", "BHD", nil, nil, "BHD\u00a012.345"},
			{-inf, "en-US", "", nil, nil, "-\u221e"},
			{-inf, "en-US", "USD", nil, nil, "-$\u221e"},
			{inf, "en-US", "USD", nil, nil, "$\u221e"},
		}
		for c in cases {
			digits, digits_err := fraction_digits_make(c.min, c.max)
			testing.expect_value(t, digits_err, nil)
			style: Locale_Style = Locale_Style_Decimal{}
			if c.currency != "" {
				style = c.currency
			}
			text, err := platform_format_number(c.number, c.tag, style, digits)
			defer delete(text)
			testing.expectf(t, err == nil && text == c.text, "%v %s %s: %s", c.number, c.tag, c.currency, text)
		}
	}

	// Foundation has no number formatter for some locales: an error, where
	// Foundation itself would crash.
	@(test)
	port__expression__locale__a_locale_without_a_formatter_fails :: proc(t: ^testing.T) {
		testkit.begin(t)
		inf := math.inf_f64(1)
		for style in ([]Locale_Style{Locale_Style_Decimal{}, "USD", Unit{unit = "meter"}}) {
			text, err := platform_format_number(inf, "th-TH-u-nu-thai", style, {})
			defer delete(text)
			if message, failed := err.?; failed {
				testing.expect_value(t, message, "Foundation formatted no string for inf")
			}
		}
	}

	// The default locale is the process's, so its own process sets it.
	@(test)
	port__expression__locale__the_default_locale_is_set_once :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.in_child_run() {
			run, ok := testkit.child_run(t, {"mln_style.port__expression__locale__the_default_locale_is_set_once"})
			if ok {
				testing.expectf(t, run.exited && run.exit_code == 0, "%s", run.output)
			}
			return
		}
		_, overridden := default_locale_override()
		testing.expect(t, !overridden)
		testing.expect_value(t, set_default_locale("sv-SE"), nil)
		testing.expect_value(t, set_default_locale("sv-SE"), nil)
		testing.expect_value(t, set_default_locale("fr-FR"), "The default locale is sv-SE already")
		testing.expect_value(t, default_locale_override() or_else "", "sv-SE")
		for tag in ([]string{"", "xx-ZZ"}) {
			collator, err := locale_collator_make(false, false, tag)
			testing.expect_value(t, err, nil)
			testing.expect_value(t, collator.collator.resolved_locale, "sv-SE")
			locale_collator_destroy(&collator)
		}
	}
}

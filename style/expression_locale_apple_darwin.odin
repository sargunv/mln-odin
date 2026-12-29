package mln_style

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:sync"
import NS "core:sys/darwin/Foundation"
import "mln:support"

// The locale services on Apple platforms: Foundation's, with the system's
// locale data. The default locale is the user's current locale.
//
// Foundation's localized comparison (`compare:options:range:locale:`) has
// neither collation types nor a case-first setting, so a collator honors
// only the `kn` extension, as `NSNumericSearch`: `co` and `kf` have no
// effect, and its resolved locale leaves them out. Its case- and
// diacritic-insensitive options select the strength.
//
// A number formats with Foundation's `NSNumberFormatter`, and a measure with
// its `NSMeasurementFormatter`. The system's ICU, `libicucore`, has the
// number skeletons that Safari's `Intl.NumberFormat` uses, but Apple counts
// its C API as non-public, and App Store Connect refuses a binary that calls
// it. Foundation has no unit for `day`, `week`, `month` and `year`, so
// formatting them fails.
//
// Each use of Foundation drains an autorelease pool of its own
// (`support.autorelease_scope()`): expressions are evaluated on threads that
// have none, and Foundation hands its locales and strings back through one.

// Whether this system's locale data makes collators and formats numbers.
HAS_LOCALE_SERVICES :: true

// A copy of `text`. Strong (+1): the caller releases it.
@(private = "file")
string_from_str :: proc(text: string) -> ^NS.String {
	return NS.String.alloc()->initWithBytes(raw_data(text), NS.UInteger(len(text)), NS.UTF8StringEncoding)
}

// The language of an ICU locale identifier or a language tag. Borrows from
// `identifier`.
@(private = "file")
language_of :: proc(identifier: string) -> string {
	end := strings.index_any(identifier, "_-@")
	return identifier if end < 0 else identifier[:end]
}

// The storage of `available_languages`.
@(private = "file")
available_languages_static: struct {
	once:      sync.Once,
	languages: map[string]struct{}, // Written once, under `once`.
}

// The languages Foundation has locale data for: built once, from
// `support.process_allocator()`, and kept for the rest of the process.
@(private = "file")
available_languages :: proc() -> ^map[string]struct{} {
	sync.once_do(&available_languages_static.once, proc() {
		allocator := support.process_allocator()
		languages := make(map[string]struct{}, allocator)
		support.autorelease_scope()
		identifiers := NS.Locale.availableLocaleIdentifiers()
		for i in 0 ..< identifiers->count() {
			language := language_of((^NS.String)(identifiers->objectAtIndex(i))->odinString())
			if language not_in languages {
				languages[strings.clone(language, allocator)] = {}
			}
		}
		available_languages_static.languages = languages
	})
	return &available_languages_static.languages
}

// The locale a BCP 47 tag names, with its Unicode extensions as keywords,
// unless the tag is empty or its language has no data (nil). Strong (+1):
// the caller releases it.
@(private = "file")
named_locale :: proc(tag: string) -> ^NS.Locale {
	if len(tag) == 0 {
		return nil
	}
	text := string_from_str(tag)
	defer text->release()
	identifier := NS.Locale.canonicalLocaleIdentifierFromString(text)
	locale := NS.Locale.localeWithLocaleIdentifier(identifier)
	if locale->languageCode()->odinString() not_in available_languages() {
		return nil
	}
	return locale->retain()
}

// The locale a BCP 47 tag names, or the default locale when it names none.
// Strong (+1): the caller releases it.
@(private = "file")
resolve_locale :: proc(tag: string) -> ^NS.Locale {
	if locale := named_locale(tag); locale != nil {
		return locale
	}
	if default, ok := default_locale_override(); ok {
		if locale := named_locale(default); locale != nil {
			return locale
		}
	}
	return NS.Locale.currentLocale()->retain()
}

// A locale's language, script and region as a language tag, without its
// keywords, which its identifier may carry after `@` or, since macOS 26, as
// a `-u-` extension. Returns memory from `allocator`.
@(private = "file")
base_tag :: proc(locale: ^NS.Locale, allocator := context.allocator) -> string {
	tag := strings.builder_make(allocator)
	strings.write_string(&tag, locale->languageCode()->odinString())
	if script := locale->scriptCode(); script != nil {
		strings.write_byte(&tag, '-')
		strings.write_string(&tag, script->odinString())
	}
	// `regionCode` needs macOS 13 and iOS 16.
	if region := locale->countryCode(); region != nil {
		strings.write_byte(&tag, '-')
		strings.write_string(&tag, region->odinString())
	}
	return strings.to_string(tag)
}

// A Foundation collator: a locale without keywords and the comparison's
// options. `Locale_Collator.collator` shares it. Crosses threads.
@(private)
Platform_Collator :: struct {
	using arc:       support.Arc,
	locale:          ^NS.Locale, // Strong (+1).
	options:         NS.StringCompareOptions,
	resolved_locale: string, // Owned by `arc.allocator`.
}

// A collator for `tag` at `sensitivity`. Never fails here, but it does where
// there is no Foundation. Returns memory from `allocator`, which must be that
// of the block it goes into; free it with `platform_collator_destroy`.
@(private)
platform_collator_make :: proc(
	tag: string,
	sensitivity: Sensitivity,
	allocator := context.allocator,
) -> (
	collator: Platform_Collator,
	err: Maybe(string),
) {
	language: string
	locale: ^NS.Locale
	{
		support.autorelease_scope()
		resolved := resolve_locale(tag)
		defer resolved->release()
		language = base_tag(resolved, context.temp_allocator)
		identifier := string_from_str(language)
		defer identifier->release()
		locale = NS.Locale.localeWithLocaleIdentifier(identifier)->retain()
	}

	keywords := collation_keywords_parse(tag, context.temp_allocator)
	defer collation_keywords_destroy(&keywords)
	numeric := keywords.numeric
	options: NS.StringCompareOptions
	if !sensitivity.case_ {
		options += {.CaseInsensitiveSearch}
	}
	if !sensitivity.diacritics {
		options += {.DiacriticInsensitiveSearch}
	}
	if numeric == true {
		options += {.NumericSearch}
	}
	honored := Collation_Keywords {
		numeric = numeric,
	}
	return Platform_Collator {
			arc = {allocator = allocator},
			locale = locale,
			options = options,
			resolved_locale = collation_keywords_append_to(&honored, language, allocator),
		},
		nil
}

@(private)
platform_collator_compare :: proc(self: ^Platform_Collator, lhs, rhs: string) -> slice.Ordering {
	support.autorelease_scope()
	left := string_from_str(lhs)
	defer left->release()
	right := string_from_str(rhs)
	defer right->release()
	result := left->compare(right, self.options, {0, left->length()}, NS.id(self.locale))
	switch result {
	case .OrderedAscending:
		return .Less
	case .OrderedSame:
		return .Equal
	case .OrderedDescending:
		return .Greater
	}
	return {}
}

// Releases `locale` and frees `resolved_locale`.
@(private)
platform_collator_destroy :: proc(self: ^Platform_Collator) {
	self.locale->release()
	delete(self.resolved_locale, self.allocator)
}

// The Foundation unit that an ECMA-402 simple unit names. Foundation has no
// unit for the calendar durations `day`, `week`, `month` and `year`.
// Strong (+1): the caller releases it. The error text lives in temp memory.
@(private = "file")
foundation_unit :: proc(unit: string) -> (measured: ^NS.Unit, err: Maybe(string)) {
	switch unit {
	case "acre":
		measured = NS.UnitArea.acres()
	case "hectare":
		measured = NS.UnitArea.hectares()
	case "bit":
		measured = NS.UnitInformationStorage.bits()
	case "byte":
		measured = NS.UnitInformationStorage.bytes()
	case "kilobit":
		measured = NS.UnitInformationStorage.kilobits()
	case "kilobyte":
		measured = NS.UnitInformationStorage.kilobytes()
	case "megabit":
		measured = NS.UnitInformationStorage.megabits()
	case "megabyte":
		measured = NS.UnitInformationStorage.megabytes()
	case "gigabit":
		measured = NS.UnitInformationStorage.gigabits()
	case "gigabyte":
		measured = NS.UnitInformationStorage.gigabytes()
	case "terabit":
		measured = NS.UnitInformationStorage.terabits()
	case "terabyte":
		measured = NS.UnitInformationStorage.terabytes()
	case "petabyte":
		measured = NS.UnitInformationStorage.petabytes()
	case "celsius":
		measured = NS.UnitTemperature.celsius()
	case "fahrenheit":
		measured = NS.UnitTemperature.fahrenheit()
	case "millimeter":
		measured = NS.UnitLength.millimeters()
	case "centimeter":
		measured = NS.UnitLength.centimeters()
	case "meter":
		measured = NS.UnitLength.meters()
	case "kilometer":
		measured = NS.UnitLength.kilometers()
	case "inch":
		measured = NS.UnitLength.inches()
	case "foot":
		measured = NS.UnitLength.feet()
	case "yard":
		measured = NS.UnitLength.yards()
	case "mile":
		measured = NS.UnitLength.miles()
	case "mile-scandinavian":
		measured = NS.UnitLength.scandinavianMiles()
	case "nanosecond":
		measured = NS.UnitDuration.nanoseconds()
	case "microsecond":
		measured = NS.UnitDuration.microseconds()
	case "millisecond":
		measured = NS.UnitDuration.milliseconds()
	case "second":
		measured = NS.UnitDuration.seconds()
	case "minute":
		measured = NS.UnitDuration.minutes()
	case "hour":
		measured = NS.UnitDuration.hours()
	case "degree":
		measured = NS.UnitAngle.degrees()
	case "fluid-ounce":
		measured = NS.UnitVolume.fluidOunces()
	case "gallon":
		measured = NS.UnitVolume.gallons()
	case "liter":
		measured = NS.UnitVolume.liters()
	case "milliliter":
		measured = NS.UnitVolume.milliliters()
	case "gram":
		measured = NS.UnitMass.grams()
	case "kilogram":
		measured = NS.UnitMass.kilograms()
	case "ounce":
		measured = NS.UnitMass.ounces()
	case "pound":
		measured = NS.UnitMass.poundsMass()
	case "stone":
		measured = NS.UnitMass.stones()
	case:
		return nil, fmt.tprintf("Foundation has no unit %s", unit)
	}
	return measured->retain(), nil
}

// The Foundation unit of a compound unit, for the ones Foundation has; nil
// for the others. Strong (+1): the caller releases it.
@(private = "file")
foundation_compound_unit :: proc(unit, per: string) -> ^NS.Unit {
	speed: ^NS.UnitSpeed
	switch {
	case unit == "kilometer" && per == "hour":
		speed = NS.UnitSpeed.kilometersPerHour()
	case unit == "mile" && per == "hour":
		speed = NS.UnitSpeed.milesPerHour()
	case unit == "meter" && per == "second":
		speed = NS.UnitSpeed.metersPerSecond()
	case:
		return nil
	}
	return speed->retain()
}

// A number formatter of a style, with the fraction digit limits and, for
// currency, the currency, whose fraction digits Foundation gives.
// Strong (+1): the caller releases it.
@(private = "file")
number_formatter :: proc(
	locale: ^NS.Locale,
	style: NS.NumberFormatterStyle,
	currency: Maybe(string),
	digits: Fraction_Digits,
) -> ^NS.NumberFormatter {
	formatter := NS.NumberFormatter.alloc()->init()
	formatter->setLocale(locale)
	formatter->setNumberStyle(style)
	currency_digits: Maybe(u8)
	if code, ok := currency.?; ok {
		text := string_from_str(code)
		defer text->release()
		formatter->setCurrencyCode(text)
		currency_digits = support.try_int_cast(u8, formatter->maximumFractionDigits()) or_else 2
	}
	min_, max_ := fraction_digits_resolve(digits, currency_digits)
	formatter->setMinimumFractionDigits(NS.UInteger(min_))
	formatter->setMaximumFractionDigits(NS.UInteger(max_))
	return formatter
}

// The error of a number that Foundation formats as nil. The text lives in temp
// memory.
@(private = "file")
formatted_no_string :: proc(number: f64) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "Foundation formatted no string for ")
	support.write_rust_display_f64(&b, number)
	return strings.to_string(b)
}

// `number` as `formatter` writes it. Returns memory from `allocator`; the
// error text lives in temp memory.
@(private = "file")
format_with :: proc(
	formatter: ^NS.NumberFormatter,
	number: f64,
	allocator := context.allocator,
) -> (
	text: string,
	err: Maybe(string),
) {
	// Foundation writes an infinity without the pattern's affixes, such as
	// a currency symbol, which ICU keeps.
	if math.is_inf(number) {
		prefix, suffix: ^NS.String
		if number > 0 {
			prefix, suffix = formatter->positivePrefix(), formatter->positiveSuffix()
		} else {
			prefix, suffix = formatter->negativePrefix(), formatter->negativeSuffix()
		}
		if prefix == nil || suffix == nil {
			// Foundation has no number formatter for the locale, such as
			// `th-TH-u-nu-thai`.
			return "", formatted_no_string(number)
		}
		return strings.concatenate({prefix->odinString(), "∞", suffix->odinString()}, allocator), nil
	}
	formatted := formatter->stringFromNumber(NS.Number.numberWithF64(number))
	if formatted == nil {
		return "", formatted_no_string(number)
	}
	return strings.clone(formatted->odinString(), allocator), nil
}

// A measurement formatter with the short unit names that ICU's default unit
// width gives, which Foundation calls medium, and that keeps the unit.
// Strong (+1): the caller releases it.
@(private = "file")
measurement_formatter :: proc(locale: ^NS.Locale, digits: Fraction_Digits) -> ^NS.MeasurementFormatter {
	formatter := NS.MeasurementFormatter.alloc()->init()
	formatter->setLocale(locale)
	formatter->setUnitOptions({.ProvidedUnit})
	formatter->setUnitStyle(.Medium)
	numbers := number_formatter(locale, .DecimalStyle, nil, digits)
	defer numbers->release()
	formatter->setNumberFormatter(numbers)
	return formatter
}

// Formats a measure. A compound unit that Foundation has no unit for formats
// as its numerator, a slash and its denominator's symbol, near CLDR's short
// pattern for a unit per another in most locales. Foundation's localized
// name of a unit alone is a long form, such as `hours`.
//
// Returns memory from `allocator`; the error text lives in temp memory.
@(private = "file")
format_unit :: proc(
	number: f64,
	locale: ^NS.Locale,
	unit: Unit,
	digits: Fraction_Digits,
	allocator := context.allocator,
) -> (
	text: string,
	err: Maybe(string),
) {
	formatter := measurement_formatter(locale, digits)
	defer formatter->release()
	compound: ^NS.Unit
	if denominator, ok := unit.per.?; ok {
		compound = foundation_compound_unit(unit.unit, denominator)
	}
	defer compound->release()
	per := unit.per if compound == nil else nil
	// The numerator's text is an intermediate of a compound unit's.
	numerator_allocator := allocator if per == nil else context.temp_allocator
	numerator: string
	if unit.unit == "percent" {
		// ICU's `percent` stem doesn't scale the number, and the percent style
		// multiplies it by 100 unless told otherwise.
		percent := number_formatter(locale, .PercentStyle, nil, digits)
		defer percent->release()
		percent->setMultiplier(NS.Number.numberWithI32(1))
		numerator = format_with(percent, number, numerator_allocator) or_return
	} else {
		measured := compound->retain()
		if measured == nil {
			measured = foundation_unit(unit.unit) or_return
		}
		defer measured->release()
		if formatter->numberFormatter()->positivePrefix() == nil {
			// Foundation has no number formatter for the locale, as above, and
			// its unit formatter would crash the process.
			return "", formatted_no_string(number)
		}
		measurement := NS.Measurement.alloc()->initWithDoubleValue(number, NS.id(measured))
		defer measurement->release()
		formatted := formatter->stringFromMeasurement(measurement)
		if formatted == nil {
			return "", formatted_no_string(number)
		}
		numerator = strings.clone(formatted->odinString(), numerator_allocator)
	}
	denominator, has_denominator := per.?
	if !has_denominator {
		return numerator, nil
	}
	per_unit := foundation_unit(denominator) or_return
	defer per_unit->release()
	return strings.concatenate({numerator, "/", per_unit->symbol()->odinString()}, allocator), nil
}

// Formats with Foundation's number and measurement formatters, which use the
// system's locale data. Returns memory from `allocator`; the error text
// lives in temp memory.
@(private)
platform_format_number :: proc(
	number: f64,
	tag: string,
	style: Locale_Style,
	digits: Fraction_Digits,
	allocator := context.allocator,
) -> (
	text: string,
	err: Maybe(string),
) {
	support.autorelease_scope()
	locale := resolve_locale(tag)
	defer locale->release()
	switch value in style {
	case Locale_Style_Decimal:
		formatter := number_formatter(locale, .DecimalStyle, nil, digits)
		defer formatter->release()
		return format_with(formatter, number, allocator)
	case string:
		formatter := number_formatter(locale, .CurrencyStyle, value, digits)
		defer formatter->release()
		return format_with(formatter, number, allocator)
	case Unit:
		return format_unit(number, locale, value, digits, allocator)
	}
	return {}, nil
}

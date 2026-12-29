#+build linux:android
package mln_style

import "core:slice"
import "core:strings"
import "core:sync"
import "core:sys/android"

import "mln:support"
import "mln:sys/jni"

// The locale services on Android: the framework's ICU (`android.icu`), with the
// system's locale data, through JNI in the app's Java VM. The default locale is
// the app's (`ULocale.getDefault()`).
//
// The Java VM is `jni.java_vm`'s. Without one, a collator or number format
// fails. Each thread that evaluates an expression attaches to the VM and stays
// attached.
//
// A collator honors `co`, `kf` and `kn`, though `co` only when ICU has that
// collation type for the language. Its resolved locale is the language tag it was
// asked for.
//
// A number formats with `NumberFormatter` from API level 30. On 29 it formats
// with `NumberFormat`, and a unit with `MeasureFormat` in its short width over
// that, which has no `petabyte` and no percentage per another unit. A unit the
// system's ICU lacks fails to format.

// Whether this system's locale data makes collators and formats numbers.
HAS_LOCALE_SERVICES :: true

// The first API level with `android.icu.number.NumberFormatter`.
@(private = "file")
NUMBER_FORMATTER_LEVEL :: 30

// Why a call into Android's ICU failed.
@(private)
Failure :: union #shared_nil {
	jni.Error,
	Unsupported,
}

// What this system's ICU can't do.
@(private)
Unsupported :: enum {
	None,
	// It lacks a unit.
	Unit,
}

// The error of a service without a Java VM.
@(private = "file")
NO_JAVA_VM :: "Locale services need Android initialization"

// The words for `failure`, of a number in `style`. Clears the Java exception. In
// temp memory.
@(private = "file", require_results)
failure_text :: proc(env: jni.Env, failure: Failure, style: Locale_Style = Locale_Style_Decimal{}) -> string {
	if _, unsupported := failure.(Unsupported); unsupported {
		text := strings.builder_make(context.temp_allocator)
		if unit, ok := style.(Unit); ok {
			unit_format(&text, &unit)
		}
		strings.write_string(&text, " can't be formatted on this platform")
		return strings.to_string(text)
	}
	return jni.error_text(env, failure.(jni.Error) or_else .None)
}

@(private = "file", require_results)
for_language_tag :: proc(env: jni.Env, tag: string) -> (locale: jni.Object, err: jni.Error) {
	text := jni.new_string(env, tag) or_return
	return jni.call_static(
		env,
		"android/icu/util/ULocale",
		"forLanguageTag",
		"(Ljava/lang/String;)Landroid/icu/util/ULocale;",
		{l = text},
	)
}

// The text that `method` of `object` returns, in temp memory.
@(private = "file", require_results)
text_of :: proc(env: jni.Env, object: jni.Object, method: cstring) -> (text: string, err: jni.Error) {
	result := jni.call_object(env, object, method, "()Ljava/lang/String;") or_return
	return jni.string_text(env, result, context.temp_allocator)
}

// The languages the system's ICU has locale data for.
@(private = "file")
available_languages: struct {
	mutex: sync.Mutex,
	// guarded by mutex. Its keys are from `support.process_allocator()`; nil until
	// they were read.
	names: map[string]struct{},
}

// Whether the system's ICU has locale data for `language`.
@(private = "file", require_results)
is_available :: proc(env: jni.Env, language: string) -> (available: bool, err: jni.Error) {
	languages := &available_languages
	sync.guard(&languages.mutex)
	if languages.names == nil {
		languages.names = read_available_languages(env) or_return
	}
	return language in languages.names, nil
}

// Returns memory from `support.process_allocator()`.
@(private = "file", require_results)
read_available_languages :: proc(env: jni.Env) -> (names: map[string]struct{}, err: jni.Error) {
	locales := jni.call_static(
		env,
		"android/icu/util/ULocale",
		"getAvailableLocales",
		"()[Landroid/icu/util/ULocale;",
	) or_return
	if locales == nil {
		return nil, .Null
	}
	allocator := support.process_allocator()
	names = make(map[string]struct{}, allocator)
	for index in 0 ..< env->GetArrayLength(locales) {
		if err = jni.frame_begin(env); err != nil {
			break
		}
		defer jni.frame_end(env)
		language: string
		if language, err = text_of(env, env->GetObjectArrayElement(locales, index), "getLanguage"); err != nil {
			break
		}
		if language not_in names {
			names[strings.clone(language, allocator)] = {}
		}
	}
	if err != nil {
		for name in names {
			delete(name, allocator)
		}
		delete(names)
		return nil, err
	}
	return names, nil
}

// The locale a BCP 47 tag names, with its Unicode extensions, or nil when the
// tag is empty or malformed or its language has no data.
@(private = "file", require_results)
named_locale :: proc(env: jni.Env, tag: string) -> (locale: jni.Object, err: jni.Error) {
	if tag == "" {
		return nil, nil
	}
	named := for_language_tag(env, tag) or_return
	language := text_of(env, named, "getLanguage") or_return
	if language == "" || !(is_available(env, language) or_return) {
		return nil, nil
	}
	return named, nil
}

// The locale a BCP 47 tag names, or the default locale when it names none.
@(private = "file", require_results)
resolve_locale :: proc(env: jni.Env, tag: string) -> (locale: jni.Object, err: jni.Error) {
	locale = named_locale(env, tag) or_return
	if locale != nil {
		return locale, nil
	}
	if default, ok := default_locale_override(); ok {
		locale = named_locale(env, default) or_return
		if locale != nil {
			return locale, nil
		}
	}
	return jni.call_static(env, "android/icu/util/ULocale", "getDefault", "()Landroid/icu/util/ULocale;")
}

// A locale's language, script and region as a language tag, without its
// keywords, in temp memory.
@(private = "file", require_results)
base_tag :: proc(env: jni.Env, locale: jni.Object) -> (tag: string, err: jni.Error) {
	name := jni.call_object(env, locale, "getBaseName", "()Ljava/lang/String;") or_return
	base := jni.new_object(env, "android/icu/util/ULocale", "(Ljava/lang/String;)V", {l = name}) or_return
	return text_of(env, base, "toLanguageTag")
}

// Whether ICU has the collation type that `locale` requests (its `collation`
// keyword, by ICU's name, such as `phonebook` for `phonebk`) for its language.
@(private = "file", require_results)
has_collation_type :: proc(env: jni.Env, locale: jni.Object) -> (has: bool, err: jni.Error) {
	keyword := jni.new_string(env, "collation") or_return
	value := jni.call_object(
		env,
		locale,
		"getKeywordValue",
		"(Ljava/lang/String;)Ljava/lang/String;",
		{l = keyword},
	) or_return
	if value == nil {
		return false, nil
	}
	requested := jni.string_text(env, value, context.temp_allocator) or_return
	values := jni.call_static(
		env,
		"android/icu/text/Collator",
		"getKeywordValuesForLocale",
		"(Ljava/lang/String;Landroid/icu/util/ULocale;Z)[Ljava/lang/String;",
		{l = keyword},
		{l = locale},
		{z = android.JNI_FALSE},
	) or_return
	if values == nil {
		return false, .Null
	}
	for index in 0 ..< env->GetArrayLength(values) {
		element := env->GetObjectArrayElement(values, index)
		available := jni.string_text(env, element, context.temp_allocator) or_return
		if available == requested {
			return true, nil
		}
		env->DeleteLocalRef(element)
	}
	return false, nil
}

// An ICU collator, frozen so that threads can share it. Case without diacritics
// is primary strength with the case level on. `Locale_Collator.collator` shares
// it. Crosses threads.
@(private)
Platform_Collator :: struct {
	using arc:       support.Arc,
	collator:        jni.Object, // Owned: a global reference.
	resolved_locale: string, // Owned by `arc.allocator`.
}

// A collator for `tag` at `sensitivity`. Fails without a Java VM, or when Java
// throws; the error text lives in temp memory. Returns memory from `allocator`,
// which must be that of the block it goes into; free it with
// `platform_collator_destroy`.
@(private)
platform_collator_make :: proc(
	tag: string,
	sensitivity: Sensitivity,
	allocator := context.allocator,
) -> (
	collator: Platform_Collator,
	err: Maybe(string),
) {
	env, attach_err := jni.begin()
	if attach_err != nil {
		return {}, NO_JAVA_VM
	}
	defer jni.end(env)
	object, resolved, failure := make_collator(env, tag, sensitivity)
	if failure != nil {
		return {}, failure_text(env, failure)
	}
	return {arc = {allocator = allocator}, collator = object, resolved_locale = strings.clone(resolved, allocator)},
		nil
}

// A collator, as a global reference that the caller owns, and its resolved locale,
// in temp memory.
@(private = "file", require_results)
make_collator :: proc(
	env: jni.Env,
	tag: string,
	sensitivity: Sensitivity,
) -> (
	collator: jni.Object,
	resolved: string,
	err: jni.Error,
) {
	base := base_tag(env, resolve_locale(env, tag) or_return) or_return
	keywords := collation_keywords_parse(tag, context.temp_allocator)
	locale := for_language_tag(env, collation_keywords_append_to(&keywords, base, context.temp_allocator)) or_return
	if !(has_collation_type(env, locale) or_return) {
		keywords.collation = nil
	}

	object := jni.call_static(
		env,
		"android/icu/text/Collator",
		"getInstance",
		"(Landroid/icu/util/ULocale;)Landroid/icu/text/Collator;",
		{l = locale},
	) or_return
	// Collator's PRIMARY, SECONDARY and TERTIARY.
	strength := i32(0)
	if sensitivity.diacritics {
		strength = 2 if sensitivity.case_ else 1
	}
	jni.call_void(env, object, "setStrength", "(I)V", {i = strength}) or_return
	if sensitivity.case_ &&
	   !sensitivity.diacritics &&
	   (jni.is_instance_of(env, object, "android/icu/text/RuleBasedCollator") or_return) {
		jni.call_void(env, object, "setCaseLevel", "(Z)V", {z = android.JNI_TRUE}) or_return
	}
	object = jni.call_object(env, object, "freeze", "()Landroid/icu/text/Collator;") or_return
	collator = jni.retain(env, object) or_return
	return collator, collation_keywords_append_to(&keywords, base, context.temp_allocator), nil
}

@(private)
platform_collator_compare :: proc(self: ^Platform_Collator, lhs, rhs: string) -> slice.Ordering {
	compare :: proc(env: jni.Env, collator: jni.Object, lhs, rhs: string) -> (order: i32, err: jni.Error) {
		return jni.call_int(
			env,
			collator,
			"compare",
			"(Ljava/lang/String;Ljava/lang/String;)I",
			{l = jni.new_string(env, lhs) or_return},
			{l = jni.new_string(env, rhs) or_return},
		)
	}
	env, attach_err := jni.begin()
	if attach_err != nil {
		return .Equal
	}
	defer jni.end(env)
	// Only a JNI failure, such as running out of memory, fails this.
	order, err := compare(env, self.collator, lhs, rhs)
	return slice.cmp(order, 0) if err == nil else .Equal
}

@(private)
platform_collator_destroy :: proc(self: ^Platform_Collator) {
	jni.release(self.collator)
	delete(self.resolved_locale, self.allocator)
}

// The `MeasureUnit` constant of a simple unit, such as `FLUID_OUNCE` for
// `fluid-ounce`; `.Unit` when the system's ICU lacks it.
@(private = "file", require_results)
measure_unit :: proc(env: jni.Env, simple: string) -> (unit: jni.Object, failure: Failure) {
	upper := strings.to_upper(simple, context.temp_allocator)
	underscored, _ := strings.replace_all(upper, "-", "_", context.temp_allocator)
	name := strings.clone_to_cstring(underscored, context.temp_allocator)
	// The durations of a day and longer, and of a second to an hour, are
	// `TimeUnit`s.
	type: cstring = "Landroid/icu/util/MeasureUnit;"
	switch simple {
	case "day", "hour", "minute", "month", "second", "week", "year":
		type = "Landroid/icu/util/TimeUnit;"
	}
	err: jni.Error
	unit, err = jni.static_field(env, "android/icu/util/MeasureUnit", name, type)
	if err != nil || unit == nil {
		env->ExceptionClear()
		return nil, .Unit
	}
	return unit, nil
}

@(private = "file", require_results)
currency_of :: proc(env: jni.Env, code: string) -> (currency: jni.Object, err: jni.Error) {
	return jni.call_static(
		env,
		"android/icu/util/Currency",
		"getInstance",
		"(Ljava/lang/String;)Landroid/icu/util/Currency;",
		{l = jni.new_string(env, code) or_return},
	)
}

// The currency's ISO 4217 fraction digits.
@(private = "file", require_results)
currency_digits_of :: proc(env: jni.Env, currency: jni.Object) -> (digits: u8, err: jni.Error) {
	count := jni.call_int(env, currency, "getDefaultFractionDigits", "()I") or_return
	return u8(count) if 0 <= count && count <= i32(max(u8)) else 2, nil
}

// `formatter` with its unit, or the unit it's per, set by `setter`.
@(private = "file", require_results)
with_unit :: proc(
	env: jni.Env,
	formatter: jni.Object,
	setter: cstring,
	unit: jni.Object,
) -> (
	result: jni.Object,
	err: jni.Error,
) {
	return jni.call_object(
		env,
		formatter,
		setter,
		"(Landroid/icu/util/MeasureUnit;)Landroid/icu/number/NumberFormatterSettings;",
		{l = unit},
	)
}

// What a cached formatter formats with: the resolved locale, as a language tag,
// and the style and fraction limits.
@(private = "file")
Formatter_Key :: struct {
	locale:   string, // Owned.
	currency: string, // Owned. "" for none.
	unit:     Maybe(Unit),
	digits:   Fraction_Digits,
}

// How many formatters `formatter_for` keeps. A style has few number formats, each
// of which formats many numbers.
@(private = "file")
CACHED_FORMATTERS :: 16

// A number formatter for a locale, style and fraction limits. Crosses threads.
@(private)
Formatter :: struct {
	using arc:   support.Arc,
	// Held while `format` formats, unless it is a `LocalizedNumberFormatter`:
	// the others aren't thread-safe.
	mutex:       sync.Mutex,
	// Owned: a global reference to a `LocalizedNumberFormatter` (API level 30),
	// which is immutable and thread-safe, or a `NumberFormat`, or a `MeasureFormat`
	// over one.
	format:      jni.Object,
	thread_safe: bool,
	// Of a `MeasureFormat`, else nil: the unit, and the one it's per or nil. Owned:
	// global references.
	unit, per:   jni.Object,
}

@(private = "file")
formatter_destroy :: proc(self: ^Formatter) {
	jni.release(self.format)
	jni.release(self.unit)
	jni.release(self.per)
}

// The last formatters made, the newest first.
@(private = "file")
formatters: struct {
	mutex:   sync.Mutex,
	// guarded by mutex. Owned, with their keys, from `support.process_allocator()`;
	// each formatter Strong.
	entries: [CACHED_FORMATTERS]struct {
		key:       Formatter_Key,
		formatter: ^Formatter,
	},
}

// The formatter for the locale, style and fraction limits: a strong reference.
// The last ones made are kept: making one takes far longer than formatting a
// number, and ICU compiles a `NumberFormatter` only once it has formatted a few.
@(private = "file", require_results)
formatter_for :: proc(
	env: jni.Env,
	locale: jni.Object,
	style: Locale_Style,
	digits: Fraction_Digits,
) -> (
	formatter: ^Formatter,
	failure: Failure,
) {
	cache := &formatters
	key := Formatter_Key {
		locale   = text_of(env, locale, "toLanguageTag") or_return,
		currency = style.(string) or_else "",
		digits   = digits,
	}
	#partial switch value in style {
	case Unit:
		key.unit = value
	}
	allocator := support.process_allocator()
	{
		sync.guard(&cache.mutex)
		for &entry in cache.entries {
			if entry.formatter != nil && entry.key == key {
				return support.arc_clone(entry.formatter), nil
			}
		}
	}

	if android.android_get_device_api_level() >= NUMBER_FORMATTER_LEVEL {
		formatter = number_formatter_create(env, locale, style, digits, allocator) or_return
	} else {
		formatter = number_format_create(env, locale, style, digits, allocator) or_return
	}
	key.locale = strings.clone(key.locale, allocator)
	key.currency = strings.clone(key.currency, allocator)
	sync.mutex_lock(&cache.mutex)
	oldest := cache.entries[CACHED_FORMATTERS - 1]
	copy(cache.entries[1:], cache.entries[:CACHED_FORMATTERS - 1])
	cache.entries[0] = {key, support.arc_clone(formatter)}
	sync.mutex_unlock(&cache.mutex)
	if oldest.formatter != nil {
		delete(oldest.key.locale, allocator)
		delete(oldest.key.currency, allocator)
		support.arc_release(oldest.formatter)
	}
	return formatter, nil
}

// A `LocalizedNumberFormatter`, whose units take their short width by default: a
// strong reference to memory from `allocator`.
@(private, require_results)
number_formatter_create :: proc(
	env: jni.Env,
	locale: jni.Object,
	style: Locale_Style,
	digits: Fraction_Digits,
	allocator := context.allocator,
) -> (
	formatter: ^Formatter,
	failure: Failure,
) {
	object := jni.call_static(
		env,
		"android/icu/number/NumberFormatter",
		"withLocale",
		"(Landroid/icu/util/ULocale;)Landroid/icu/number/LocalizedNumberFormatter;",
		{l = locale},
	) or_return
	currency_digits: Maybe(u8)
	switch value in style {
	case Locale_Style_Decimal:
	case string:
		currency := currency_of(env, value) or_return
		object = with_unit(env, object, "unit", currency) or_return
		currency_digits = currency_digits_of(env, currency) or_return
	case Unit:
		// As in Intl, a number in percent is already a percentage, which ICU's
		// percent unit doesn't multiply.
		simple := measure_unit(env, value.unit) or_return
		object = with_unit(env, object, "unit", simple) or_return
		if per, ok := value.per.?; ok {
			object = with_unit(env, object, "perUnit", measure_unit(env, per) or_return) or_return
		}
	}

	lower, upper := fraction_digits_resolve(digits, currency_digits)
	precision := jni.call_static(
		env,
		"android/icu/number/Precision",
		"minMaxFraction",
		"(II)Landroid/icu/number/FractionPrecision;",
		{i = i32(lower)},
		{i = i32(upper)},
	) or_return
	object = jni.call_object(
		env,
		object,
		"precision",
		"(Landroid/icu/number/Precision;)Landroid/icu/number/NumberFormatterSettings;",
		{l = precision},
	) or_return
	half_even := jni.static_field(env, "java/math/RoundingMode", "HALF_EVEN", "Ljava/math/RoundingMode;") or_return
	object = jni.call_object(
		env,
		object,
		"roundingMode",
		"(Ljava/math/RoundingMode;)Landroid/icu/number/NumberFormatterSettings;",
		{l = half_even},
	) or_return
	return support.arc_create(
			Formatter{format = jni.retain(env, object) or_return, thread_safe = true},
			formatter_destroy,
			allocator,
		),
		nil
}

// A `NumberFormat` in the decimal, currency or percent style, or a
// `MeasureFormat` in its short width over one in the decimal style: a strong
// reference to memory from `allocator`.
@(private, require_results)
number_format_create :: proc(
	env: jni.Env,
	locale: jni.Object,
	style: Locale_Style,
	digits: Fraction_Digits,
	allocator := context.allocator,
) -> (
	formatter: ^Formatter,
	failure: Failure,
) {
	unit, per: jni.Object
	instance: cstring = "getInstance"
	currency: jni.Object
	currency_digits: Maybe(u8)
	is_percent: bool
	switch value in style {
	case Locale_Style_Decimal:
	case string:
		instance = "getCurrencyInstance"
		currency = currency_of(env, value) or_return
		currency_digits = currency_digits_of(env, currency) or_return
	case Unit:
		if is_percent = value == {unit = "percent"}; is_percent {
			instance = "getPercentInstance"
			break
		}
		unit = measure_unit(env, value.unit) or_return
		if name, ok := value.per.?; ok {
			per = measure_unit(env, name) or_return
		}
	}
	format := jni.call_static(
		env,
		"android/icu/text/NumberFormat",
		instance,
		"(Landroid/icu/util/ULocale;)Landroid/icu/text/NumberFormat;",
		{l = locale},
	) or_return
	if currency != nil {
		jni.call_void(env, format, "setCurrency", "(Landroid/icu/util/Currency;)V", {l = currency}) or_return
	}
	// As in Intl, a number in percent is already a percentage.
	if is_percent && (jni.is_instance_of(env, format, "android/icu/text/DecimalFormat") or_return) {
		jni.call_void(env, format, "setMultiplier", "(I)V", {i = 1}) or_return
	}

	lower, upper := fraction_digits_resolve(digits, currency_digits)
	jni.call_void(env, format, "setMaximumFractionDigits", "(I)V", {i = i32(upper)}) or_return
	jni.call_void(env, format, "setMinimumFractionDigits", "(I)V", {i = i32(lower)}) or_return
	// BigDecimal.ROUND_HALF_EVEN.
	jni.call_void(env, format, "setRoundingMode", "(I)V", {i = 6}) or_return
	if unit != nil {
		width := jni.static_field(
			env,
			"android/icu/text/MeasureFormat$FormatWidth",
			"SHORT",
			"Landroid/icu/text/MeasureFormat$FormatWidth;",
		) or_return
		format = jni.call_static(
			env,
			"android/icu/text/MeasureFormat",
			"getInstance",
			"(Landroid/icu/util/ULocale;Landroid/icu/text/MeasureFormat$FormatWidth;" +
			"Landroid/icu/text/NumberFormat;)Landroid/icu/text/MeasureFormat;",
			{l = locale},
			{l = width},
			{l = format},
		) or_return
	}

	formatter = support.arc_create(Formatter{}, formatter_destroy, allocator)
	defer if failure != nil {
		support.arc_release(formatter)
		formatter = nil
	}
	formatter.format = jni.retain(env, format) or_return
	if unit != nil {
		formatter.unit = jni.retain(env, unit) or_return
	}
	if per != nil {
		formatter.per = jni.retain(env, per) or_return
	}
	return formatter, nil
}

// Formats `number`. Returns memory from `allocator`.
@(private, require_results)
formatter_format :: proc(
	env: jni.Env,
	self: ^Formatter,
	number: f64,
	allocator := context.allocator,
) -> (
	text: string,
	err: jni.Error,
) {
	if self.thread_safe {
		formatted := jni.call_object(
			env,
			self.format,
			"format",
			"(D)Landroid/icu/number/FormattedNumber;",
			{d = number},
		) or_return
		formatted = jni.call_object(env, formatted, "toString", "()Ljava/lang/String;") or_return
		return jni.string_text(env, formatted, allocator)
	}
	sync.guard(&self.mutex)
	if self.unit == nil {
		formatted := jni.call_object(env, self.format, "format", "(D)Ljava/lang/String;", {d = number}) or_return
		return jni.string_text(env, formatted, allocator)
	}
	amount := jni.call_static(env, "java/lang/Double", "valueOf", "(D)Ljava/lang/Double;", {d = number}) or_return
	measure := jni.new_object(
		env,
		"android/icu/util/Measure",
		"(Ljava/lang/Number;Landroid/icu/util/MeasureUnit;)V",
		{l = amount},
		{l = self.unit},
	) or_return
	formatted: jni.Object
	if self.per == nil {
		formatted = jni.call_object(
			env,
			self.format,
			"format",
			"(Ljava/lang/Object;)Ljava/lang/String;",
			{l = measure},
		) or_return
	} else {
		builder := jni.new_object(env, "java/lang/StringBuilder", "()V") or_return
		position := jni.new_object(env, "java/text/FieldPosition", "(I)V", {i = 0}) or_return
		builder = jni.call_object(
			env,
			self.format,
			"formatMeasurePerUnit",
			"(Landroid/icu/util/Measure;Landroid/icu/util/MeasureUnit;Ljava/lang/StringBuilder;" +
			"Ljava/text/FieldPosition;)Ljava/lang/StringBuilder;",
			{l = measure},
			{l = self.per},
			{l = builder},
			{l = position},
		) or_return
		formatted = jni.call_object(env, builder, "toString", "()Ljava/lang/String;") or_return
	}
	return jni.string_text(env, formatted, allocator)
}

// Formats with `NumberFormatter`, or on API level 29 with `NumberFormat` and
// `MeasureFormat`. Returns memory from `allocator`; the error text lives in temp
// memory.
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
	format :: proc(
		env: jni.Env,
		number: f64,
		tag: string,
		style: Locale_Style,
		digits: Fraction_Digits,
		allocator := context.allocator,
	) -> (
		text: string,
		failure: Failure,
	) {
		locale := resolve_locale(env, tag) or_return
		formatter := formatter_for(env, locale, style, digits) or_return
		defer support.arc_release(formatter)
		return formatter_format(env, formatter, number, allocator)
	}
	env, attach_err := jni.begin()
	if attach_err != nil {
		return "", NO_JAVA_VM
	}
	defer jni.end(env)
	failure: Failure
	text, failure = format(env, number, tag, style, digits, allocator)
	if failure != nil {
		return "", failure_text(env, failure, style)
	}
	return text, nil
}

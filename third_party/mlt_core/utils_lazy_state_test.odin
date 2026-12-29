#+test
#+private file
package mln_third_party_mlt_core

import "core:strings"
import "core:testing"

import "mln:support/testkit"

Raw_Word :: distinct string

// impl(Decode)
@(private = "package")
raw_word_decode :: proc(
	self: Raw_Word,
	_decoder: ^Decoder,
	allocator := context.allocator,
) -> (
	parsed: string,
	err: Mlt_Error,
) {
	if len(self) == 0 {
		return "", Mlt_Error_Integer_Overflow{}
	}
	return strings.clone(string(self), allocator), nil
}

drop_string :: proc(s: ^string) {
	delete(s^)
}

error_text :: proc(err: Mlt_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	mlt_error_format(&b, err)
	return strings.to_string(b)
}

@(test)
port__utils__lazy_state__tests__decode_replaces_raw_with_parsed :: proc(t: ^testing.T) {
	testkit.begin(t)
	lazy: Lazy_Parsed(Raw_Word, string) = Raw_Word("x")
	defer lazy_parsed_destroy(&lazy, nil, drop_string)
	{
		d := decoder_default()
		defer decoder_destroy(&d)
		v, err := lazy_parsed_decode(&lazy, &d)
		testing.expectf(t, err == nil, "unexpected error: %v", err)
		if v != nil {
			testing.expect_value(t, v^, "x")
		}
	}
	{
		v, err := lazy_parsed_as_parsed(&lazy)
		testing.expectf(t, err == nil, "unexpected error: %v", err)
		if v != nil {
			testing.expect_value(t, v^, "x")
		}
	}
	{
		d := decoder_default()
		defer decoder_destroy(&d)
		v, err := lazy_parsed_decode(&lazy, &d)
		testing.expectf(t, err == nil, "unexpected error: %v", err)
		if v != nil {
			testing.expect_value(t, v^, "x")
		}
	}
}

@(test)
port__utils__lazy_state__tests__a_failed_decode_leaves_the_prior_failure_behind :: proc(t: ^testing.T) {
	testkit.begin(t)
	lazy: Lazy_Parsed(Raw_Word, string) = Raw_Word("")
	defer lazy_parsed_destroy(&lazy, nil, drop_string)
	{
		d := decoder_default()
		defer decoder_destroy(&d)
		_, err := lazy_parsed_decode(&lazy, &d)
		_, ok := err.(Mlt_Error_Integer_Overflow)
		testing.expectf(t, ok, "expected IntegerOverflow, got %v", err)
	}
	{
		d := decoder_default()
		defer decoder_destroy(&d)
		_, err := lazy_parsed_decode(&lazy, &d)
		_, ok := err.(Mlt_Error_Prior_Parse_Failure)
		testing.expectf(t, ok, "expected PriorParseFailure, got %v", err)
	}
	{
		d := decoder_default()
		defer decoder_destroy(&d)
		_, err := lazy_parsed_into_parsed(lazy, &d)
		_, ok := err.(Mlt_Error_Prior_Parse_Failure)
		testing.expectf(t, ok, "expected PriorParseFailure, got %v", err)
	}
}

@(test)
port__utils__lazy_state__tests__into_parsed_on_parsed_returns_the_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	lazy: Lazy_Parsed(Raw_Word, string) = strings.clone("x")
	d := decoder_default()
	defer decoder_destroy(&d)
	v, err := lazy_parsed_into_parsed(lazy, &d)
	defer delete(v)
	testing.expectf(t, err == nil, "unexpected error: %v", err)
	testing.expect_value(t, v, "x")
}

@(test)
port__utils__lazy_state__tests__as_parsed_on_raw_names_the_parsed_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	lazy: Lazy_Parsed(Raw_Word, string) = Raw_Word("x")
	_, err := lazy_parsed_as_parsed(&lazy)
	testing.expectf(t, err != nil, "expected an error")
	testing.expect_value(t, error_text(err), "alloc::string::String is not decoded")
}

@(test)
port__utils__lazy_state__tests__as_parsed_on_parsed_returns_the_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	lazy: Lazy_Parsed(Raw_Word, string) = strings.clone("x")
	defer lazy_parsed_destroy(&lazy, nil, drop_string)
	v, err := lazy_parsed_as_parsed(&lazy)
	testing.expectf(t, err == nil, "unexpected error: %v", err)
	if v != nil {
		testing.expect_value(t, v^, "x")
	}
}

@(test)
port__utils__lazy_state__tests__as_parsed_after_failure_reports_prior_failure :: proc(t: ^testing.T) {
	testkit.begin(t)
	lazy: Lazy_Parsed(Raw_Word, string) = Lazy_Parsed_Parsing_Failed{}
	_, err := lazy_parsed_as_parsed(&lazy)
	testing.expectf(t, err != nil, "expected an error")
	testing.expect_value(t, error_text(err), "previous decode/parsing attempt failed")
}

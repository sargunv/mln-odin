#+test
#+private file
package mln_third_party_geojson

// Tests of the readers and writers, also against the goldens of
// testdata/README.md, which the oracle wrote.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

@(test)
port__geojson__tests__test_geojson_from_features :: proc(t: ^testing.T) {
	testkit.begin(t)
	features := make([dynamic]Feature)
	append(&features, feature_from_geometry(geometry_make_point(position_from_array3_f64({0., 0., 0.}))))
	append(&features, feature_from_geometry(geometry_make_point(position_from_array3_f64({1., 1., 1.}))))

	geojson := geo_json_from_features(features)
	defer geo_json_destroy(&geojson)
	want_features := make([dynamic]Feature)
	append(
		&want_features,
		Feature {
			bbox = nil,
			geometry = geometry_make_point(position_from_array3_f64({0., 0., 0.})),
			id = nil,
			properties = nil,
			foreign_members = nil,
		},
	)
	append(
		&want_features,
		Feature {
			bbox = nil,
			geometry = geometry_make_point(position_from_array3_f64({1., 1., 1.})),
			id = nil,
			properties = nil,
			foreign_members = nil,
		},
	)
	want := Geo_Json(Feature_Collection{features = want_features, bbox = nil, foreign_members = nil})
	defer geo_json_destroy(&want)
	testing.expect(t, geo_json_equal(&geojson, &want))
}

@(test)
port__geojson__tests__test_missing_properties_key :: proc(t: ^testing.T) {
	testkit.begin(t)
	value := serde_json.json_object(
		{"type", "Feature"},
		{
			"geometry",
			serde_json.json_object({"type", "Point"}, {"coordinates", serde_json.json_array(f64(102.0), f64(0.5))}),
		},
	)
	json_str := serde_json.to_string(value, context.temp_allocator)
	serde_json.value_destroy(&value)

	geojson, err := geo_json_from_str(json_str)
	defer geo_json_destroy(&geojson)
	testing.expect_value(t, err, nil)
	want := Geo_Json(
		Feature {
			bbox = nil,
			geometry = geometry_make_point(position_from_array2_f64({102.0, 0.5})),
			id = nil,
			properties = nil,
			foreign_members = nil,
		},
	)
	defer geo_json_destroy(&want)
	testing.expect(t, geo_json_equal(&geojson, &want))
}

@(test)
port__geojson__tests__test_invalid_json :: proc(t: ^testing.T) {
	testkit.begin(t)
	geojson_str := `{
           "type": "FeatureCollection",
           "features": [
             !INTENTIONAL_TYPO! {
               "type": "Feature",
               "properties": {},
               "geometry": {
                 "type": "Point",
                 "coordinates": [
                   -0.13583511114120483,
                   51.5218870403801
                 ]
               }
             }
           ]
        }`
	_, err := geo_json_from_str(geojson_str)
	_, ok := err.(Error_Malformed_Geo_Json)
	testing.expect(t, ok)
}

@(test)
port__geojson__tests__geojson_with_invalid_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	value := serde_json.json_object({"type", "TYPO-FeatureCollection"}, {"features", serde_json.json_array()})
	geojson_str := serde_json.to_string(value, context.temp_allocator)
	serde_json.value_destroy(&value)

	_, err := geo_json_from_str(geojson_str)
	testing.expect(t, err != nil)
	_, ok := err.(Error_Malformed_Geo_Json)
	testing.expect(t, ok)
}

@(test)
port__geojson__tests__geojson_with_missing_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	value := serde_json.json_object({"features", serde_json.json_array()})
	geojson_str := serde_json.to_string(value, context.temp_allocator)
	serde_json.value_destroy(&value)

	_, err := geo_json_from_str(geojson_str)
	testing.expect(t, err != nil)
	_, ok := err.(Error_Malformed_Geo_Json)
	testing.expect(t, ok)
}

@(test)
port__geojson__tests__not_an_object :: proc(t: ^testing.T) {
	testkit.begin(t)
	geojson_str := "[]"
	_, err := geo_json_from_str(geojson_str)
	testing.expect(t, err != nil)
	_, ok := err.(Error_Malformed_Geo_Json)
	testing.expect(t, ok)
	b := strings.builder_make(context.temp_allocator)
	error_format(&b, err)
	testing.expect(t, strings.contains(strings.to_string(b), "expected GeoJson object"))
}

// ---------------------------------------------------------------------------
// Differential tests against geojson 1.0.0 (testdata/README.md).

// At most this many mismatches are logged per test.
MAX_REPORTED :: 20

// The goldens' file `name`, or nil after failing the test.
read_golden :: proc(t: ^testing.T, name: string) -> []u8 {
	path := testkit.package_file(strings.concatenate({"testdata/", name}, context.temp_allocator))
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return nil
	}
	return data
}

fnv :: proc(bytes_: []u8) -> u64 {
	h: u64 = 0xcbf2_9ce4_8422_2325
	for b in bytes_ {
		h ~= u64(b)
		h *= 0x0000_0100_0000_01b3
	}
	return h
}

// The goldens' escaping: `\`, tab, line feed and carriage return as `\\`,
// `\t`, `\n` and `\r`.
escape :: proc(s: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for c in s {
		switch c {
		case '\\':
			strings.write_string(&b, `\\`)
		case '\t':
			strings.write_string(&b, `\t`)
		case '\n':
			strings.write_string(&b, `\n`)
		case '\r':
			strings.write_string(&b, `\r`)
		case:
			strings.write_rune(&b, c)
		}
	}
	return strings.to_string(b)
}

unescape :: proc(s: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for i := 0; i < len(s); i += 1 {
		if s[i] != '\\' || i + 1 == len(s) {
			strings.write_byte(&b, s[i])
			continue
		}
		i += 1
		switch s[i] {
		case 't':
			strings.write_byte(&b, '\t')
		case 'n':
			strings.write_byte(&b, '\n')
		case 'r':
			strings.write_byte(&b, '\r')
		case:
			strings.write_byte(&b, s[i])
		}
	}
	return strings.to_string(b)
}

category_names := [serde_json.Category]string {
	.Io     = "io",
	.Syntax = "syntax",
	.Data   = "data",
	.Eof    = "eof",
}

Object_Kind :: enum {
	Geo_Json,
	Geometry,
	Feature,
	Feature_Collection,
}

Parsed :: union {
	Geo_Json,
	Geometry,
	Feature,
	Feature_Collection,
}

parsed_destroy :: proc(p: ^Parsed) {
	switch &x in p {
	case Geo_Json:
		geo_json_destroy(&x)
	case Geometry:
		geometry_destroy(&x)
	case Feature:
		feature_destroy(&x)
	case Feature_Collection:
		feature_collection_destroy(&x)
	}
	p^ = nil
}

// The parsed object as compact JSON, after checking that a clone of it is
// equal to it and writes the same.
parsed_to_string :: proc(t: ^testing.T, p: ^Parsed) -> string {
	b := strings.builder_make(context.temp_allocator)
	s := serde_json.Serializer {
		b = &b,
	}
	c := strings.builder_make(context.temp_allocator)
	cs := serde_json.Serializer {
		b = &c,
	}
	equal: bool
	switch &x in p {
	case Geo_Json:
		geo_json_to_json(&s, &x)
		y := geo_json_clone(&x)
		equal = geo_json_equal(&x, &y)
		geo_json_to_json(&cs, &y)
		geo_json_destroy(&y)
	case Geometry:
		geometry_to_json(&s, &x)
		y := geometry_clone(&x)
		equal = geometry_equal(&x, &y)
		geometry_to_json(&cs, &y)
		geometry_destroy(&y)
	case Feature:
		feature_to_json(&s, &x)
		y := feature_clone(&x)
		equal = feature_equal(&x, &y)
		feature_to_json(&cs, &y)
		feature_destroy(&y)
	case Feature_Collection:
		feature_collection_to_json(&s, &x)
		y := feature_collection_clone(&x)
		equal = feature_collection_equal(&x, &y)
		feature_collection_to_json(&cs, &y)
		feature_collection_destroy(&y)
	}
	out := strings.to_string(b)
	// A NaN never reaches a parsed tree, so a clone is always equal.
	testing.expectf(t, equal, "clone differs from %s", out)
	testing.expectf(t, strings.to_string(c) == out, "clone writes %s, not %s", strings.to_string(c), out)
	return out
}

serde_outcome :: proc(err: serde_json.Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	serde_json.error_format(&b, err)
	return fmt.tprintf("err\t%s\t%s", category_names[serde_json.error_classify(err)], escape(strings.to_string(b)))
}

// `input` read as `kind` with the package's `*_from_json_str`.
from_json_str :: proc(kind: Object_Kind, input: string) -> (p: Parsed, err: serde_json.Error) {
	switch kind {
	case .Geo_Json:
		v: Geo_Json
		v, err = geo_json_from_json_str(input)
		if err == nil {
			p = v
		}
	case .Geometry:
		v: Geometry
		v, err = geometry_from_json_str(input)
		if err == nil {
			p = v
		}
	case .Feature:
		v: Feature
		v, err = feature_from_json_str(input)
		if err == nil {
			p = v
		}
	case .Feature_Collection:
		v: Feature_Collection
		v, err = feature_collection_from_json_str(input)
		if err == nil {
			p = v
		}
	}
	return
}

// `T::from_str` of `input`.
from_str :: proc(kind: Object_Kind, input: string) -> (p: Parsed, err: Error) {
	switch kind {
	case .Geo_Json:
		v: Geo_Json
		v, err = geo_json_from_str(input)
		if err == nil {
			p = v
		}
	case .Geometry:
		v: Geometry
		v, err = geometry_from_str(input)
		if err == nil {
			p = v
		}
	case .Feature:
		v: Feature
		v, err = feature_from_str(input)
		if err == nil {
			p = v
		}
	case .Feature_Collection:
		v: Feature_Collection
		v, err = feature_collection_from_str(input)
		if err == nil {
			p = v
		}
	}
	return
}

// `T::deserialize(&value)`.
from_json :: proc(kind: Object_Kind, value: serde_json.Value) -> (p: Parsed, err: serde_json.Error) {
	switch kind {
	case .Geo_Json:
		v: Geo_Json
		v, err = geo_json_from_json(value)
		if err == nil {
			p = v
		}
	case .Geometry:
		v: Geometry
		v, err = geometry_from_json(value)
		if err == nil {
			p = v
		}
	case .Feature:
		v: Feature
		v, err = feature_from_json(value)
		if err == nil {
			p = v
		}
	case .Feature_Collection:
		v: Feature_Collection
		v, err = feature_collection_from_json(value)
		if err == nil {
			p = v
		}
	}
	return
}

kind_from_name :: proc(name: string) -> (kind: Object_Kind, ok: bool) {
	switch name {
	case "geojson":
		return .Geo_Json, true
	case "geometry":
		return .Geometry, true
	case "feature":
		return .Feature, true
	case "feature_collection":
		return .Feature_Collection, true
	}
	return .Geo_Json, false
}

// The goldens' outcome of reading `input` in `mode`.
case_outcome :: proc(t: ^testing.T, mode: string, input: string) -> (outcome: string, ok: bool) {
	how, _, kind_name := strings.partition(mode, ":")
	kind, known := kind_from_name(kind_name)
	if !known {
		return "", false
	}
	p: Parsed
	defer parsed_destroy(&p)
	switch how {
	case "str":
		err: serde_json.Error
		p, err = from_json_str(kind, input)
		if err != nil {
			return serde_outcome(err), true
		}
	case "from_str":
		err: Error
		p, err = from_str(kind, input)
		if err != nil {
			category := "other"
			if e, is_json := err.(Error_Malformed_Geo_Json); is_json {
				category = category_names[serde_json.error_classify(serde_json.Error(e))]
			}
			b := strings.builder_make(context.temp_allocator)
			error_format(&b, err)
			return fmt.tprintf("err\t%s\t%s", category, escape(strings.to_string(b))), true
		}
	case "value":
		value, value_err := serde_json.from_str(input)
		defer serde_json.value_destroy(&value)
		if !testing.expectf(t, value_err == nil, "%q does not read as a Value", input) {
			return "", false
		}
		err: serde_json.Error
		p, err = from_json(kind, value)
		if err != nil {
			return serde_outcome(err), true
		}
	case:
		return "", false
	}
	return fmt.tprintf("ok\t%s", escape(parsed_to_string(t, &p))), true
}

// Every generated input reads as geojson 1.0.0 reads it, from text and from a
// `Value`, as each of the four object types: byte-identical output, or the
// same error category and text.
@(test)
port__geojson__cases_read_as_geojson :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_golden(t, "cases.tsv")
	defer delete(data)
	text := string(data)
	cases, rows, failed := 0, 0, 0
	name, input: string
	expected := make(map[string]string)
	defer delete(expected)
	for line in strings.split_lines_iterator(&text) {
		if line == "" {
			continue
		}
		f := strings.split(line, "\t", context.allocator)
		defer delete(f)
		if f[0] == "case" {
			if !testing.expectf(t, len(f) == 3, "malformed golden line: %s", line) {
				return
			}
			clear(&expected)
			free_all(context.temp_allocator)
			name, input = f[1], unescape(f[2])
			cases += 1
			continue
		}
		mode := f[0]
		want: string
		if len(f) == 3 && f[1] == "same" {
			want = expected[f[2]]
		} else {
			want = strings.join(f[1:], "\t", context.temp_allocator)
		}
		expected[mode] = want
		rows += 1
		got, ok := case_outcome(t, mode, input)
		if !testing.expectf(t, ok, "%s: unknown mode %s", name, mode) {
			continue
		}
		if got != want {
			failed += 1
			if failed <= MAX_REPORTED {
				testing.expectf(t, false, "%s %s (%q)\n got: %s\nwant: %s", name, mode, input, got, want)
			}
		}
	}
	testing.expectf(t, failed == 0, "%d of %d rows differ", failed, rows)
	testing.expect(t, cases > 900)
}

// The outcome of reading one corpus object as a `GeoJson`, as the corpus
// writes it: `ok <length>:<fnv>` or the error.
corpus_outcome :: proc(t: ^testing.T, p: ^Parsed, err: serde_json.Error) -> string {
	if err != nil {
		return serde_outcome(err)
	}
	out := parsed_to_string(t, p)
	return fmt.tprintf("ok\t%d:%016x", len(out), fnv(transmute([]u8)out))
}

corpus_line :: proc(t: ^testing.T, path, kind, text: string, value: serde_json.Value) -> string {
	str_p, str_err := from_json_str(.Geo_Json, text)
	defer parsed_destroy(&str_p)
	value_p, value_err := from_json(.Geo_Json, value)
	defer parsed_destroy(&value_p)
	return fmt.tprintf(
		"%s\t%s\t%s\t%s",
		path,
		kind,
		corpus_outcome(t, &str_p, str_err),
		corpus_outcome(t, &value_p, value_err),
	)
}

// Every JSON file of mln-rs, and every inline GeoJSON source of its
// styles, reads as a `GeoJson` as geojson 1.0.0 reads it, from text and from
// a `Value`: the same verdict, and byte-identical output.
@(test)
port__geojson__repository_corpus_reads_as_geojson :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_golden(t, "corpus.tsv")
	defer delete(data)
	text := string(data)
	rows, failed := 0, 0
	current_path: string
	file_text: []u8
	file_value: serde_json.Value
	defer delete(file_text)
	defer serde_json.value_destroy(&file_value)
	for line in strings.split_lines_iterator(&text) {
		if line == "" {
			continue
		}
		f := strings.split_n(line, "\t", 3, context.temp_allocator)
		if !testing.expectf(t, len(f) == 3, "malformed golden line: %s", line) {
			return
		}
		path, kind := f[0], f[1]
		if path != current_path {
			delete(file_text)
			serde_json.value_destroy(&file_value)
			file_text = nil
			current_path = path
			ok: bool
			file_text, ok = testkit.read_crate_file(t, "", path)
			if !ok {
				continue
			}
			value_err: serde_json.Error
			file_value, value_err = serde_json.from_slice(file_text)
			testing.expectf(t, value_err == nil, "%s does not read as a Value", path)
		}
		if file_text == nil {
			continue
		}
		rows += 1
		got: string
		if kind == "file" {
			got = corpus_line(t, path, kind, string(file_text), file_value)
		} else {
			name := unescape(strings.trim_prefix(kind, "source:"))
			sources, _ := serde_json.value_get(file_value, "sources")
			source, _ := serde_json.value_get(sources, name)
			source_data, _ := serde_json.value_get(source, "data")
			source_text := serde_json.to_string(source_data, context.temp_allocator)
			got = corpus_line(t, path, kind, source_text, source_data)
		}
		if got != line {
			failed += 1
			if failed <= MAX_REPORTED {
				testing.expectf(t, false, "\n got: %s\nwant: %s", got, line)
			}
		}
		free_all(context.temp_allocator)
	}
	testing.expectf(t, failed == 0, "%d of %d rows differ", failed, rows)
	testing.expect(t, rows > 1000)
}

package mln_third_party_geojson

import "core:fmt"
import "core:strings"

import serde_json "mln:third_party/serde_json"

// Errors which can occur when encoding, decoding, and converting GeoJSON; nil
// is success. An error, its strings and the `Feature` it may point at live in
// temp memory: whoever keeps one formats it with `error_format` into memory of
// its own.
Error :: union {
	Error_Invalid_Writer_State,
	Error_Io,
	Error_Invalid_Geometry_Conversion,
	Error_Feature_Has_No_Geometry,
	Error_Invalid_Geometry_Dimensions,
	Error_Geometry_Without_Coordinates_Key,
	Error_Geometry_Collection_Without_Geometries_Key,
	Error_Malformed_Geo_Json,
	Error_Expected_Type,
	Error_Position_Too_Short,
}
Error_Invalid_Writer_State :: distinct string
// The text of an I/O error. Nothing in this package reads or writes a stream,
// so nothing makes one.
Error_Io :: distinct string
Error_Invalid_Geometry_Conversion :: struct {
	expected_type: string,
	found_type:    string,
}
// The feature, in temp memory.
Error_Feature_Has_No_Geometry :: distinct ^Feature
Error_Invalid_Geometry_Dimensions :: struct {
	geometry_type: Deserialize_Geometry_Type,
	dimensions:    u8,
}
Error_Geometry_Without_Coordinates_Key :: struct {
	geometry_type: Deserialize_Geometry_Type,
}
Error_Geometry_Collection_Without_Geometries_Key :: struct {}
Error_Malformed_Geo_Json :: distinct serde_json.Error
Error_Expected_Type :: struct {
	expected: string,
	actual:   string,
}
Error_Position_Too_Short :: distinct int

// Writes the text of `err`, which is the `geojson` crate's.
error_format :: proc(b: ^strings.Builder, err: Error) {
	switch e in err {
	case Error_Invalid_Writer_State:
		fmt.sbprintf(b, "invalid writer state: %s", string(e))
	case Error_Io:
		fmt.sbprintf(b, "IO Error: %s", string(e))
	case Error_Invalid_Geometry_Conversion:
		fmt.sbprintf(b, "Expected type: `%s`, but found `%s`", e.expected_type, e.found_type)
	case Error_Feature_Has_No_Geometry:
		strings.write_string(b, "Attempted to a convert a feature without a geometry into a geo_types::Geometry: `")
		if e != nil {
			feature_format(b, (^Feature)(e))
		}
		strings.write_string(b, "`")
	case Error_Invalid_Geometry_Dimensions:
		strings.write_string(b, "Encountered geometry type: `")
		deserialize_geometry_type_format(b, e.geometry_type)
		fmt.sbprintf(b, "` with unexpected coordinates dimensions: %d", e.dimensions)
	case Error_Geometry_Without_Coordinates_Key:
		strings.write_string(b, "Encountered geometry type: `")
		deserialize_geometry_type_format(b, e.geometry_type)
		strings.write_string(b, "` with no `coordinates` key")
	case Error_Geometry_Collection_Without_Geometries_Key:
		strings.write_string(b, "Encountered GeometryCollection with no `geometries` key")
	case Error_Malformed_Geo_Json:
		strings.write_string(b, "Error while deserializing GeoJSON: ")
		serde_json.error_format(b, serde_json.Error(e))
	case Error_Expected_Type:
		fmt.sbprintf(b, "Expected GeoJSON type `%s`, found `%s`", e.expected, e.actual)
	case Error_Position_Too_Short:
		fmt.sbprintf(b, "A position must contain two or more elements, but got `%d`", int(e))
	}
}

// A `Malformed_Geo_Json` error, or nil for nil.
error_from_serde_json_error :: proc(error: serde_json.Error) -> Error {
	if error == nil {
		return nil
	}
	return Error_Malformed_Geo_Json(error)
}

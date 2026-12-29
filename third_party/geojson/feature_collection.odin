package mln_third_party_geojson

import "base:runtime"

import "mln:support"
import serde_json "mln:third_party/serde_json"

// Feature Collection Object
//
// [GeoJSON Format Specification § 3.3](https://tools.ietf.org/html/rfc7946#section-3.3)
//
// `feature_collection_format` writes a collection: an empty one is
// `{"type":"FeatureCollection","features":[]}`. `feature_collection_from_str`
// reads one.
//
// A tree owns its arrays, strings and JSON values, all from one allocator: free
// it with `feature_collection_destroy`, copy it with
// `feature_collection_clone`.
Feature_Collection :: struct {
	// Bounding Box
	//
	// [GeoJSON Format Specification § 5](https://tools.ietf.org/html/rfc7946#section-5)
	bbox:            Maybe(Bbox), // Owned.
	features:        [dynamic]Feature, // Owned.
	// Foreign Members
	//
	// [GeoJSON Format Specification § 6](https://tools.ietf.org/html/rfc7946#section-6.1)
	//
	// See the package's foreign members documentation (lib.odin) for
	// details, including limitations on key names.
	foreign_members: Maybe(Json_Object), // Owned.
}

// Construct a `Feature_Collection` from Features, as
// `feature_collection_from_iter` does. Takes ownership of the features of
// `features`. Returns memory from `allocator`; free it with
// `feature_collection_destroy`.
feature_collection_make :: proc(features: []Feature, allocator := context.allocator) -> Feature_Collection {
	return feature_collection_from_iter(features, allocator)
}

// The `type` a feature collection must have: any other is an error.
@(private = "file", rodata)
deserialize_feature_collection_type_variants := []string{"FeatureCollection"}

@(private = "file")
feature_collection_visit_map :: proc(
	d: ^serde_json.Deserializer,
	feature_collection: ^Feature_Collection,
	allocator: runtime.Allocator,
) -> serde_json.Error {
	has_type, has_bbox, has_features: bool
	collect := make([dynamic]serde_json.Member, allocator)
	defer flat_map_destroy(&collect, allocator)
	first := true
	for serde_json.deserializer_map_has_next_key(d, &first) or_return {
		key := serde_json.deserializer_map_key(d) or_return
		switch key {
		case "type":
			if has_type {
				return serde_json.error_duplicate_field("type")
			}
			serde_json.deserializer_parse_object_colon(d) or_return
			_ = serde_json.read_unit_variant(d, deserialize_feature_collection_type_variants) or_return
			has_type = true
		case "bbox":
			if has_bbox {
				return serde_json.error_duplicate_field("bbox")
			}
			serde_json.deserializer_parse_object_colon(d) or_return
			feature_collection.bbox = read_maybe_bbox(d, allocator) or_return
			has_bbox = true
		case "features":
			if has_features {
				return serde_json.error_duplicate_field("features")
			}
			serde_json.deserializer_parse_object_colon(d) or_return
			feature_collection.features = deserialize_features(d, allocator) or_return
			has_features = true
		case:
			deserialize_flat_map_entry(d, &collect, key, allocator) or_return
		}
	}
	if !has_type {
		return serde_json.error_missing_field("type")
	}
	if !has_features {
		return serde_json.error_missing_field("features")
	}
	feature_collection.foreign_members = flat_map_take(&collect, allocator)
	normalize_foreign_members(&feature_collection.foreign_members, allocator)
	return nil
}

@(private = "file")
feature_collection_visit_object :: proc(
	object: serde_json.Object,
	feature_collection: ^Feature_Collection,
	allocator: runtime.Allocator,
) -> serde_json.Error {
	has_type, has_bbox, has_features: bool
	collect := make([dynamic]serde_json.Member, allocator)
	defer flat_map_destroy(&collect, allocator)
	for m in object {
		switch m.key {
		case "type":
			if has_type {
				return serde_json.error_duplicate_field("type")
			}
			_ = serde_json.read_unit_variant(m.value, deserialize_feature_collection_type_variants) or_return
			has_type = true
		case "bbox":
			if has_bbox {
				return serde_json.error_duplicate_field("bbox")
			}
			feature_collection.bbox = read_maybe_bbox(m.value, allocator) or_return
			has_bbox = true
		case "features":
			if has_features {
				return serde_json.error_duplicate_field("features")
			}
			feature_collection.features = features_from_json(m.value, allocator) or_return
			has_features = true
		case:
			flat_map_entry_from_json(&collect, m, allocator)
		}
	}
	if !has_type {
		return serde_json.error_missing_field("type")
	}
	if !has_features {
		return serde_json.error_missing_field("features")
	}
	feature_collection.foreign_members = flat_map_take(&collect, allocator)
	normalize_foreign_members(&feature_collection.foreign_members, allocator)
	return nil
}

// Reads the JSON text `s`. Returns memory from `allocator`; free it with
// `feature_collection_destroy`.
feature_collection_from_str :: proc(
	s: string,
	allocator := context.allocator,
) -> (
	feature_collection: Feature_Collection,
	err: Error,
) {
	json_err: serde_json.Error
	feature_collection, json_err = feature_collection_from_json_str(s, allocator)
	return feature_collection, error_from_serde_json_error(json_err)
}

// Create a `Feature_Collection` from `Feature`s. If every item contains a
// bounding-box of the same dimension, then the output has a bounding-box of the
// union of them. Otherwise, the output will not have a bounding-box. Takes
// ownership of the features of `iter`. Returns memory from `allocator`; free it
// with `feature_collection_destroy`.
feature_collection_from_iter :: proc(iter: []Feature, allocator := context.allocator) -> Feature_Collection {
	bbox: Maybe(Bbox) = make(Bbox, allocator)

	features := make([dynamic]Feature, 0, len(iter), allocator)
	for feat in iter {
		// Try to compute the bounding-box
		if curr_bbox, ok := &bbox.?; ok {
			curr_len := len(curr_bbox)
			fbox, _ := feat.bbox.?
			switch {
			case len(fbox) == 0 || len(fbox) % 2 != 0 || (curr_len != 0 && curr_len != len(fbox)):
				// No bounding-box, a malformed one or one of another dimension
				maybe_bbox_destroy(&bbox)
			case curr_len == 0:
				// First iteration: just copy values from fbox
				resize(curr_bbox, len(fbox))
				copy(curr_bbox[:], fbox[:])
			case:
				// Update bbox by computing min/max
				for &bc, idx in curr_bbox {
					fc := fbox[idx]
					if idx < curr_len / 2 {
						// These are the min coords
						bc = support.min_num(fc, bc)
					} else {
						bc = support.max_num(fc, bc)
					}
				}
			}
		}
		// else: implies we can't compute a bounding-box for this collection
		append(&features, feat)
	}
	return Feature_Collection{bbox = bbox, features = features}
}

// Returns memory from `allocator`; free it with `feature_collection_destroy`.
feature_collection_clone :: proc(fc: ^Feature_Collection, allocator := context.allocator) -> Feature_Collection {
	c: Feature_Collection
	if bbox, ok := fc.bbox.?; ok {
		c.bbox = bbox_clone(bbox[:], allocator)
	}
	c.features = make([dynamic]Feature, 0, len(fc.features), allocator)
	for &f in fc.features {
		append(&c.features, feature_clone(&f, allocator))
	}
	if foreign_members, ok := fc.foreign_members.?; ok {
		c.foreign_members = object_clone(foreign_members, allocator)
	}
	return c
}

feature_collection_equal :: proc(a, b: ^Feature_Collection) -> bool {
	if !maybe_bbox_equal(a.bbox, b.bbox) || len(a.features) != len(b.features) {
		return false
	}
	for &f, i in a.features {
		if !feature_equal(&f, &b.features[i]) {
			return false
		}
	}
	return maybe_object_equal(a.foreign_members, b.foreign_members)
}

// Frees everything `fc` owns, which came from `allocator`.
feature_collection_destroy :: proc(fc: ^Feature_Collection, allocator := context.allocator) {
	maybe_bbox_destroy(&fc.bbox)
	features_destroy(&fc.features, allocator)
	maybe_object_destroy(&fc.foreign_members, allocator)
	fc^ = {}
}

// Writes `"type": "FeatureCollection"`, `bbox` when it is set, `features`, then
// the foreign members when they are set.
feature_collection_to_json :: proc(s: ^serde_json.Serializer, fc: ^Feature_Collection) {
	serde_json.serializer_begin_object(s)
	serde_json.serializer_key(s, "type")
	serde_json.serializer_str(s, "FeatureCollection")
	if bbox, ok := fc.bbox.?; ok {
		serde_json.serializer_key(s, "bbox")
		f64_seq_to_json(s, bbox[:])
	}
	serde_json.serializer_key(s, "features")
	serde_json.serializer_begin_array(s)
	for &f in fc.features {
		serde_json.serializer_element(s)
		feature_to_json(s, &f)
	}
	serde_json.serializer_end_array(s)
	if foreign_members, ok := fc.foreign_members.?; ok {
		foreign_members_to_json(s, foreign_members)
	}
	serde_json.serializer_end_object(s)
}

// Returns memory from `allocator`; free it with `feature_collection_destroy`.
feature_collection_deserialize :: proc(
	d: ^serde_json.Deserializer,
	allocator := context.allocator,
) -> (
	feature_collection: Feature_Collection,
	err: serde_json.Error,
) {
	serde_json.deserializer_begin_map(d, "struct DeserializeFeatureCollectionHelper") or_return
	visit_err := feature_collection_visit_map(d, &feature_collection, allocator)
	if err = serde_json.deserializer_finish_map(d, visit_err); err != nil {
		feature_collection_destroy(&feature_collection, allocator)
		return {}, err
	}
	return feature_collection, nil
}

// Returns memory from `allocator`; free it with `feature_collection_destroy`.
feature_collection_from_json :: proc(
	v: serde_json.Value,
	allocator := context.allocator,
) -> (
	feature_collection: Feature_Collection,
	err: serde_json.Error,
) {
	object, ok := v.(serde_json.Object)
	if !ok {
		return {}, serde_json.error_invalid_type(serde_json.value_unexpected(v), "struct DeserializeFeatureCollectionHelper")
	}
	if err = feature_collection_visit_object(object, &feature_collection, allocator); err != nil {
		feature_collection_destroy(&feature_collection, allocator)
		return {}, err
	}
	return feature_collection, nil
}

// Reads the JSON text `s`: one collection, and only whitespace after it.
// Returns memory from `allocator`; free it with `feature_collection_destroy`.
feature_collection_from_json_str :: proc(
	s: string,
	allocator := context.allocator,
) -> (
	feature_collection: Feature_Collection,
	err: serde_json.Error,
) {
	d := serde_json.deserializer_from_str(s, allocator)
	defer serde_json.deserializer_destroy(&d)
	feature_collection = feature_collection_deserialize(&d, allocator) or_return
	if err = serde_json.deserializer_end(&d); err != nil {
		feature_collection_destroy(&feature_collection, allocator)
		return {}, err
	}
	return feature_collection, nil
}

@(private)
deserialize_features :: proc(
	d: ^serde_json.Deserializer,
	allocator: runtime.Allocator,
) -> (
	features: [dynamic]Feature,
	err: serde_json.Error,
) {
	return deserialize_list(d, feature_deserialize, feature_destroy, allocator)
}

@(private)
features_from_json :: proc(
	v: serde_json.Value,
	allocator: runtime.Allocator,
) -> (
	features: [dynamic]Feature,
	err: serde_json.Error,
) {
	return list_from_json(v, feature_from_json, feature_destroy, allocator)
}

@(private)
features_destroy :: proc(features: ^[dynamic]Feature, allocator: runtime.Allocator) {
	support.destroy_all(features[:], feature_destroy, allocator)
	delete(features^)
	features^ = nil
}

package mln_third_party_fast_mvt

// A feature's geometry type, as section 4.3.4 of the specification describes
// it.
Geom_Type :: enum i32 {
	Unknown    = 0,
	Point      = 1,
	Linestring = 2,
	Polygon    = 3,
}

// The type of value `value`; `ok = false` for a value the enum does not know.
geom_type_from_i32 :: proc(value: i32) -> (geom_type: Geom_Type, ok: bool) {
	switch value {
	case 0:
		return .Unknown, true
	case 1:
		return .Point, true
	case 2:
		return .Linestring, true
	case 3:
		return .Polygon, true
	case:
		return {}, false
	}
}

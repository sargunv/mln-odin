package mln_third_party_geo_types

// Any geometry. A tree owns its arrays, all from one allocator: free it with
// `geometry_destroy`, copy it with `geometry_clone`.
Geometry :: union($T: typeid) #no_nil {
	Point(T),
	Line(T),
	Line_String(T),
	Polygon(T),
	Multi_Point(T),
	Multi_Line_String(T),
	Multi_Polygon(T),
	Geometry_Collection(T),
	Rect(T),
	Triangle(T),
}

// Frees every array the tree owns and leaves a zero `Point`.
geometry_destroy :: proc(g: ^Geometry($T)) {
	#partial switch &x in g {
	case Line_String(T):
		line_string_destroy(&x)
	case Polygon(T):
		polygon_destroy(&x)
	case Multi_Point(T):
		multi_point_destroy(&x)
	case Multi_Line_String(T):
		multi_line_string_destroy(&x)
	case Multi_Polygon(T):
		multi_polygon_destroy(&x)
	case Geometry_Collection(T):
		geometry_collection_destroy(&x)
	}
	g^ = Point(T){}
}

// Returns memory from `allocator`; free it with `geometry_destroy`.
geometry_clone :: proc(g: ^Geometry($T), allocator := context.allocator) -> Geometry(T) {
	#partial switch &x in g {
	case Line_String(T):
		return line_string_clone(&x, allocator)
	case Polygon(T):
		return polygon_clone(&x, allocator)
	case Multi_Point(T):
		return multi_point_clone(&x, allocator)
	case Multi_Line_String(T):
		return multi_line_string_clone(&x, allocator)
	case Multi_Polygon(T):
		return multi_polygon_clone(&x, allocator)
	case Geometry_Collection(T):
		return geometry_collection_clone(&x, allocator)
	}
	return g^ // `Point`, `Line`, `Rect` and `Triangle` own nothing.
}

// True for the same variant with equal contents.
geometry_equal :: proc(a, b: ^Geometry($T)) -> bool {
	switch &x in a {
	case Point(T):
		y, ok := b.(Point(T))
		return ok && point_equal(x, y)
	case Line(T):
		y, ok := &b.(Line(T))
		return ok && line_equal(&x, y)
	case Line_String(T):
		y, ok := &b.(Line_String(T))
		return ok && line_string_equal(&x, y)
	case Polygon(T):
		y, ok := &b.(Polygon(T))
		return ok && polygon_equal(&x, y)
	case Multi_Point(T):
		y, ok := &b.(Multi_Point(T))
		return ok && multi_point_equal(&x, y)
	case Multi_Line_String(T):
		y, ok := &b.(Multi_Line_String(T))
		return ok && multi_line_string_equal(&x, y)
	case Multi_Polygon(T):
		y, ok := &b.(Multi_Polygon(T))
		return ok && multi_polygon_equal(&x, y)
	case Geometry_Collection(T):
		y, ok := &b.(Geometry_Collection(T))
		return ok && geometry_collection_equal(&x, y)
	case Rect(T):
		y, ok := b.(Rect(T))
		return ok && rect_equal(x, y)
	case Triangle(T):
		y, ok := &b.(Triangle(T))
		return ok && triangle_equal(&x, y)
	}
	return false
}

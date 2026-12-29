package mln_third_party_cheap_ruler

Distance_Unit :: enum {
	Kilometers,
	Miles,
	Nautical_Miles,
	Meters,
	Yards,
	Feet,
	Inches,
}

// The factor that scales kilometers into the unit.
//
// The operands are typed, so each quotient rounds to f64; an untyped constant
// quotient would round once from exact precision.
@(private)
distance_unit_conversion_factor_kilometers :: proc(unit: Distance_Unit) -> f64 {
	@(static, rodata)
	factors := [Distance_Unit]f64 {
		.Kilometers     = 1,
		.Miles          = f64(1000) / f64(1609.344),
		.Nautical_Miles = f64(1000) / f64(1852.0),
		.Meters         = f64(1000),
		.Yards          = f64(1000) / f64(0.9144),
		.Feet           = f64(1000) / f64(0.3048),
		.Inches         = f64(1000) / f64(0.0254),
	}
	return factors[unit]
}

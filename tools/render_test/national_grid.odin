package mln_tools_render_test

// EPSG:27700, the British National Grid, from WGS84 through the Helmert
// transformation, on Ordnance Survey's tile grid: the projection that the
// `projection/national-grid` render tests draw in.
//
// The formulas and constants are those of Ordnance Survey's "A Guide to
// Coordinate Systems in Great Britain", V3.6 (2020): annex A for the constants,
// B for Cartesian coordinates, C for the transverse Mercator projection, section
// 6.6 for the Helmert transformation.

import "base:runtime"
import "core:math"

import mln_style "mln:style"
import "mln:support"

@(private)
RADIANS_PER_DEGREE :: f64(math.PI) / f64(180.0)
@(private = "file")
RADIANS_PER_ARC_SECOND :: RADIANS_PER_DEGREE / f64(3600.0)

// An ellipsoid by its semi-major and semi-minor axes, in meters.
@(private)
Ellipsoid :: struct {
	a: f64,
	b: f64,
}

// The square of the eccentricity.
@(private = "file")
ellipsoid_e2 :: proc(self: Ellipsoid) -> f64 {
	return (self.a * self.a - self.b * self.b) / (self.a * self.a)
}

@(private)
AIRY_1830 :: Ellipsoid {
	a = 6_377_563.396,
	b = 6_356_256.909,
}
@(private)
GRS80 :: Ellipsoid {
	a = 6_378_137.0,
	b = 6_356_752.314_1,
}

// A latitude and a longitude in degrees, and a height above the ellipsoid in
// meters.
@(private)
Lat_Lng_Height :: struct {
	latitude:  f64,
	longitude: f64,
	height:    f64,
}

// `position` on `ellipsoid` to Cartesian coordinates (B2 to B5).
@(private)
cartesian_from_lat_lng_height :: proc(ellipsoid: Ellipsoid, position: Lat_Lng_Height) -> [3]f64 {
	phi := position.latitude * RADIANS_PER_DEGREE
	lambda := position.longitude * RADIANS_PER_DEGREE
	// One call for each angle's sine and cosine: separate ones round some
	// angles differently.
	sin_phi, cos_phi := support.sin_cos(phi)
	sin_lambda, cos_lambda := support.sin_cos(lambda)
	e2 := ellipsoid_e2(ellipsoid)
	nu := ellipsoid.a / math.sqrt(1.0 - e2 * sin_phi * sin_phi)
	return {
		(nu + position.height) * cos_phi * cos_lambda,
		(nu + position.height) * cos_phi * sin_lambda,
		((1.0 - e2) * nu + position.height) * sin_phi,
	}
}

// Cartesian coordinates to a latitude, a longitude and a height on
// `ellipsoid` (B6 to B9), iterating until the latitude moves by less than a
// micrometer.
@(private)
lat_lng_height_from_cartesian :: proc(ellipsoid: Ellipsoid, cartesian: [3]f64) -> Lat_Lng_Height {
	x, y, z := expand_values(cartesian)
	latitude_tolerance := f64(1e-6) / f64(6_378_137.0)
	e2 := ellipsoid_e2(ellipsoid)
	p := support.hypot(x, y)
	nu_at :: proc(ellipsoid: Ellipsoid, e2, sin_phi: f64) -> f64 {
		return ellipsoid.a / math.sqrt(1.0 - e2 * sin_phi * sin_phi)
	}
	phi := support.atan(z / (p * (1.0 - e2)))
	for {
		sin_phi := math.sin(phi)
		next := support.atan((z + e2 * nu_at(ellipsoid, e2, sin_phi) * sin_phi) / p)
		change := next - phi
		phi = next
		if abs(change) < latitude_tolerance {
			break
		}
	}
	sin_phi, cos_phi := support.sin_cos(phi)
	return {
		latitude = phi / RADIANS_PER_DEGREE,
		longitude = support.atan2(y, x) / RADIANS_PER_DEGREE,
		height = p / cos_phi - nu_at(ellipsoid, e2, sin_phi),
	}
}

// A seven-parameter Helmert transformation of Cartesian coordinates
// (section 6.2, equation 3).
@(private)
Helmert :: struct {
	translation:          [3]f64,
	scale_ppm:            f64,
	rotation_arc_seconds: [3]f64,
}

@(private)
helmert_apply :: proc(self: ^Helmert, cartesian: [3]f64) -> [3]f64 {
	x, y, z := expand_values(cartesian)
	s := 1.0 + self.scale_ppm * 1e-6
	rx, ry, rz := expand_values(self.rotation_arc_seconds * RADIANS_PER_ARC_SECOND)
	tx, ty, tz := expand_values(self.translation)
	return {tx + s * x - rz * y + ry * z, ty + rz * x + s * y - rx * z, tz - ry * x + rx * y + s * z}
}

// The reverse transformation, as section 6.2 gives it: every parameter
// negated.
@(private = "file")
helmert_reversed :: proc(self: ^Helmert) -> Helmert {
	return {
		translation = -self.translation,
		scale_ppm = -self.scale_ppm,
		rotation_arc_seconds = -self.rotation_arc_seconds,
	}
}

// WGS84 or ETRS89, which differ negligibly here, to OSGB36 (section 6.6,
// table 4). It is up to 3.5 m (95%) from the National Grid's definitive
// transformation, OSTN15.
@(private)
ETRS89_TO_OSGB36 :: Helmert {
	translation          = {-446.448, 125.157, -542.060},
	scale_ppm            = 20.4894,
	rotation_arc_seconds = {-0.1502, -0.2470, -0.8421},
}

// A transverse Mercator projection of an ellipsoid (annex C).
@(private)
Transverse_Mercator :: struct {
	ellipsoid:         Ellipsoid,
	scale:             f64,
	origin_latitude:   f64,
	central_longitude: f64,
	false_easting:     f64,
	false_northing:    f64,
}

// The radii of curvature in the prime vertical and along the meridian,
// scaled by F0, and their ratio less one (C2).
@(private = "file")
Radii :: struct {
	nu:   f64,
	rho:  f64,
	eta2: f64,
}

// A latitude and a longitude in degrees to an easting and a northing in
// meters (C1 to C5).
@(private)
transverse_mercator_forward :: proc(self: ^Transverse_Mercator, latitude, longitude: f64) -> [2]f64 {
	phi := latitude * RADIANS_PER_DEGREE
	sin_phi, cos_phi := support.sin_cos(phi)
	tan2 := support.tan(phi) * support.tan(phi)
	nu, rho, eta2 := expand_values(transverse_mercator_radii(self, phi))
	i := transverse_mercator_meridian_arc(self, phi) + self.false_northing
	ii := nu / 2.0 * sin_phi * cos_phi
	iii := nu / 24.0 * sin_phi * math.pow(cos_phi, 3.0) * (5.0 - tan2 + 9.0 * eta2)
	iiia := nu / 720.0 * sin_phi * math.pow(cos_phi, 5.0) * (61.0 - 58.0 * tan2 + tan2 * tan2)
	iv := nu * cos_phi
	v := nu / 6.0 * math.pow(cos_phi, 3.0) * (nu / rho - tan2)
	vi := nu / 120.0 * math.pow(cos_phi, 5.0) * (5.0 - 18.0 * tan2 + tan2 * tan2 + 14.0 * eta2 - 58.0 * tan2 * eta2)
	d_lambda := (longitude - self.central_longitude) * RADIANS_PER_DEGREE
	return {
		self.false_easting + iv * d_lambda + v * math.pow(d_lambda, 3.0) + vi * math.pow(d_lambda, 5.0),
		i + ii * d_lambda * d_lambda + iii * math.pow(d_lambda, 4.0) + iiia * math.pow(d_lambda, 6.0),
	}
}

// An easting and a northing in meters to a latitude and a longitude in
// degrees (C6 to C9), iterating until the northing of the latitude found
// is within 0.01 mm.
@(private)
transverse_mercator_inverse :: proc(self: ^Transverse_Mercator, easting, northing: f64) -> [2]f64 {
	northing_tolerance := 0.01e-3
	a_f0 := self.ellipsoid.a * self.scale
	phi := (northing - self.false_northing) / a_f0 + self.origin_latitude * RADIANS_PER_DEGREE
	residual := northing - self.false_northing - transverse_mercator_meridian_arc(self, phi)
	for abs(residual) >= northing_tolerance {
		phi += residual / a_f0
		residual = northing - self.false_northing - transverse_mercator_meridian_arc(self, phi)
	}
	tan_phi := support.tan(phi)
	tan2 := tan_phi * tan_phi
	_, cos_phi := support.sin_cos(phi) // merged with `transverse_mercator_radii`'s sine
	sec_phi := 1.0 / cos_phi
	nu, rho, eta2 := expand_values(transverse_mercator_radii(self, phi))
	vii := tan_phi / (2.0 * rho * nu)
	viii := tan_phi / (24.0 * rho * math.pow(nu, 3.0)) * (5.0 + 3.0 * tan2 + eta2 - 9.0 * tan2 * eta2)
	ix := tan_phi / (720.0 * rho * math.pow(nu, 5.0)) * (61.0 + 90.0 * tan2 + 45.0 * tan2 * tan2)
	x := sec_phi / nu
	xi := sec_phi / (6.0 * math.pow(nu, 3.0)) * (nu / rho + 2.0 * tan2)
	xii := sec_phi / (120.0 * math.pow(nu, 5.0)) * (5.0 + 28.0 * tan2 + 24.0 * tan2 * tan2)
	xiia :=
		sec_phi /
		(5040.0 * math.pow(nu, 7.0)) *
		(61.0 + 662.0 * tan2 + 1320.0 * tan2 * tan2 + 720.0 * math.pow(tan2, 3.0))
	d_e := easting - self.false_easting
	latitude := phi - vii * d_e * d_e + viii * math.pow(d_e, 4.0) - ix * math.pow(d_e, 6.0)
	d_lambda := x * d_e - xi * math.pow(d_e, 3.0) + xii * math.pow(d_e, 5.0) - xiia * math.pow(d_e, 7.0)
	return {latitude / RADIANS_PER_DEGREE, self.central_longitude + d_lambda / RADIANS_PER_DEGREE}
}

@(private = "file")
transverse_mercator_radii :: proc(self: ^Transverse_Mercator, phi: f64) -> Radii {
	e2 := ellipsoid_e2(self.ellipsoid)
	// The sine of `support.sin_cos`, whose cosine the callers use: `math.sin`
	// rounds some angles differently.
	sin_phi, _ := support.sin_cos(phi)
	w := 1.0 - e2 * sin_phi * sin_phi
	nu := self.ellipsoid.a * self.scale / math.sqrt(w)
	rho := self.ellipsoid.a * self.scale * (1.0 - e2) / math.pow(w, 1.5)
	return {nu = nu, rho = rho, eta2 = nu / rho - 1.0}
}

// The meridional arc from the true origin's latitude to `phi`, scaled by
// F0 (C3).
@(private = "file")
transverse_mercator_meridian_arc :: proc(self: ^Transverse_Mercator, phi: f64) -> f64 {
	a, b := expand_values(self.ellipsoid)
	n := (a - b) / (a + b)
	n2, n3 := n * n, n * n * n
	phi0 := self.origin_latitude * RADIANS_PER_DEGREE
	d, s := phi - phi0, phi + phi0
	return(
		b *
		self.scale *
		((1.0 + n + 5.0 * n2 / 4.0 + 5.0 * n3 / 4.0) * d -
				(3.0 * n + 3.0 * n2 + 21.0 * n3 / 8.0) * math.sin(d) * math.cos(s) +
				(15.0 * n2 / 8.0 + 15.0 * n3 / 8.0) * math.sin(2.0 * d) * math.cos(2.0 * s) -
				(35.0 * n3 / 24.0) * math.sin(3.0 * d) * math.cos(3.0 * s)) \
	)
}

// The National Grid's projection of OSGB36 (annex A.2).
@(private)
NATIONAL_GRID_PROJECTION :: Transverse_Mercator {
	ellipsoid         = AIRY_1830,
	scale             = 0.999_601_271_7,
	origin_latitude   = 49.0,
	central_longitude = -2.0,
	false_easting     = 400_000.0,
	false_northing    = -100_000.0,
}

// A WGS84 latitude and longitude at sea level to a National Grid easting
// and northing.
@(private)
easting_northing_from_wgs84 :: proc(latitude, longitude: f64) -> [2]f64 {
	wgs84 := cartesian_from_lat_lng_height(GRS80, {latitude = latitude, longitude = longitude, height = 0.0})
	etrs89_to_osgb36 := ETRS89_TO_OSGB36
	osgb36 := lat_lng_height_from_cartesian(AIRY_1830, helmert_apply(&etrs89_to_osgb36, wgs84))
	projection := NATIONAL_GRID_PROJECTION
	return transverse_mercator_forward(&projection, osgb36.latitude, osgb36.longitude)
}

// The guide's way back from a National Grid easting and northing to WGS84:
// the projection's inverse series, then the Helmert transformation
// reversed. Over Britain it lands a few millimeters from the point that
// `easting_northing_from_wgs84` takes there, since the reversed
// transformation isn't quite the inverse and the height it leaves out isn't
// zero.
@(private = "file")
approximate_wgs84_from_easting_northing :: proc(easting, northing: f64) -> [2]f64 {
	projection := NATIONAL_GRID_PROJECTION
	latitude, longitude := expand_values(transverse_mercator_inverse(&projection, easting, northing))
	osgb36 := cartesian_from_lat_lng_height(AIRY_1830, {latitude = latitude, longitude = longitude, height = 0.0})
	etrs89_to_osgb36 := ETRS89_TO_OSGB36
	osgb36_to_etrs89 := helmert_reversed(&etrs89_to_osgb36)
	wgs84 := lat_lng_height_from_cartesian(GRS80, helmert_apply(&osgb36_to_etrs89, osgb36))
	return {wgs84.latitude, wgs84.longitude}
}

// A National Grid easting and northing to the WGS84 latitude and longitude
// that `easting_northing_from_wgs84` takes back to it within a
// micrometer. Each step moves the target of the guide's way back by what is
// left.
@(private)
wgs84_from_easting_northing :: proc(easting, northing: f64) -> [2]f64 {
	tolerance := 1e-6
	max_steps := 8
	target := [2]f64{easting, northing}
	lat_lng := approximate_wgs84_from_easting_northing(easting, northing)
	for _ in 0 ..< max_steps {
		reached_easting, reached_northing := expand_values(easting_northing_from_wgs84(lat_lng[0], lat_lng[1]))
		easting_left, northing_left := easting - reached_easting, northing - reached_northing
		if support.hypot(easting_left, northing_left) < tolerance {
			break
		}
		target += {easting_left, northing_left}
		lat_lng = approximate_wgs84_from_easting_northing(target[0], target[1])
	}
	return lat_lng
}

// The side of an Ordnance Survey level 0 tile in meters. Level 0 is 5 by 6
// of them from E -238375, N 1376256.
@(private = "file")
LEVEL_0_TILE_SIZE :: f64(229_376.0)

// The tile zoom of OS level 0: the registered tile 0/0/0 is the 8 by 8
// square of level 0 tiles around Great Britain.
@(private = "file")
LEVEL_0_ZOOM :: i32(3)

// The converter of `national_grid`.
@(private = "file")
National_Grid :: struct {
	crs_converter: mln_style.Crs_Converter,
	allocator:     runtime.Allocator, // the box's allocator
}

@(private = "file", rodata)
national_grid_vtable := mln_style.Crs_Converter_VTable {
	forward = national_grid_forward,
	inverse = national_grid_inverse,
	destroy = national_grid_destroy,
}

@(private = "file")
national_grid_forward :: proc(
	converter: ^mln_style.Crs_Converter,
	coords: []mln_style.Crs_Lat_Lng,
	positions: []mln_style.Crs_Point,
) {
	for i in 0 ..< min(len(positions), len(coords)) {
		easting, northing := expand_values(easting_northing_from_wgs84(coords[i].latitude, coords[i].longitude))
		positions[i] = mln_style.Crs_Point{easting, northing}
	}
}

@(private = "file")
national_grid_inverse :: proc(
	converter: ^mln_style.Crs_Converter,
	positions: []mln_style.Crs_Point,
	coords: []mln_style.Crs_Lat_Lng,
) {
	for i in 0 ..< min(len(coords), len(positions)) {
		latitude, longitude := expand_values(wgs84_from_easting_northing(positions[i].x, positions[i].y))
		coords[i] = mln_style.Crs_Lat_Lng{latitude, longitude}
	}
}

@(private = "file")
national_grid_destroy :: proc(converter: ^mln_style.Crs_Converter) {
	self := container_of(converter, National_Grid, "crs_converter")
	free(self, self.allocator)
}

// EPSG:27700, the British National Grid, under `name`: WGS84 through the
// Helmert transformation, on Ordnance Survey's tile grid, where a tile's
// zoom is its OS level plus 3. Copies `name`. Returns memory from
// `allocator`; free it with `mln_style.crs_destroy`.
@(private)
national_grid :: proc(name: string, allocator := context.allocator) -> mln_style.Crs {
	converter := new_clone(
		National_Grid{crs_converter = {vtable = &national_grid_vtable}, allocator = allocator},
		allocator,
	)
	return mln_style.crs_make(
		name,
		&converter.crs_converter,
		mln_style.Tile_Matrix_Set {
			mln_style.Crs_Point{-238_375.0, 1_376_256.0},
			LEVEL_0_TILE_SIZE * f64(i32(1) << u32(LEVEL_0_ZOOM)),
		},
		{40.0, 70.0},
		allocator,
	)
}

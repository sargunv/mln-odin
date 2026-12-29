# GeoJSON moved to the world square, as mln-rs moves it

`features_to_world.txt` is what
`port__sources__geojson__reproject__moves_features_as_rust` of `style`
checks `features_to_world` against. Each line has a case's number, then each
moved feature's geometry: its kind, its lengths and the bits of its positions
(`nan` for any NaN), or `none`. The features come from a seeded generator that
the test repeats: every kind of geometry, positions past the latitude range,
past the poles and around the world more than once, and ones that aren't
numbers. The cases take turns with three worlds: Mercator, a projection of the
latitudes -60 to 70 and one of -60 to 90, both without a place for longitudes
past 300.

A Rust program writes it.

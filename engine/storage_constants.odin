package mln_engine

import "core:time"

// The storage's defaults and URL protocols.

DEFAULT_MAX_CACHE_SIZE :: u64(50 * 1024 * 1024)

@(private)
DEFAULT_RATE_LIMIT_TIMEOUT :: 5 * time.Second

ASSET_PROTOCOL :: "asset://"
@(private)
FILE_PROTOCOL :: "file://"
@(private)
MBTILES_PROTOCOL :: "mbtiles://"
@(private)
PMTILES_PROTOCOL :: "pmtiles://"
@(private)
DEFAULT_MAXIMUM_CONCURRENT_REQUESTS :: u32(20)

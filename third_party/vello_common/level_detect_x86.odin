#+build amd64
package mln_third_party_vello_common

import "core:sys/info"

// The best level that this CPU has.
level_detect :: proc "contextless" () -> Level {
	return .Fused if info.cpu_features() >= {.fma, .avx2} else .Separate
}

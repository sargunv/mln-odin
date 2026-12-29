#+build !amd64
package mln_third_party_vello_common

// The level of this target.
level_detect :: proc "contextless" () -> Level {
	return .Fused when HAS_FUSED else .Separate
}

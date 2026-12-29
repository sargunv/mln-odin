package mln_support_testkit

// Comparing a test's text with the SHA-256 of the expected one, where the
// repository can't hold the text itself: it quotes a font of macOS.

import "core:crypto/sha2"
import "core:encoding/hex"
import "core:os"
import "core:strings"
import "core:testing"

// The SHA-256 of `data` in lowercase hex. Returns memory from `allocator`.
sha256_hex :: proc(data: []u8, allocator := context.temp_allocator) -> string {
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, data)
	digest: [sha2.DIGEST_SIZE_256]u8
	sha2.final(&ctx, digest[:])
	return string(hex.encode(digest[:], allocator) or_else nil)
}

// Checks that the SHA-256 of `got` is `want`, in lowercase hex. If not, the test
// fails, and `got` is written to `digest-mismatches/<name>` in the directory of
// the artifacts, `MLN_ODIN_OUT` or else the repository's `target`.
expect_sha256 :: proc(t: ^testing.T, name, want, got: string, loc := #caller_location) -> bool {
	actual := sha256_hex(transmute([]u8)got)
	if actual == want {
		return true
	}
	out := os.get_env("MLN_ODIN_OUT", context.temp_allocator)
	if out == "" {
		out = strings.concatenate({repo_root(), "/target"}, context.temp_allocator)
	}
	path := strings.concatenate({out, "/digest-mismatches/", name}, context.temp_allocator)
	err := os.make_directory_all(os.dir(path))
	if err == nil || err == .Exist {
		err = os.write_entire_file(path, got)
	}
	note := "it is in" if err == nil else "it could not be written to"
	testing.expectf(
		t,
		false,
		"%s: the text's SHA-256 is %s, recorded %s; %s %s",
		name,
		actual,
		want,
		note,
		path,
		loc = loc,
	)
	return false
}

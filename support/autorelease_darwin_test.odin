#+build darwin
#+test
#+private file
package mln_support

import NS "core:sys/darwin/Foundation"
import "core:testing"
import "mln:support/testkit"

@(test)
port__autorelease__scope_releases_what_was_autoreleased_inside :: proc(t: ^testing.T) {
	testkit.begin(t)
	obj := NS.Object.alloc()->init()
	defer obj->release()
	{
		autorelease_scope()
		obj->retain()
		obj->autorelease()
		testing.expect_value(t, obj->retainCount(), 2)
		{
			autorelease_scope() // nested pools drain on their own
			obj->retain()
			obj->autorelease()
			testing.expect_value(t, obj->retainCount(), 3)
		}
		testing.expect_value(t, obj->retainCount(), 2)
	}
	testing.expect_value(t, obj->retainCount(), 1)
}

#+build !windows
package tool_policy

import "core:sys/posix"
import "core:testing"

@(test)
test_process_is_privileged_follows_effective_user_id :: proc(t: ^testing.T) {
	expected := posix.geteuid() == 0
	assert(
		process_is_privileged() == expected,
		"expected process_is_privileged to be true only for effective user ID 0",
	)
}

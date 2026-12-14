#+build !windows
package tool_policy

import "core:sys/posix"

// Reports whether Mimir runs as root (effective user ID 0).
process_is_privileged :: proc() -> bool {
	return posix.geteuid() == 0
}

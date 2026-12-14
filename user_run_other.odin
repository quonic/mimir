#+build !windows
package main

import "builtin_tools"
import "core:fmt"
import "core:os"
import "core:sys/posix"
import "session"

// Runs command in the default shell on the terminal of Mimir and waits for it. The command is
// in the session and process group of Mimir, so it has the terminal: sudo can ask for a
// password. While it runs, Mimir ignores SIGINT and SIGQUIT, so Ctrl+C stops only the command.
user_terminal_run :: proc(command, workingDirectory: string) -> session.User_Run_Result {
	desc := os.Process_Desc {
		command     = []string{builtin_tools.get_default_shell(), "-c", command},
		working_dir = workingDirectory,
		stdin       = os.stdin,
		stdout      = os.stdout,
		stderr      = os.stderr,
	}
	process, startErr := os.process_start(desc)
	if startErr != nil {
		return session.User_Run_Result{startError = fmt.tprint(startErr)}
	}
	// The handlers change after the start, so the command keeps the default handlers.
	previousInterrupt := posix.signal(.SIGINT, auto_cast posix.SIG_IGN)
	previousQuit := posix.signal(.SIGQUIT, auto_cast posix.SIG_IGN)
	defer {
		posix.signal(.SIGINT, previousInterrupt)
		posix.signal(.SIGQUIT, previousQuit)
	}
	processState, waitErr := os.process_wait(process)
	if waitErr != nil {
		return session.User_Run_Result{started = true, exitCode = -1}
	}
	if processState.signal != 0 {
		return session.User_Run_Result{started = true, exitCode = 128 + processState.signal}
	}
	return session.User_Run_Result{started = true, exitCode = processState.exit_code}
}

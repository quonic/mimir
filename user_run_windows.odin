#+build windows
package main

import "builtin_tools"
import "core:fmt"
import "core:os"
import win32 "core:sys/windows"
import "session"

// Runs command in Windows PowerShell on the console of Mimir and waits for it. While it runs,
// Mimir handles Ctrl+C and Ctrl+Break itself, so they stop only the command. A handler routine
// is not inherited, unlike SetConsoleCtrlHandler(nil, TRUE).
user_terminal_run :: proc(command, workingDirectory: string) -> session.User_Run_Result {
	desc := os.Process_Desc {
		command     = []string {
			builtin_tools.get_default_shell(),
			"-NoProfile",
			"-Command",
			command,
		},
		working_dir = workingDirectory,
		stdin       = os.stdin,
		stdout      = os.stdout,
		stderr      = os.stderr,
	}
	process, startErr := os.process_start(desc)
	if startErr != nil {
		return session.User_Run_Result{startError = fmt.tprint(startErr)}
	}
	win32.SetConsoleCtrlHandler(user_run_ctrl_handler, true)
	defer win32.SetConsoleCtrlHandler(user_run_ctrl_handler, false)
	processState, waitErr := os.process_wait(process)
	if waitErr != nil {
		return session.User_Run_Result{started = true, exitCode = -1}
	}
	return session.User_Run_Result{started = true, exitCode = processState.exit_code}
}

@(private = "file")
user_run_ctrl_handler :: proc "system" (ctrlType: win32.DWORD) -> win32.BOOL {
	return win32.BOOL(ctrlType == win32.CTRL_C_EVENT || ctrlType == win32.CTRL_BREAK_EVENT)
}

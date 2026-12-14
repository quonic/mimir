#+build !windows
package builtin_tools

import "core:fmt"
import "core:os"
import "core:testing"

// Runs script in bash with terminal_process_exec. The caller deletes stdout and stderr.
@(private = "file")
run_bash :: proc(
	script: string,
	workingDirectory := "",
	environment: []string = nil,
	noNewPrivileges := false,
) -> (
	exitCode: int,
	stdout: string,
	stderr: string,
	err: os.Error,
) {
	desc := os.Process_Desc {
		command     = []string{"/bin/bash", "-c", script},
		working_dir = workingDirectory,
		env         = environment,
	}
	stdoutBytes, stderrBytes: []byte
	exitCode, stdoutBytes, stderrBytes, err = terminal_process_exec(desc, noNewPrivileges)
	return exitCode, string(stdoutBytes), string(stderrBytes), err
}

@(test)
test_terminal_process_has_no_controlling_terminal :: proc(t: ^testing.T) {
	// sudo, ssh and gpg read passwords from /dev/tty. A process with no controlling terminal
	// cannot open it, so these prompts fail at once instead of taking over the terminal UI.
	exitCode, stdout, stderr, err := run_bash(
		`if (exec 3</dev/tty) 2>/dev/null; then echo has-tty; else echo no-tty; fi`,
	)
	defer delete(stdout)
	defer delete(stderr)
	assert(err == nil, fmt.tprintf("expected no error, got %v", err))
	assert(exitCode == 0, fmt.tprintf("expected exit code 0, got %d", exitCode))
	assert(stdout == "no-tty\n", fmt.tprintf("expected %q, got %q", "no-tty\n", stdout))
	_ = t
}

@(test)
test_terminal_process_runs_in_a_new_session :: proc(t: ^testing.T) {
	when ODIN_OS == .Linux {
		// Field 6 of /proc/<pid>/stat is the session ID. The comm field of bash has no spaces.
		exitCode, stdout, stderr, err := run_bash(
			`read -r -a fields < /proc/$$/stat; ` +
			`if [ "${fields[5]}" = "$$" ]; then echo leader; else echo other; fi`,
		)
		defer delete(stdout)
		defer delete(stderr)
		assert(err == nil, fmt.tprintf("expected no error, got %v", err))
		assert(exitCode == 0, fmt.tprintf("expected exit code 0, got %d", exitCode))
		assert(
			stdout == "leader\n",
			fmt.tprintf("expected the shell to lead its own session, got %q", stdout),
		)
	}
	_ = t
}

@(test)
test_terminal_process_stdin_is_empty :: proc(t: ^testing.T) {
	exitCode, stdout, stderr, err := run_bash(`cat; echo done`)
	defer delete(stdout)
	defer delete(stderr)
	assert(err == nil, fmt.tprintf("expected no error, got %v", err))
	assert(exitCode == 0, fmt.tprintf("expected exit code 0, got %d", exitCode))
	assert(stdout == "done\n", fmt.tprintf("expected %q, got %q", "done\n", stdout))
	_ = t
}

@(test)
test_terminal_process_returns_exit_code_and_stderr :: proc(t: ^testing.T) {
	exitCode, stdout, stderr, err := run_bash(`echo out; echo err >&2; exit 3`)
	defer delete(stdout)
	defer delete(stderr)
	assert(err == nil, fmt.tprintf("expected no error, got %v", err))
	assert(exitCode == 3, fmt.tprintf("expected exit code 3, got %d", exitCode))
	assert(stdout == "out\n", fmt.tprintf("expected stdout %q, got %q", "out\n", stdout))
	assert(stderr == "err\n", fmt.tprintf("expected stderr %q, got %q", "err\n", stderr))
	_ = t
}

@(test)
test_terminal_process_reports_signal_as_exit_code :: proc(t: ^testing.T) {
	exitCode, stdout, stderr, err := run_bash(`kill -TERM $$`)
	defer delete(stdout)
	defer delete(stderr)
	assert(err == nil, fmt.tprintf("expected no error, got %v", err))
	// SIGTERM is 15 on every supported platform.
	assert(exitCode == 128 + 15, fmt.tprintf("expected exit code 143, got %d", exitCode))
	_ = t
}

@(test)
test_terminal_process_reads_large_output_on_both_pipes :: proc(t: ^testing.T) {
	// Each stream is larger than a pipe buffer. Reading one pipe to the end before the other
	// would block the process.
	SIZE :: 200000
	exitCode, stdout, stderr, err := run_bash(
		fmt.tprintf(
			`for i in 1 2; do head -c %d /dev/zero | tr '\0' a; ` +
			`head -c %d /dev/zero | tr '\0' b >&2; done`,
			SIZE / 2,
			SIZE / 2,
		),
	)
	defer delete(stdout)
	defer delete(stderr)
	assert(err == nil, fmt.tprintf("expected no error, got %v", err))
	assert(exitCode == 0, fmt.tprintf("expected exit code 0, got %d", exitCode))
	assert(len(stdout) == SIZE, fmt.tprintf("expected %d stdout bytes, got %d", SIZE, len(stdout)))
	assert(len(stderr) == SIZE, fmt.tprintf("expected %d stderr bytes, got %d", SIZE, len(stderr)))
	_ = t
}

@(test)
test_terminal_process_uses_working_directory_and_environment :: proc(t: ^testing.T) {
	exitCode, stdout, stderr, err := run_bash(
		`printf '%s %s' "$PWD" "$MIMIR_TEST_VALUE"`,
		"/",
		[]string{"MIMIR_TEST_VALUE=marker"},
	)
	defer delete(stdout)
	defer delete(stderr)
	assert(err == nil, fmt.tprintf("expected no error, got %v", err))
	assert(exitCode == 0, fmt.tprintf("expected exit code 0, got %d", exitCode))
	assert(stdout == "/ marker", fmt.tprintf("expected %q, got %q", "/ marker", stdout))
	_ = t
}

@(test)
test_terminal_process_sets_no_new_privileges :: proc(t: ^testing.T) {
	when ODIN_OS == .Linux {
		exitCode, stdout, stderr, err := run_bash(
			`grep NoNewPrivs /proc/self/status`,
			noNewPrivileges = true,
		)
		defer delete(stdout)
		defer delete(stderr)
		assert(err == nil, fmt.tprintf("expected no error, got %v", err))
		assert(exitCode == 0, fmt.tprintf("expected exit code 0, got %d", exitCode))
		assert(
			stdout == "NoNewPrivs:\t1\n",
			fmt.tprintf("expected the no_new_privs flag to be set, got %q", stdout),
		)
	}
	_ = t
}

@(test)
test_terminal_process_reports_missing_program :: proc(t: ^testing.T) {
	desc := os.Process_Desc {
		command = []string{"/nonexistent/mimir-test-program"},
	}
	exitCode, stdout, stderr, err := terminal_process_exec(desc)
	defer delete(stdout)
	defer delete(stderr)
	assert(err != nil, "expected an error for a program that does not exist, got none")
	assert(exitCode == 0, fmt.tprintf("expected exit code 0 with the error, got %d", exitCode))
	_ = t
}

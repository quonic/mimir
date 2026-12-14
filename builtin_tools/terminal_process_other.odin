#+build !windows
package builtin_tools

import "core:c"
import "core:os"
import "core:strings"
import "core:sys/linux"
import "core:sys/posix"

@(private = "file")
PIPE_READ :: 0
@(private = "file")
PIPE_WRITE :: 1
// The prctl operation that sets the no_new_privs flag of the calling thread (linux/prctl.h).
@(private = "file")
PR_SET_NO_NEW_PRIVS :: 38

// Runs the command of desc to completion and returns its exit code and output. desc.command[0]
// is the path of the program: PATH is not searched. Standard input is /dev/null. A process that
// a signal stops gets the exit code 128 + the signal number, as in a shell.
//
// os.process_exec starts the process in the session of Mimir, so the process keeps the
// controlling terminal of the user. Programs that ask for a password or passphrase (sudo, ssh,
// gpg, git) open /dev/tty and do not read standard input. In the terminal UI, the prompt writes
// over the screen and takes keystrokes from Mimir, and the agent waits for the command forever.
// sudo can also use the cached credentials of that terminal and run the command as root with no
// prompt. This procedure starts the process in a new session that has no controlling terminal,
// so these programs fail at once.
//
// When noNewPrivileges is true, on Linux the process runs with the no_new_privs flag, which its
// children inherit: setuid and setgid bits and file capabilities do not give more privileges,
// so sudo, su, doas and pkexec cannot run as root. If the flag cannot be set, the command does
// not run. On other platforms noNewPrivileges has no effect.
terminal_process_exec :: proc(
	desc: os.Process_Desc,
	noNewPrivileges := false,
	allocator := context.allocator,
) -> (
	exitCode: int,
	stdout: []byte,
	stderr: []byte,
	err: os.Error,
) {
	if len(desc.command) == 0 {
		return 0, nil, nil, .Invalid_Command
	}

	// The child cannot allocate: after fork, the child of a process that has threads can call
	// only async-signal-safe functions. Everything that it uses is made here.
	path := strings.clone_to_cstring(desc.command[0], context.temp_allocator)
	arguments := make([]cstring, len(desc.command) + 1, context.temp_allocator)
	for argument, index in desc.command {
		arguments[index] = strings.clone_to_cstring(argument, context.temp_allocator)
	}
	environment := posix.environ
	if desc.env != nil {
		entries := make([]cstring, len(desc.env) + 1, context.temp_allocator)
		for entry, index in desc.env {
			entries[index] = strings.clone_to_cstring(entry, context.temp_allocator)
		}
		environment = raw_data(entries)
	}
	workingDirectory: cstring
	if desc.working_dir != "" {
		workingDirectory = strings.clone_to_cstring(desc.working_dir, context.temp_allocator)
	}

	nullFD := posix.open("/dev/null", {.CLOEXEC})
	if nullFD == -1 {
		return 0, nil, nil, terminal_last_error()
	}
	defer posix.close(nullFD)

	// The pipes for standard output, standard error and the exec status. The child writes the
	// errno of a failed setup or execve to the status pipe. A successful execve closes the
	// pipe, because all the pipe ends are close-on-exec.
	stdoutPipe := [2]posix.FD{-1, -1}
	stderrPipe := [2]posix.FD{-1, -1}
	statusPipe := [2]posix.FD{-1, -1}
	defer {
		terminal_close_pipe(&stdoutPipe)
		terminal_close_pipe(&stderrPipe)
		terminal_close_pipe(&statusPipe)
	}
	terminal_open_pipe(&stdoutPipe) or_return
	terminal_open_pipe(&stderrPipe) or_return
	terminal_open_pipe(&statusPipe) or_return

	pid := posix.fork()
	if pid == -1 {
		return 0, nil, nil, terminal_last_error()
	}
	if pid == 0 {
		// A new session has no controlling terminal. The child of fork is not a process group
		// leader, so setsid cannot fail.
		posix.setsid()
		if posix.dup2(nullFD, posix.STDIN_FILENO) == -1 ||
		   posix.dup2(stdoutPipe[PIPE_WRITE], posix.STDOUT_FILENO) == -1 ||
		   posix.dup2(stderrPipe[PIPE_WRITE], posix.STDERR_FILENO) == -1 {
			terminal_child_fail(statusPipe[PIPE_WRITE])
		}
		if workingDirectory != nil && posix.chdir(workingDirectory) != .OK {
			terminal_child_fail(statusPipe[PIPE_WRITE])
		}
		when ODIN_OS == .Linux {
			if noNewPrivileges {
				if errno := linux.prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0); errno != .NONE {
					terminal_child_fail(statusPipe[PIPE_WRITE], c.int(errno))
				}
			}
		}
		posix.execve(path, raw_data(arguments), environment)
		terminal_child_fail(statusPipe[PIPE_WRITE])
	}

	// The parent closes its copies of the write ends, so the reads end when the process and
	// its children close theirs.
	terminal_close(&stdoutPipe[PIPE_WRITE])
	terminal_close(&stderrPipe[PIPE_WRITE])
	terminal_close(&statusPipe[PIPE_WRITE])

	childErrno: c.int
	for {
		count := posix.read(statusPipe[PIPE_READ], cast([^]byte)&childErrno, size_of(childErrno))
		if count == -1 && posix.errno() == .EINTR {
			continue
		}
		if count != size_of(childErrno) {
			childErrno = 0
		}
		break
	}
	if childErrno != 0 {
		terminal_wait(pid)
		return 0, nil, nil, os.Platform_Error(childErrno)
	}

	stdoutBuffer := make([dynamic]byte, allocator)
	stderrBuffer := make([dynamic]byte, allocator)
	readErr := terminal_read_outputs(
		stdoutPipe[PIPE_READ],
		stderrPipe[PIPE_READ],
		&stdoutBuffer,
		&stderrBuffer,
	)
	if readErr != nil {
		// Stop the process group, so that the wait below does not block on a process that
		// writes to a pipe that is no longer read.
		posix.kill(-pid, .SIGKILL)
	}
	exitCode, err = terminal_wait(pid)
	if readErr != nil {
		err = readErr
	}
	return exitCode, stdoutBuffer[:], stderrBuffer[:], err
}

// Reads standard output and standard error of the process into the buffers until both pipes
// are closed. Both pipes are read together, so that a process that fills one of them does not
// block.
@(private = "file")
terminal_read_outputs :: proc(
	stdoutFD, stderrFD: posix.FD,
	stdoutBuffer, stderrBuffer: ^[dynamic]byte,
) -> os.Error {
	// poll ignores entries with a negative file descriptor, so a closed pipe gets -1.
	entries := [2]posix.pollfd{{fd = stdoutFD, events = {.IN}}, {fd = stderrFD, events = {.IN}}}
	buffers := [2]^[dynamic]byte{stdoutBuffer, stderrBuffer}
	openCount := len(entries)
	chunk: [4096]byte
	for openCount > 0 {
		if posix.poll(raw_data(entries[:]), posix.nfds_t(len(entries)), -1) == -1 {
			if posix.errno() == .EINTR {
				continue
			}
			return terminal_last_error()
		}
		for &entry, index in entries {
			if entry.fd == -1 || entry.revents == {} {
				continue
			}
			count := posix.read(entry.fd, raw_data(chunk[:]), len(chunk))
			if count > 0 {
				append(buffers[index], ..chunk[:count])
				continue
			}
			if count == -1 && posix.errno() == .EINTR {
				continue
			}
			// End of file, or the pipe cannot be read.
			entry.fd = -1
			openCount -= 1
		}
	}
	return nil
}

// Waits for the process to end and returns its exit code.
@(private = "file")
terminal_wait :: proc(pid: posix.pid_t) -> (exitCode: int, err: os.Error) {
	status: c.int
	for posix.waitpid(pid, &status, {}) == -1 {
		if posix.errno() != .EINTR {
			return 0, terminal_last_error()
		}
	}
	// WIFEXITED comes first: on Linux, posix.WIFSIGNALED is also true for exit status 0.
	if posix.WIFEXITED(status) {
		return int(posix.WEXITSTATUS(status)), nil
	}
	if posix.WIFSIGNALED(status) {
		return 128 + int(posix.WTERMSIG(status)), nil
	}
	return 0, nil
}

// Opens a pipe. Both ends are close-on-exec, so that no other process inherits them.
@(private = "file")
terminal_open_pipe :: proc(pipe: ^[2]posix.FD) -> os.Error {
	if posix.pipe(pipe) != .OK {
		pipe^ = {-1, -1}
		return terminal_last_error()
	}
	for fd in pipe {
		if posix.fcntl(fd, .SETFD, c.int(posix.FD_CLOEXEC)) == -1 {
			return terminal_last_error()
		}
	}
	return nil
}

@(private = "file")
terminal_close_pipe :: proc(pipe: ^[2]posix.FD) {
	terminal_close(&pipe[PIPE_READ])
	terminal_close(&pipe[PIPE_WRITE])
}

// Closes fd if it is open, and sets it to -1.
@(private = "file")
terminal_close :: proc(fd: ^posix.FD) {
	if fd^ != -1 {
		posix.close(fd^)
		fd^ = -1
	}
}

// Sends code, or errno when code is 0, to the parent through statusFD and ends the child. It
// uses only async-signal-safe functions.
@(private = "file")
terminal_child_fail :: proc(statusFD: posix.FD, code: c.int = 0) -> ! {
	code := code
	if code == 0 {
		code = c.int(posix.errno())
	}
	posix.write(statusFD, cast([^]byte)&code, size_of(code))
	posix._exit(127)
}

@(private = "file")
terminal_last_error :: proc() -> os.Error {
	return os.Platform_Error(posix.errno())
}

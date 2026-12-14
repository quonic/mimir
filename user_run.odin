package main

import "console"
import "core:fmt"
import "core:os"
import "core:strings"
import term_input "console/input"
import "session"

// A command that the user agreed, in the approval overlay, to run in their own terminal
// (privilegeEscalation askUser). run_app runs it after the current input, because run_app owns
// the terminal state.
User_Run_Request :: struct {
	active:           bool,
	toolCallID:       string,
	command:          string,
	workingDirectory: string,
}

app_clear_user_run_request :: proc(state: ^App_State) {
	request := &state.userRunRequest
	delete(request.toolCallID, context.allocator)
	delete(request.command, context.allocator)
	delete(request.workingDirectory, context.allocator)
	request^ = {}
}

// Takes the command of the shown user-run approval as the pending user run.
app_request_user_run :: proc(state: ^App_State) {
	view := &state.approvalView
	app_clear_user_run_request(state)
	state.userRunRequest = User_Run_Request {
		active           = true,
		toolCallID       = strings.clone(view.toolCallID, context.allocator),
		command          = strings.clone(view.action.command, context.allocator),
		workingDirectory = strings.clone(view.action.workingDirectory, context.allocator),
	}
	state.status = "Running the command in your terminal"
}

// Leaves the terminal UI, runs the pending user run in the user's terminal, waits for Enter and
// returns to the terminal UI. The command reads the terminal itself, so sudo asks the user for
// the password directly: the password does not go through Mimir. The session gets the exit
// code.
app_run_user_command :: proc(state: ^App_State, rawState: ^console.Raw_Terminal_State) {
	if !state.userRunRequest.active {
		return
	}
	defer app_clear_user_run_request(state)
	request := state.userRunRequest

	app_leave_terminal_ui(rawState)
	displayCommand := approval_display_text(request.command, context.temp_allocator)
	displayDirectory := approval_display_text(request.workingDirectory, context.temp_allocator)
	_, _ = console.write(
		fmt.tprintf(
			"\r\nMimir: running this command for the agent, in %s:\r\n\r\n    %s\r\n\r\n",
			displayDirectory,
			displayCommand,
		),
	)
	result := user_terminal_run(request.command, request.workingDirectory)
	if result.started {
		_, _ = console.write(
			fmt.tprintf("\r\nMimir: the command exited with code %d.\r\n", result.exitCode),
		)
	} else {
		_, _ = console.write(
			fmt.tprintf("\r\nMimir: the command could not start: %s\r\n", result.startError),
		)
	}
	_, _ = console.write("Press Enter to return to Mimir.")
	app_wait_for_enter()
	app_enter_terminal_ui(state, rawState)

	_ = session.session_complete_user_run(state.session, request.toolCallID, result)
	_ = app_drain_session_events(state)
}

// Restores the terminal that Mimir changed in run_app: the normal screen, the cursor, no mouse
// tracking or bracketed paste, and cooked input.
app_leave_terminal_ui :: proc(rawState: ^console.Raw_Terminal_State) {
	_, _ = console.set_mouse_tracking_sgr(.Drag, false)
	_, _ = console.set_bracketed_paste_mode(false)
	_, _ = console.write(console.terminal_app_stop_sequence())
	console.restore_raw_input_mode(rawState)
}

// Sets up the terminal for the terminal UI again, after app_leave_terminal_ui.
app_enter_terminal_ui :: proc(state: ^App_State, rawState: ^console.Raw_Terminal_State) {
	rawState^, _ = console.enable_raw_input_mode()
	_, _ = console.write(console.terminal_app_start_sequence())
	_, _ = console.set_mouse_tracking_sgr(.Drag, true)
	_, _ = console.set_bracketed_paste_mode(true)
	if state.inputState.protocol == .Kitty {
		// The keyboard flags belong to the alternate screen, so they are set again.
		_, _ = console.write(term_input.KITTY_KEYBOARD_FLAGS_SEQUENCE)
	}
	app_refresh_terminal_size(state)
}

// Reads standard input, in cooked mode, until the end of a line.
app_wait_for_enter :: proc() {
	buffer: [1]byte
	for {
		count, err := os.read(os.stdin, buffer[:])
		if err != nil || count <= 0 || buffer[0] == '\n' {
			return
		}
	}
}

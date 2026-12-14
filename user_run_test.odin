package main

import "core:fmt"
import "core:testing"
import "session"
import "tool_policy"

@(test)
test_user_run_overlay_offers_run_and_deny :: proc(t: ^testing.T) {
	state := app_init(context.allocator)
	defer app_destroy(&state)
	app_show_session_event(
		&state,
		session.Approval_Requested {
			toolCallID = "call-1",
			action = tool_policy.Permission_Action {
				effect = .Execute,
				command = "sudo make install",
				workingDirectory = "/repo",
				escalation = true,
			},
			safety = session.Approval_Safety{status = .Not_Checked},
			userRun = true,
		},
	)
	assert(app_has_overlay(&state, Approval_Overlay), "expected the approval overlay")
	sequence := render_app_frame_sequence(&state, 24, 100, context.temp_allocator)
	assert(contains_string(sequence, "Run in my terminal"), "expected the run choice")
	assert(!contains_string(sequence, "Allow session"), "expected no session grant choice")
	assert(!contains_string(sequence, "Allow always"), "expected no persistent grant choice")

	// The arrow keys and the number keys move between the two choices only.
	app_move_approval_choice(&state, 1)
	assert(state.approvalView.choice == .Deny, "expected Down to select Deny")
	app_move_approval_choice(&state, 1)
	assert(state.approvalView.choice == .Allow_Once, "expected Down to wrap to Run")
	assert(app_handle_approval_input(&state, '3'), "expected key 3 to be handled")
	assert(state.approvalView.choice == .Allow_Once, "expected key 3 to change nothing")
	assert(app_handle_approval_input(&state, '2'), "expected key 2 to be handled")
	assert(state.approvalView.choice == .Deny, "expected key 2 to select Deny")

	// Choosing Run hands the command to run_app instead of to the tool worker.
	app_apply_approval_choice(&state, .Allow_Once)
	assert(state.userRunRequest.active, "expected a pending user run")
	assert(
		state.userRunRequest.command == "sudo make install" &&
		state.userRunRequest.workingDirectory == "/repo" &&
		state.userRunRequest.toolCallID == "call-1",
		"expected the user run to carry the command of the approval",
	)
	_ = t
}

@(test)
test_user_terminal_run_returns_the_exit_code :: proc(t: ^testing.T) {
	// "exit 3" works in bash and in Windows PowerShell.
	result := user_terminal_run("exit 3", ".")
	assert(result.started, fmt.tprintf("expected the command to start: %s", result.startError))
	assert(result.exitCode == 3, fmt.tprintf("expected exit code 3, got %d", result.exitCode))

	missing := user_terminal_run("exit 0", "/nonexistent/mimir-user-run")
	assert(!missing.started, "expected a missing working directory to stop the start")
	_ = t
}

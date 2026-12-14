package tool_policy

import "core:fmt"
import "core:testing"

@(test)
test_command_uses_escalation_detects_default_programs :: proc(t: ^testing.T) {
	cases := [?]struct {
		command:  string,
		expected: bool,
	} {
		// Plain commands.
		{"sudo apt install curl", true},
		{"/usr/bin/sudo true", true},
		{"doas make install", true},
		{"su -c 'id'", true},
		{"pkexec bash", true},
		{"run0 id", true},
		{"SUDO.EXE whoami", true},
		{"runas /user:Administrator cmd", true},
		// Quotes and backslashes do not hide the program.
		{`"sudo" id`, true},
		{`'su'do id`, true},
		{`s\udo id`, true},
		// Separators, subshells and substitutions.
		{"make && sudo make install", true},
		{"false || sudo true", true},
		{"echo hi; sudo true", true},
		{"echo hi\nsudo true", true},
		{"echo hi | sudo tee /etc/x", true},
		{"(sudo true)", true},
		{"echo $(sudo id)", true},
		{`echo "$(sudo id)"`, true},
		{"echo `sudo id`", true},
		{`echo "x ` + "`sudo id`" + ` y"`, true},
		{"diff <(sudo cat /etc/shadow) x", true},
		{"cmd & sudo true", true},
		{"if true; then sudo true; fi", true},
		{"! sudo true", true},
		// Assignments, redirections and wrappers before the program.
		{"FOO=1 BAR=2 sudo true", true},
		{"env FOO=1 sudo true", true},
		{"env -i sudo true", true},
		{"nohup sudo true", true},
		{"nice -n 10 sudo true", true},
		{"timeout 5s sudo true", true},
		{"exec sudo true", true},
		{"command sudo true", true},
		{"echo x | xargs sudo rm", true},
		{"find . -name x -exec sudo rm {} \\;", true},
		{"echo x 2>&1 && sudo true", true},
		// Scripts inside commands.
		{`bash -c "sudo true"`, true},
		{`sh -ec 'cd /; sudo true'`, true},
		{`bash -o pipefail -c "sudo true"`, true},
		{`eval "sudo true"`, true},
		{`powershell -Command "sudo whoami"`, true},
		{`pwsh -c "gsudo whoami"`, true},
		{"Start-Process notepad -Verb RunAs", true},
		{"saps cmd -Verb:RunAs", true},
		// systemd-run and machinectl.
		{"systemd-run id", true},
		{"systemd-run --user --pty id", false},
		{"systemd-run --user sudo id", true},
		{"machinectl shell root@", true},
		{"machinectl list", false},
		// Commands that only mention a program name.
		{"echo sudo", false},
		{"grep sudo /etc/group", false},
		{"apt-cache show sudo", false},
		{"cat sudo.txt", false},
		{"echo hi > sudo", false},
		{"ls # sudo true", false},
		{"sudoku", false},
		{"pseudo true", false},
		{"bash script.sh", false},
		{"Start-Process notepad", false},
		{"", false},
	}
	for testCase in cases {
		actual := command_uses_escalation(testCase.command, nil, .POSIX)
		assert(
			actual == testCase.expected,
			fmt.tprintf(
				"expected command_uses_escalation(%q) to be %v, got %v",
				testCase.command,
				testCase.expected,
				actual,
			),
		)
	}
	_ = t
}

@(test)
test_command_uses_escalation_reads_powershell_syntax :: proc(t: ^testing.T) {
	cases := [?]struct {
		command:  string,
		expected: bool,
	} {
		{`C:\Tools\gsudo.exe whoami`, true},
		{`& 'C:\Program Files\gsudo\gsudo.exe' whoami`, true},
		{"s`udo whoami", true},
		{`Write-Output "$(sudo whoami)"`, true},
		{"Get-Item x; sudo whoami", true},
		{"Start-Process pwsh -Verb RunAs", true},
		{`Write-Output "sudo"`, false},
		{"Get-ChildItem C:\\sudo", false},
	}
	for testCase in cases {
		actual := command_uses_escalation(testCase.command, nil, .PowerShell)
		assert(
			actual == testCase.expected,
			fmt.tprintf(
				"expected PowerShell command %q to give %v, got %v",
				testCase.command,
				testCase.expected,
				actual,
			),
		)
	}
	_ = t
}

@(test)
test_command_uses_escalation_uses_configured_list :: proc(t: ^testing.T) {
	names := []string{"Elevate"}
	assert(
		command_uses_escalation("elevate make install", names, .POSIX),
		"expected a configured program name to match without regard to case",
	)
	assert(
		!command_uses_escalation("sudo make install", names, .POSIX),
		"expected a configured list to replace the default list",
	)
	_ = t
}

@(test)
test_escalation_policy_strings_round_trip :: proc(t: ^testing.T) {
	for policy in Escalation_Policy {
		text := escalation_policy_to_string(policy)
		parsed, ok := escalation_policy_from_string(text)
		assert(ok && parsed == policy, fmt.tprintf("expected %q to parse as %v", text, policy))
	}
	parsed, ok := escalation_policy_from_string("")
	assert(ok && parsed == .Deny, "expected an empty value to mean deny")
	_, ok = escalation_policy_from_string("sometimes")
	assert(!ok, "expected an unknown value to be rejected")
	_ = t
}

@(test)
test_escalation_command_name_is_valid :: proc(t: ^testing.T) {
	assert(escalation_command_name_is_valid("sudo"), "expected sudo to be a valid name")
	assert(!escalation_command_name_is_valid(""), "expected an empty name to be rejected")
	assert(!escalation_command_name_is_valid("sudo -n"), "expected whitespace to be rejected")
	assert(!escalation_command_name_is_valid("/usr/bin/sudo"), "expected a path to be rejected")
	_ = t
}

@(test)
test_escalation_policy_controls_decision :: proc(t: ^testing.T) {
	action := Permission_Action {
		effect           = .Execute,
		projectRoot      = "/repo",
		command          = "sudo make install",
		workingDirectory = "/repo",
		escalation       = true,
	}
	sudoGrant := Permission_Grant {
		kind        = .Command_Prefix,
		projectRoot = "/repo",
		command     = "sudo",
	}
	grants := []Permission_Grant{sudoGrant}

	decision := permission_action_decision(action, grants, grants, .Deny)
	assert(
		decision == .Denied_Escalation,
		fmt.tprintf("expected Denied_Escalation under Deny, got %v", decision),
	)
	decision = permission_action_decision(action, grants, grants, .Deny_Strict)
	assert(
		decision == .Denied_Escalation,
		fmt.tprintf("expected Denied_Escalation under Deny_Strict, got %v", decision),
	)
	decision = permission_action_decision(action, grants, grants, .Ask_User)
	assert(
		decision == .User_Run_Required,
		fmt.tprintf("expected User_Run_Required under Ask_User, got %v", decision),
	)
	decision = permission_action_decision(action, grants, grants, .Allow)
	assert(
		decision == .Approval_Required,
		fmt.tprintf("expected a grant not to allow an escalation command, got %v", decision),
	)

	_, grantOK := tool_dispatch_grant_from_action(action, context.temp_allocator)
	assert(!grantOK, "expected no grant to be made from an escalation command")
	_ = t
}

@(test)
test_dispatcher_reads_escalation_settings :: proc(t: ^testing.T) {
	dispatcher, ok := tool_dispatcher_init("/repo", nil)
	assert(ok, "expected the dispatcher to initialize")
	defer tool_dispatcher_destroy(&dispatcher)
	call := Tool_Call {
		id      = "run_in_terminal",
		command = "make && sudo make install",
	}

	decision := tool_dispatch_decide(&dispatcher, call)
	assert(
		decision == .Denied_Escalation,
		fmt.tprintf("expected Deny by default with no settings, got %v", decision),
	)

	settings := Escalation_Settings {
		policy = .Allow,
	}
	tool_dispatcher_set_escalation(&dispatcher, &settings)
	decision = tool_dispatch_decide(&dispatcher, call)
	assert(
		decision == .Approval_Required,
		fmt.tprintf("expected approval under Allow, got %v", decision),
	)

	settings.policy = .Deny
	decision = tool_dispatch_decide(&dispatcher, Tool_Call{id = "run_in_terminal", command = "ls"})
	assert(
		decision == .Approval_Required,
		fmt.tprintf("expected an ordinary command to need approval, got %v", decision),
	)
	_ = t
}

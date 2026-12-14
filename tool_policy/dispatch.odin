package tool_policy

import "core:mem"
import "core:strings"

Tool_Dispatcher :: struct {
	projectRoot:      string,
	// Points at the shared config's grant array (or nil). The dispatcher reads
	// it on every decision and never keeps its own copy, so a grant appended
	// through any dispatcher is seen by all of them even if the array grows.
	persistentGrants: ^[dynamic]Permission_Grant,
	sessionGrants:    [dynamic]Permission_Grant,
	// Points at the shared config's escalation settings (or nil, which means Deny with
	// DEFAULT_ESCALATION_COMMANDS). Like persistentGrants, it is read on every decision.
	escalation:       ^Escalation_Settings,
	allocator:        mem.Allocator,
}

Tool_Dispatch_Result :: struct {
	decision: Permission_Decision,
	action:   Permission_Action,
	actionOK: bool,
}

tool_dispatch_result_destroy :: proc(
	result: ^Tool_Dispatch_Result,
	allocator := context.allocator,
) {
	if result.actionOK {
		permission_action_destroy(&result.action, allocator)
	}
	result^ = {}
}

Tool_Call :: struct {
	callID:            string,
	id:                string,
	filePath:          string,
	directoryPath:     string,
	startLine:         string,
	endLine:           string,
	content:           string,
	patchContent:      string,
	overwrite:         string,
	command:           string,
	workingDirectory:  string,
	timeout:           int,
	query:             string,
	maxResults:        int,
	task:              string,
	subagentToolsJSON: string,
	subagentDepth:     int,
	old:               string,
	new:               string,
}

tool_call_clone :: proc(call: Tool_Call, allocator := context.allocator) -> Tool_Call {
	clone := Tool_Call {
		callID            = strings.clone(call.callID, allocator),
		id                = strings.clone(call.id, allocator),
		filePath          = strings.clone(call.filePath, allocator),
		directoryPath     = strings.clone(call.directoryPath, allocator),
		startLine         = strings.clone(call.startLine, allocator),
		endLine           = strings.clone(call.endLine, allocator),
		content           = strings.clone(call.content, allocator),
		patchContent      = strings.clone(call.patchContent, allocator),
		overwrite         = strings.clone(call.overwrite, allocator),
		command           = strings.clone(call.command, allocator),
		workingDirectory  = strings.clone(call.workingDirectory, allocator),
		timeout           = call.timeout,
		query             = strings.clone(call.query, allocator),
		maxResults        = call.maxResults,
		task              = strings.clone(call.task, allocator),
		subagentToolsJSON = strings.clone(call.subagentToolsJSON, allocator),
		subagentDepth     = call.subagentDepth,
		old               = strings.clone(call.old, allocator),
		new               = strings.clone(call.new, allocator),
	}
	return clone
}

tool_call_destroy :: proc(call: ^Tool_Call, allocator := context.allocator) {
	delete(call.callID, allocator)
	delete(call.id, allocator)
	delete(call.filePath, allocator)
	delete(call.directoryPath, allocator)
	delete(call.startLine, allocator)
	delete(call.endLine, allocator)
	delete(call.content, allocator)
	delete(call.patchContent, allocator)
	delete(call.overwrite, allocator)
	delete(call.command, allocator)
	delete(call.workingDirectory, allocator)
	delete(call.query, allocator)
	delete(call.task, allocator)
	delete(call.subagentToolsJSON, allocator)
	delete(call.old, allocator)
	delete(call.new, allocator)
}

tool_dispatcher_init :: proc(
	projectRoot: string,
	persistentGrants: ^[dynamic]Permission_Grant,
	allocator := context.allocator,
) -> (
	Tool_Dispatcher,
	bool,
) {
	canonicalRoot, rootOK := permission_normalize_absolute_path(projectRoot, allocator)
	if !rootOK {
		return Tool_Dispatcher{}, false
	}
	return Tool_Dispatcher {
			projectRoot = canonicalRoot,
			persistentGrants = persistentGrants,
			sessionGrants = make([dynamic]Permission_Grant, 0, 0, allocator),
			allocator = allocator,
		},
		true
}

// Makes the dispatcher read the escalation settings at escalation for every decision.
tool_dispatcher_set_escalation :: proc(
	dispatcher: ^Tool_Dispatcher,
	escalation: ^Escalation_Settings,
) {
	dispatcher.escalation = escalation
}

// Returns the escalation policy and program names of the dispatcher.
tool_dispatcher_escalation :: proc(
	dispatcher: ^Tool_Dispatcher,
) -> (
	policy: Escalation_Policy,
	commands: []string,
) {
	if dispatcher.escalation == nil {
		return .Deny, nil
	}
	return dispatcher.escalation.policy, dispatcher.escalation.commands[:]
}

tool_dispatcher_destroy :: proc(dispatcher: ^Tool_Dispatcher) {
	if dispatcher.projectRoot != "" {
		delete(dispatcher.projectRoot, dispatcher.allocator)
	}
	for &grant in dispatcher.sessionGrants {
		permission_grant_destroy(&grant, dispatcher.allocator)
	}
	delete(dispatcher.sessionGrants)
}

tool_dispatcher_add_session_grant :: proc(
	dispatcher: ^Tool_Dispatcher,
	grant: Permission_Grant,
) -> bool {
	if grant.projectRoot != dispatcher.projectRoot {
		return false
	}

	clone := Permission_Grant {
		kind        = grant.kind,
		projectRoot = strings.clone(grant.projectRoot, dispatcher.allocator),
		directory   = strings.clone(grant.directory, dispatcher.allocator),
		command     = strings.clone(grant.command, dispatcher.allocator),
	}
	append(&dispatcher.sessionGrants, clone)
	return true
}

tool_dispatch_build_action :: proc(
	dispatcher: ^Tool_Dispatcher,
	call: Tool_Call,
) -> (
	Permission_Action,
	bool,
) {
	action := Permission_Action {
		projectRoot = dispatcher.projectRoot,
	}
	switch call.id {
	case "read_file", "get_file_info", "read_skill", "grep_search":
		if call.id == "grep_search" && (call.query == "" || call.maxResults <= 0) {
			return Permission_Action{}, false
		}
		resolvedPath, pathOK := permission_resolve_project_path(
			dispatcher.projectRoot,
			call.filePath,
			dispatcher.allocator,
		)
		if !pathOK {
			return Permission_Action{}, false
		}
		action.effect = .Read
		action.targetPath = resolvedPath
		action.targetPathOwned = true
	case "list_available_shells", "search_code", "find_code":
		if (call.id == "search_code" || call.id == "find_code") && call.query == "" {
			return Permission_Action{}, false
		}
		action.effect = .Read
		action.targetPath = dispatcher.projectRoot
	case "list_directory":
		resolvedPath, pathOK := permission_resolve_project_path(
			dispatcher.projectRoot,
			call.directoryPath,
			dispatcher.allocator,
		)
		if !pathOK {
			return Permission_Action{}, false
		}
		action.effect = .Read
		action.targetPath = resolvedPath
		action.targetPathOwned = true
	case "write_file", "patch_file":
		resolvedPath, pathOK := permission_resolve_project_path(
			dispatcher.projectRoot,
			call.filePath,
			dispatcher.allocator,
		)
		if !pathOK || !permission_path_is_within_project(dispatcher.projectRoot, resolvedPath) {
			if resolvedPath != "" {
				delete(resolvedPath, dispatcher.allocator)
			}
			return Permission_Action{}, false
		}
		action.effect = .Write
		action.targetPath = resolvedPath
		action.targetPathOwned = true
	case "replace_string_in_file":
		resolvedPath, pathOK := permission_resolve_project_path(
			dispatcher.projectRoot,
			call.filePath,
			dispatcher.allocator,
		)
		if !pathOK || !permission_path_is_within_project(dispatcher.projectRoot, resolvedPath) {
			if resolvedPath != "" {
				delete(resolvedPath, dispatcher.allocator)
			}
			return Permission_Action{}, false
		}
		action.effect = .Write
		action.targetPath = resolvedPath
		action.targetPathOwned = true
	case "run_in_terminal":
		if call.command == "" {
			return Permission_Action{}, false
		}
		action.effect = .Execute
		action.command = call.command
		_, escalationCommands := tool_dispatcher_escalation(dispatcher)
		action.escalation = command_uses_escalation(call.command, escalationCommands)
		if call.workingDirectory == "" {
			action.workingDirectory = dispatcher.projectRoot
			break
		}
		resolvedDirectory, directoryOK := permission_resolve_project_path(
			dispatcher.projectRoot,
			call.workingDirectory,
			dispatcher.allocator,
		)
		if !directoryOK ||
		   !permission_path_is_within_project(dispatcher.projectRoot, resolvedDirectory) {
			if resolvedDirectory != "" {
				delete(resolvedDirectory, dispatcher.allocator)
			}
			return Permission_Action{}, false
		}
		action.workingDirectory = resolvedDirectory
		action.workingDirectoryOwned = true
	case "run_subagent":
		if call.task == "" {
			return Permission_Action{}, false
		}
		action.effect = .Execute
		action.command = call.task
		action.workingDirectory = dispatcher.projectRoot
	case:
		return Permission_Action{}, false
	}
	return action, true
}

tool_dispatch_prepare :: proc(
	dispatcher: ^Tool_Dispatcher,
	call: Tool_Call,
) -> Tool_Dispatch_Result {
	action, actionOK := tool_dispatch_build_action(dispatcher, call)
	if !actionOK {
		return Tool_Dispatch_Result{decision = .Denied}
	}
	persistentGrants: []Permission_Grant
	if dispatcher.persistentGrants != nil {
		persistentGrants = dispatcher.persistentGrants[:]
	}
	escalationPolicy, _ := tool_dispatcher_escalation(dispatcher)
	return Tool_Dispatch_Result {
		decision = permission_action_decision(
			action,
			persistentGrants,
			dispatcher.sessionGrants[:],
			escalationPolicy,
		),
		action = action,
		actionOK = true,
	}
}

tool_dispatch_decide :: proc(
	dispatcher: ^Tool_Dispatcher,
	call: Tool_Call,
) -> Permission_Decision {
	result := tool_dispatch_prepare(dispatcher, call)
	defer tool_dispatch_result_destroy(&result, dispatcher.allocator)
	return result.decision
}

tool_dispatch_grant_from_action :: proc(
	action: Permission_Action,
	allocator := context.allocator,
) -> (
	Permission_Grant,
	bool,
) {
	grant := Permission_Grant {
		projectRoot = strings.clone(action.projectRoot, allocator),
	}
	switch action.effect {
	case .Write:
		lastSlash := -1
		for index := 0; index < len(action.targetPath); index += 1 {
			if action.targetPath[index] == '/' {
				lastSlash = index
			}
		}
		if lastSlash <= 0 {
			permission_grant_destroy(&grant, allocator)
			return Permission_Grant{}, false
		}
		grant.kind = .Directory_Subtree
		grant.directory = strings.clone(action.targetPath[:lastSlash], allocator)
	case .Execute:
		// A command prefix grant would also allow commands chained after an escalation.
		if action.workingDirectory != action.projectRoot || action.escalation {
			permission_grant_destroy(&grant, allocator)
			return Permission_Grant{}, false
		}
		grant.kind = .Command_Prefix
		grant.command = strings.clone(action.command, allocator)
	case .Read:
		permission_grant_destroy(&grant, allocator)
		return Permission_Grant{}, false
	}
	return grant, true
}

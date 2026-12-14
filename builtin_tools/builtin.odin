package builtin_tools

import ai "../ai"
import tool_policy "../tool_policy"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:text/regex"
import "core:unicode/utf8"

// Tool IDs for builtins (excludes search_code and find_code which are app-provided)
TOOL_READ_FILE :: "read_file"
TOOL_WRITE_FILE :: "write_file"
TOOL_REPLACE_STRING_IN_FILE :: "replace_string_in_file"
TOOL_IN_TERMINAL :: "run_in_terminal"
TOOL_LIST_SHELLS :: "list_available_shells"
TOOL_LIST_DIRECTORY :: "list_directory"
TOOL_GET_FILE_INFO :: "get_file_info"
TOOL_READ_SKILL :: "read_skill"
TOOL_RUN_SUBAGENT :: "run_subagent"
TOOL_PATCH_FILE :: "patch_file"
TOOL_GREP_SEARCH :: "grep_search"
GREP_SEARCH_DEFAULT_MAX_RESULTS :: 50
GREP_SEARCH_MAX_RESULTS :: 200

Grep_Search_Result :: struct {
	line_number: int,
	text:        string,
}

Grep_Search_Response :: struct {
	results: []Grep_Search_Result,
}

// ============================================================
// Filesystem Operations
// ============================================================

read_file :: proc(file_path: string) -> string {
	data, err := os.read_entire_file_from_path(file_path, context.allocator)
	if err != nil {
		return fmt.aprintf("Error reading file: %s", err)
	}
	defer delete(data, context.allocator)
	return strings.clone(string(data), context.allocator)
}

grep_search :: proc(file_path, search_string: string, max_results: int) -> string {
	if max_results <= 0 {
		return strings.clone(
			"Error searching file: max_results must be positive.",
			context.allocator,
		)
	}

	pattern, patternErr := regex.create(
		search_string,
		{.No_Capture},
		context.allocator,
		context.temp_allocator,
	)
	if patternErr != nil {
		return fmt.aprintf("Error compiling regular expression: %v", patternErr)
	}
	defer regex.destroy_regex(pattern, context.allocator)

	data, readErr := os.read_entire_file_from_path(file_path, context.allocator)
	if readErr != nil {
		return fmt.aprintf("Error reading file: %s", readErr)
	}
	defer delete(data, context.allocator)

	results := make([dynamic]Grep_Search_Result, 0, min(max_results, 16), context.allocator)
	defer delete(results)
	lines := strings.split(string(data), "\n", context.temp_allocator)
	defer delete(lines, context.temp_allocator)
	capture := regex.preallocate_capture(context.allocator)
	defer regex.destroy_capture(capture, context.allocator)
	for line, lineIndex in lines {
		lineText := patch_line_text(line)
		_, matched := regex.match(pattern, lineText, &capture, context.temp_allocator)
		if !matched {
			continue
		}
		append(&results, Grep_Search_Result{line_number = lineIndex + 1, text = lineText})
		if len(results) == max_results {
			break
		}
	}

	response := Grep_Search_Response {
		results = results[:],
	}
	jsonData, marshalErr := json.marshal(response, allocator = context.allocator)
	if marshalErr != nil {
		return fmt.aprintf("Error serializing grep search results: %s", marshalErr)
	}
	defer delete(jsonData, context.allocator)
	return strings.clone(string(jsonData), context.allocator)
}

write_file :: proc(file_path: string, content: string, overwrite: string) -> string {
	if overwrite == "false" {
		if _, err := os.stat(file_path, context.allocator); err == nil {
			return strings.clone(
				"File already exists. Use overwrite option to replace it.",
				context.allocator,
			)
		}
	} else if overwrite == "true" {
		if _, err := os.stat(file_path, context.allocator); err == nil {
			rm_err := os.remove(file_path)
			if rm_err != nil {
				return fmt.aprintf("Error overwriting file: %s", rm_err)
			}
		}
	} else {
		return fmt.aprintf("Invalid value for overwrite: %s. Use 'true' or 'false'.", overwrite)
	}
	err := os.write_entire_file_from_string(file_path, content)
	if err != nil {
		return fmt.aprintf("Error writing file: %s", err)
	}
	return strings.clone("File written successfully", context.allocator)
}

replace_string_in_file :: proc(file_path: string, old: string, new: string) -> string {
	content := read_file(file_path)
	if strings.contains(content, old) {
		content, _ = strings.replace(content, old, new, -1, context.allocator)
		write_file(file_path, content, "true")
		return strings.clone("String replaced successfully", context.allocator)
	} else {
		return strings.clone("String not found in file", context.allocator)
	}
}

Patch_Line :: struct {
	text:       string,
	hasNewline: bool,
}

patch_line_text :: proc(line: string) -> string {
	if strings.ends_with(line, "\r") {
		return line[:len(line) - 1]
	}
	return line
}

patch_parse_range :: proc(text: string, index: ^int, prefix: u8) -> (int, int, bool) {
	if index^ >= len(text) || text[index^] != prefix {
		return 0, 0, false
	}
	index^ += 1
	startIndex := index^
	for index^ < len(text) && text[index^] >= '0' && text[index^] <= '9' {
		index^ += 1
	}
	if startIndex == index^ {
		return 0, 0, false
	}
	start, startOK := strconv.parse_int(text[startIndex:index^])
	if !startOK {
		return 0, 0, false
	}
	count := 1
	if index^ < len(text) && text[index^] == ',' {
		index^ += 1
		countIndex := index^
		for index^ < len(text) && text[index^] >= '0' && text[index^] <= '9' {
			index^ += 1
		}
		if countIndex == index^ {
			return 0, 0, false
		}
		count, startOK = strconv.parse_int(text[countIndex:index^])
		if !startOK {
			return 0, 0, false
		}
	}
	return start, count, true
}

patch_parse_hunk_header :: proc(
	line: string,
) -> (
	oldStart, oldCount, newStart, newCount: int,
	ok: bool,
) {
	if !strings.starts_with(line, "@@ ") {
		return
	}
	index := 3
	oldStart, oldCount, ok = patch_parse_range(line, &index, '-')
	if !ok || index >= len(line) || line[index] != ' ' {
		return 0, 0, 0, 0, false
	}
	index += 1
	newStart, newCount, ok = patch_parse_range(line, &index, '+')
	if !ok || index + 3 > len(line) || line[index:index + 3] != " @@" {
		return 0, 0, 0, 0, false
	}
	return oldStart, oldCount, newStart, newCount, true
}

patch_range_index :: proc(start, count: int) -> (int, bool) {
	if start < 0 || count < 0 || (start == 0 && count != 0) {
		return 0, false
	}
	if count == 0 {
		return start, true
	}
	return start - 1, true
}

patch_file :: proc(file_path: string, patch_content: string) -> string {
	data, readErr := os.read_entire_file_from_path(file_path, context.allocator)
	if readErr != nil {
		return fmt.aprintf("Error applying patch: could not read file: %s", readErr)
	}
	defer delete(data, context.allocator)

	source := string(data)
	usesCRLF := strings.contains(source, "\r\n")
	sourceParts := strings.split(source, "\n", context.allocator)
	defer delete(sourceParts, context.allocator)
	sourceCount := len(sourceParts)
	if strings.ends_with(source, "\n") {
		sourceCount -= 1
	}
	sourceLines := make([]Patch_Line, sourceCount, context.allocator)
	defer delete(sourceLines, context.allocator)
	for index in 0 ..< sourceCount {
		sourceLines[index] = Patch_Line {
			text       = patch_line_text(sourceParts[index]),
			hasNewline = index < sourceCount - 1 || strings.ends_with(source, "\n"),
		}
	}

	patchParts := strings.split(patch_content, "\n", context.allocator)
	defer delete(patchParts, context.allocator)
	patchCount := len(patchParts)
	if patchCount > 0 && patchParts[patchCount - 1] == "" {
		patchCount -= 1
	}
	headerIndex := -1
	for index in 0 ..< patchCount {
		line := patch_line_text(patchParts[index])
		if strings.starts_with(line, "Binary files ") ||
		   strings.starts_with(line, "rename from ") ||
		   strings.starts_with(line, "rename to ") {
			return strings.clone(
				"Error applying patch: binary and rename patches are not supported.",
				context.allocator,
			)
		}
		if strings.starts_with(line, "--- ") {
			headerIndex = index
			break
		}
	}
	if headerIndex < 0 || headerIndex + 1 >= patchCount {
		return strings.clone(
			"Error applying patch: missing unified diff file headers.",
			context.allocator,
		)
	}
	oldHeader := patch_line_text(patchParts[headerIndex])
	newHeader := patch_line_text(patchParts[headerIndex + 1])
	if !strings.starts_with(newHeader, "+++ ") {
		return strings.clone(
			"Error applying patch: expected new-file header after old-file header.",
			context.allocator,
		)
	}
	if strings.contains(oldHeader, "/dev/null") || strings.contains(newHeader, "/dev/null") {
		return strings.clone(
			"Error applying patch: creating and deleting files is not supported.",
			context.allocator,
		)
	}

	resultLines := make([dynamic]Patch_Line, 0, sourceCount, context.allocator)
	defer delete(resultLines)
	sourceIndex := 0
	patchIndex := headerIndex + 2
	hunkCount := 0
	for patchIndex < patchCount {
		header := patch_line_text(patchParts[patchIndex])
		if strings.starts_with(header, "--- ") || strings.starts_with(header, "diff --git ") {
			return strings.clone(
				"Error applying patch: multiple file patches are not supported.",
				context.allocator,
			)
		}
		oldStart, oldCount, newStart, newCount, headerOK := patch_parse_hunk_header(header)
		if !headerOK {
			return fmt.aprintf("Error applying patch: invalid hunk header: %s", header)
		}
		oldTarget, oldTargetOK := patch_range_index(oldStart, oldCount)
		newTarget, newTargetOK := patch_range_index(newStart, newCount)
		if !oldTargetOK || !newTargetOK || oldTarget < sourceIndex || oldTarget > sourceCount {
			return strings.clone(
				"Error applying patch: hunk range is outside the target file.",
				context.allocator,
			)
		}
		for sourceIndex < oldTarget {
			append(&resultLines, sourceLines[sourceIndex])
			sourceIndex += 1
		}
		if newTarget != len(resultLines) {
			return strings.clone(
				"Error applying patch: new-file hunk position is inconsistent.",
				context.allocator,
			)
		}

		patchIndex += 1
		seenOld, seenNew := 0, 0
		previousOperation: u8
		previousSourceIndex := -1
		for patchIndex < patchCount {
			line := patch_line_text(patchParts[patchIndex])
			if strings.starts_with(line, "@@ ") ||
			   strings.starts_with(line, "--- ") ||
			   strings.starts_with(line, "diff --git ") {
				break
			}
			if line == `\ No newline at end of file` {
				if previousOperation == '+' {
					resultLines[len(resultLines) - 1].hasNewline = false
				} else if previousOperation == ' ' || previousOperation == '-' {
					if previousSourceIndex < 0 || sourceLines[previousSourceIndex].hasNewline {
						return strings.clone(
							"Error applying patch: no-newline marker does not match target file.",
							context.allocator,
						)
					}
					if previousOperation == ' ' {
						resultLines[len(resultLines) - 1].hasNewline = false
					}
				} else {
					return strings.clone(
						"Error applying patch: misplaced no-newline marker.",
						context.allocator,
					)
				}
				previousOperation = 0
				patchIndex += 1
				continue
			}
			if len(line) == 0 || (line[0] != ' ' && line[0] != '+' && line[0] != '-') {
				return strings.clone("Error applying patch: invalid hunk line.", context.allocator)
			}
			operation := line[0]
			text := line[1:]
			switch operation {
			case ' ', '-':
				if sourceIndex >= sourceCount || sourceLines[sourceIndex].text != text {
					return fmt.aprintf(
						"Error applying patch: context mismatch at source line %d.",
						sourceIndex + 1,
					)
				}
				previousSourceIndex = sourceIndex
				if operation == ' ' {
					append(&resultLines, sourceLines[sourceIndex])
					seenNew += 1
				}
				sourceIndex += 1
				seenOld += 1
			case '+':
				append(&resultLines, Patch_Line{text = text, hasNewline = true})
				previousSourceIndex = -1
				seenNew += 1
			}
			previousOperation = operation
			patchIndex += 1
		}
		if seenOld != oldCount || seenNew != newCount {
			return fmt.aprintf(
				"Error applying patch: hunk count mismatch (expected -%d/+%d, got -%d/+%d).",
				oldCount,
				newCount,
				seenOld,
				seenNew,
			)
		}
		hunkCount += 1
	}
	if hunkCount == 0 {
		return strings.clone("Error applying patch: patch contains no hunks.", context.allocator)
	}
	for sourceIndex < sourceCount {
		append(&resultLines, sourceLines[sourceIndex])
		sourceIndex += 1
	}

	builder: strings.Builder
	strings.builder_init(&builder, context.allocator)
	newline := "\n"
	if usesCRLF {
		newline = "\r\n"
	}
	for line in resultLines {
		strings.write_string(&builder, line.text)
		if line.hasNewline {
			strings.write_string(&builder, newline)
		}
	}
	result := strings.to_string(builder)
	defer delete(result, context.allocator)
	writeErr := os.write_entire_file_from_string(file_path, result)
	if writeErr != nil {
		return fmt.aprintf("Error applying patch: could not write file: %s", writeErr)
	}
	return strings.clone("Patch applied successfully", context.allocator)
}

list_directory :: proc(directory_path: string) -> string {
	file_infos, err := os.read_directory_by_path(directory_path, 0, context.allocator)
	if err != nil {
		return fmt.aprintf("list_directory_tool: Error reading directory: %s", err)
	}
	defer os.file_info_slice_delete(file_infos, context.allocator)

	json_data, marshal_err := json.marshal(file_infos, allocator = context.allocator)
	if marshal_err != nil {
		return fmt.aprintf(
			"list_directory_tool: Error converting results to JSON: %s",
			marshal_err,
		)
	}
	defer delete(json_data, context.allocator)
	return strings.clone(string(json_data), context.allocator)
}

get_file_info :: proc(file_path: string) -> string {
	file_info, err := os.stat(file_path, context.allocator)
	if err != nil {
		return fmt.aprintf("get_file_info_tool: Error reading file info: %s", err)
	}
	json_data, marshal_err := json.marshal(file_info, allocator = context.allocator)
	if marshal_err != nil {
		return fmt.aprintf("get_file_info_tool: Error converting results to JSON: %s", marshal_err)
	}
	defer delete(json_data, context.allocator)
	return strings.clone(string(json_data), context.allocator)
}

// ============================================================
// Shell Operations
// ============================================================

// Windows PowerShell ships with every supported Windows version. It is used instead of cmd.exe
// because it splits its command line by the same rules that windows_command_line uses to quote
// arguments; cmd.exe does not, so quotes in a command would reach it as \".
WINDOWS_POWERSHELL_PATH :: `C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe`

// The shell that run_in_terminal uses, as told to the model in the tool description.
when ODIN_OS == .Windows {
	TERMINAL_SHELL_NAME :: "Windows PowerShell"
	TERMINAL_INPUT_NOTE :: ", with no input"
} else {
	TERMINAL_SHELL_NAME :: "bash"
	// terminal_process_exec starts commands with no controlling terminal. Commands with
	// elevated privileges are not named here: the system prompt describes them for the
	// privilegeEscalation setting.
	TERMINAL_INPUT_NOTE ::
		", with no input and no terminal, so a command that asks for a password or " +
		"passphrase (such as ssh) fails at once"
}

get_default_shell :: proc() -> string {
	if ODIN_OS == .Windows {
		return WINDOWS_POWERSHELL_PATH
	} else if ODIN_OS == .Linux ||
	   ODIN_OS == .Darwin ||
	   ODIN_OS == .FreeBSD ||
	   ODIN_OS == .OpenBSD ||
	   ODIN_OS == .NetBSD {
		return `/bin/bash`
	} else {
		return ""
	}
}

list_available_shells :: proc() -> string {
	shells := [dynamic]string{}
	defer delete(shells)
	if ODIN_OS == .Windows {
		if os.exists(`C:\Windows\System32\cmd.exe`) {
			append(&shells, `C:\Windows\System32\cmd.exe`)
		}
		if os.exists(WINDOWS_POWERSHELL_PATH) {
			append(&shells, WINDOWS_POWERSHELL_PATH)
		}
		if os.exists(`C:\Program Files\PowerShell\7\pwsh.exe`) {
			append(&shells, `C:\Program Files\PowerShell\7\pwsh.exe`)
		}
		if len(shells) == 0 {
			return strings.clone(
				"list_available_shells_tool: No shells found on Windows. This should not happen. Please report this issue to the user.",
				context.allocator,
			)
		}

	} else if ODIN_OS == .Linux ||
	   ODIN_OS == .Darwin ||
	   ODIN_OS == .FreeBSD ||
	   ODIN_OS == .OpenBSD ||
	   ODIN_OS == .NetBSD {
		data, err := os.read_entire_file_from_path("/etc/shells", context.allocator)
		if err == nil {
			defer delete(data, context.allocator)
			lines := strings.split(string(data), "\n")
			defer delete(lines)
			for &line in lines {
				line = strings.trim(line, " \t")
				if line != "" && !strings.starts_with(line, "#") {
					append(&shells, line)
				}
			}
		} else {
			// Tool output goes to the model. Nothing is printed: in ACP mode stdout carries only
			// protocol messages.
			return fmt.aprintf("list_available_shells_tool: Error reading /etc/shells: %v", err)
		}
	} else {
		return fmt.aprintf("list_available_shells_tool: Unsupported OS: %s", ODIN_OS)
	}
	joined_shells := strings.join(shells[:], ", ")
	return joined_shells
}

// Runs command in the platform shell. noNewPrivileges is passed to terminal_process_exec.
run_in_terminal :: proc(
	command: string,
	working_directory: string = "",
	timeout: int = 0,
	noNewPrivileges := false,
) -> string {
	shell := get_default_shell()
	if shell == "" {
		return fmt.aprintf("run_in_terminal_tool: Unsupported OS: %s", ODIN_OS)
	}

	proc_desc := os.Process_Desc {
		command = terminal_shell_arguments(shell, command, context.temp_allocator),
	}
	workingDirectoryOwned := false
	if working_directory == "" {
		{
			gwd_err: os.Error
			proc_desc.working_dir, gwd_err = os.get_working_directory(context.allocator)
			if gwd_err != nil {
				return fmt.aprintf(
					"run_in_terminal_tool: Error getting working directory: %s",
					gwd_err,
				)
			}
			workingDirectoryOwned = true
		}
	} else if !os.is_directory(working_directory) {
		return fmt.aprintf(
			"run_in_terminal_tool: Working directory does not exist: %s",
			working_directory,
		)
	} else {
		proc_desc.working_dir = working_directory
	}
	defer if workingDirectoryOwned {
		delete(proc_desc.working_dir, context.allocator)
	}
	proc_desc.env, _ = os.environ(context.allocator)
	defer {
		for environmentEntry in proc_desc.env {
			delete(environmentEntry, context.allocator)
		}
		delete(proc_desc.env, context.allocator)
	}

	exitCode, stdout, stderr, err := terminal_process_exec(
		proc_desc,
		noNewPrivileges,
		context.allocator,
	)
	defer delete(stdout, context.allocator)
	defer delete(stderr, context.allocator)
	if err != nil {
		return fmt.aprintf("run_in_terminal_tool: Error executing command `%s`: %s", command, err)
	}
	if exitCode != 0 {
		return fmt.aprintf(
			"run_in_terminal_tool: Command exited with code %d. Stderr: %s",
			exitCode,
			string(stderr),
		)
	}
	return terminal_result_json(string(stdout), string(stderr), context.allocator)
}

// Returns the arguments that run command in shell. bash takes the command after -c. Windows
// PowerShell takes it after -Command, without a profile or prompts. It first sets the console
// output encoding to UTF-8: Windows PowerShell otherwise writes non-ASCII output in the OEM
// code page.
terminal_shell_arguments :: proc(
	shell, command: string,
	allocator := context.allocator,
) -> []string {
	when ODIN_OS == .Windows {
		arguments := make([]string, 5, allocator)
		arguments[0] = shell
		arguments[1] = "-NoProfile"
		arguments[2] = "-NonInteractive"
		arguments[3] = "-Command"
		arguments[4] = strings.concatenate(
			{"[Console]::OutputEncoding = [System.Text.Encoding]::UTF8; ", command},
			allocator,
		)
		return arguments
	} else {
		arguments := make([]string, 3, allocator)
		arguments[0] = shell
		arguments[1] = "-c"
		arguments[2] = command
		return arguments
	}
}

// Returns the Windows command line for arguments. An argument with a space, a quote or a
// character that cmd.exe or PowerShell treats specially is quoted, by the rules that the C
// runtime and CommandLineToArgvW use to split a command line: backslashes are doubled only
// before a quote or the closing quote. These are the rules of os.process_exec.
windows_command_line :: proc(arguments: []string, allocator := context.allocator) -> string {
	builder: strings.Builder
	strings.builder_init(&builder, allocator)
	for argument, index in arguments {
		if index > 0 {
			strings.write_byte(&builder, ' ')
		}
		if argument != "" && !strings.contains_any(argument, "()[]{}^=;!'+,`~\" \t") {
			strings.write_string(&builder, argument)
			continue
		}
		strings.write_byte(&builder, '"')
		backslashes := 0
		for character in transmute([]byte)argument {
			switch character {
			case '\\':
				backslashes += 1
				continue
			case '"':
				// Each backslash before a quote is doubled, and the quote is escaped.
				write_repeated_byte(&builder, '\\', 2 * backslashes + 1)
			case:
				write_repeated_byte(&builder, '\\', backslashes)
			}
			backslashes = 0
			strings.write_byte(&builder, character)
		}
		// Backslashes before the closing quote are doubled.
		write_repeated_byte(&builder, '\\', 2 * backslashes)
		strings.write_byte(&builder, '"')
	}
	return strings.to_string(builder)
}

@(private = "file")
write_repeated_byte :: proc(builder: ^strings.Builder, character: byte, count: int) {
	for _ in 0 ..< count {
		strings.write_byte(builder, character)
	}
}

// Returns the run_in_terminal result as a JSON object with the stdout and stderr text. The
// result is built with a builder, not fmt: fmt treats '{' in a format string as a directive.
terminal_result_json :: proc(stdout, stderr: string, allocator := context.allocator) -> string {
	builder: strings.Builder
	strings.builder_init(&builder, 0, len(stdout) + len(stderr) + 32, allocator)
	strings.write_string(&builder, `{"stdout": `)
	write_json_string(&builder, stdout)
	strings.write_string(&builder, `, "stderr": `)
	write_json_string(&builder, stderr)
	strings.write_byte(&builder, '}')
	return strings.to_string(builder)
}

// ============================================================
// JSON Text
// ============================================================

// Writes text as a JSON string literal, with the quotes. It escapes quotes, backslashes and
// control characters. Bytes that are not valid UTF-8, as command output can contain, become
// U+FFFD, so the result is always valid JSON.
write_json_string :: proc(builder: ^strings.Builder, text: string) {
	hex := "0123456789abcdef"
	strings.write_byte(builder, '"')
	for index := 0; index < len(text); {
		b := text[index]
		if b >= utf8.RUNE_SELF {
			r, width := utf8.decode_rune_in_string(text[index:])
			if r == utf8.RUNE_ERROR && width <= 1 {
				strings.write_string(builder, "\\ufffd")
				index += 1
				continue
			}
			strings.write_string(builder, text[index:index + width])
			index += width
			continue
		}
		switch b {
		case '"':
			strings.write_string(builder, "\\\"")
		case '\\':
			strings.write_string(builder, "\\\\")
		case '\b':
			strings.write_string(builder, "\\b")
		case '\f':
			strings.write_string(builder, "\\f")
		case '\n':
			strings.write_string(builder, "\\n")
		case '\r':
			strings.write_string(builder, "\\r")
		case '\t':
			strings.write_string(builder, "\\t")
		case:
			if b < 0x20 || b == 0x7f {
				strings.write_string(builder, "\\u00")
				strings.write_byte(builder, hex[b >> 4])
				strings.write_byte(builder, hex[b & 0x0f])
			} else {
				strings.write_byte(builder, b)
			}
		}
		index += 1
	}
	strings.write_byte(builder, '"')
}

// ============================================================
// Tool Definitions and Execution Boundary
// ============================================================

// AI-compatible tool definitions for providers
builtin_ai_tool_definitions :: proc(
	allocator := context.allocator,
) -> [dynamic]ai.Tool_Definition {
	definitions := make([dynamic]ai.Tool_Definition, 0, 12, allocator)
	append(
		&definitions,
		ai.Tool_Definition {
			name = TOOL_READ_FILE,
			description = "Read one file in the active project and return its whole text. " +
			"There is no line range: the entire file comes back in one result. A relative " +
			"file_path is resolved against the project root. If the file cannot be read, the " +
			"result starts with \"Error reading file:\".",
			parametersJSON = `{"type":"object","properties":{"file_path":{"type":"string","description":"Path relative to the project root, or an absolute path"}},"required":["file_path"]}`,
		},
	)
	append(
		&definitions,
		ai.Tool_Definition {
			name = TOOL_READ_SKILL,
			description = "Load the instructions of an enabled skill, by the name the system " +
			"prompt's skills list gives. With resource, return one file from inside that " +
			"skill's directory instead, such as a reference file its instructions link to. " +
			"Unknown or disabled skills, and resource paths that leave the skill's directory, " +
			"return an error.",
			parametersJSON = `{"type":"object","properties":{"name":{"type":"string","description":"The skill's name"},"resource":{"type":"string","description":"Optional path relative to the skill's directory, such as references/guide.md"}},"required":["name"]}`,
		},
	)
	append(
		&definitions,
		ai.Tool_Definition {
			name = TOOL_WRITE_FILE,
			description = "Create a file in the active project, or replace a whole existing " +
			"file, with content. overwrite is required: \"false\" fails if the file already " +
			"exists, \"true\" replaces it. To change part of an existing file, " +
			"replace_string_in_file or patch_file keep the rest of the file as it is.",
			parametersJSON = `{"type":"object","properties":{"file_path":{"type":"string","description":"Path relative to the project root, or an absolute path"},"content":{"type":"string","description":"The complete new file text"},"overwrite":{"type":"string","enum":["true","false"]}},"required":["file_path","content","overwrite"]}`,
		},
	)
	append(
		&definitions,
		ai.Tool_Definition {
			name = TOOL_REPLACE_STRING_IN_FILE,
			description = "Replace text in one file in the active project. Every occurrence " +
			"of old is replaced with new, so include enough surrounding lines in old to match " +
			"only the place you mean. old must match the file exactly, including whitespace " +
			"and indentation. Returns \"String not found in file\" when old does not occur.",
			parametersJSON = `{"type":"object","properties":{"file_path":{"type":"string","description":"Path relative to the project root, or an absolute path"},"old":{"type":"string","description":"Exact existing text; must not be empty"},"new":{"type":"string","description":"Replacement text"}},"required":["file_path","old","new"]}`,
		},
	)
	append(
		&definitions,
		ai.Tool_Definition {
			name = TOOL_PATCH_FILE,
			description = "Apply a unified diff to one existing file in the active project. " +
			"patch_content needs --- and +++ file headers and one or more @@ hunk headers. " +
			"Context and removed lines must match the current file exactly, and each hunk's " +
			"line counts must match its header. One file per call; it cannot create, delete " +
			"or rename files. On failure nothing is written and the error names the mismatch.",
			parametersJSON = `{"type":"object","properties":{"file_path":{"type":"string"},"patch_content":{"type":"string"}},"required":["file_path","patch_content"]}`,
		},
	)
	append(
		&definitions,
		ai.Tool_Definition {
			name = TOOL_IN_TERMINAL,
			description = "Run one shell command in the active project and wait for it to " +
			"finish. Commands run non-interactively in " +
			TERMINAL_SHELL_NAME +
			TERMINAL_INPUT_NOTE +
			". There is no timeout, so a command that never exits (a " +
			"server, a watcher) blocks the agent. On exit code 0 the result is JSON with " +
			"stdout and stderr; on any other exit code it is the code and stderr only.",
			parametersJSON = `{"type":"object","properties":{"command":{"type":"string"},"working_directory":{"type":"string","description":"Directory relative to the project root; defaults to the project root"}},"required":["command"]}`,
		},
	)
	append(
		&definitions,
		ai.Tool_Definition {
			name = TOOL_LIST_SHELLS,
			description = "List the shells installed on this machine. Informational only: " +
			"run_in_terminal always uses " +
			TERMINAL_SHELL_NAME +
			".",
			parametersJSON = `{"type":"object","properties":{}}`,
		},
	)
	append(
		&definitions,
		ai.Tool_Definition {
			name = TOOL_LIST_DIRECTORY,
			description = "List the entries of one directory in the active project, not " +
			"recursively, as a JSON array of file-info objects (name, path, type, size). A " +
			"relative directory_path is resolved against the project root.",
			parametersJSON = `{"type":"object","properties":{"directory_path":{"type":"string"}},"required":["directory_path"]}`,
		},
	)
	append(
		&definitions,
		ai.Tool_Definition {
			name = TOOL_GET_FILE_INFO,
			description = "Return metadata for one file or directory in the active project " +
			"(type, size, permissions, timestamps) as JSON, without reading its contents.",
			parametersJSON = `{"type":"object","properties":{"file_path":{"type":"string"}},"required":["file_path"]}`,
		},
	)
	append(
		&definitions,
		ai.Tool_Definition {
			name = TOOL_GREP_SEARCH,
			description = "Search one file in the active project with an Odin regular " +
			"expression and return the matching lines with their line numbers, as JSON. Use " +
			"it to find the lines you need in a large file instead of reading all of it. It " +
			"does not search directories.",
			parametersJSON = `{"type":"object","properties":{"file_path":{"type":"string"},"search_string":{"type":"string","description":"Odin regular expression; case-sensitive unless specified by the pattern"},"max_results":{"type":"integer","description":"Maximum matching lines; defaults to 50 and is capped at 200"}},"required":["file_path","search_string"]}`,
		},
	)
	append(
		&definitions,
		ai.Tool_Definition {
			name = TOOL_RUN_SUBAGENT,
			description = "Start a child agent on a self-contained task and wait for its " +
			"final answer. The child sees only task, not this conversation, so put every " +
			"path, constraint and finding it needs into task. It is worth it for a sizeable, " +
			"independent piece of work whose result fits in a short answer; small lookups " +
			"are faster to do directly.",
			parametersJSON = `{"type":"object","properties":{"task":{"type":"string","description":"The self-contained task for the subagent to complete"},"tools":{"type":"array","items":{"type":"string"},"description":"Names of tools the subagent is allowed to use"},"depth":{"type":"integer","description":"How many further levels of subagents this subagent may itself spawn"}},"required":["task","tools"]}`,
		},
	)
	// Note: search_code and find_code are included here for API compatibility with AI providers,
	// but they remain application-provided (require live code index + embedding client).
	append(
		&definitions,
		ai.Tool_Definition {
			name = "search_code",
			description = "Search the active project's code by meaning: return the indexed " +
			"code chunks most related to a natural-language query, with their file paths, " +
			"as JSON. Needs a configured embedding model and returns an error without one. " +
			"For exact identifiers or strings, find_code is the precise search.",
			parametersJSON = `{"type":"object","properties":{"query":{"type":"string"},"max_results":{"type":"integer","description":"Defaults to 5 and is capped at 10"}},"required":["query"]}`,
		},
	)
	append(
		&definitions,
		ai.Tool_Definition {
			name = "find_code",
			description = "Find exact text across the active project's code files, such as " +
			"an identifier or a signature, and return the matches with their file paths, as " +
			"JSON. Needs no embedding model.",
			parametersJSON = `{"type":"object","properties":{"query":{"type":"string"},"max_results":{"type":"integer","description":"Defaults to 5 and is capped at 10"}},"required":["query"]}`,
		},
	)
	return definitions
}

// Execute a builtin tool call. Returns result string or error message.
// Uses tool_policy for path resolution to ensure security boundaries.
execute_builtin_tool :: proc(
	dispatcher: ^tool_policy.Tool_Dispatcher,
	call: tool_policy.Tool_Call,
) -> string {
	prepared := tool_policy.tool_dispatch_prepare(dispatcher, call)
	defer tool_policy.tool_dispatch_result_destroy(&prepared, dispatcher.allocator)

	switch prepared.decision {
	case .Denied:
		return "Permission denied."
	case .Denied_Escalation, .User_Run_Required:
		// A user-run command never runs on the tool worker.
		return tool_policy.ESCALATION_DENIED_OUTPUT
	case .Approval_Required, .Allowed_Read_Only, .Allowed_Session, .Allowed_Persistent:
	// The caller has either received policy approval or explicitly authorized this call once.
	case:
		return "Permission denied."
	}

	switch call.id {
	case TOOL_LIST_SHELLS:
		return list_available_shells()
	case TOOL_READ_FILE:
		path, pathOK := tool_policy.permission_resolve_project_path(
			dispatcher.projectRoot,
			call.filePath,
			dispatcher.allocator,
		)
		if !pathOK {
			return "Permission denied."
		}
		defer delete(path, dispatcher.allocator)
		return read_file(path)
	case TOOL_WRITE_FILE:
		path, pathOK := tool_policy.permission_resolve_project_path(
			dispatcher.projectRoot,
			call.filePath,
			dispatcher.allocator,
		)
		if !pathOK {
			return "Permission denied."
		}
		defer delete(path, dispatcher.allocator)
		return write_file(path, call.content, call.overwrite)
	case TOOL_PATCH_FILE:
		path, pathOK := tool_policy.permission_resolve_project_path(
			dispatcher.projectRoot,
			call.filePath,
			dispatcher.allocator,
		)
		if !pathOK {
			return "Permission denied."
		}
		defer delete(path, dispatcher.allocator)
		return patch_file(path, call.patchContent)
	case TOOL_LIST_DIRECTORY:
		path, pathOK := tool_policy.permission_resolve_project_path(
			dispatcher.projectRoot,
			call.directoryPath,
			dispatcher.allocator,
		)
		if !pathOK {
			return "Permission denied."
		}
		defer delete(path, dispatcher.allocator)
		return list_directory(path)
	case TOOL_GET_FILE_INFO:
		path, pathOK := tool_policy.permission_resolve_project_path(
			dispatcher.projectRoot,
			call.filePath,
			dispatcher.allocator,
		)
		if !pathOK {
			return "Permission denied."
		}
		defer delete(path, dispatcher.allocator)
		return get_file_info(path)
	case TOOL_GREP_SEARCH:
		path, pathOK := tool_policy.permission_resolve_project_path(
			dispatcher.projectRoot,
			call.filePath,
			dispatcher.allocator,
		)
		if !pathOK {
			return "Permission denied."
		}
		defer delete(path, dispatcher.allocator)
		return grep_search(path, call.query, call.maxResults)
	case TOOL_IN_TERMINAL:
		workingDirectory := dispatcher.projectRoot
		if call.workingDirectory != "" {
			resolvedDirectory, directoryOK := tool_policy.permission_resolve_project_path(
				dispatcher.projectRoot,
				call.workingDirectory,
				dispatcher.allocator,
			)
			if !directoryOK {
				return "Permission denied."
			}
			defer delete(resolvedDirectory, dispatcher.allocator)
			workingDirectory = resolvedDirectory
		}
		escalationPolicy, _ := tool_policy.tool_dispatcher_escalation(dispatcher)
		return run_in_terminal(
			call.command,
			workingDirectory,
			call.timeout,
			escalationPolicy == .Deny_Strict,
		)
	case TOOL_REPLACE_STRING_IN_FILE:
		path, pathOK := tool_policy.permission_resolve_project_path(
			dispatcher.projectRoot,
			call.filePath,
			dispatcher.allocator,
		)
		if !pathOK {
			return "Permission denied."
		}
		defer delete(path, dispatcher.allocator)
		return replace_string_in_file(path, call.old, call.new)
	case:
		return fmt.aprintf("Unknown builtin tool: %s", call.id)
	}

	return "Permission denied."
}

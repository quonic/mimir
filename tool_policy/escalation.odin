package tool_policy

import "core:mem"
import "core:strings"

// Escalation_Policy controls shell commands that run a program with elevated privileges, such
// as sudo. The config key is privilegeEscalation.
Escalation_Policy :: enum int {
	// Deny every escalation command before approval.
	Deny = 0,
	// Deny, and on Linux also run every terminal command with the no_new_privs flag, so that
	// setuid programs and file capabilities cannot give a command more privileges. On other
	// platforms it is the same as Deny.
	Deny_Strict,
	// Mimir does not run escalation commands. A front end with a terminal asks the user to run
	// the command there (User_Run_Required); a front end without one denies it.
	Ask_User,
	// Escalation commands go through the approval method, but no permission grant matches
	// them.
	Allow,
}

// Reports whether policy denies escalation commands before approval.
escalation_policy_denies :: proc(policy: Escalation_Policy) -> bool {
	switch policy {
	case .Deny, .Deny_Strict:
		return true
	case .Ask_User, .Allow:
		return false
	}
	return true
}

// Escalation_Settings is the privilege escalation part of the config. The dispatcher reads it
// through a pointer, so a change to the config applies to the next decision.
Escalation_Settings :: struct {
	policy:   Escalation_Policy,
	// The names of the escalation programs. An empty list means
	// DEFAULT_ESCALATION_COMMANDS.
	commands: [dynamic]string,
}

// The programs that run a command with elevated privileges. systemd-run is an escalation only
// without --user, and machinectl only with its shell or login command.
DEFAULT_ESCALATION_COMMANDS :: [?]string {
	"sudo",
	"sudo-rs",
	"doas",
	"su",
	"pkexec",
	"run0",
	"systemd-run",
	"machinectl",
	"gsudo",
	"runas",
}

// The shell syntax that a command is read with.
Escalation_Syntax :: enum int {
	POSIX = 0,
	// Windows PowerShell: the backtick escapes the next character and a backslash is an
	// ordinary character.
	PowerShell,
}

// The syntax of run_in_terminal commands on this platform.
when ODIN_OS == .Windows {
	ESCALATION_TERMINAL_SYNTAX :: Escalation_Syntax.PowerShell
} else {
	ESCALATION_TERMINAL_SYNTAX :: Escalation_Syntax.POSIX
}

// The tool result for an escalation command that the Deny or Deny_Strict policy refuses.
ESCALATION_DENIED_OUTPUT ::
	"Permission denied: commands that run with elevated privileges (such as sudo) are " +
	"disabled. Do not look for another way to get elevated privileges. Tell the user the " +
	"exact command and ask them to run it."

// The tool result for an escalation command under Ask_User when the front end has no terminal
// to give the command to.
ESCALATION_USER_RUN_UNAVAILABLE_OUTPUT ::
	"Permission denied: commands that run with elevated privileges (such as sudo) must be run " +
	"by the user, and this client cannot run them in the user's terminal. Tell the user the " +
	"exact command and ask them to run it."

// The depth limit for commands inside commands (bash -c, eval, $(...) is not counted).
@(private = "file")
ESCALATION_MAX_DEPTH :: 4

escalation_settings_destroy :: proc(settings: ^Escalation_Settings, allocator: mem.Allocator) {
	for command in settings.commands {
		delete(command, allocator)
	}
	delete(settings.commands)
	settings^ = {}
}

escalation_policy_from_string :: proc(value: string) -> (Escalation_Policy, bool) {
	switch value {
	case "", "deny":
		return .Deny, true
	case "denyStrict":
		return .Deny_Strict, true
	case "askUser":
		return .Ask_User, true
	case "allow":
		return .Allow, true
	}
	return .Deny, false
}

escalation_policy_to_string :: proc(policy: Escalation_Policy) -> string {
	switch policy {
	case .Deny:
		return "deny"
	case .Deny_Strict:
		return "denyStrict"
	case .Ask_User:
		return "askUser"
	case .Allow:
		return "allow"
	}
	return "deny"
}

// Reports whether name can be an entry of the escalation command list: a program name with no
// whitespace or path separator.
escalation_command_name_is_valid :: proc(name: string) -> bool {
	if name == "" {
		return false
	}
	return !strings.contains_any(name, " \t\r\n/\\")
}

// Reports whether the shell command runs one of the escalation programs in commands, or one
// of DEFAULT_ESCALATION_COMMANDS when commands is empty.
//
// The detection is a best effort and is not a security boundary. It reads the command with
// syntax, the way the shell splits it: quotes and escapes, the separators ; & && | || and newlines,
// subshells, $(...), backticks and process substitution. It skips variable assignments,
// redirections, shell keywords and wrappers such as env, nohup and xargs. It also reads the
// script of sh -c, bash -c, powershell -Command and eval, the command of find -exec, and
// PowerShell's Start-Process -Verb RunAs. A command that builds the program name at run time,
// or a script that runs sudo, is not detected.
command_uses_escalation :: proc(
	command: string,
	commands: []string,
	syntax := ESCALATION_TERMINAL_SYNTAX,
) -> bool {
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena)
	defer mem.dynamic_arena_destroy(&arena)
	allocator := mem.dynamic_arena_allocator(&arena)

	names := commands
	if len(names) == 0 {
		defaults := DEFAULT_ESCALATION_COMMANDS
		names = make([]string, len(defaults), allocator)
		copy(names, defaults[:])
	}
	return escalation_script_matches(command, names, syntax, 0, allocator)
}

@(private = "file")
Escalation_Token :: struct {
	text:      string,
	// The token ends a simple command.
	separator: bool,
	// The token is the target of a redirection, not a word of the command.
	redirect:  bool,
}

// A command substitution or backtick that the tokenizer is in.
@(private = "file")
Escalation_Context :: struct {
	// The tokenizer was in double quotes when the substitution started.
	inDouble: bool,
	// The byte that ends the substitution: ')' or '`'.
	closer:   byte,
}

@(private = "file")
escalation_script_matches :: proc(
	script: string,
	names: []string,
	syntax: Escalation_Syntax,
	depth: int,
	allocator: mem.Allocator,
) -> bool {
	if depth > ESCALATION_MAX_DEPTH {
		return false
	}
	tokens := escalation_tokenize(script, syntax, allocator)
	words := make([dynamic]string, 0, 8, allocator)
	for token in tokens {
		if token.separator {
			if escalation_words_match(words[:], names, syntax, depth, allocator) {
				return true
			}
			clear(&words)
			continue
		}
		if !token.redirect {
			append(&words, token.text)
		}
	}
	return escalation_words_match(words[:], names, syntax, depth, allocator)
}

// Splits script into words and separators the way the shell does, without expansion.
@(private = "file")
escalation_tokenize :: proc(
	script: string,
	syntax: Escalation_Syntax,
	allocator: mem.Allocator,
) -> [dynamic]Escalation_Token {
	escape: byte = '`' if syntax == .PowerShell else '\\'

	tokens := make([dynamic]Escalation_Token, 0, 16, allocator)
	contexts := make([dynamic]Escalation_Context, 0, 2, allocator)
	word := strings.builder_make(allocator)
	inWord := false
	inDouble := false
	redirectNext := false

	flush :: proc(
		tokens: ^[dynamic]Escalation_Token,
		word: ^strings.Builder,
		inWord: ^bool,
		redirectNext: ^bool,
		allocator: mem.Allocator,
	) {
		if !inWord^ {
			return
		}
		text := strings.clone(strings.to_string(word^), allocator)
		append(tokens, Escalation_Token{text = text, redirect = redirectNext^})
		strings.builder_reset(word)
		inWord^ = false
		redirectNext^ = false
	}
	separate :: proc(tokens: ^[dynamic]Escalation_Token) {
		append(tokens, Escalation_Token{separator = true})
	}

	index := 0
	for index < len(script) {
		character := script[index]
		next: byte = 0
		if index + 1 < len(script) {
			next = script[index + 1]
		}

		if inDouble {
			switch {
			case character == '"':
				inDouble = false
				index += 1
			case character == escape && next != 0 &&
			     (syntax == .PowerShell || strings.index_byte("\"\\$`\n", next) >= 0):
				strings.write_byte(&word, next)
				index += 2
			case character == '$' && next == '(':
				flush(&tokens, &word, &inWord, &redirectNext, allocator)
				append(&contexts, Escalation_Context{inDouble = true, closer = ')'})
				inDouble = false
				separate(&tokens)
				index += 2
			case character == '`' && syntax == .POSIX:
				flush(&tokens, &word, &inWord, &redirectNext, allocator)
				append(&contexts, Escalation_Context{inDouble = true, closer = '`'})
				inDouble = false
				separate(&tokens)
				index += 1
			case:
				strings.write_byte(&word, character)
				index += 1
			}
			continue
		}

		if character == escape {
			if next == '\n' {
				index += 2
			} else if next != 0 {
				inWord = true
				strings.write_byte(&word, next)
				index += 2
			} else {
				index += 1
			}
			continue
		}

		switch character {
		case '\'':
			inWord = true
			closing := strings.index_byte(script[index + 1:], '\'')
			if closing < 0 {
				strings.write_string(&word, script[index + 1:])
				index = len(script)
			} else {
				strings.write_string(&word, script[index + 1:index + 1 + closing])
				index += closing + 2
			}
		case '"':
			inWord = true
			inDouble = true
			index += 1
		case ' ', '\t', '\r':
			flush(&tokens, &word, &inWord, &redirectNext, allocator)
			index += 1
		case '#':
			if inWord {
				strings.write_byte(&word, character)
				index += 1
				break
			}
			newline := strings.index_byte(script[index:], '\n')
			index = len(script) if newline < 0 else index + newline
		case '\n', ';', '(':
			flush(&tokens, &word, &inWord, &redirectNext, allocator)
			separate(&tokens)
			index += 1
		case '|':
			flush(&tokens, &word, &inWord, &redirectNext, allocator)
			separate(&tokens)
			index += 1
			if next == '|' || next == '&' {
				index += 1
			}
		case '&':
			if next == '>' {
				flush(&tokens, &word, &inWord, &redirectNext, allocator)
				index = escalation_skip_redirection(script, index)
				redirectNext = true
				break
			}
			flush(&tokens, &word, &inWord, &redirectNext, allocator)
			separate(&tokens)
			index += 1
			if next == '&' {
				index += 1
			}
		case '<', '>':
			// A number just before the operator is a file descriptor, not a word.
			if inWord && escalation_is_digits(strings.to_string(word)) {
				strings.builder_reset(&word)
				inWord = false
			}
			flush(&tokens, &word, &inWord, &redirectNext, allocator)
			if next == '(' {
				// Process substitution runs a command.
				append(&contexts, Escalation_Context{closer = ')'})
				separate(&tokens)
				index += 2
				break
			}
			index = escalation_skip_redirection(script, index)
			redirectNext = true
		case ')':
			flush(&tokens, &word, &inWord, &redirectNext, allocator)
			separate(&tokens)
			index += 1
			if len(contexts) > 0 && contexts[len(contexts) - 1].closer == ')' {
				inDouble = pop(&contexts).inDouble
				inWord = inDouble
			}
		case '`':
			// POSIX only: in PowerShell the backtick is the escape character.
			flush(&tokens, &word, &inWord, &redirectNext, allocator)
			separate(&tokens)
			index += 1
			if len(contexts) > 0 && contexts[len(contexts) - 1].closer == '`' {
				inDouble = pop(&contexts).inDouble
				inWord = inDouble
			} else {
				append(&contexts, Escalation_Context{closer = '`'})
			}
		case '$':
			if next == '(' {
				flush(&tokens, &word, &inWord, &redirectNext, allocator)
				append(&contexts, Escalation_Context{closer = ')'})
				separate(&tokens)
				index += 2
				break
			}
			inWord = true
			strings.write_byte(&word, character)
			index += 1
		case:
			inWord = true
			strings.write_byte(&word, character)
			index += 1
		}
	}
	flush(&tokens, &word, &inWord, &redirectNext, allocator)
	return tokens
}

// Returns the index after the redirection operator that starts at index.
@(private = "file")
escalation_skip_redirection :: proc(script: string, index: int) -> int {
	index := index
	for index < len(script) && strings.index_byte("<>&|", script[index]) >= 0 {
		index += 1
	}
	return index
}

@(private = "file")
escalation_is_digits :: proc(text: string) -> bool {
	if text == "" {
		return false
	}
	for character in transmute([]byte)text {
		if character < '0' || character > '9' {
			return false
		}
	}
	return true
}

// Returns the lowercase program name of word: the last path component, without .exe.
@(private = "file")
escalation_program_name :: proc(word: string, allocator: mem.Allocator) -> string {
	name := word
	if separator := strings.last_index_any(name, "/\\"); separator >= 0 {
		name = name[separator + 1:]
	}
	name = strings.to_lower(name, allocator)
	return strings.trim_suffix(name, ".exe")
}

@(private = "file")
escalation_name_in :: proc(name: string, names: []string) -> bool {
	for entry in names {
		if strings.equal_fold(name, entry) {
			return true
		}
	}
	return false
}

// Reports whether word is a variable assignment such as NAME=value.
@(private = "file")
escalation_is_assignment :: proc(word: string) -> bool {
	equals := strings.index_byte(word, '=')
	if equals <= 0 {
		return false
	}
	for character, index in transmute([]byte)word[:equals] {
		isLetter :=
			(character >= 'a' && character <= 'z') ||
			(character >= 'A' && character <= 'Z') ||
			character == '_'
		if !isLetter && (index == 0 || character < '0' || character > '9') {
			return false
		}
	}
	return true
}

// Reports whether the simple command words runs an escalation program.
@(private = "file")
escalation_words_match :: proc(
	words: []string,
	names: []string,
	syntax: Escalation_Syntax,
	depth: int,
	allocator: mem.Allocator,
) -> bool {
	index := 0
	for index < len(words) {
		word := words[index]
		name := escalation_program_name(word, allocator)
		rest := words[index + 1:]
		switch name {
		case "!", "{", "}", "if", "then", "else", "elif", "fi", "do", "done", "while", "until",
		     "coproc":
			// Shell keywords before a command.
			index += 1
			continue
		}
		if escalation_is_assignment(word) {
			index += 1
			continue
		}

		if escalation_name_in(name, names) {
			switch name {
			case "systemd-run":
				// systemd-run --user runs a command for the user. It is a wrapper then.
				if !escalation_has_word(rest, "--user") {
					return true
				}
			case "machinectl":
				return(
					escalation_has_word(rest, "shell") ||
					escalation_has_word(rest, "login") \
				)
			case:
				return true
			}
		}

		switch name {
		case "start-process", "saps", "start":
			// PowerShell: Start-Process -Verb RunAs, or -Verb:RunAs.
			for argument in rest {
				lower := strings.to_lower(argument, allocator)
				if lower == "runas" || strings.has_prefix(lower, "-verb:runas") {
					return true
				}
			}
			return false
		case "sh", "bash", "zsh", "dash", "ksh", "mksh", "ash", "fish":
			for argument, argumentIndex in rest {
				isScriptOption :=
					len(argument) > 1 &&
					argument[0] == '-' &&
					argument[1] != '-' &&
					strings.index_byte(argument, 'c') > 0
				if isScriptOption && argumentIndex + 1 < len(rest) {
					return escalation_script_matches(
						rest[argumentIndex + 1],
						names,
						.POSIX,
						depth + 1,
						allocator,
					)
				}
			}
			return false
		case "powershell", "pwsh":
			for argument, argumentIndex in rest {
				lower := strings.to_lower(argument, allocator)
				isCommandOption :=
					len(lower) > 1 && lower[0] == '-' && strings.has_prefix("-command", lower)
				if isCommandOption && argumentIndex + 1 < len(rest) {
					script := strings.join(rest[argumentIndex + 1:], " ", allocator)
					return escalation_script_matches(
						script,
						names,
						.PowerShell,
						depth + 1,
						allocator,
					)
				}
			}
			return false
		case "eval":
			script := strings.join(rest, " ", allocator)
			return escalation_script_matches(script, names, syntax, depth + 1, allocator)
		case "find":
			for argument, argumentIndex in rest {
				switch argument {
				case "-exec", "-execdir", "-ok", "-okdir":
					if escalation_words_match(
						rest[argumentIndex + 1:],
						names,
						syntax,
						depth,
						allocator,
					) {
						return true
					}
				}
			}
			return false
		case "env", "exec", "nohup", "time", "command", "builtin", "nice", "ionice", "stdbuf",
		     "setsid", "timeout", "xargs", "watch", "strace", "ltrace", "unbuffer", "chrt",
		     "taskset", "caffeinate", "systemd-run":
			// A wrapper runs the command that follows its options. Option values that are
			// numbers (nice -n 10) are skipped too.
			index += 1
			for index < len(words) {
				argument := words[index]
				isOption := len(argument) > 1 && argument[0] == '-'
				isNumber := argument != "" && argument[0] >= '0' && argument[0] <= '9'
				if !isOption && !isNumber && !escalation_is_assignment(argument) {
					break
				}
				index += 1
			}
			continue
		}
		return false
	}
	return false
}

@(private = "file")
escalation_has_word :: proc(words: []string, word: string) -> bool {
	for entry in words {
		if entry == word {
			return true
		}
	}
	return false
}

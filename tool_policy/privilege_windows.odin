#+build windows
package tool_policy

import win "core:sys/windows"

// Reports whether Mimir runs with an elevated administrator token. A process that is not
// elevated, or whose token Mimir cannot read, gives false.
process_is_privileged :: proc() -> bool {
	token: win.HANDLE
	if !win.OpenProcessToken(win.GetCurrentProcess(), win.TOKEN_QUERY, &token) {
		return false
	}
	defer win.CloseHandle(token)
	// TOKEN_ELEVATION is a struct with one DWORD field, TokenIsElevated.
	elevated: win.DWORD
	returnLength: win.DWORD
	if !win.GetTokenInformation(
		token,
		.TokenElevation,
		&elevated,
		size_of(elevated),
		&returnLength,
	) {
		return false
	}
	return elevated != 0
}

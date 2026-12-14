# Agents.md

## Project Status - Alpha

Making breaking changes to the project is currently allowed, but it is recommended to avoid doing so unless necessary. If breaking changes are made, they should be clearly documented in the commit messages and in the documentation to ensure that users are aware of the changes and can update their code accordingly. It is important to maintain clear communication with users and contributors about any changes that may affect them, especially if those changes are breaking.

## Odin Programming Language

- Overview of the language: <https://odin-lang.org/docs/overview/>
- Base Library Collection: `$HOME/Odin/base`
- Core Library Collection: `$HOME/Odin/core`
- Vendor Library Collection: `$HOME/Odin/vendor`
- Shared Library Collection: `$HOME/Odin/shared`
- GitHub Repository: <https://github.com/odin-lang/Odin>

### Language Quirks

- Variable declarations follow the syntax `name: type = value`, where the type can be inferred from the value if it is not explicitly specified. For example, `x := 5` will infer that `x` is of type `int`, while `y: f32 = 3.14` explicitly declares that `y` is of type `f32`. If the type cannot be inferred from the value, it must be explicitly declared to avoid compilation errors.
- For getting the length of an array, use `len(array)`. This includes strings, slices, and other array-like structures.
- Assigning `myString = ""` does not free a string; it only drops the reference. Free an owned string with `delete(myString, allocator)`, using the allocator that made it, exactly once. To avoid a double free, delete only strings the code owns (cloned or allocated, not literals or slices of another string), and reset the field to `""` after deleting it if it can be freed again later.
- `sync.mutex_guard` releases the lock at the end of the statement that calls it. Use it only as `if sync.mutex_guard(&m) { ... }`, with the critical section inside the braces. `if !sync.mutex_guard(&m) { return }` releases the lock right away, so the rest of the procedure runs without it. To hold a lock for a whole procedure, write `sync.mutex_lock(&m)` followed by `defer sync.mutex_unlock(&m)`.

## Code Style

- Tabs are used for indentation, with a standard indentation level of 4 spaces.
- One True Brace Style is used for braces, with the opening brace on the same line as the control statement and the closing brace on a new line.
- Lines should not exceed 100 characters in length, and should be broken up into multiple lines if necessary.
- Variable and function names should be descriptive and use camelCase.
- In camelCase names, use "URL" (not "Url"), "API" (not "Api"), "ID" (not "Id"), and "HTTP" (not "Http").
- Constants should be in all uppercase letters with underscores separating words.
- Comments should be used to explain the purpose of code blocks and any complex logic, and should be written in English.

## Odin Checker

- Checking for compile errors for the current project in the root directory: `odin check .`

## Continuous Integration

- `.github/workflows/ci.yml` runs `odin check .` and `odin test` on every package listed in its Test step on pushes to `main` and on pull requests, for both Linux and Windows.
- `.github/workflows/release.yml` builds and publishes release assets for `v*` tags. See `docs/releases.md`.

## Testing

- Test files: `*_test.odin` (e.g., `chat_test.odin`)
- Test command: `odin test <package>` for each package directory (`odin test .` runs only the root package's tests). Run the packages you changed, and the full list in `.github/workflows/ci.yml` before a pull request.
- Use the built-in testing library from Odin. `import "core:testing"` and any procedures must have `t: ^testing.T,` as the first parameter.
- Use `assert(a == VALUE, "message that test failed")` for assertions in tests, and provide a clear message that indicates what the expected value was and what the actual value is if the assertion fails.

## Security

- Use appropriate data types that limit exposure of sensitive information
- Never commit secrets or API keys to repository
- Follow principle of least privilege for database access and other resources

## Configuration

When adding new configuration options, update all relevant places:

- `settings/config.odin` for the new configuration option
- `config_test.odin` and `settings/settings_test.odin` for tests related to the new configuration option
- Documentation to include the new configuration option and its purpose
- Any relevant code that uses the new configuration option should be updated to handle it appropriately
- Ensure that the new configuration option is properly validated and has appropriate default values if necessary
- If the new configuration option is sensitive (e.g., API keys, secrets), ensure that it is not hardcoded in the codebase and is instead loaded from environment variables or secure vaults
- Documentation in docs/configuration.md

All configuration keys use consistent naming and MUST be documented.

## Agent skills

### Issue tracker

GitHub Issues are used for repo work tracking. See `docs/agents/issue-tracker.md`.

### Domain docs

Single-context layout is used for this repo: a root `CONTEXT.md` plus `docs/adr/` at the repo root. See `docs/agents/domain.md`.

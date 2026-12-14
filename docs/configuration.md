# Configuration

Mimir stores its main configuration file here:

```text
$HOME/.config/mimir/config.json
```

Mimir stores submitted input history here:

```text
$HOME/.cache/mimir/history-<working-directory-hash>.json
```

Each history file belongs to one absolute working directory. `/clear` removes
only the history file for the current directory.

Mimir stores semantic code indexes here:

```text
$HOME/.cache/mimir/code-index-<project-and-model-hash>.vdb
```

Mimir uses the Git project root for the cache when it finds one. Otherwise, it
uses the working directory. The cache also identifies the embedding provider and
model. Projects and embedding models do not share vectors. Mimir loads a
matching cache at startup. It builds the cache when `search_code` first uses it.

## First Run

At startup, Mimir probes the default native Ollama endpoint:

```text
http://localhost:11434
```

If Ollama is available, Mimir saves a default provider configuration. Otherwise,
Mimir asks for an endpoint URL and an optional API key. It saves the
configuration after it connects successfully.

At startup, Mimir updates model lists for configured Ollama providers. Select a
model with `/config`. If the configuration is invalid, Mimir starts setup mode
and keeps the existing file.

## Configuration Format

The initial configuration shape is:

```json
{
  "selectedProvider": "ollama",
  "selectedModel": "",
  "embeddingProvider": "",
  "embeddingModel": "",
  "safetyProvider": "",
  "safetyModel": "",
  "approvalMethod": "alwaysAsk",
  "privilegeEscalation": "deny",
  "escalationCommands": [],
  "toolContinuations": 1000,
  "maxSubagentDepth": 2,
  "maxSubagentsPerSession": 10,
  "connectTimeoutSeconds": 30,
  "stallTimeoutSeconds": 300,
  "systemPrompt": "",
  "systemPromptMode": "append",
  "contextWindows": [
    {
      "providerName": "ollama",
      "model": "qwen3.5",
      "tokens": 262144
    }
  ],
  "providers": [
    {
      "name": "ollama",
      "type": "ollama",
      "endpoint": "http://localhost:11434",
      "apiKey": "",
      "model": "",
      "enabled": true
    }
  ],
  "disabledSkills": [],
  "permissionGrants": []
}
```

`selectedProvider` and `selectedModel` set the chat model.
`embeddingProvider` and `embeddingModel` set the model for semantic code search.
They are separate from the chat model. Before you use `search_code`, select an
embedding provider and model in `Embedding Model`. Mimir does not select a
default embedding model.

`safetyProvider` and `safetyModel` set the model that classifies tool actions in
the approval dialog. Select a chat provider and model in `Safety Model` to use
a separate safety model. If both values are empty, Mimir uses the chat provider
and model. An incomplete or invalid safety selection disables safety advice.

`approvalMethod` controls actions that require approval after Mimir checks the
normal permission grants. It defaults to `alwaysAsk` when omitted. Set it in
`/config` under `Advanced`, or use one of these JSON values:

- `alwaysAsk`: show the approval dialog. Shell commands show safety advice when
  a safety model is available.
- `approveSafe`: classify writes and shell commands. Mimir
  allows only an exact `SAFE|reason` response. An unavailable safety model,
  malformed response, `RISKY`, or `UNCLEAR` response opens the approval dialog.
- `approveAll`: allow every action that would otherwise require approval. Mimir
  does not call the safety model.
- `denyAll`: deny every action that would otherwise require approval.

Read-only project access and matching session or persistent permission grants
are resolved before `approvalMethod`; this setting does not create or change
permission grants.

`toolContinuations` sets the maximum number of consecutive model and tool
continuation cycles for one request. It must be a positive integer and defaults
to `1000`. Change it through `/config` in `Advanced`, or edit the JSON file.

`connectTimeoutSeconds` sets how many seconds Mimir waits to connect to a
provider before the request fails. It applies to every provider request. It must
be a positive integer and defaults to `30`.

`stallTimeoutSeconds` sets how many seconds a request may receive no data before
it fails. This includes the wait for the first response byte, so a local model
that processes a long prompt needs a high value. A response that keeps
streaming data never times out. It must be a positive integer and defaults to
`300`.

Change both timeouts through `/config` in `Advanced`, or edit the JSON file. A
value of `0` or a missing key uses the default. A negative value makes the
config file invalid.

## Skills

Mimir discovers Agent Skills from these locations, in this order:

1. `.mimir/skills/` in the project
2. `~/.config/mimir/skills/` in the user home directory
3. `.agents/skills/` in the project
4. `.agents/skills/` in the user home directory

The first skill with a given name wins. A skill is a directory containing a
`SKILL.md` file with YAML frontmatter. The required `name` and `description`
fields are validated according to the Agent Skills specification. Optional
`license`, `compatibility`, `metadata`, and `allowed-tools` fields are retained.

Mimir supports scalar frontmatter values, comments, quoted values, and a flat
string-to-string `metadata` map. It does not interpret arbitrary YAML types or
multiline YAML values. `allowed-tools` is retained as metadata and does not
bypass Mimir's normal tool policy.

Skills are enabled by default. The `disabledSkills` array stores names disabled
from the Skills settings page. Enabled skill metadata is shown to the model;
the full body is loaded only when the model calls `read_skill`. Relative files
under a skill directory can also be requested as resources. Resource paths may
not escape the skill directory.

Invalid skills are skipped and shown as warnings in Settings. Refreshing the
Skills page reloads discovery for future requests and does not change an agent
that is already running.

`maxSubagentDepth` sets how many levels of subagents the `run_subagent`
tool may spawn. A top-level agent that calls `run_subagent` starts its
child with this many levels of budget remaining; each further nested subagent
must request a `depth` at or below its own remaining budget minus one. It must
be a non-negative integer and defaults to `2`. Set it to `0` to disable
subagent spawning.

`maxSubagentsPerSession` caps the total number of subagents `run_subagent`
may spawn for one session, across all nesting levels. It must be a
non-negative integer and defaults to `10`.

`systemPrompt` adds instructions for the chat model. Mimir always has an
original default coding-agent prompt. `systemPromptMode` controls how custom
text is used:

- `append` (the default) sends Mimir's default prompt followed by the custom
  prompt. Use this to add project, style, or workflow instructions while
  retaining Mimir's normal coding-agent behavior.
- `replace` sends only `systemPrompt`. An empty value intentionally sends no
  configured system instruction.

Set both values in `/config` under `Advanced`. The system-prompt editor accepts
multiple lines. Press Enter for a new line, Ctrl-S to save, or Esc to discard
the edit. **Reset system prompt** clears the custom prompt and restores
`append` mode. Configurations created before these fields existed behave as an
empty custom prompt in `append` mode.

`contextWindows` can store a manual context limit for a provider and model. The
value must not be negative. A value of `0` means the limit is unknown. For
Ollama, Mimir reads a positive `model_info` key that ends in `.context_length`
from `/api/show`. This value takes priority over the manual limit. For
OpenAI-compatible providers, Mimir uses the positive `limit.context` value
from the OpenAI branch of models.dev when available. **Refresh models** finds
these values for listed models and saves changed positive values. Missing,
unsupported, or unavailable metadata keeps an existing limit and does not stop
chat.

Mimir also uses this value to size each response: it requests up to the
context window minus the current conversation's estimated size, so replies
get room to complete without pushing the request past the model's limit. A
value of `0` falls back to a fixed request size instead.

## Privilege Escalation

`privilegeEscalation` controls shell commands that run a program with elevated
privileges, such as `sudo`. It defaults to `deny` when omitted. Set it in
`/config` under `Advanced`, or use one of these JSON values:

- `deny`: Mimir denies an escalation command before `approvalMethod` and
  permission grants are checked, also under `approveAll`. The system prompt
  tells the model that escalation is disabled, and the denial tells it to ask
  you to run the command.
- `denyStrict`: the same as `deny`. On Linux, every terminal command also runs
  with the `no_new_privs` flag, which its child processes inherit. Setuid and
  setgid bits and file capabilities then give no privileges, so `sudo`, `su`,
  `doas` and `pkexec` cannot run as root, even from a script or with a
  `NOPASSWD` rule. Programs that need those privileges for ordinary work fail
  too, for example rootless `podman` (`newuidmap`), `fusermount`, `newgrp` and,
  on some distributions, `ping`. `run0` and `systemd-run` ask polkit over D-Bus
  and are not stopped by the flag; they are still denied by name. On other
  platforms `denyStrict` is the same as `deny`.
- `askUser`: Mimir does not run escalation commands itself. In the terminal
  UI, the approval dialog asks *This command needs elevated privileges. Run it
  in your terminal?* and offers *Run in my terminal* and *Deny*, whatever
  `approvalMethod` is. *Run in my terminal* leaves the full-screen UI and runs
  the command in your terminal, so `sudo` asks you for the password itself:
  the password does not go through Mimir or the model. Ctrl+C stops the
  command, not Mimir. When the command ends, press Enter to return to Mimir.
  The model gets the exit code, not the output. ACP clients and the headless
  harness have no terminal to give the command to, so there `askUser` is the
  same as `deny`, and the model is told to ask you to run the command.
- `allow`: escalation commands go through `approvalMethod` like other
  commands, so `approveAll` runs them without asking. Commands have no
  terminal, so an escalation program that asks for a password fails at once;
  the model is told to ask you to run the command then.

In every mode, a permission grant never applies to an escalation command,
because a `commandPrefix` grant also matches commands that are chained after
the prefix. Only a one-time approval works for an escalation command: in the
terminal UI, *Allow session* and *Allow always* show a warning and keep the
dialog open, and ACP clients are offered only *Allow once* and *Deny*.

`escalationCommands` lists the program names that count as escalation. An
empty list, the default, means `sudo`, `sudo-rs`, `doas`, `su`, `pkexec`,
`run0`, `systemd-run`, `machinectl`, `gsudo` and `runas`. A non-empty list
replaces the default list. Each entry is a program name with no whitespace or
path separator, and is matched without regard to case. `systemd-run` counts
only without `--user`, and `machinectl` only with its `shell` or `login`
command. PowerShell's `Start-Process -Verb RunAs` always counts.

Every mode uses this name check. On Linux, `denyStrict` also adds a block that
a script cannot get around.

Mimir reads each command the way the shell splits it. It finds the program
after separators, subshells, command substitution, variable assignments,
redirections and wrappers such as `env`, `nohup` and `xargs`, and it reads the
scripts of `sh -c`, `bash -c`, `powershell -Command` and `eval`. This is a best
effort, not a security boundary: a command that builds the program name at run
time, or a script that runs `sudo` itself, is not detected. Use `denyStrict` on
Linux when that matters.

These settings cannot limit a Mimir that already runs as root, or as an
elevated administrator on Windows: every command it runs has full privileges.
At startup, the terminal UI and the headless runner add a warning note to the
history (the model does not see it), and in ACP mode every `session/new`
writes the warning to stderr and sends a warning `notice` when the client
supports notices. Run Mimir as a normal user.

## Permission Grants

Built-in file operations are confined to Mimir's active project directory.
Mimir allows reads inside the project directory by default. Writes and commands
need approval unless a matching grant exists. Mimir stores grants in the user
configuration. Each grant applies to one canonical project path.

`permissionGrants` accepts the following grant kinds:

```json
{
  "permissionGrants": [
    {
      "kind": "directorySubtree",
      "projectRoot": "/home/user/project",
      "directory": "/home/user/project/generated"
    },
    {
      "kind": "commandPrefix",
      "projectRoot": "/home/user/project",
      "command": "odin test"
    }
  ]
}
```

A `directorySubtree` grant applies only to writes in that directory. A
`commandPrefix` grant applies only when the command runs from the project root
and starts with the configured command. No grant applies to a privilege
escalation command (see [Privilege Escalation](#privilege-escalation)).

Mimir rejects malformed grants, paths outside the project root, and path
traversal when it loads the configuration.

## ACP Mode

`mimir --acp` runs Mimir as an Agent Client Protocol agent for editors (see
[Using Mimir From an Editor](acp.md)). It has no config keys of its own. ACP
sessions use the same keys as the terminal UI: the selected provider and model,
`approvalMethod`, `privilegeEscalation` and `escalationCommands`,
`safetyProvider` and `safetyModel`, `toolContinuations`, the
subagent limits, the timeouts, `systemPrompt` and `systemPromptMode`,
`contextWindows`, `disabledSkills` and `permissionGrants`.

- ACP mode reads the config file once, at startup. Restart the agent from the
  editor after you change it.
- `approvalMethod` is applied before the client is asked. Under `approveAll`
  or `denyAll` the client never sees a permission request, and under
  `approveSafe` a `SAFE` verdict runs the call without asking.
- An *Always allow* choice in the client appends a grant to
  `permissionGrants` and saves the config file, as the terminal approval
  dialog does.
- ACP mode does not run the first-run setup. If the config file is missing,
  it uses the default Ollama config; if it is invalid, `mimir --acp` exits with
  status 1.

## Diagnostics

Raw LLM HTTP response output from the latest chat request is written to:

```text
$HOME/.cache/mimir/last_session.log
```

Mimir replaces the log when a new chat request starts. It adds response bodies
or stream chunks as they arrive. The log can contain model output and provider
error bodies. Treat it as local diagnostic data.

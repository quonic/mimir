package main

import "ai"
import "core:os"
import "core:strings"
import "core:testing"
import "settings"

@(test)
test_provider_type_round_trip :: proc(t: ^testing.T) {
	providerType, ok := settings.provider_type_from_string("ollama")
	assert(ok, "expected ollama provider type string to parse")
	assert(providerType == .Ollama, "expected ollama provider type")
	assert(
		settings.provider_type_to_string(providerType) == "ollama",
		"expected ollama round trip",
	)
	openAIType, openAIOK := settings.provider_type_from_string("openai")
	assert(openAIOK, "expected openai provider type string to parse")
	assert(openAIType == .OpenAI, "expected OpenAI provider type")
	assert(settings.provider_type_to_string(openAIType) == "openai", "expected OpenAI round trip")

	_, invalidOk := settings.provider_type_from_string("wat")
	assert(!invalidOk, "expected unknown provider type to fail")
	_ = t
}
@(test)
test_parse_config_from_json :: proc(t: ^testing.T) {
	payload := `{
  "selectedProvider": "ollama",
  "selectedModel": "llama3.2",
	"contextWindows": [
		{
			"providerName": "ollama",
			"model": "llama3.2",
			"tokens": 131072
		}
	],
  "providers": [
    {
      "name": "ollama",
      "type": "ollama",
      "endpoint": "http://localhost:11434",
      "apiKey": "",
      "model": "llama3.2",
      "enabled": true
    }
  ],
	"disabledSkills": [],
	"permissionGrants": [
		{
			"kind": "directorySubtree",
			"projectRoot": "/tmp/mimir",
			"directory": "/tmp/mimir/generated"
		}
	]
}`

	config, err := settings.parse_config_from_json(payload, context.allocator)
	defer settings.config_destroy(&config)

	assert(err == .None, "expected valid config JSON to parse")
	assert(config.selectedProvider == "ollama", "expected selected provider")
	assert(config.selectedModel == "llama3.2", "expected selected model")
	assert(config.embeddingProvider == "", "expected missing embedding provider to stay empty")
	assert(config.embeddingModel == "", "expected missing embedding model to stay empty")
	assert(config.safetyProvider == "", "expected missing safety provider to stay empty")
	assert(config.safetyModel == "", "expected missing safety model to stay empty")
	assert(
		config.approvalMethod == .Always_Ask,
		"expected missing approval method to default to always ask",
	)
	assert(
		config.escalation.policy == .Deny,
		"expected missing privilegeEscalation to default to deny",
	)
	assert(
		len(config.escalation.commands) == 0,
		"expected missing escalationCommands to stay empty (the default list)",
	)
	assert(
		config.toolContinuations == settings.DEFAULT_TOOL_CONTINUATIONS,
		"expected missing tool continuation limit to use the default",
	)
	assert(
		config.maxSubagentDepth == settings.DEFAULT_MAX_SUBAGENT_DEPTH,
		"expected missing max subagent depth to use the default",
	)
	assert(
		config.maxSubagentsPerSession == settings.DEFAULT_MAX_SUBAGENTS_PER_SESSION,
		"expected missing max subagents per session to use the default",
	)
	assert(
		config.connectTimeoutSeconds == settings.DEFAULT_CONNECT_TIMEOUT_SECONDS,
		"expected missing connect timeout to use the default",
	)
	assert(
		config.stallTimeoutSeconds == settings.DEFAULT_STALL_TIMEOUT_SECONDS,
		"expected missing stall timeout to use the default",
	)
	assert(config.systemPrompt == "", "expected missing system prompt to stay empty")
	assert(
		config.systemPromptMode == .Append,
		"expected missing system prompt mode to default to append",
	)
	assert(len(config.providers) == 1, "expected one provider")
	assert(config.providers[0].type == ai.Interface_Type.Ollama, "expected Ollama provider")
	assert(config.providers[0].model == "llama3.2", "expected provider model")
	assert(
		settings.config_context_window_tokens(&config, "ollama", "llama3.2") == 131072,
		"expected model-specific context window",
	)
	assert(config.providers[0].enabled, "expected provider to be enabled")
	assert(len(config.disabledSkills) == 0, "expected no disabled skills")
	assert(len(config.permissionGrants) == 1, "expected one permission grant")
	assert(
		config.permissionGrants[0].kind == .Directory_Subtree,
		"expected directory subtree permission grant",
	)
	_ = t
}

@(test)
test_disabled_skills_round_trip :: proc(t: ^testing.T) {
	payload := `{
  "providers": [],
  "disabledSkills": ["odin", "code-review"]
}`
	config, err := settings.parse_config_from_json(payload, context.allocator)
	defer settings.config_destroy(&config)
	assert(err == .None, "expected disabled skills config to parse")
	assert(len(config.disabledSkills) == 2, "expected disabled skill names")
	assert(config.disabledSkills[0] == "odin", "expected first disabled skill")
	assert(config.disabledSkills[1] == "code-review", "expected second disabled skill")
	serialized := settings.config_to_json(config, context.temp_allocator)
	defer delete(serialized, context.temp_allocator)
	assert(
		strings.contains(serialized, `"disabledSkills": ["odin","code-review"]`),
		"expected disabled skills in serialized config",
	)
	_ = t
}

@(test)
test_parse_config_rejects_invalid_provider_type :: proc(t: ^testing.T) {
	payload := `{
  "selectedProvider": "bad",
  "selectedModel": "",
  "providers": [
    {
      "name": "bad",
      "type": "bad",
      "endpoint": "http://localhost:11434",
      "apiKey": "",
      "model": "",
      "enabled": true
    }
  ],
	"disabledSkills": []
}`

	_, err := settings.parse_config_from_json(payload, context.allocator)
	assert(err == .Invalid_JSON, "expected invalid provider type to reject config")
	_ = t
}

@(test)
test_load_config_reports_missing_file :: proc(t: ^testing.T) {
	home, tempErr := os.make_directory_temp("", "mimir-config-*", context.temp_allocator)
	assert(tempErr == nil, "expected temp home directory")
	defer os.remove_all(home)

	_, err := settings.load_config_from_file(home, context.temp_allocator)
	assert(err == .Not_Found, "expected missing config file to be reported")
	_ = t
}

@(test)
test_save_and_load_config_round_trip :: proc(t: ^testing.T) {
	home, tempErr := os.make_directory_temp("", "mimir-config-*", context.temp_allocator)
	assert(tempErr == nil, "expected temp home directory")
	defer os.remove_all(home)

	config := settings.default_ollama_config(context.temp_allocator)
	config.selectedModel = "llama3.2"
	config.embeddingProvider = "ollama"
	config.embeddingModel = "nomic-embed-text"
	config.safetyProvider = "ollama"
	config.safetyModel = "llama3.2:instruct"
	config.approvalMethod = .Approve_Safe
	config.escalation.policy = .Allow
	append(&config.escalation.commands, "sudo", "elevate")
	config.toolContinuations = 2500
	config.maxSubagentDepth = 3
	config.maxSubagentsPerSession = 5
	config.connectTimeoutSeconds = 12
	config.stallTimeoutSeconds = 600
	config.systemPrompt = "Use tabs.\nRun tests."
	config.systemPromptMode = .Replace
	config.providers[0].model = "llama3.2"
	assert(
		settings.config_set_context_window_tokens(&config, "ollama", "llama3.2", 131072),
		"expected context window setting to save",
	)
	defer {
		delete(config.providers)
		for &entry in config.contextWindows {
			delete(entry.providerName, context.temp_allocator)
			delete(entry.model, context.temp_allocator)
		}
		delete(config.contextWindows)
		delete(config.disabledSkills)
		delete(config.permissionGrants)
	}

	saveErr := settings.save_config_to_file(home, config)
	assert(saveErr == .None, "expected config save to succeed")

	loaded, loadErr := settings.load_config_from_file(home, context.temp_allocator)
	defer {
		delete(loaded.providers)
		for &entry in loaded.contextWindows {
			delete(entry.providerName, context.temp_allocator)
			delete(entry.model, context.temp_allocator)
		}
		delete(loaded.contextWindows)
		delete(loaded.disabledSkills)
		delete(loaded.permissionGrants)
	}

	assert(loadErr == .None, "expected config load to succeed")
	assert(
		loaded.selectedProvider == settings.DEFAULT_CONFIG_PROVIDER,
		"expected selected provider",
	)
	assert(loaded.selectedModel == "llama3.2", "expected selected model round trip")
	assert(loaded.embeddingProvider == "ollama", "expected embedding provider round trip")
	assert(loaded.embeddingModel == "nomic-embed-text", "expected embedding model round trip")
	assert(loaded.safetyProvider == "ollama", "expected safety provider round trip")
	assert(loaded.safetyModel == "llama3.2:instruct", "expected safety model round trip")
	assert(loaded.approvalMethod == .Approve_Safe, "expected approval method round trip")
	assert(loaded.escalation.policy == .Allow, "expected privilegeEscalation round trip")
	assert(
		len(loaded.escalation.commands) == 2 &&
		loaded.escalation.commands[0] == "sudo" &&
		loaded.escalation.commands[1] == "elevate",
		"expected escalationCommands round trip",
	)
	assert(loaded.toolContinuations == 2500, "expected tool continuation limit round trip")
	assert(loaded.maxSubagentDepth == 3, "expected max subagent depth round trip")
	assert(loaded.maxSubagentsPerSession == 5, "expected max subagents per session round trip")
	assert(loaded.connectTimeoutSeconds == 12, "expected connect timeout round trip")
	assert(loaded.stallTimeoutSeconds == 600, "expected stall timeout round trip")
	assert(loaded.systemPrompt == "Use tabs.\nRun tests.", "expected system prompt round trip")
	assert(loaded.systemPromptMode == .Replace, "expected system prompt mode round trip")
	assert(len(loaded.providers) == 1, "expected one provider after load")
	assert(
		loaded.providers[0].endpoint == settings.DEFAULT_CONFIG_ENDPOINT,
		"expected endpoint round trip",
	)
	assert(loaded.providers[0].model == "llama3.2", "expected provider model round trip")
	assert(
		settings.config_context_window_tokens(&loaded, "ollama", "llama3.2") == 131072,
		"expected context window round trip",
	)
	_ = t
}

@(test)
test_parse_config_rejects_negative_tool_continuations :: proc(t: ^testing.T) {
	payload := `{
  "toolContinuations": -1,
  "providers": [],
	"disabledSkills": []
}`

	_, err := settings.parse_config_from_json(payload, context.temp_allocator)
	assert(err == .Invalid_JSON, "expected negative tool continuation limit to reject config")
	_ = t
}

@(test)
test_parse_config_rejects_negative_max_subagent_depth :: proc(t: ^testing.T) {
	payload := `{
  "maxSubagentDepth": -1,
  "providers": [],
	"disabledSkills": []
}`

	_, err := settings.parse_config_from_json(payload, context.temp_allocator)
	assert(err == .Invalid_JSON, "expected negative max subagent depth to reject config")
	_ = t
}

@(test)
test_parse_config_rejects_negative_max_subagents_per_session :: proc(t: ^testing.T) {
	payload := `{
  "maxSubagentsPerSession": -1,
  "providers": [],
	"disabledSkills": []
}`

	_, err := settings.parse_config_from_json(payload, context.temp_allocator)
	assert(err == .Invalid_JSON, "expected negative max subagents per session to reject config")
	_ = t
}

@(test)
test_parse_config_rejects_negative_timeouts :: proc(t: ^testing.T) {
	connectPayload := `{
  "connectTimeoutSeconds": -1,
  "providers": [],
  "disabledSkills": []
}`
	_, connectErr := settings.parse_config_from_json(connectPayload, context.temp_allocator)
	assert(connectErr == .Invalid_JSON, "expected negative connect timeout to reject config")

	stallPayload := `{
  "stallTimeoutSeconds": -5,
  "providers": [],
  "disabledSkills": []
}`
	_, stallErr := settings.parse_config_from_json(stallPayload, context.temp_allocator)
	assert(stallErr == .Invalid_JSON, "expected negative stall timeout to reject config")
	_ = t
}

@(test)
test_parse_config_rejects_invalid_approval_method :: proc(t: ^testing.T) {
	payload := `{
  "approvalMethod": "sometimes",
  "providers": [],
	"disabledSkills": []
}`

	_, err := settings.parse_config_from_json(payload, context.temp_allocator)
	assert(err == .Invalid_JSON, "expected invalid approval method to reject config")
	_ = t
}

@(test)
test_parse_config_rejects_invalid_escalation_settings :: proc(t: ^testing.T) {
	policyPayload := `{
  "privilegeEscalation": "sometimes",
  "providers": []
}`
	_, policyErr := settings.parse_config_from_json(policyPayload, context.temp_allocator)
	assert(policyErr == .Invalid_JSON, "expected invalid privilegeEscalation to reject config")

	commandPayload := `{
  "escalationCommands": ["sudo -n"],
  "providers": []
}`
	_, commandErr := settings.parse_config_from_json(commandPayload, context.temp_allocator)
	assert(
		commandErr == .Invalid_JSON,
		"expected an escalationCommands entry with whitespace to reject config",
	)

	strictPayload := `{
  "privilegeEscalation": "denyStrict",
  "providers": []
}`
	strictConfig, strictErr := settings.parse_config_from_json(
		strictPayload,
		context.temp_allocator,
	)
	assert(
		strictErr == .None && strictConfig.escalation.policy == .Deny_Strict,
		"expected privilegeEscalation denyStrict to parse",
	)

	askPayload := `{
  "privilegeEscalation": "askUser",
  "providers": []
}`
	askConfig, askErr := settings.parse_config_from_json(askPayload, context.temp_allocator)
	assert(
		askErr == .None && askConfig.escalation.policy == .Ask_User,
		"expected privilegeEscalation askUser to parse",
	)

	emptyPayload := `{
  "escalationCommands": [""],
  "providers": []
}`
	_, emptyErr := settings.parse_config_from_json(emptyPayload, context.temp_allocator)
	assert(emptyErr == .Invalid_JSON, "expected an empty escalationCommands entry to reject config")
	_ = t
}

@(test)
test_parse_config_rejects_invalid_system_prompt_mode :: proc(t: ^testing.T) {
	payload := `{
  "systemPromptMode": "sometimes",
  "providers": [],
	"disabledSkills": []
}`

	_, err := settings.parse_config_from_json(payload, context.temp_allocator)
	assert(err == .Invalid_JSON, "expected invalid system prompt mode to reject config")
	_ = t
}

@(test)
test_system_prompt_mode_string_round_trip :: proc(t: ^testing.T) {
	modes := [2]settings.System_Prompt_Mode{.Append, .Replace}
	for mode in modes {
		value := settings.system_prompt_mode_to_string(mode)
		parsed, parsedOK := settings.system_prompt_mode_from_string(value)
		assert(parsedOK, "expected system prompt mode string to parse")
		assert(parsed == mode, "expected system prompt mode string round trip")
	}
	_ = t
}

@(test)
test_approval_method_string_round_trip :: proc(t: ^testing.T) {
	methods := [4]settings.Approval_Method{.Always_Ask, .Approve_Safe, .Approve_All, .Deny_All}
	for method in methods {
		value := settings.approval_method_to_string(method)
		parsed, parsedOK := settings.approval_method_from_string(value)
		assert(parsedOK, "expected approval method string to parse")
		assert(parsed == method, "expected approval method string round trip")
	}
	_ = t
}

@(test)
test_config_update_context_window_tokens_changes_only_new_values :: proc(t: ^testing.T) {
	config := settings.default_ollama_config(context.temp_allocator)
	defer settings.config_destroy(&config)

	assert(
		settings.config_update_context_window_tokens(&config, "ollama", "qwen3", 32768),
		"expected new context window to be added",
	)
	assert(
		!settings.config_update_context_window_tokens(&config, "ollama", "qwen3", 32768),
		"expected unchanged context window to be a no-op",
	)
	assert(
		settings.config_update_context_window_tokens(&config, "ollama", "qwen3", 65536),
		"expected changed context window to update",
	)
	assert(
		settings.config_context_window_tokens(&config, "ollama", "qwen3") == 65536,
		"expected updated model-specific context window",
	)
	assert(
		!settings.config_update_context_window_tokens(&config, "ollama", "qwen3", 0),
		"expected unknown context window to be ignored",
	)
	_ = t
}

@(test)
test_parse_config_rejects_permission_grant_outside_project :: proc(t: ^testing.T) {
	payload := `{
	"selectedProvider": "ollama",
	"selectedModel": "",
	"providers": [],
	"disabledSkills": [],
	"permissionGrants": [
		{
			"kind": "directorySubtree",
			"projectRoot": "/workspace/project",
			"directory": "/tmp"
		}
	]
}`

	_, err := settings.parse_config_from_json(payload, context.temp_allocator)
	assert(err == .Invalid_JSON, "expected out-of-project directory grant to reject config")
	_ = t
}

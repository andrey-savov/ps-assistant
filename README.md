# ps-assistant

A lightweight `/ai` PowerShell meta-command that turns natural language requests into executable PowerShell commands directly inside your editable prompt buffer.

## Features

- **Cross-version PowerShell support**: Works on both **Windows PowerShell 5.1** and **PowerShell 7.x**.
- **In-place PSReadLine buffer injection**: Pressing `Enter` on a `/ai ...` line calls the LLM and replaces your prompt buffer in-place so you can review, edit, or press `Enter` to run (automatically falls back to printing + adding to history when PSReadLine is not loaded).
- **100% environment variable configuration**: No config files, no `.env`, no registry entries.
- **Generic Chat Completions API**: Works with OpenRouter, Google Gemini (AI Studio), LiteLLM, Ollama, OpenAI, and any OpenAI-compatible `/chat/completions` endpoint.
- **Zero-dependency `iex` install, upgrade, and uninstall**: Installs into both Windows PowerShell 5.1 and PowerShell 7.x profiles when present.

## Quick Install (`iex`)

Install via PowerShell (optionally override the source via `$env:AI_PSHELL_INSTALL_URL`):

```powershell
irm https://raw.githubusercontent.com/andrey-savov/ps-assistant/main/install.ps1 | iex
```

Or from a local clone:

```powershell
.\install.ps1
```

## Usage

```powershell
PS > /ai "find all PDF files in subdirs modified since yesterday"
```

When you press `Enter`, `/ai` replaces the line in your prompt buffer with the generated command (without executing it automatically), for example:

```powershell
PS > Get-ChildItem -Recurse -Filter *.pdf | Where-Object { $_.LastWriteTime -ge (Get-Date).AddDays(-1) }
```

Unquoted prompts work too:

```powershell
PS > /ai list top 10 processes by working set memory
```

### Management Flags

| Command | Description |
| :--- | :--- |
| `/ai` or `/ai --help` (`-h`, `-?`) | Show usage, flags, and environment variable documentation |
| `/ai --status` | Show current configuration, resolved endpoint, masked API key, and PSReadLine hook status |
| `/ai --upgrade` | Download and reload the latest `ps-assistant.ps1` from `AI_PSHELL_INSTALL_URL` |
| `/ai --uninstall` | Remove profile hooks, install directory, and session functions |
| `/ai --version` (`-v`) | Print installed version |

## Environment Variables

All configuration is controlled exclusively via `AI_PSHELL_*` environment variables:

| Variable | Purpose | Default |
| :--- | :--- | :--- |
| `AI_PSHELL_API_KEY` | Bearer token for authentication (required for remote endpoints; optional for local hosts `localhost`, `127.0.0.1`, `::1`, `0.0.0.0`) | *(unset)* |
| `AI_PSHELL_BASE_URL` | Base URL or full `/chat/completions` endpoint URL | `https://openrouter.ai/api/v1` |
| `AI_PSHELL_MODEL` | Model identifier sent in the request JSON payload | `google/gemini-2.5-flash` |
| `AI_PSHELL_TIMEOUT` | HTTP request timeout in seconds (positive integer) | `30` |
| `AI_PSHELL_SYSTEM_PROMPT` | Override the auto-generated PowerShell version system prompt | *(auto-generated)* |
| `AI_PSHELL_INSTALL_URL` | Base raw URL used by `install.ps1` and `/ai --upgrade` | `https://raw.githubusercontent.com/andrey-savov/ps-assistant/main` |
| `AI_PSHELL_INSTALL_DIR` | Directory where `ps-assistant.ps1` and `uninstall.ps1` are stored | `~/.ps-assistant` |

## Provider Configuration Examples

### OpenRouter (default)

```powershell
$env:AI_PSHELL_API_KEY = "sk-or-v1-..."
$env:AI_PSHELL_MODEL   = "google/gemini-2.5-flash"
```

### LiteLLM Proxy

```powershell
$env:AI_PSHELL_BASE_URL = "http://localhost:4000/v1"
$env:AI_PSHELL_API_KEY  = "sk-litellm-..."
$env:AI_PSHELL_MODEL    = "gpt-4o-mini"
```

### Ollama (local, no API key required)

```powershell
$env:AI_PSHELL_BASE_URL = "http://localhost:11434/v1"
$env:AI_PSHELL_MODEL    = "qwen2.5-coder:7b"
```

### OpenAI

```powershell
$env:AI_PSHELL_BASE_URL = "https://api.openai.com/v1"
$env:AI_PSHELL_API_KEY  = "sk-..."
$env:AI_PSHELL_MODEL    = "gpt-4o-mini"
```

### Google Gemini (AI Studio)

Use Google's `/v1beta/openai` OpenAI-compatible endpoint with an API key from [Google AI Studio](https://aistudio.google.com/apikey):

```powershell
$env:AI_PSHELL_BASE_URL = "https://generativelanguage.googleapis.com/v1beta/openai"
$env:AI_PSHELL_API_KEY  = "<your-gemini-api-key>"
$env:AI_PSHELL_MODEL    = "gemini-2.5-flash"
```

### Persisting Environment Variables on Windows

```powershell
[Environment]::SetEnvironmentVariable("AI_PSHELL_API_KEY", "sk-or-v1-...", "User")
[Environment]::SetEnvironmentVariable("AI_PSHELL_MODEL", "google/gemini-2.5-flash", "User")
```

## Upgrade & Uninstall

Upgrade in-place:

```powershell
/ai --upgrade
```

Uninstall from the current session:

```powershell
/ai --uninstall
```

Or uninstall remotely via `iex`:

```powershell
irm https://raw.githubusercontent.com/andrey-savov/ps-assistant/main/uninstall.ps1 | iex
```

## Running Tests

The test suite has zero external dependencies and runs on both Windows PowerShell 5.1 and PowerShell 7.x:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1
pwsh -NoProfile -File .\tests\run-tests.ps1
```

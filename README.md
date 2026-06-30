# `pi.sh` - a pi shell-wrapped sandbox

> Based on Vicki Boykis' [blog post](https://vickiboykis.com/2026/06/15/running-local-models-is-good-now/). Wraps the `pi` agent harness in a podman container using a bash script such that it can talk to a `llama-swap` process running on bare metal and external LLM API providers like mistral.

## Requirements

- `podman`
- `bash` >= 4
- `node`
- `llama.cpp`
- `llama-swap`

## Usage

### 1. Download Models

In this example we'll use gemma 4 31b and qwen3.6 27b from huggingface. You may download others but then also update the config files mentioned below.

To download the models run

```bash
llama-cli -hf unsloth/gemma-4-31B-it-GGUF:Q4_K_M
llama-cli -hf unsloth/Qwen3.6-27B-GGUF:Q4_K_M
```

By default those should appear in `~/.cache/huggingface/hub`. If that's not the case check the content of the following environment variables, one of them may be set to something else: `LLAMA_CACHE`, `HF_HUB_CACHE`, `HUGGINGFACE_HUB_CACHE`, `HF_HOME` (note that they are listed in the order of their priority).

### 2. Start the llm server for `pi` to talk to - `llama-swap`

Start `llama-swap` using

```bash
llama-swap --config ~/.config/llama-swap/config.yaml --listen 0.0.0.0:8080
```

with a `config.yaml` like [this one](./config.yaml).

### 3. Prepare `pi`

If not already done, add `~/.pi/agent/models.json` and `~/.pi/agent/settings.json`.

This [`models.json`](./models.json) plays nicely with the above config.yaml, if you are in need of one. You may use this as a starting point for [`settings.json`](./settings.json).

If you want `pi` to also have some skills or default prompts you also want to fill int `~/.pi/agent/skills/` and `~/.pi/agent/prompts/`. But those are not critical here.

`~/.pi/agent/auth.json` is relevant to talk to LLM API providers. See the dedicated [section below](#api-keys-via-macos-keychain)

### 4. Build and run `pi` inside the container

Run

```bash
bash ./pi.sh
```

## Features of `pi.sh`

### `--sandbox` / `--no-sandbox`

`--sandbox` applies the following [`podman run` flags](https://docs.podman.io/en/stable/markdown/podman-run.1.html):

```bash
--cap-drop ALL
--security-opt no-new-privileges:true
--read-only
--tmpfs /tmp:rw,size=64m,mode=1777
--tmpfs /root/.cache:rw,size=128m
--security-opt mask=/proc/kallsyms:/proc/asound:/proc/scsi
--security-opt proc-opts=noexec,nodev,nosuid
--pids-limit 256
--memory 2g
--cpus 2
--ulimit nofile=4096:8192
--ulimit nproc=256:512
--ulimit core=0:0
```

Note that this is capability / filesystem / resource isolation only, not network egress filtering.


### `--rebuild` / `--rebuild-full`

`--rebuild` rebuilds the image and `--rebuild-full` does so without the cache.

### Automatic seeding

Upon image creation the podman volume `pish_pi-agent-home` is filled / seeded with artefacts relevant for `pi` functionalities. This includes:

- `~/.pi/agent/models.json`
- `~/.pi/agent/settings.json`
- `~/.pi/agent/skills`
- `~/.pi/agent/prompts`
- `~/.pi/agent/auth.json`

This also means that when you want to rebuild, you may have to manually wipe the volume. See [resetting below](#resetting).

Note: If you are managing `models.json` and so one elsewhere and just placed a symlink in that location, e.g. because you manage this via `nix`, rest assured. `pi.sh` resolves symlinks, e.g. using `resolved="$(readlink -f "${HOME}/.pi/agent/models.json" 2>/dev/null || echo "")"`.

### `PI_SANDBOX` and `WORKSPACE`

`PI_SANDBOX` controls within `pi.sh` whether or not to apply the sandbox restrictions (beyond running in a container).

`WORKSPACE` is the location you are in when you want to use `pi.sh`.

Both variables will be filled from the command line and the context from the location you are in when running `pi.sh`. But they can be passed as environment variables as well.

### `pi` arguments

If you want to pass specific arguments to `pi` when using `pi.sh` you can use `--`, e.g.

```bash
bash pi.sh -- myfavoritemodel
```

`pi` flag also work.

### API Keys via macOS Keychain

API keys are provided to `pi` from the macOS keychain via environment variables like

```bash
MISTRAL_API_KEY=... bash /path/to/pi.sh
```

This prevents them being written to the terminal history or them lying around in an `.env` file in the workspace for the agent to read.

For this keychain route, first you need to create your relevant api key entry, like

```bash
security add-generic-password -a "$USER" -s "MISTRAL_API_KEY" -w
```

This will prompt you to paste your key twice.

You can retrieve / review it using

```bash
security find-generic-password -a "$USER" -s "MISTRAL_API_KEY" -w
```

In order for `pi` to use that api key `~/.pi/agent/auth.json` should look like

```json
{
    "mistral": { "type": "api_key", "key": "$MISTRAL_API_KEY" }
}
```

Note: For this to work, it is important that the `"key"` entry is just the name of the key with a `$` in front. So what you manage via `security`, what you add to `auth.json` and pass as the env var needs to match.

Then, in this repo, the full command would look something like

```bash
MISTRAL_API_KEY="$(security find-generic-password -a "$USER" -s MISTRAL_API_KEY -w 2>/dev/null)" bash ./pi.sh
```

for mistral in particular or for openrouter

```bash
OPENROUTER_API_KEY="$(security find-generic-password -a "$USER" -s OPENROUTER_API_KEY -w 2>/dev/null)" bash ./pi.sh
```

You may pass multiple keys of course.

Full list of supported keys: `ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, `GEMINI_API_KEY`, `DEEPSEEK_API_KEY`, `MISTRAL_API_KEY`.

You may want to define an alias or such though. ;-)

### container name

The container name is derived in from the repo slug as repo slug + PID: `"pi-${repo_slug}-$$"`.

## Development

### Resetting

In case you want to rebuild the container and ensure a clean slate use

```bash
podman container prune -f
podman volume rm pish_pi-agent-home
bash ./pi.sh --rebuild-full
```

### git hooks

A basic `.pre-commit-config.yaml` is provided. Install via

```bash
prek install
```

or

```bash
pre-commit install
```

depending on which tool you favor.

### Extending the list of supported api keys

To add further api keys please extend the `for key` loop in [`pi.sh`](./pi.sh). And if you don't want to confuse yourself in the future, also update the `usage()` function, updating the help manual.

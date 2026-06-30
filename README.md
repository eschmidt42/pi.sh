# pish

## Usage

```bash
podman container prune -f
podman volume rm pish_pi-agent-home
```

```bash
bash ./pi.sh --rebuild
bash ./pi.sh --rebuild-full
bash ./pi.sh --sandbox
```

```bash
podman run --rm -it  \
  -v "$(pwd):/workspace" \
  -v pish_pi-agent-home:/root/.pi/agent \
  pi-agent:latest
```

## API Keys on macos

```bash
security add-generic-password -a "$USER" -s "MISTRAL_API_KEY" -w
```

will prompt you to paste your key twice.

You can retrieve it using

```bash
security find-generic-password -a "$USER" -s "MISTRAL_API_KEY" -w
```

`~/.pi/agent/auth.json` should then look like

```json
{
    "mistral": { "type": "api_key", "key": "$MISTRAL_API_KEY" }
}
```

```bash
MISTRAL_API_KEY="$(security find-generic-password -a "$USER" -s MISTRAL_API_KEY -w 2>/dev/null)" bash ./pi.sh
```
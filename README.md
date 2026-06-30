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
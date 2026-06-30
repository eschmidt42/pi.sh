#!/usr/bin/env bash
set -euo pipefail

# Pi — Start the containerized Pi agent, following official containerization guidance.

# SCRIPT_DIR points to the store path where pi.sh files live.
SCRIPT_DIR=/Users/eric/PetProjects/pi-sandbox

WORKSPACE_DIR="${WORKSPACE:-$(pwd)}"
case "$WORKSPACE_DIR" in
    /*) ;;
    *)  WORKSPACE_DIR="$(cd -- "$WORKSPACE_DIR" && pwd)" ;;
esac
export WORKSPACE="$WORKSPACE_DIR"

sandbox="${PI_SANDBOX:-0}"
rebuild=0
no_cache=0
pi_args=()

usage() {
cat <<'EOF'
Usage: pish [OPTIONS] [-- PI_ARGS ...]

Run the pi agent harness inside a Podman container, with the current
directory (or $WORKSPACE) mounted at /workspace.

Options:
-h, --help            Show this help and exit
--sandbox             Enable sandbox restrictions (cap-drop, no-new-privileges)
--no-sandbox          Disable sandbox restrictions (default)
--rebuild             Rebuild the pi-agent image before running
--rebuild-full        Rebuild from scratch (no cache) before running

Environment:
WORKSPACE             Host directory to mount at /workspace (default: $PWD)
PI_SANDBOX            Set to 1 to enable sandbox by default (same as --sandbox)
ANTHROPIC_API_KEY     Passed through to the container if set
OPENAI_API_KEY        Passed through to the container if set
GEMINI_API_KEY        Passed through to the container if set
DEEPSEEK_API_KEY      Passed through to the container if set
MISTRAL_API_KEY      Passed through to the container if set

Files:
~/.pi/agent/models.json  Seeded into the pi-agent-home volume on first run

Any arguments after the options are forwarded to pi itself. To pass flags
that start with -- to pi, place them after a literal -- (not yet enforced;
currently all unknown args are forwarded to pi).

Examples:
pish                          # start pi interactively
pish --rebuild                # rebuild image, then start pi
pish --rebuild-full           # no-cache rebuild, then start pi
pish --sandbox                # start pi with sandbox restrictions
pish -- model-name            # start pi with a specific model

The container reaches host-side services via host.containers.internal
(resolved to the Podman gvproxy address on macOS).
EOF
}

while (($#)); do
case "$1" in
    -h|--help)    usage; exit 0 ;;
    --sandbox)    sandbox=1 ;;
    --no-sandbox) sandbox=0 ;;
    --rebuild)      rebuild=1 ;;
    --rebuild-full) rebuild=1; no_cache=1 ;;
    -*)            echo "pish: unknown option '$1' (try --help)" >&2; exit 1 ;;
    *)             pi_args+=("$1") ;;
esac
shift
done

compose_files=( -f "$SCRIPT_DIR/docker-compose.yml" )
if [[ "$sandbox" == "1" ]]; then
    if [[ ! -f "$SCRIPT_DIR/docker-compose.sandbox.yml" ]]; then
        echo "Error: --sandbox requested but sandbox compose file not found." >&2
        exit 1
    fi
    compose_files+=( -f "$SCRIPT_DIR/docker-compose.sandbox.yml" )
fi

project_name="pish"
vol_name="${project_name}_pi-agent-home"

# ── Rebuild step (if requested) ──────────────────────────────
if [[ "$rebuild" == "1" ]]; then
    build_cmd=( podman build )
    if [[ "$no_cache" == "1" ]]; then
        build_cmd+=( --no-cache )
    fi
    build_cmd+=( -t pi-agent:latest -f "$SCRIPT_DIR/Dockerfile" "$SCRIPT_DIR" )
    echo "Rebuilding pi image (no-cache=$no_cache)..."
    "${build_cmd[@]}" || { echo "Build failed." >&2; exit 1; }
fi
# ──────────────────────────────────────────────────────────────

repo_slug="$(basename -- "$WORKSPACE_DIR" | tr -c 'a-zA-Z0-9_.-' '-' | sed 's/^[^a-zA-Z0-9]*//')"
repo_slug="${repo_slug:-workspace}"
[[ "$repo_slug" =~ ^[a-zA-Z0-9] ]] || repo_slug="w$repo_slug"
container_name="pi-${repo_slug}-$$"

api_key_args=()
for key in ANTHROPIC_API_KEY OPENAI_API_KEY GEMINI_API_KEY DEEPSEEK_API_KEY; do
    api_key_args+=( -e "$key" )
done

# Seed models.json into the named volume on first run.
if [[ -f "${HOME}/.pi/agent/models.json" ]]; then

if ! podman volume inspect "${vol_name}" >/dev/null 2>&1 || \
    ! podman run --rm -v "${vol_name}:/data" busybox test -f /data/models.json 2>/dev/null; then
    
    # Resolve symlinks — the file may point into /nix/store, which Docker
    # Desktop can't bind-mount by default.
    resolved="$(readlink -f "${HOME}/.pi/agent/models.json" 2>/dev/null || echo "")"
    source_path="${HOME}/.pi/agent/models.json"

    if [[ -n "$resolved" && "$resolved" == /nix/store/* ]]; then
    # Copy to a Docker-shareable temp location.
    tmpdir="$(mktemp -d)"
    cp "$resolved" "$tmpdir/models.json"
    source_path="$tmpdir/models.json"
    trap 'rm -rf "$tmpdir"' EXIT
    echo "Seeding models.json (resolved from Nix store) into pi-agent-home volume..."
    else
    echo "Seeding models.json into pi-agent-home volume..."
    fi
    
    podman run --rm \
    -v "${vol_name}:/data" \
    -v "$source_path:/seed/models.json:ro" \
    busybox cp /seed/models.json /data/models.json
fi
fi

# Seed settings.json into the named volume on first run.
if [[ -f "${HOME}/.pi/agent/settings.json" ]]; then

if ! podman volume inspect "${vol_name}" >/dev/null 2>&1 || \
    ! podman run --rm -v "${vol_name}:/data" busybox test -f /data/settings.json 2>/dev/null; then
    
    # Resolve symlinks — the file may point into /nix/store, which Docker
    # Desktop can't bind-mount by default.
    resolved="$(readlink -f "${HOME}/.pi/agent/settings.json" 2>/dev/null || echo "")"
    source_path="${HOME}/.pi/agent/settings.json"

    if [[ -n "$resolved" && "$resolved" == /nix/store/* ]]; then
    # Copy to a Docker-shareable temp location.
    tmpdir="$(mktemp -d)"
    cp "$resolved" "$tmpdir/settings.json"
    source_path="$tmpdir/settings.json"
    trap 'rm -rf "$tmpdir"' EXIT
    echo "Seeding settings.json (resolved from Nix store) into pi-agent-home volume..."
    else
    echo "Seeding settings.json into pi-agent-home volume..."
    fi
    
    podman run --rm \
    -v "${vol_name}:/data" \
    -v "$source_path:/seed/settings.json:ro" \
    busybox cp /seed/settings.json /data/settings.json
fi
fi

# Seed skills directory into the volume if it exists on the host.
if [[ -d "${HOME}/.pi/agent/skills" ]]; then

# (Re)seed skills if the volume lacks a skills/ dir. Unlike models.json,
# skills are a directory tree, so we copy the whole tree each time the
# volume is missing it. To force a re-seed after editing skills, run
# `pish --rebuild-full` (or delete the volume: podman volume rm <vol>).
if ! podman run --rm -v "${vol_name}:/data" busybox test -d /data/skills 2>/dev/null; then
    resolved="$(readlink -f "${HOME}/.pi/agent/skills" 2>/dev/null || echo "")"
    source_path="${HOME}/.pi/agent/skills"
    tmpdir2=""

    if [[ -n "$resolved" && "$resolved" == /nix/store/* ]]; then
    tmpdir2="$(mktemp -d)"
    cp -R "$resolved" "$tmpdir2/skills"
    source_path="$tmpdir2/skills"
    # Merge with the existing trap without overwriting it.
    trap 'rm -rf "$tmpdir" "$tmpdir2"' EXIT
    echo "Seeding skills (resolved from Nix store) into pi-agent-home volume..."
    else
    echo "Seeding skills into pi-agent-home volume..."
    fi

    podman run --rm \
    -v "${vol_name}:/data" \
    -v "$source_path:/seed/skills:ro" \
    busybox sh -c 'cp -R /seed/skills /data/skills'
fi
fi

# Seed prompts directory into the volume if it exists on the host.
if [[ -d "${HOME}/.pi/agent/prompts" ]]; then

# (Re)seed prompts if the volume lacks a prompts/ dir. Unlike models.json,
# prompts are a directory tree, so we copy the whole tree each time the
# volume is missing it. To force a re-seed after editing prompts, run
# `pish --rebuild-full` (or delete the volume: podman volume rm <vol>).
if ! podman run --rm -v "${vol_name}:/data" busybox test -d /data/prompts 2>/dev/null; then
    resolved="$(readlink -f "${HOME}/.pi/agent/prompts" 2>/dev/null || echo "")"
    source_path="${HOME}/.pi/agent/prompts"
    tmpdir2=""

    if [[ -n "$resolved" && "$resolved" == /nix/store/* ]]; then
    tmpdir2="$(mktemp -d)"
    cp -R "$resolved" "$tmpdir2/prompts"
    source_path="$tmpdir2/prompts"
    # Merge with the existing trap without overwriting it.
    trap 'rm -rf "$tmpdir" "$tmpdir2"' EXIT
    echo "Seeding prompts (resolved from Nix store) into pi-agent-home volume..."
    else
    echo "Seeding prompts into pi-agent-home volume..."
    fi

    podman run --rm \
    -v "${vol_name}:/data" \
    -v "$source_path:/seed/prompts:ro" \
    busybox sh -c 'cp -R /seed/prompts /data/prompts'
fi
fi

# Seed context7 into the volume (idempotent via marker file).
# Mirrors home.nix's context7.nix activation: run `pi install` into the
# volume so it survives the volume mount that shadows the image's
# /root/.pi/agent. The marker prevents re-running on every start.

if ! podman run --rm -v "${vol_name}:/data" busybox test -f /data/.context7-installed 2>/dev/null; then

    echo "Installing pi context7 extension into pi-agent-home volume..."

    # Run pi install inside a throwaway container with the volume mounted,
    # so it writes directly into the volume's ~/.pi/agent tree.

    podman run --rm \
        -v "${vol_name}:/root/.pi/agent" \
        -e PI_CODING_AGENT_DIR=/root/.pi/agent \
        --entrypoint /bin/sh \
        pi-agent:latest \
        -c 'pi install npm:@upstash/context7-pi && touch /root/.pi/agent/.context7-installed'

fi

# Resolve the host gateway IP for --add-host.
# On macOS, Podman's gvproxy uses 192.168.127.254 for host.containers.internal,
# but --add-host ...:host-gateway fails because Podman can't resolve it at
# container creation time. We resolve the actual IP from the default network.
# host_gw_ip="$(podman network inspect -f '{{range .Subnets}}{{.Gateway}}{{end}}' podman 2>/dev/null || echo "192.168.127.2")"

# Fallback: if the network inspect doesn't return a gateway, use the
# well-known gvproxy host IP for macOS Podman machines.
# if [[ -z "$host_gw_ip" ]]; then
#     host_gw_ip="192.168.127.254"
# fi
# On macOS, Podman runs in a VM behind gvproxy, which exposes the host at
# 192.168.127.254. The `podman network inspect ... podman` gateway is the
# in-VM bridge subnet gateway (e.g. 10.88.0.1) and is NOT the host, so we
# must not use it on macOS.
host_gw_ip="192.168.127.254"

run_cmd=(
podman run --rm
    --interactive --tty
    --name "$container_name"
    --volume "$WORKSPACE_DIR:/workspace"
    --volume "${vol_name}:/root/.pi/agent"
    --env PI_CODING_AGENT_DIR=/root/.pi/agent
    # --add-host "host.docker.internal:host-gateway"
    # --network "pasta:--map-gw"
    --add-host "host.docker.internal:$host_gw_ip"
    --add-host "host.containers.internal:$host_gw_ip"
    --workdir /workspace
)

# Pass through API keys that are set on the host.
for key in ANTHROPIC_API_KEY OPENAI_API_KEY GEMINI_API_KEY DEEPSEEK_API_KEY; do
    if [[ -n "${!key:-}" ]]; then
        run_cmd+=( --env "$key" )
    fi
done

# Sandbox-specific restrictions.
if [[ "$sandbox" == "1" ]]; then
    run_cmd+=(
        --cap-drop ALL
        --security-opt no-new-privileges:true
    )
    # For network isolation, replace --add-host with a restricted --network.
    # Currently --add-host is kept so local model servers remain reachable.
fi

run_cmd+=( pi-agent:latest )

if (( ${#pi_args[@]} )); then
    run_cmd+=( "${pi_args[@]}" )
fi

exec "${run_cmd[@]}"
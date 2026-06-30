#!/usr/bin/env bash
set -euo pipefail

# Pi — Start the containerized Pi agent, following official containerization guidance.

# SCRIPT_DIR points to the store path where pi.sh related files live.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
pi_agent_version="${PI_AGENT_VERSION:-}"

WORKSPACE_DIR="${WORKSPACE:-$(pwd)}"
case "$WORKSPACE_DIR" in
    /*) ;;
    *)  WORKSPACE_DIR="$(cd -- "$WORKSPACE_DIR" && pwd)" ;;
esac
export WORKSPACE="$WORKSPACE_DIR"

declare -a TMPS=()
trap 'rm -rf "${TMPS[@]:-}" 2>/dev/null' EXIT

sandbox="${PI_SANDBOX:-0}"
rebuild=0
no_cache=0
pi_args=()

usage() {
cat <<'EOF'
Usage: pi.sh [OPTIONS] [-- PI_ARGS ...]

Run the pi agent harness inside a Podman container, with the current
directory (or $WORKSPACE) mounted at /workspace.

Options:
-h, --help            Show this help and exit
--sandbox             Enable sandbox restrictions (cap-drop, no-new-privileges)
--no-sandbox          Disable sandbox restrictions (default)
--rebuild             Rebuild the pi-agent image before running
--rebuild-full        Rebuild from scratch (no cache) before running
--version VER         Pin the pi agent version (e.g. 0.79.0) for --rebuild

Environment:
WORKSPACE             Host directory to mount at /workspace (default: $PWD)
PI_SANDBOX            Set to 1 to enable sandbox by default (same as --sandbox)
PI_AGENT_VERSION      Pin the pi agent version for --rebuild (same as --version)
ANTHROPIC_API_KEY     Passed through to the container if set
OPENAI_API_KEY        Passed through to the container if set
GEMINI_API_KEY        Passed through to the container if set
DEEPSEEK_API_KEY      Passed through to the container if set
MISTRAL_API_KEY       Passed through to the container if set

Files:
~/.pi/agent/models.json    Seeded into the pi-agent-home volume on first run
~/.pi/agent/settings.json  Seeded into the pi-agent-home volume on first run
~/.pi/agent/skills         Seeded into the pi-agent-home volume on first run
~/.pi/agent/prompts        Seeded into the pi-agent-home volume on first run
~/.pi/agent/auth.json      Seeded into the pi-agent-home volume on first run

Any arguments after the options are forwarded to pi itself. To pass flags
that start with `--` to pi, place them after a literal `--`.

Examples:
bash pi.sh                            # start pi interactively
bash pi.sh --rebuild                  # rebuild image, then start pi
bash pi.sh --rebuild-full             # no-cache rebuild, then start pi
bash pi.sh --rebuild --version 0.79.0 # rebuild using `pi` version 0.79.0
bash pi.sh --sandbox                  # start pi with sandbox restrictions
bash pi.sh -- model-name              # start pi with a specific model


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
        --version)
            shift
            [[ $# -gt 0 ]] || { echo "pi.sh: --version requires a value" >&2; exit 1; }
            pi_agent_version="$1"
            ;;
        --) shift; while (($#)); do pi_args+=("$1"); shift; done; break ;;
        -*)            echo "pi.sh: unknown option '$1' (try --help)" >&2; exit 1 ;;
        *)             pi_args+=("$1") ;;
    esac
    shift
done

project_name="pish"
vol_name="${project_name}_pi-agent-home"


# ── Rebuild step (if requested) ──────────────────────────────

if [[ -n "$pi_agent_version" && "$rebuild" == "0" ]]; then
    echo "pish: --version has no effect without --rebuild (the existing image won't change)" >&2
fi

if [[ "$rebuild" == "1" ]]; then
    build_cmd=( podman build )
    if [[ "$no_cache" == "1" ]]; then
        build_cmd+=( --no-cache )
    fi
    if [[ -n "$pi_agent_version" ]]; then
        build_cmd+=( --build-arg "PI_AGENT_VERSION=${pi_agent_version}" )
    fi
    build_cmd+=( -t pi-agent:latest -f "$SCRIPT_DIR/Dockerfile" "$SCRIPT_DIR" )
    echo "Rebuilding pi image (no-cache=$no_cache)..."
    "${build_cmd[@]}" || { echo "Build failed." >&2; exit 1; }
fi
# ──────────────────────────────────────────────────────────────

repo_slug="$(basename -- "$WORKSPACE_DIR" | tr -c 'a-zA-Z0-9_.-' '-' | sed 's/^[^a-zA-Z0-9]*//')"
repo_slug="${repo_slug:-workspace}"
[[ "$repo_slug" =~ ^[a-zA-Z0-9] ]] || repo_slug="w$repo_slug"
repo_slug="${repo_slug:0:50}"
container_name="pi-${repo_slug}-$$"

seed_file() {
    local rel="$1" dest="$2" mode="${3:-}"
    local host="${HOME}/.pi/agent/${rel}"
    
    [[ -f "$host" ]] || return 0
    
    if podman run --rm \
        -v "${vol_name}:/data" \
        busybox test -f "/data/${dest}" 2>/dev/null; then 
        return 0
    fi
    
    local resolved tmpdir source_path="$host"
    resolved="$(readlink -f "$host" 2>/dev/null || echo "")"
    
    if [[ -n "$resolved" && "$resolved" == /nix/store/* ]]; then
        tmpdir="$(mktemp -d)"; TMPS+=("$tmpdir")
        cp "$resolved" "$tmpdir/${dest}"
        source_path="$tmpdir/${dest}"
        echo "Seeding ${rel} (resolved from Nix store)..."
    else
        echo "Seeding ${rel}..."
    fi
    
    podman run --rm \
        -v "${vol_name}:/data" \
        -v "${source_path}:/seed/${dest}:ro" \
        busybox cp "/seed/${dest}" "/data/${dest}" \
        || { echo "Seeding failed" >&2; exit 1; }
    
    if [[ -n "$mode" ]]; then
        podman run --rm \
            -v "${vol_name}:/data" \
            busybox chmod "$mode" "/data/${dest}"
    fi
    
}

seed_dir() {
    local rel="$1" dest="$2"
    local host="${HOME}/.pi/agent/${rel}"
    
    [[ -d "$host" ]] || return 0
    
    if podman run --rm \
        -v "${vol_name}:/data" \
        busybox test -d "/data/${dest}" 2>/dev/null; then
        return 0
    fi

    local resolved tmpdir source_path="$host"
    resolved="$(readlink -f "$host" 2>/dev/null || echo "")"
    
    if [[ -n "$resolved" && "$resolved" == /nix/store/* ]]; then
        tmpdir="$(mktemp -d)"; TMPS+=("$tmpdir")
        cp -R "$resolved" "$tmpdir/${dest}"
        source_path="$tmpdir/${dest}"
        echo "Seeding ${rel}/ (resolved from Nix store)..."
    else
        echo "Seeding ${rel}/..."
    fi
    podman run --rm \
        -v "${vol_name}:/data" \
        -v "${source_path}:/seed/${dest}:ro" \
        busybox sh -c "cp -R /seed/${dest} /data/${dest}" || { echo "Seeding failed" >&2; exit 1; }
}


# Seed models.json, settings.json and auth.json into the named volume on first run.
seed_file models.json models.json
seed_file settings.json settings.json
seed_file auth.json auth.json 600

# Seed skills and prompts directories into the named volume on first run.
seed_dir skills skills
seed_dir prompts prompts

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

# On macOS, Podman runs in a VM behind gvproxy, which exposes the host at
# 192.168.127.254. The `podman network inspect ... podman` gateway is the
# in-VM bridge subnet gateway (e.g. 10.88.0.1) and is NOT the host, so we
# must not use it on macOS.
if [[ "$(uname -s)" == "Darwin" ]]; then
    host_gw_ip="192.168.127.254"
else
    host_gw_ip="host-gateway"   # resolved by podman/docker at runtime
fi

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
for key in ANTHROPIC_API_KEY OPENAI_API_KEY GEMINI_API_KEY DEEPSEEK_API_KEY MISTRAL_API_KEY; do
    if [[ -n "${!key:-}" ]]; then
        run_cmd+=( --env "$key" )
    fi
done

# Sandbox-specific restrictions.
if [[ "$sandbox" == "1" ]]; then
    run_cmd+=(
        "--cap-drop" "ALL"
        "--security-opt" "no-new-privileges:true"
        "--read-only"
        "--tmpfs" "/tmp:rw,size=64m,mode=1777"
        "--tmpfs" "/root/.cache:rw,size=128m"
        "--security-opt" "mask=/proc/kallsyms:/proc/asound:/proc/scsi"
        "--security-opt" "proc-opts=noexec,nodev,nosuid"
        "--pids-limit" "256"
        "--memory" "2g"
        "--cpus" "2"
        "--ulimit" "nofile=4096:8192"    # max open file descriptors
        "--ulimit" "nproc=256:512"       # max processes (reinforces --pids-limit)
        "--ulimit" "core=0:0"            # no core dumps (prevents sensitive data leakage)
    )
    # Network: kept on default bridge with --add-host for llama-swap.
    # --sandbox provides capability/filesystem/resource isolation,
    # not network egress filtering.
fi

run_cmd+=( pi-agent:latest )

if (( ${#pi_args[@]} )); then
    run_cmd+=( "${pi_args[@]}" )
fi

exec "${run_cmd[@]}"
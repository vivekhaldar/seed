# seed-start: plant or resume a seed from the Nix environment in flake.nix.
#
# Packaged with writeShellApplication, which supplies the shebang, strict
# mode, and a PATH holding seed, llm (with seed's plugins), git, and core
# tools. It is the command a TryNix link types at the guest's shell, so it
# assumes nothing about the machine: no uv, no git identity, possibly no
# usable HOME. Credentials come from the environment, llm's key store, or a
# prompt; they are never written to the planted directory, git, or a URL.

PROVIDER=""
MODEL=""
DIR="${SEED_DIR:-}"
OUTPUT_CAP=10000
OUTPUT_CAP_SET=false
NO_VERIFY=false
HAS_TTY=false
INTERACTIVE_SELECTION=false

die() {
    printf 'seed-start: %s\n' "$*" >&2
    exit 1
}

usage() {
    cat <<'EOF'
Plant a seed agent in a writable directory and start it, or resume one.

Usage:
  seed-start [--provider NAME] [--model ID] [--dir PATH] [--output-cap N] [--no-verify]

Options:
  --provider NAME  gemini, openrouter, openai, anthropic, codex, or custom
  --model ID       Override the provider's recommended model
  --dir PATH       Where the seed lives (default: $SEED_DIR or ~/my-seed)
  --output-cap N   Max characters of an exec result returned to the model (default: 10000)
  --no-verify      Skip the live credential and model check
  -h, --help       Show this help

Run it again with the same --dir to resume the seed planted there.
EOF
}

while (($#)); do
    case "$1" in
        --provider)
            (($# >= 2)) || die "--provider requires a value"
            PROVIDER="$2"
            shift 2
            ;;
        --model)
            (($# >= 2)) || die "--model requires a value"
            MODEL="$2"
            shift 2
            ;;
        --dir)
            (($# >= 2)) || die "--dir requires a value"
            DIR="$2"
            shift 2
            ;;
        --output-cap)
            (($# >= 2)) || die "--output-cap requires a value"
            OUTPUT_CAP="$2"
            [[ "$OUTPUT_CAP" =~ ^[1-9][0-9]*$ ]] || die "--output-cap must be a positive integer"
            OUTPUT_CAP_SET=true
            shift 2
            ;;
        --no-verify)
            NO_VERIFY=true
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            die "unknown option: $1"
            ;;
    esac
done

if [[ -t 0 ]]; then
    HAS_TTY=true
fi

require_tty() {
    "$HAS_TTY" || die "interactive setup needs a terminal; set a provider API key or pass --provider and --model"
}

_READ_SECRET_TTY=""

restore_tty_on_signal() {
    if [[ -n "$_READ_SECRET_TTY" ]]; then
        stty "$_READ_SECRET_TTY" 2>/dev/null || true
        _READ_SECRET_TTY=""
    fi
    exit 130
}

read_secret() {
    local prompt="$1"
    local value=""
    local ch=""
    if [[ -t 0 ]]; then
        _READ_SECRET_TTY="$(stty -g)"
        trap 'restore_tty_on_signal' INT TERM
        stty -echo
    fi
    printf '%s' "$prompt"
    while IFS= read -r -n 1 ch; do
        if [[ -z "$ch" || "$ch" == $'\r' || "$ch" == $'\004' ]]; then
            break
        fi
        if [[ "$ch" == $'\x7f' || "$ch" == $'\b' ]]; then
            if ((${#value} > 0)); then
                value="${value%?}"
                printf '\b \b'
            fi
            continue
        fi
        value+="$ch"
        printf '*'
    done
    if [[ -n "$_READ_SECRET_TTY" ]]; then
        stty "$_READ_SECRET_TTY" 2>/dev/null || true
        _READ_SECRET_TTY=""
        trap - INT TERM
    fi
    printf '\n'
    REPLY="$value"
}

has_llm_keys_file() {
    if [[ -n "${LLM_USER_PATH:-}" ]]; then
        [[ -f "${LLM_USER_PATH%/}/keys.json" ]]
    else
        [[ -f "${XDG_CONFIG_HOME:-$HOME/.config}/io.datasette.llm/keys.json" ]] ||
            [[ -f "$HOME/Library/Application Support/io.datasette.llm/keys.json" ]]
    fi
}

printf 'Starting seed-start...\n'

# llm keeps its key store under HOME. A browser VM may start without a HOME
# or with one that does not exist yet, so fall back to a scratch directory.
if [[ -z "${HOME:-}" ]] || ! mkdir -p "$HOME" 2>/dev/null || [[ ! -w "$HOME" ]]; then
    HOME="${TMPDIR:-/tmp}/seed-home"
    mkdir -p "$HOME" || die "could not create a home directory at $HOME"
fi
export HOME

DIR="${DIR:-${HOME%/}/my-seed}"
mkdir -p "$DIR" || die "could not create $DIR"
cd "$DIR" || die "could not enter $DIR"

printf 'Checking git identity and credentials...\n'

# The seed commits to git when it germinates, and so does the agent. A fresh
# VM has no identity, so supply one for this process tree only, without
# touching any git config.
if [[ -z "${GIT_AUTHOR_EMAIL:-}${GIT_COMMITTER_EMAIL:-}${EMAIL:-}" ]] &&
    ! git config user.email >/dev/null 2>&1; then
    export GIT_AUTHOR_EMAIL="seed@localhost" GIT_COMMITTER_EMAIL="seed@localhost"
fi
if [[ -z "${GIT_AUTHOR_NAME:-}${GIT_COMMITTER_NAME:-}" ]] &&
    ! git config user.name >/dev/null 2>&1; then
    export GIT_AUTHOR_NAME="seed" GIT_COMMITTER_NAME="seed"
fi

# Accept common provider variable names while exporting the names that the
# llm plugins consume. The generated runner repeats these mappings.
if [[ -n "${OPENROUTER_API_KEY:-}" && -z "${OPENROUTER_KEY:-}" ]]; then
    export OPENROUTER_KEY="$OPENROUTER_API_KEY"
fi
if [[ -n "${GEMINI_API_KEY:-}" && -z "${LLM_GEMINI_KEY:-}" ]]; then
    export LLM_GEMINI_KEY="$GEMINI_API_KEY"
fi

if [[ -e seed.py || -e run_seed.sh ]]; then
    [[ -f seed.py && -f run_seed.sh ]] ||
        die "$PWD has only one of seed.py and run_seed.sh; pass --dir to plant somewhere else"
    RESUME_ARGS=()
    if [[ -n "$MODEL" ]]; then
        RESUME_ARGS+=(-m "$MODEL")
    fi
    if "$OUTPUT_CAP_SET"; then
        RESUME_ARGS+=(--output-cap "$OUTPUT_CAP")
    fi
    printf 'Resuming the seed in %s\n' "$PWD"
    exec bash ./run_seed.sh "${RESUME_ARGS[@]}"
fi

CONFIGURED_KEYS=""
if has_llm_keys_file; then
    printf 'Reading stored llm keys (loading llm plugins)...\n'
    CONFIGURED_KEYS="$(llm keys list 2>/dev/null || true)"
fi

has_stored_key() {
    local wanted="$1"
    local configured
    while IFS= read -r configured; do
        [[ "$configured" == "$wanted" ]] && return 0
    done <<<"$CONFIGURED_KEYS"
    return 1
}

DETECTED_PROVIDERS=()

add_detected_provider() {
    local candidate="$1"
    local detected
    for detected in "${DETECTED_PROVIDERS[@]}"; do
        [[ "$detected" == "$candidate" ]] && return
    done
    DETECTED_PROVIDERS+=("$candidate")
}

if [[ -n "${OPENROUTER_KEY:-}" ]] || has_stored_key openrouter; then
    add_detected_provider openrouter
fi
if [[ -n "${ANTHROPIC_API_KEY:-}" ]] || has_stored_key anthropic; then
    add_detected_provider anthropic
fi
if [[ -n "${LLM_GEMINI_KEY:-}" ]] || has_stored_key gemini; then
    add_detected_provider gemini
fi
if [[ -n "${OPENAI_API_KEY:-}" ]] || has_stored_key openai; then
    add_detected_provider openai
fi
if [[ -f "${CODEX_HOME:-$HOME/.codex}/auth.json" ]]; then
    add_detected_provider codex
fi

choose_provider() {
    require_tty
    INTERACTIVE_SELECTION=true
    cat <<'EOF'

How should this seed think?
  1) Gemini      quickest start; free tier available
  2) OpenRouter  one key, many models; usage charges vary
  3) OpenAI      OpenAI API key
  4) Anthropic   Anthropic API key
  5) Codex       existing ChatGPT/Codex subscription
  6) Custom      an already-configured llm model
EOF
    local choice
    read -rp 'Choice [1]: ' choice
    case "${choice:-1}" in
        1|gemini) PROVIDER="gemini" ;;
        2|openrouter) PROVIDER="openrouter" ;;
        3|openai) PROVIDER="openai" ;;
        4|anthropic) PROVIDER="anthropic" ;;
        5|codex) PROVIDER="codex" ;;
        6|custom) PROVIDER="custom" ;;
        *) die "invalid provider choice: $choice" ;;
    esac
}

if [[ -z "$PROVIDER" ]]; then
    if [[ -n "$MODEL" ]]; then
        PROVIDER="custom"
    elif ((${#DETECTED_PROVIDERS[@]} == 1)); then
        PROVIDER="${DETECTED_PROVIDERS[0]}"
        printf 'Detected %s credentials.\n' "$PROVIDER"
    elif ((${#DETECTED_PROVIDERS[@]} > 1)); then
        if "$HAS_TTY"; then
            printf 'Found credentials for: %s\n' "${DETECTED_PROVIDERS[*]}"
            choose_provider
        else
            die "multiple credentials found (${DETECTED_PROVIDERS[*]}); pass --provider to choose one"
        fi
    else
        choose_provider
    fi
fi

KEY_NAME=""
KEY_ENV=""
KEY_URL=""
DEFAULT_MODEL=""

case "$PROVIDER" in
    gemini)
        KEY_NAME="gemini"
        KEY_ENV="LLM_GEMINI_KEY"
        KEY_URL="https://aistudio.google.com/app/apikey"
        DEFAULT_MODEL="gemini-flash-latest"
        ;;
    openrouter)
        KEY_NAME="openrouter"
        KEY_ENV="OPENROUTER_KEY"
        KEY_URL="https://openrouter.ai/keys"
        DEFAULT_MODEL="openrouter/openrouter/auto"
        ;;
    openai)
        KEY_NAME="openai"
        KEY_ENV="OPENAI_API_KEY"
        KEY_URL="https://platform.openai.com/api-keys"
        DEFAULT_MODEL="gpt-5.6-sol"
        ;;
    anthropic)
        KEY_NAME="anthropic"
        KEY_ENV="ANTHROPIC_API_KEY"
        KEY_URL="https://console.anthropic.com/settings/keys"
        DEFAULT_MODEL="claude-sonnet-5"
        ;;
    codex)
        DEFAULT_MODEL="openai-codex/gpt-5.6-sol"
        ;;
    custom)
        ;;
    *)
        die "unknown provider '$PROVIDER'; use gemini, openrouter, openai, anthropic, codex, or custom"
        ;;
esac

if [[ -z "$MODEL" ]]; then
    if [[ "$PROVIDER" == "custom" ]]; then
        require_tty
        read -rp 'llm model ID: ' MODEL
    elif "$INTERACTIVE_SELECTION"; then
        read -rp "Model [$DEFAULT_MODEL]: " MODEL
        MODEL="${MODEL:-$DEFAULT_MODEL}"
    else
        MODEL="$DEFAULT_MODEL"
    fi
fi

[[ -n "$MODEL" ]] || die "model ID cannot be empty"
[[ "$MODEL" != *$'\n'* && "$MODEL" != *$'\r'* ]] || die "model ID cannot contain a newline"

NEW_KEY=""
if [[ -n "$KEY_NAME" ]]; then
    if [[ -n "${!KEY_ENV:-}" ]]; then
        printf 'Using %s from the environment (it will not be copied to disk).\n' "$KEY_ENV"
    elif has_stored_key "$KEY_NAME"; then
        printf 'Using the stored %s key.\n' "$KEY_NAME"
    else
        require_tty
        printf '\nCreate a %s key: %s\n' "$PROVIDER" "$KEY_URL"
        printf 'It will be verified before llm stores it outside the seed directory.\n'
        read_secret "Paste your $PROVIDER API key: "
        NEW_KEY="$REPLY"
        [[ -n "$NEW_KEY" ]] || die "API key cannot be empty"
        printf -v "$KEY_ENV" '%s' "$NEW_KEY"
        export "${KEY_ENV?}"
    fi
elif [[ "$PROVIDER" == "codex" ]]; then
    [[ -f "${CODEX_HOME:-$HOME/.codex}/auth.json" ]] ||
        die "Codex needs an existing login at ${CODEX_HOME:-$HOME/.codex}/auth.json; choose an API key provider instead"
fi

printf 'Checking that %s is available and supports tools (loading llm and plugins)...\n' "$MODEL"
if ! python3 - "$MODEL" "$PROVIDER" <<'PY'
import difflib
import sys
import llm
import llm.plugins

requested, provider = sys.argv[1], sys.argv[2]
llm.plugins.load_plugins()

def provider_matches(model_id, aliases, prov):
    mid = model_id.lower()
    if prov == "anthropic":
        return mid.startswith("anthropic/") or "claude" in mid
    if prov == "gemini":
        return "gemini" in mid
    if prov == "openrouter":
        return mid.startswith("openrouter/")
    if prov == "codex":
        return mid.startswith("openai-codex/")
    if prov == "openai":
        return (
            not mid.startswith("openrouter/")
            and not mid.startswith("openai-codex/")
            and (mid.startswith("gpt-") or mid.startswith("o1") or mid.startswith("o3") or mid.startswith("o4"))
        )
    return True

def print_diagnostics(reason):
    print(f"seed-start: {reason}", file=sys.stderr)
    plugins = llm.get_plugins()
    if plugins:
        plist = ", ".join(f"{p['name']} {p.get('version', '?')}" for p in plugins)
        print(f"  Installed llm plugins: {plist}", file=sys.stderr)
    else:
        print("  Installed llm plugins: (none)", file=sys.stderr)

    tool_models = [
        mwa for mwa in llm.get_models_with_aliases()
        if getattr(mwa.model, "supports_tools", False)
    ]
    candidates = []
    for mwa in tool_models:
        candidates.append(mwa.model.model_id)
        candidates.extend(mwa.aliases)
    close = difflib.get_close_matches(requested, candidates, n=5, cutoff=0.5)
    if close:
        print(f"  Did you mean: {', '.join(close)}", file=sys.stderr)

    matching = [
        mwa for mwa in tool_models
        if provider_matches(mwa.model.model_id, mwa.aliases, provider)
    ]
    if matching:
        label = f"tool-capable {provider} models" if provider and provider != "custom" else "tool-capable models"
        shown = list(reversed(matching))[:12]
        print(f"  Available {label} (showing {len(shown)} newest of {len(matching)}):", file=sys.stderr)
        for mwa in shown:
            alias_str = f" (aliases: {', '.join(mwa.aliases)})" if mwa.aliases else ""
            print(f"    - {mwa.model.model_id}{alias_str}", file=sys.stderr)
    else:
        print(f"  No tool-capable models found for provider '{provider}' ({len(tool_models)} total tool-capable models installed).", file=sys.stderr)
    print("  Run 'llm models list --tools' to see all available tool-capable models.", file=sys.stderr)

try:
    model = llm.get_model(requested)
except Exception as exc:
    print_diagnostics(f"model '{requested}' could not be loaded ({type(exc).__name__}: {exc})")
    sys.exit(1)

if not getattr(model, "supports_tools", False):
    print_diagnostics(
        f"model '{requested}' (resolved to '{model.model_id}') is installed, but does not support tool calls (supports_tools=False)"
    )
    sys.exit(1)
PY
then
    exit 1
fi

if "$NO_VERIFY"; then
    printf 'Skipping live credential verification (--no-verify).\n'
else
    printf 'Verifying credentials with one minimal model request...\n'
    if ! llm prompt --no-log --model "$MODEL" "Reply with only OK." </dev/null >/dev/null; then
        die "live verification failed; check the key, account credit, and model access"
    fi
    printf 'Credentials and model verified.\n'
fi

if [[ -n "$NEW_KEY" ]]; then
    # `llm keys set` prompts with getpass, which reads the terminal rather
    # than a pipe, so hand the key to llm's own command inside Python. That
    # also keeps it out of every process's argument list.
    if ! printf '%s' "$NEW_KEY" | python3 -c '
import sys
from llm.cli import cli
cli(["keys", "set", sys.argv[1], "--value", sys.stdin.read()])
' "$KEY_NAME" >/dev/null; then
        die "llm could not store the key"
    fi
    unset NEW_KEY
    unset "$KEY_ENV"
    printf 'Stored the %s key with llm.\n' "$KEY_NAME"
fi

# The same runner install.sh writes. seed only writes its own runner, which
# has no model, when none exists, so this one is kept and remembers MODEL.
{
    cat <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
[[ -n "${OPENROUTER_API_KEY:-}" && -z "${OPENROUTER_KEY:-}" ]] && export OPENROUTER_KEY="$OPENROUTER_API_KEY"
[[ -n "${GEMINI_API_KEY:-}" && -z "${LLM_GEMINI_KEY:-}" ]] && export LLM_GEMINI_KEY="$GEMINI_API_KEY"
EOF
    printf 'DEFAULT_MODEL=%q\n' "$MODEL"
    printf 'PLANTED_OUTPUT_CAP=%q\n' "$OUTPUT_CAP"
    cat <<'EOF'
exec ./seed.py --output-cap "${SEED_OUTPUT_CAP:-$PLANTED_OUTPUT_CAP}" -m "${SEED_MODEL:-$DEFAULT_MODEL}" "$@"
EOF
} >run_seed.sh
chmod +x run_seed.sh

printf 'Planting seed in %s with %s (output cap %s)...\n' "$PWD" "$MODEL" "$OUTPUT_CAP"
exec seed --output-cap "$OUTPUT_CAP" -m "$MODEL"

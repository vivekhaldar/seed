#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = [
#     "llm>=0.32",
#     "llm-anthropic",
#     "llm-gemini",
#     "llm-openai-via-codex",
#     "llm-openrouter",
# ]
# ///
"""A seed agent: the smallest starting point from which an agent can grow.

This file is the entire frozen layer. Everything else -- tools, memory,
conventions, even the agent's own system prompt -- lives in ./self/ and is
grown by the agent itself. Plant it in an empty directory and start talking:

    uvx --from git+https://github.com/vivekhaldar/seed.git seed

Design: docs/DESIGN.md in the seed repo.
"""

import argparse
import datetime
import json
import os
import pathlib
import subprocess

import llm

SELF_DIR = pathlib.Path.cwd() / "self"
SELF_MD = SELF_DIR / "SELF.md"
SESSIONS_DIR = SELF_DIR / "sessions"
DEFAULT_OUTPUT_CAP = 10_000
OUTPUT_CAP = DEFAULT_OUTPUT_CAP
DEFAULT_MODEL = "openai-codex/gpt-5.6-sol"

GENESIS = ""

def positive_int(value: str) -> int:
    try:
        parsed = int(value)
    except ValueError as error:
        raise argparse.ArgumentTypeError("must be a positive integer") from error
    if parsed < 1:
        raise argparse.ArgumentTypeError("must be a positive integer")
    return parsed


def render_run_seed_sh(output_cap: int) -> str:
    """Runner written when a seed is planted. The cap is fixed at that moment."""
    return (
        "#!/usr/bin/env bash\n"
        "set -euo pipefail\n"
        'cd "$(dirname "$0")"\n'
        "# Chosen when this seed was planted. SEED_OUTPUT_CAP overrides one session.\n"
        f"PLANTED_OUTPUT_CAP={output_cap}\n"
        'exec ./seed.py --output-cap "${SEED_OUTPUT_CAP:-$PLANTED_OUTPUT_CAP}" "$@"\n'
    )


def execute(command: str) -> str:
    """Run a bash command. Returns its exit code, stdout, and stderr."""
    print(f"\n[exec] {command}", flush=True)
    result = subprocess.run(
        ["bash", "-c", command], capture_output=True, text=True, cwd=pathlib.Path.cwd()
    )
    output = (
        f"exit code: {result.returncode}\n"
        f"--- stdout ---\n{result.stdout}"
        f"--- stderr ---\n{result.stderr}"
    )
    if len(output) > OUTPUT_CAP:
        output = output[:OUTPUT_CAP] + "\n[output truncated]"
    print("\n".join("  | " + line for line in output.splitlines()), flush=True)
    return output


def record(conversation, session_file: pathlib.Path) -> None:
    """Flight recorder: dump the verbatim session so far. History, not memory."""
    SESSIONS_DIR.mkdir(parents=True, exist_ok=True)
    session_file.write_text(
        json.dumps([r.to_dict() for r in conversation.responses], indent=2)
    )


def _git_toplevel(cwd: pathlib.Path) -> pathlib.Path | None:
    result = subprocess.run(
        ["git", "rev-parse", "--show-toplevel"],
        cwd=cwd,
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        return None
    return pathlib.Path(result.stdout.strip())


def germinate() -> None:
    if SELF_MD.exists():
        return
    SELF_DIR.mkdir(parents=True, exist_ok=True)
    SELF_MD.write_text(GENESIS)

    cwd = pathlib.Path.cwd()
    # Fresh plant: repo at cwd so the copied loop is in this individual's
    # history. Already inside a repo: nest git in self/ instead of committing
    # onto the parent.
    git_root = SELF_DIR if _git_toplevel(cwd) is not None else cwd

    def git(*args: str) -> None:
        subprocess.run(["git", *args], cwd=git_root, check=True, capture_output=True)

    git("init", "-q")
    tracked = ["self/SELF.md"]
    if git_root == SELF_DIR:
        git("add", "SELF.md")
    else:
        git("add", "self/SELF.md")
        for name in ("seed.py", "run_seed.sh", "run_seed_litellm.sh"):
            if (cwd / name).exists():
                git("add", name)
                tracked.append(name)
    git("commit", "-q", "-m", "genesis")
    print(f"germinated: {', '.join(tracked)} (commit: genesis)")


def plant(output_cap: int) -> None:
    """Leave a visible copy of the loop and a local runner in cwd."""
    running = pathlib.Path(__file__).resolve()
    cwd = pathlib.Path.cwd()
    planted: list[str] = []

    dest_loop = cwd / "seed.py"
    if not dest_loop.exists() and running != dest_loop.resolve():
        dest_loop.write_bytes(running.read_bytes())
        dest_loop.chmod(dest_loop.stat().st_mode | 0o111)
        planted.append("seed.py")

    dest_runner = cwd / "run_seed.sh"
    if not dest_runner.exists():
        dest_runner.write_text(render_run_seed_sh(output_cap))
        dest_runner.chmod(dest_runner.stat().st_mode | 0o111)
        planted.append("run_seed.sh")

    src_litellm_runner = running.parent / "run_seed_litellm.sh"
    dest_litellm_runner = cwd / "run_seed_litellm.sh"
    if (
        src_litellm_runner.exists()
        and not dest_litellm_runner.exists()
        and src_litellm_runner.resolve() != dest_litellm_runner.resolve()
    ):
        dest_litellm_runner.write_bytes(src_litellm_runner.read_bytes())
        dest_litellm_runner.chmod(dest_litellm_runner.stat().st_mode | 0o111)
        planted.append("run_seed_litellm.sh")

    if planted:
        print(f"planted: {', '.join(planted)} (output cap {output_cap})")


def _litellm_endpoint_from_env() -> str | None:
    for var in ("LITELLM_ENDPOINT", "LITELLM_API_BASE", "LITELLM_BASE_URL"):
        value = os.environ.get(var)
        if value:
            return value
    return None


def resolve_model(
    model_id: str,
    litellm_endpoint: str | None = None,
    litellm_api_key: str | None = None,
):
    """Return an llm model, routing through an OpenAI-compatible LiteLLM endpoint if given."""
    if not litellm_endpoint:
        return llm.get_model(model_id)

    from llm.default_plugins.openai_models import Chat

    class LiteLLMChat(Chat):
        needs_key = "litellm"
        key_env_var = "LITELLM_API_KEY"

    return LiteLLMChat(
        model_id=model_id,
        model_name=model_id,
        api_base=litellm_endpoint,
        key=litellm_api_key,
        supports_tools=True,
        supports_schema=True,
    )


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Plant or resume a seed agent in the current directory."
    )
    parser.add_argument(
        "-m",
        "--model",
        default=DEFAULT_MODEL,
        help=f"llm model id (default: {DEFAULT_MODEL})",
    )
    parser.add_argument(
        "--litellm-endpoint",
        "--api-base",
        dest="litellm_endpoint",
        default=None,
        help=(
            "LiteLLM (OpenAI-compatible) base URL "
            "(or LITELLM_ENDPOINT / LITELLM_API_BASE / LITELLM_BASE_URL)"
        ),
    )
    parser.add_argument(
        "--litellm-api-key",
        "--api-key",
        dest="litellm_api_key",
        default=None,
        help=(
            "API key for the LiteLLM endpoint "
            "(or LITELLM_API_KEY / `llm keys set litellm`)"
        ),
    )
    parser.add_argument(
        "--output-cap",
        type=positive_int,
        default=None,
        help=(
            "Maximum characters of an exec result returned to the model "
            f"(default: {DEFAULT_OUTPUT_CAP}, or SEED_OUTPUT_CAP). "
            "Recorded in run_seed.sh when that runner is created."
        ),
    )
    args = parser.parse_args()

    litellm_endpoint = args.litellm_endpoint or _litellm_endpoint_from_env()
    if args.litellm_api_key and not litellm_endpoint:
        parser.error(
            "--litellm-api-key requires --litellm-endpoint "
            "(or LITELLM_ENDPOINT / LITELLM_API_BASE / LITELLM_BASE_URL)"
        )

    output_cap = args.output_cap
    if output_cap is None and os.environ.get("SEED_OUTPUT_CAP"):
        output_cap = positive_int(os.environ["SEED_OUTPUT_CAP"])
    if output_cap is None:
        output_cap = DEFAULT_OUTPUT_CAP
    global OUTPUT_CAP
    OUTPUT_CAP = output_cap

    plant(output_cap)
    germinate()
    model = resolve_model(
        args.model,
        litellm_endpoint=litellm_endpoint,
        litellm_api_key=args.litellm_api_key,
    )
    conversation = model.conversation(tools=[execute])
    session_file = SESSIONS_DIR / (
        datetime.datetime.now().strftime("%Y-%m-%dT%H-%M-%S") + ".json"
    )
    endpoint_note = f" · endpoint: {litellm_endpoint}" if litellm_endpoint else ""
    print(
        f"seed agent · model: {model.model_id}{endpoint_note} · ctrl-d ends the session"
    )

    while True:
        try:
            user = input("\nyou> ")
        except EOFError:
            print("\nsession over. only what was written to self/ survives.")
            return
        if not user.strip():
            continue
        print()
        for chunk in conversation.chain(user, system=SELF_MD.read_text() or None):
            print(chunk, end="", flush=True)
        print()
        record(conversation, session_file)


if __name__ == "__main__":
    main()

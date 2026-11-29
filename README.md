# seed

A seed agent: the smallest starting point from which an agent can grow.

[`seed.py`](seed.py) calls a language model with one tool: `exec`, which runs
shell commands. It loads the system prompt from `self/SELF.md`. The agent can
edit `self/` to retain tools, notes, and behavior between sessions.

Everything an agent normally gets from a framework — tools, memory, skills,
conventions — must instead be *grown* by the agent, session by session, into
its `self/` directory.

## Plant one

```bash
mkdir my-agent && cd my-agent
curl -fsSL https://raw.githubusercontent.com/vivekhaldar/seed/master/install.sh | bash
```

The setup detects an existing provider credential or asks which provider and
model to use. It checks that the model supports tools, verifies the credential
with one minimal model request, securely hands a newly pasted key to `llm`'s
user-level key store, and then starts the seed. Gemini Flash is the picker
default and has a free tier; OpenRouter, OpenAI, Anthropic, an existing Codex
subscription, and custom `llm` models are also available.

The first run copies `seed.py` into this directory and creates a configured
`run_seed.sh` (never overwriting either file), germinates `self/SELF.md`, and
commits those files together in a fresh git repo here — the loop is part of
this individual's history, not only `self/`. Then it drops you into a REPL.
Start talking. Everything the agent wants to keep must be written into
`self/` — sessions are ephemeral and nothing else survives.

Come back to the same agent with the local runner — no need to `uvx` again:

```bash
./run_seed.sh
SEED_MODEL=claude-sonnet-5 ./run_seed.sh  # override for one session
./run_seed.sh -m gpt-5.6-sol              # equivalent explicit override
```

`exec` returns at most 10,000 characters to the model unless a different cap
is chosen when the seed is planted. That number is written into `run_seed.sh`
as `PLANTED_OUTPUT_CAP`. `SEED_OUTPUT_CAP` overrides it for one session.

```bash
curl -fsSL https://raw.githubusercontent.com/vivekhaldar/seed/master/install.sh |
  bash -s -- --provider gemini --output-cap 10000000 --no-run
```

A verbatim transcript of every session is recorded to `self/sessions/*.json`
(updated after each turn). This is a flight recorder, not memory: the agent
never loads it at boot, but you can read it — and the agent may grow tools to
study its own past.

One seed, many individuals: each directory you plant in grows a different
agent, diverging based on what it experiences.

## Try it in your browser

A [TryNix](https://trynix.dev) link boots a real Linux machine in a browser
tab, with seed ready to run and nothing installed locally. Linux runs as
WebAssembly ([unkernel](https://github.com/pithings/unkernel)), fetches this
repo's Nix environment from a binary cache, and types `seed-start` at the
shell. `seed-start` asks for a provider (Gemini by default), takes the API key
with hidden input, verifies it, plants a seed in `~/my-seed`, and starts it.

The current link is in the summary of the latest
[TryNix workflow run](https://github.com/vivekhaldar/seed/actions/workflows/trynix.yml?query=branch%3Amaster)
on `master`, and each pull request gets a comment with a link to its own
build. Links have this shape:

```text
https://trynix.dev/?engine=unkernel&path=/nix/store/<digest>-seed-env&cache=https://<cache>.cachix.org+<public-key>&boot=1&run=seed-start
```

Things to know before you share one:

- **Browser.** unkernel needs JSPI: Chrome or Edge 137+, Firefox 153+, or
  Safari 27+. In older browsers the link won't boot (TryNix's other engine
  emulates x86_64, which can't run this aarch64 build); use `install.sh`
  instead.
- **Nothing persists.** The machine lives in the tab's memory. Reloading or
  closing the tab discards `self/`, its git history, and the stored key. To
  keep an agent, push `~/my-seed` to a git remote from inside the VM, or plant
  one locally with `install.sh`.
- **Keys stay in the VM.** You paste the key into the VM, and `llm` stores it
  in the VM's home directory. It is never part of the link; don't put one in
  a `run=` parameter.
- **Network.** The VM reaches model APIs through TryNix's WebSocket relay
  (`wisp.unkernel.dev`). TLS ends inside the VM, so the relay sees which hosts
  you connect to, not your traffic.

The same environment runs anywhere Nix does (`aarch64-linux` or
`x86_64-linux`), without uv:

```bash
nix run github:vivekhaldar/seed                 # plant or resume ~/my-seed
nix run github:vivekhaldar/seed -- --dir ./bot  # somewhere else; --help for options
```

A seed planted this way runs on the Nix store's Python, so install the
environment (`nix profile install github:vivekhaldar/seed`) if you want it to
survive garbage collection.

To publish links from a fork or a new cache, create a public
[Cachix](https://www.cachix.org) cache. Then add the repository variables
`CACHIX_NAME` (the cache name) and `CACHIX_PUBLIC_KEY` (its
`name.cachix.org-1:...` key), and the repository secret `CACHIX_AUTH_TOKEN`
(a token that can push to it). The [TryNix workflow](.github/workflows/trynix.yml)
then builds `seed-env` for `aarch64-linux` on an Arm runner and plants a seed
offline as a test. It pushes the closure, checks that a browser can read it
from the cache, and writes the link to the run summary. Without those
settings, it still builds and tests the environment.

## Configuration

Models and keys are handled entirely by [llm](https://llm.datasette.io/)
(Simon Willison's library). Keys are stored outside the planted directory and
are never written to `run_seed.sh`, `seed.py`, or git. The setup offers these
recommended defaults:

| Provider | Default model | Credential |
| --- | --- | --- |
| Gemini | `gemini-flash-latest` | Gemini API key |
| OpenRouter | `openrouter/openrouter/auto` | OpenRouter API key |
| OpenAI | `gpt-5.6-sol` | OpenAI API key |
| Anthropic | `claude-sonnet-5` | Anthropic API key |
| Codex | `openai-codex/gpt-5.6-sol` | Existing Codex login |

If exactly one credential is present, setup selects its provider without
prompting. This makes a container with an injected `OPENROUTER_API_KEY`,
`OPENROUTER_KEY`, `ANTHROPIC_API_KEY`, `GEMINI_API_KEY`, `LLM_GEMINI_KEY`, or
`OPENAI_API_KEY` zero-touch. Stored `llm` keys and an existing Codex login are
detected too. If multiple providers are configured, pass `--provider` or
choose interactively rather than letting setup silently pick one.

For unattended setup, pass the provider and optionally a model:

```bash
curl -fsSL https://raw.githubusercontent.com/vivekhaldar/seed/master/install.sh |
  bash -s -- --provider gemini --model gemini-flash-latest --output-cap 10000 --no-run
```

The matching credential must already be available in the environment or
`llm`'s key store. The live check uses a small number of tokens and may incur
a minimal provider charge; pass `--no-verify` to deliberately skip it. To
inspect the script before running it, download it first and run
`bash install.sh`.

The original direct entry point remains available for users who already have
`uv` and their model credentials configured:

```bash
uvx --from git+https://github.com/vivekhaldar/seed.git seed -m MODEL
```

## Design

Why it's shaped this way — McCarthy's metacircular eval, homoiconicity, the
prior art, and the risks we consciously accepted: [docs/DESIGN.md](docs/DESIGN.md).

## License

Seed is licensed under the [Sovereign Source License (SSL) v0.3](SovereignLicense.md).
The canonical license project is maintained by
[Smart Assets](https://gitlab.com/smart-assets.io/SovereignLicense).

## Video walkthrough

[![Watch the video](https://img.youtube.com/vi/3xwpkR5vgBo/maxresdefault.jpg)](https://www.youtube.com/watch?v=3xwpkR5vgBo)

# seed

A seed agent: the smallest starting point from which an agent can grow.

**[Try seed in your browser](https://trynix.dev/?engine=unkernel&path=/nix/store/m34m53vv31r8xphpkr2qkdf19mzzihc2-seed-env&cache=https://vivekhaldar.github.io/seed/cache+seed.github.io-1:0e4DHsyEc0AHMmqq9yeuSjnTqBLpkQ9E5NnecrbxYpc%3D&boot=1&run=seed-start)** — no install. Pick a provider and enter your own LLM API key when prompted in the terminal.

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
on `master`. Pull requests build and test the environment and do not publish
a link. Links have this shape:

```text
https://trynix.dev/?engine=unkernel&path=/nix/store/<digest>-seed-env&cache=https://vivekhaldar.github.io/seed/cache+<public-key>&boot=1&run=seed-start
```

TryNix is not tied to a cache vendor. It evaluates
`.#packages.aarch64-linux.seed-env` to a `/nix/store/...` path and asks the
cache URL in the link for that path's narinfo. The cache is this repository's
GitHub Pages site, at `https://vivekhaldar.github.io/seed/cache`: ordinary
narinfo and NAR files, signed with this repo's key. Pages sends
`access-control-allow-origin: *` on every file, which is what lets the page
read them. Paths that `cache.nixos.org` already has are not copied; TryNix
fetches those from there.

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

### Publishing the cache

Handoff for the next person on this work (architecture, what has been tested,
what is left): [docs/nix-trynix-pages-cache.md](docs/nix-trynix-pages-cache.md).

The [TryNix workflow](.github/workflows/trynix.yml) builds `seed-env` for
`aarch64-linux` on an Arm runner and plants a seed offline as a test. On a
push to `master`, and when a maintainer runs the workflow by hand, it signs
the closure, merges it into the GitHub Pages cache, and writes the link to
the run summary. Pull requests only build and test. A pull request from a
fork has no repository secrets and a read-only token, so it cannot sign or
deploy the cache. Do not switch the workflow to `pull_request_target`: that
would hand the signing key to the pull request's code.

GitHub Pages serves one site, and each deploy replaces it. The publish step
downloads the previous cache (listed in `manifest.txt`) and merges the new
paths in, so an older link keeps working. A site can be about 1 GB. The step
stops around 800 MB by dropping the oldest paths that are not part of the new
closure. Dependencies already on `cache.nixos.org` are left there.

One-time setup:

1. Generate a signing key. Keep the secret out of git (`secret.key` is
   gitignored):

   ```bash
   nix key generate-secret --key-name seed.github.io-1 > secret.key
   nix key convert-secret-to-public < secret.key > nix/binary-cache.pub
   ```

   The older equivalent is
   `nix-store --generate-binary-cache-key seed.github.io-1 secret.key nix/binary-cache.pub`.

2. Commit `nix/binary-cache.pub`. It must be one line, `name:base64`. The
   placeholder comments in that file do not publish. `flake.nix` already
   lists `https://vivekhaldar.github.io/seed/cache` as an extra substituter.
   Nix asks before accepting that. `nixConfig` cannot read the key file, so
   add the same public line by hand:

   ```nix
   nixConfig.extra-trusted-public-keys = [ "seed.github.io-1:..." ];
   ```

3. Add the contents of `secret.key` as the repository secret `NIX_SIGNING_KEY`,
   then delete the file:

   ```bash
   gh secret set NIX_SIGNING_KEY < secret.key
   rm secret.key
   ```

   The workflow publishes only when this secret and `nix/binary-cache.pub` are
   the same key pair.

4. In the repository settings, open **Pages** and set the source to
   **GitHub Actions**. If the `github-pages` environment only allows the
   default branch, a hand-run from another branch will not deploy until the
   workflow is on `master`.

5. Approve the TryNix workflow if GitHub is waiting on a run. The link
   appears in that run's summary after Pages is serving the new narinfo.

A fork that wants its own links repeats these steps on the fork. That is a
separate cache and a separate key; it is not a way to write this one.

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

## Run in a container

The `exec` tool runs arbitrary shell commands, so a container is a natural
pot to plant in. Build the image straight from the repo:

```bash
docker build -t seed https://github.com/vivekhaldar/seed.git
```

Mount a directory at `/agent` — that is where everything the agent is
(`seed.py`, `run_seed.sh`, `self/`) lives, so the individual survives the
container. Mounting `~/.codex` reuses your Codex CLI login for the default
model:

```bash
mkdir my-agent
docker run -it --rm \
  -v "$PWD/my-agent:/agent" \
  -v ~/.codex:/root/.codex \
  seed
```

For other providers, pass an API key as an environment variable and pick a
model:

```bash
docker run -it --rm \
  -v "$PWD/my-agent:/agent" \
  -e OPENROUTER_API_KEY \
  seed -m openrouter/moonshotai/kimi-k2
```

or mount keys you already set with `llm keys set`:
`-v ~/.config/io.datasette.llm:/root/.config/io.datasette.llm`.

Come back to the same agent by mounting the same directory again.

## Design

Why it's shaped this way — McCarthy's metacircular eval, homoiconicity, the
prior art, and the risks we consciously accepted: [docs/DESIGN.md](docs/DESIGN.md).

## License

Seed is licensed under the [Sovereign Source License (SSL) v0.3](SovereignLicense.md).
The canonical license project is maintained by
[Smart Assets](https://gitlab.com/smart-assets.io/SovereignLicense).

## Video walkthrough

[![Watch the video](https://img.youtube.com/vi/3xwpkR5vgBo/maxresdefault.jpg)](https://www.youtube.com/watch?v=3xwpkR5vgBo)

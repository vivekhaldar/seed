# Handoff: TryNix browser link and the GitHub Pages binary cache

This is the state of [PR #18](https://github.com/vivekhaldar/seed/pull/18)
(`copilot/implement-17`) as of the commit that adds this file. It implements
[issue #17](https://github.com/vivekhaldar/seed/issues/17). The issue text
still says to publish through Cachix. The owner later asked for a self-hosted
cache on GitHub Pages instead. Do not put Cachix back unless the owner asks.

The PR is open and draft. It has not been merged. No private signing key has
been generated or committed. GitHub Pages is not enabled on the repository, so
there is no live TryNix link yet.

## Goal

One link that boots a real Linux machine in a browser tab with seed ready to
run, and nothing installed on the visitor's machine. The machine is
[unkernel](https://github.com/pithings/unkernel) (a Linux kernel compiled to
WebAssembly) hosted by [TryNix](https://trynix.dev). It runs aarch64 binaries,
fetches this repo's Nix environment from a binary cache, and runs
`seed-start`. `seed-start` asks for a model provider (Gemini by default),
takes the API key with hidden input, verifies it, plants a seed in
`~/my-seed`, and starts the REPL.

The link shape, once the cache exists:

```text
https://trynix.dev/?engine=unkernel&path=/nix/store/<digest>-seed-env&cache=https://vivekhaldar.github.io/seed/cache+<public-key>&boot=1&run=seed-start
```

Issue #17's acceptance criteria, and where each stands:

| Criterion | State |
| --- | --- |
| `nix build` of `seed-env` for aarch64-linux | Evaluated (dry-run) and the six local derivations were built under qemu-user. A native Arm build has not run. |
| `seed-start` plants and resumes without `uv` or a git identity | Passed on x86_64, including the offline `plant` check. |
| `./run_seed.sh` in the planted directory works without `uv` | Passed inside that check. |
| Actions builds aarch64, publishes a cache, and emits a TryNix URL | Workflow is written. It has not completed: Pages is off, the public key is a placeholder, and the Arm run is waiting on maintainer approval. |
| A JSPI browser boots the link and completes one live LLM turn that uses `exec` | Not run. A stub model on x86_64 did print an `exec` result. No live model turn has been tested. |

## Architecture

### Nix packaging

`flake.nix` (nixpkgs-unstable locked at `ebe7efa`, 2026-11-29) builds three
packages for `aarch64-linux` and `x86_64-linux`:

- `seed`. The repo's `seed.py` is unchanged. The build rewrites the
  `uv run --script` shebang to the bundled Python with
  `substituteInPlace --replace-fail`.
- `seed-start` (`nix/seed-start.sh`), a `writeShellApplication`. This is the
  command the TryNix link runs.
- `seed-env` (also `default`), a `buildEnv` of seed, seed-start, a Python
  with `llm` plus the anthropic, gemini, openrouter, and openai-via-codex
  plugins, and bash, git, curl, coreutils, and the usual text tools.
  `llm-openai-via-codex` is not in nixpkgs, so the flake builds it from PyPI.
  The Python is nixpkgs' 3.14, which satisfies the issue's "3.11+" requirement.

`apps.default` runs `seed-start`, so `nix run github:vivekhaldar/seed` works.
`checks.<system>.plant` plants a seed in the build sandbox with no network,
no `HOME`, no git identity, no `uv`, and a placeholder key, then resumes
through `./run_seed.sh` and `seed-start`.

`seed-start` chooses a writable directory (`--dir`, `$SEED_DIR`, or
`~/my-seed`, falling back to a temporary `HOME` when the real one is
unusable), sets a `seed <seed@localhost>` git identity when none is
configured, maps `GEMINI_API_KEY` and `OPENROUTER_API_KEY` onto the names the
plugins read, and passes an explicit `-m`. Seed's built-in default model needs
a Codex login, so the launcher must not rely on it. Keys are stored with
`llm` and are never written into the flake, the script, the planted tree, or
the URL.

### TryNix

[TryNix](https://github.com/fzakaria/trynix) is cache-provider agnostic. The
action (`fzakaria/trynix@7e7e793594cb58efb48279b17b4e15bbc6fbe91b`, which is
v1) evaluates `.#packages.aarch64-linux.seed-env` to a store path and builds a
URL from two inputs: a cache URL and a public key. It does not know or care
whether the files came from Cachix. The guest the action describes is x86_64,
so the workflow turns the action's own PR comment off and composes the
unkernel link itself:

```bash
site="${BASE_URL%%\?*}"
query="${BASE_URL#*\?}"
url="${site}?engine=unkernel&${query}&boot=1&run=seed-start"
```

unkernel needs JSPI: Chrome or Edge 137+, Firefox 153+, Safari 27+. A link
that names `engine=unkernel` does not fall back. TryNix's other engine
emulates x86_64 and cannot run this aarch64 build. The tab has no persistent
disk. Outbound HTTPS goes through TryNix's relay (`wisp.unkernel.dev`); TLS
ends inside the VM.

Background the owner pointed at:
[any Nix package, live in your browser](https://fzakaria.com/2026/09/04/any-nix-package-live-in-your-browser).

### Why Cachix was dropped

A Nix binary cache is a directory of static files (`nix-cache-info`,
`*.narinfo`, `nar/*.nar.xz`) served over HTTPS. The browser can read it when
every response has `access-control-allow-origin: *`. GitHub Pages sends that
header on real Pages sites (checked on `https://pages.github.com/` and
`https://tldr.sh/`). TryNix already falls back to `cache.nixos.org` for paths
that cache has. Cachix is one way to host the files we sign. It is not
required.

The cache URL is `https://vivekhaldar.github.io/seed/cache` (a subpath, so the
site root can be a short index). `nix/pages-index.html` is copied to the site
root, with `.nojekyll` so Jekyll does not rewrite the cache.

### How a publish works

`.github/workflows/trynix.yml`:

- Triggers: `push` to `master`, `pull_request`, `workflow_dispatch`.
- `seed-env` runs on `ubuntu-24.04-arm`. It installs Nix with
  `cachix/install-nix-action` (that action only installs Nix; it is not a
  Cachix cache) and sets `accept-flake-config = true`, so the extra
  substituter does not prompt in CI. It runs `nix flake check -L`, then
  `nix build .#packages.aarch64-linux.seed-env`.
- Publish is gated to `push` and `workflow_dispatch`. The publish step also
  refuses `pull_request` if it is ever reached. `NIX_SIGNING_KEY` is referenced
  only in that step.
- The step writes the secret to a `0600` temp file, checks that
  `nix key convert-secret-to-public` matches the one non-comment line of
  `nix/binary-cache.pub`, and runs `nix/publish-github-pages-cache.sh`.
- `actions/upload-pages-artifact` and, in a separate job,
  `actions/deploy-pages` publish the site. Deploy is its own job because
  querying the artifact from the same job that uploaded it has been observed
  to see zero artifacts. Deploy has `pages: write` and `id-token: write` and
  uses the `github-pages` environment. The build job does not.
- A third job waits until `https://vivekhaldar.github.io/seed/cache/<digest>.narinfo`
  returns 200 and an `access-control-allow-origin` header (up to about five
  minutes), then runs TryNix with `verify: fail` and writes the unkernel link
  to the run summary.
- Pull requests do not get a boot link. They get one edited-in-place comment
  (`<!-- seed-trynix -->`) saying this PR does not publish. A fork's token
  cannot write that comment; the step warns and continues.
- Publishes share the concurrency group `trynix-pages` and do not cancel each
  other, so two deploys cannot overwrite a half-written site. Pull requests
  cancel only their own ref.

`nix/publish-github-pages-cache.sh`:

1. If the previous cache's `manifest.txt` exists, download each relative path.
   Entries that are absolute or contain `..` are rejected. A missing file
   after a real manifest fails the publish. A missing manifest (the first
   deploy, which is the current state) is fine.
2. `nix copy --to "file://$dest?compression=xz&secret-key=$key"` the requested
   store paths. The secret is a file path, never printed.
3. Delete any narinfo whose 32-character digest already answers on
   `https://cache.nixos.org`, and delete its NAR when nothing else references
   it. TryNix fetches those from cache.nixos.org. The requested root must
   still have a local narinfo or exist upstream.
4. If the directory is over 800 MB, delete the oldest narinfos that are not
   part of this publish, plus unreferenced NARs. GitHub Pages sites are about
   1 GB. If only the new closure remains and it is still over the limit, the
   script warns and keeps it.
5. `nix store verify --sigs-needed 1` with this key. A leftover path signed by
   some other key is dropped. A path from this publish that fails verification
   fails the job.
6. Rewrite `manifest.txt`. The next run needs it, because Pages has no
   directory listing and each deploy replaces the whole site.

A `gh-pages` git branch was rejected: a single NAR can exceed GitHub's 100 MB
file limit, and a Pages deploy replaces the site anyway. The artifact upload
does not have that git limit. Merging the previous site is what keeps an old
link working.

`flake.nix` sets:

```nix
nixConfig.extra-substituters = [ "https://vivekhaldar.github.io/seed/cache" ];
```

`nixConfig` is parsed as a literal. `builtins.readFile` of the public key
fails with `expected a set but got a thunk`. After the owner generates the
key, they add one line by hand:

```nix
nixConfig.extra-trusted-public-keys = [ "seed.github.io-1:..." ];
```

Until that line exists, Nix will not trust signatures from the cache. An
invalid placeholder key must not be committed: Nix rejects a bad key. The
file `nix/binary-cache.pub` is comments only on purpose.

### Fork safety

- A `pull_request` from a fork receives no repository secrets and a read-only
  `GITHUB_TOKEN`. It cannot sign or deploy, even if the workflow file in the
  fork asks for `pages: write`.
- Do not switch this workflow to `pull_request_target`. That event checks out
  the pull request's code with the base repository's secrets. Flake evaluation
  is arbitrary code.
- The signing key is not read on `pull_request`. Publish runs on `push` to
  `master` and on `workflow_dispatch` (a maintainer action).
- A same-repository pull request is a weaker boundary. GitHub runs the
  workflow file from the PR head, and a person who can open that PR and whose
  workflows are approved can edit the file to print a secret. Forks cannot.
  That matches the TryNix author's model: maintainer-triggered publish, or a
  separate cache for untrusted previews. This repo does not have a preview
  cache.
- A fork that wants its own links repeats the setup on the fork. That is a
  different key and a different Pages site.

## What has been tested

Two local passes. Neither was a GitHub-hosted run of this workflow. The
machine was x86_64, Nix 2.36, flakes and the sandbox on, `extra-platforms`
including `aarch64-linux`, and qemu-user registered with binfmt. There was no
LLM API key in the environment.

### Run 1, at `224abbe` (packaging, before the Pages change)

Recorded on the PR:
[test plan](https://github.com/vivekhaldar/seed/pull/18#issuecomment-7263472968),
[test results](https://github.com/vivekhaldar/seed/pull/18#issuecomment-7263654157).
No code changes came out of this pass.

Passed:

- `nix flake check -L` for `x86_64-linux`, including the offline `plant`
  check: placeholder `LLM_GEMINI_KEY`, no `HOME`, no `uv`, Nix shebang,
  `DEFAULT_MODEL=gemini-flash-latest`, genesis commit authored
  `seed <seed@localhost>`, then resume through `./run_seed.sh` and
  `seed-start`.
- `nix run . -- --help`.
- `seed-start` as a user would drive it: `--help`; missing key with no
  terminal; `--output-cap 0`; unknown provider; a model id containing a
  newline; an unknown model failing before `run_seed.sh` is written; plant
  and resume; `GEMINI_API_KEY` and `OPENROUTER_API_KEY` mapped onto
  `LLM_GEMINI_KEY` and `OPENROUTER_KEY`; two credentials and no terminal
  requiring `--provider`; a directory that contains only `seed.py` refused;
  Codex without `auth.json` refused; an unwritable `HOME` falling back to
  `$TMPDIR/seed-home`.
- An interactive pty session: Gemini, the default model, a key containing
  `/+=` and a space. The key was not echoed. `llm` stored it in `keys.json`
  mode `0600`. It did not appear in the planted tree. A later non-interactive
  run reused the stored key. Output cap `1234` was recorded in `run_seed.sh`.
- `openrouter/openrouter/auto` is tool-capable and plants with `--no-verify`.
- Live verification with `LLM_GEMINI_KEY=placeholder` and no `--no-verify`
  called Gemini, got `API key not valid`, and did not plant.
- One REPL turn of the planted Nix `seed.py` against a stub model registered
  in-process. The model issued `exec` of `printf`. The transcript contained
  `hello-from-exec`.
- `nix build .#packages.aarch64-linux.seed-env --dry-run`: 179 paths would be
  fetched from cache.nixos.org (about 199 MiB) and 6 local derivations built
  (`seed`, `seed-start`, `seed-env`, the Python env, `llm-openai-via-codex`,
  and a builder helper).

Failed, and left alone (see Known issues): the aarch64 `plant` check under
qemu-user, `ModuleNotFoundError: No module named 'llm'`.

Blocked then, and still blocked: the Actions run
https://github.com/vivekhaldar/seed/actions/runs/46290543907 ended
`action_required` in 0 seconds with no jobs. No Cachix variables or secrets
were configured. That run does not contain the Pages commit. Do not treat
approving it as approval of the current head.

### Run 2, at `c0fb91f` (Pages cache)

Recorded on the PR:
[decision to leave Cachix](https://github.com/vivekhaldar/seed/pull/18#issuecomment-7268596989),
[what the commit changed](https://github.com/vivekhaldar/seed/pull/18#issuecomment-7268813828),
[owner setup](https://github.com/vivekhaldar/seed/pull/18#issuecomment-7268814811).

The signing key used here was created with `nix key generate-secret` in
`/tmp`, used, and deleted. It is not in git. `git` history was checked for a
`name:base64` key line before the commit; there isn't one.

Passed:

- shellcheck 0.9.0 on `nix/publish-github-pages-cache.sh`: no findings.
- actionlint 1.7.7 on `.github/workflows/trynix.yml`: no findings. The file
  also parses as YAML.
- `nix flake check --accept-flake-config` on x86_64: all checks passed. The
  plant derivation was already valid, so it was not rebuilt. The usual
  "omitted incompatible systems: aarch64-linux" warning was printed.
- x86_64 `seed-env` was
  `/nix/store/rra6b3864n4p3b04hklfjbhxrjqxlfb6-seed-env`, 125 paths in the
  closure. After the script dropped paths that `cache.nixos.org` already
  serves, the cache held 5 narinfos and 49123 bytes:
  `python3-3.14.10-env`, `llm-openai-via-codex`, `seed-0.1.0`, `seed-start`,
  and `seed-env`. Each narinfo was signed only by `seed.github.io-1`.
  `nix store verify --sigs-needed 1` against the `file://` cache passed.
  The glibc narinfo was absent. The private key material was not in the
  directory.
- Served over HTTP: `nix path-info --store http://127.0.0.1:…` returned
  `seed-env`. The same query for glibc missed.
- A one-file path signed only by the throwaway key: `nix copy --from` that
  HTTP store with `--extra-trusted-public-keys` succeeded, and the same copy
  without the key exited 1 with `lacks a signature by a trusted key`.
- A `hello` closure copied into an empty store from the local HTTP cache.
  Those paths also carry a `cache.nixos.org` signature, so a copy without
  our key still succeeds. That is why the negative test used a path we built
  locally.
- Merge: a second publish with `--previous-url` pointing at the first cache
  downloaded `manifest.txt` and kept the new path. With `--size-limit-mb 1`
  the large previous narinfos were pruned and the new path stayed.
- A manifest entry of `../…` was rejected (exit 2) before anything was
  downloaded. A signing key placed inside `--dest` was rejected (exit 2).
- `nixConfig` with a `let` / `builtins.readFile` does not evaluate
  (`expected a set but got a thunk`). The committed flake uses a literal
  substituter URL only.
- `https://vivekhaldar.github.io/seed/cache/nix-cache-info` is a 404. The
  repository's Pages flag is off (`has_pages: false`). The 404 page from
  GitHub does not send `access-control-allow-origin`. Real Pages sites do.

Not covered by run 2: `nix copy --from` of the trimmed `seed-env` cache alone
cannot satisfy the closure, because glibc and the rest were intentionally
left on cache.nixos.org. TryNix uses both caches. path-info of `seed-env` and
signature verification of its NAR are what was checked.

## Known issues

- **aarch64 `import llm` fails under qemu-user only.** The plant check built
  `seed-env`, then `bin/seed` died with `ModuleNotFoundError: No module named
  'llm'`. `llm models list` in the same build had already succeeded, because
  that wrapper sets `NIX_PYTHONPATH`. qemu `-strace` showed the C wrapper
  exec'ing the base CPython with argv[0] set to the `withPackages` interpreter,
  which is the same layout as x86_64. On x86_64, Python takes `sys.prefix`
  from argv[0] and `import llm` works. Under qemu-user, `sys.executable` stays
  the base interpreter and the env's site-packages are invisible. This was
  treated as a qemu-user `/proc/self/exe` quirk, not a flake bug. Do not change
  the shebang or the wrapper to "fix" it unless a native Arm run fails the
  same way.
- **The Arm build, the Pages deploy, and a browser boot have not run.** The
  workflow file is unexecuted on GitHub for the Pages commit.
- **No live LLM turn.** The only model call was the deliberate bad-key check
  (`API key not valid`, nothing planted) and one stub `exec` turn
  (`hello-from-exec`). Issue #17's last acceptance box is open.
- **Pages is off, and the public key file is a placeholder.** A `master` push
  of this workflow will fail the publish step until the owner setup below is
  done. Pull request runs still only build and test.
- **Same-repo workflow edits can see secrets** if GitHub runs them. Forks
  cannot. See Fork safety.
- **Pruning can drop an old path's dependencies before the path itself** when
  the site is near 800 MB, because it deletes oldest narinfos one at a time.
  The paths from the publish being built are kept. The x86_64 unique closure
  was 49 KB, so this does not matter until the cache has grown.
- **`github-pages` may only allow the default branch.** A
  `workflow_dispatch` from `copilot/implement-17` can build and then fail at
  deploy until the workflow file is on `master`, or until the environment
  rule is widened. Widening it does not by itself give forks the signing key.

## Owner setup

These are the same steps as the README. They are repeated here so they can be
checked off without hunting.

1. Generate a key pair. `secret.key` and `*.secret-key` are gitignored.

   ```bash
   nix key generate-secret --key-name seed.github.io-1 > secret.key
   nix key convert-secret-to-public < secret.key > nix/binary-cache.pub
   ```

   The older equivalent is:

   ```bash
   nix-store --generate-binary-cache-key seed.github.io-1 secret.key nix/binary-cache.pub
   ```

2. Commit `nix/binary-cache.pub` as one line, `name:base64`, replacing the
   comments. Add the same line to `flake.nix`:

   ```nix
   nixConfig.extra-trusted-public-keys = [ "seed.github.io-1:..." ];
   ```

   `nix flake check` will ask before accepting the substituter, unless
   `accept-flake-config` is set. CI already sets it.

3. Add the repository secret and delete the file:

   ```bash
   gh secret set NIX_SIGNING_KEY < secret.key
   rm secret.key
   ```

   The workflow publishes only when `nix key convert-secret-to-public` of
   this secret equals the committed line.

4. Repository **Settings → Pages → Source: GitHub Actions**. The cache URL is
   `https://vivekhaldar.github.io/seed/cache`. If the `github-pages`
   environment only allows the default branch, a hand-run from this branch
   will not deploy until the workflow is on `master`.

5. Approve the TryNix workflow for the current head of `copilot/implement-17`.
   The run https://github.com/vivekhaldar/seed/actions/runs/46290543907 is the
   old one (no jobs, and it predates the Pages commit). Approving a run
   approves the commit that run was created for.

After deploy, the link is in that run's summary. It boots only once Pages is
serving the new narinfo.

## Next steps for whoever picks this up

Do not merge unless the owner says so. Do not force-push. Do not generate a
private key into the repo, the PR, or a comment.

1. **Confirm you are on the PR head.**
   `git rev-parse --abbrev-ref HEAD` is `copilot/implement-17`, and
   `git log --oneline origin/master..HEAD` includes `6d5884d` (Nix packaging),
   `224abbe` (unkernel links do not fall back), `c0fb91f` (Pages cache), and
   the commit that added this file.
   Verify: `git status` is clean and the branch tracks `origin`.

2. **Read the workflow before changing it.**
   `.github/workflows/trynix.yml`, `nix/publish-github-pages-cache.sh`,
   `nix/binary-cache.pub`, and the `nixConfig` block in `flake.nix`.
   Verify: `rg CACHIX_` returns nothing. The only `cachix/` reference is
   `cachix/install-nix-action`, which installs Nix.

3. **Ask the owner to do the setup above, or do it if they have handed you
   the key out of band.** Do not invent a key and commit the public half:
   the private half would not be in `NIX_SIGNING_KEY`, and the publish step
   compares them.
   Verify: `nix/binary-cache.pub` matches
   `^[A-Za-z0-9._+-]+:[A-Za-z0-9+/=]+$` on its one non-comment line, and
   `gh secret list` includes `NIX_SIGNING_KEY`. Do not print the secret.

4. **Enable Pages and approve the workflow.**
   Verify: a run on the current head gets past `action_required`, the
   `seed-env` job's log contains `all checks passed` for the aarch64 plant
   check (this is the native check of the qemu `import llm` question), the
   deploy job goes green, and the link job's summary contains a `trynix.dev`
   URL with `engine=unkernel`, `boot=1`, and `run=seed-start`.

5. **Confirm the cache is actually a cache.**
   From the built store path, the digest is the first 32 characters of the
   base name.

   ```bash
   curl -sI "https://vivekhaldar.github.io/seed/cache/${digest}.narinfo"
   ```

   Verify: HTTP 200 and an `access-control-allow-origin` header. Also fetch
   `…/cache/nix-cache-info` and `…/cache/manifest.txt`. Then, with the public
   key from `nix/binary-cache.pub`:

   ```bash
   nix path-info --store https://vivekhaldar.github.io/seed/cache /nix/store/…
   ```

6. **If the aarch64 plant check fails with `No module named 'llm'` on the Arm
   runner, that is a real bug.** The qemu failure is not evidence that the
   Arm runner will fail. Fix it only with a log from `ubuntu-24.04-arm`.

7. **Boot the link in a JSPI browser.**
   Verify: the tab reaches a shell, `seed-start` runs, a real key plants a
   seed, and one turn uses `exec`. Confirm the planted `seed.py` shebang is
   the Nix Python and that nothing invokes `uv`. This is the open acceptance
   criterion. There is still no API key in the agent environment; the owner
   has to paste one into the VM. Do not put a key in the URL.

8. **Watch the second publish.**
   After another `master` push, `manifest.txt` should still list the previous
   narinfos (Pages replaces the site; the script merges it back).
   Verify: an older `<digest>.narinfo` from the first deploy still returns 200.

9. **Confirm a fork cannot publish.**
   A pull request's log should say `This run publishes: false`, and the PR
   comment should say the pull request does not publish a browser link. The
   Pages narinfos should be unchanged by that run.
   Verify: the fork run has no `NIX_SIGNING_KEY` in its environment, and the
   deploy job is skipped.

## Commits on the PR branch

| Commit | What it is |
| --- | --- |
| `6d5884d` | Package seed with Nix for TryNix browser links. Flake, `seed-start`, the first workflow (Cachix-shaped). |
| `224abbe` | README: links that name unkernel do not fall back in non-JSPI browsers. |
| `c0fb91f` | Publish the TryNix binary cache on GitHub Pages. Removes `CACHIX_*`. |
| the commit that adds this file | This handoff. |

PR comments, in order:
[test plan](https://github.com/vivekhaldar/seed/pull/18#issuecomment-7263472968),
[test results](https://github.com/vivekhaldar/seed/pull/18#issuecomment-7263654157),
[why Cachix was dropped](https://github.com/vivekhaldar/seed/pull/18#issuecomment-7268596989),
[the Pages commit](https://github.com/vivekhaldar/seed/pull/18#issuecomment-7268813828),
[owner setup](https://github.com/vivekhaldar/seed/pull/18#issuecomment-7268814811).

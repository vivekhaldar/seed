{
  description = "seed: the smallest starting point from which an agent can grow";

  # GitHub Pages binary cache. nixConfig has to be a literal, so the
  # public key is duplicated from nix/binary-cache.pub here. See README.md.
  nixConfig = {
    extra-substituters = [ "https://vivekhaldar.github.io/seed/cache" ];
    extra-trusted-public-keys = [ "seed.github.io-1:0e4DHsyEc0AHMmqq9yeuSjnTqBLpkQ9E5NnecrbxYpc=" ];
  };

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

  outputs =
    { self, nixpkgs }:
    let
      inherit (nixpkgs) lib;

      # aarch64-linux is what unkernel (and so a TryNix link) runs.
      # x86_64-linux keeps `nix run` working on ordinary machines.
      systems = [
        "aarch64-linux"
        "x86_64-linux"
      ];
      forAllSystems = f: lib.genAttrs systems (system: f system nixpkgs.legacyPackages.${system});

      version = (lib.importTOML ./pyproject.toml).project.version;

      seedPackages =
        pkgs:
        let
          python = pkgs.python3;

          # Not in nixpkgs yet; seed's default model and Codex option use it.
          llm-openai-via-codex = python.pkgs.buildPythonPackage rec {
            pname = "llm-openai-via-codex";
            version = "0.1a0";
            pyproject = true;
            src = python.pkgs.fetchPypi {
              pname = "llm_openai_via_codex";
              inherit version;
              hash = "sha256-kwGHv2Gx/1cNciqdrCzkGdXBKzzfOAyCWlFnMwo6er4=";
            };
            build-system = [ python.pkgs.setuptools ];
            dependencies = [
              python.pkgs.llm
              python.pkgs.openai
            ];
            pythonImportsCheck = [ "llm_openai_via_codex" ];
            meta = {
              description = "Access OpenAI models via a Codex subscription";
              homepage = "https://github.com/simonw/llm-openai-via-codex";
              license = lib.licenses.asl20;
            };
          };

          # llm-anthropic 0.31 unconditionally injects extra_body["temperature"] = 1.0
          # when temperature/top_p are unset, which newer Claude models (such as
          # claude-sonnet-5.5) reject with HTTP 400 "temperature: Extra inputs are not permitted".
          # Only send temperature when explicitly requested.
          llm-anthropic = python.pkgs.llm-anthropic.overridePythonAttrs (old: {
            postPatch = (old.postPatch or "") + ''
              substituteInPlace llm_anthropic.py \
                --replace-fail \
                  '        else:
                          extra_body["temperature"] = (
                              prompt.options.temperature
                              if prompt.options.temperature is not None
                              else DEFAULT_TEMPERATURE
                          )' \
                  '        elif prompt.options.temperature is not None:
                          extra_body["temperature"] = prompt.options.temperature'
            '';
          });

          # The dependencies in seed.py's inline script metadata.
          pythonEnv = python.withPackages (ps: [
            ps.llm
            llm-anthropic
            ps.llm-gemini
            ps.llm-openrouter
            llm-openai-via-codex
          ]);

          # What the agent's `exec` tool and the launcher can reach.
          tools = with pkgs; [
            bashInteractive
            coreutils
            curl
            diffutils
            findutils
            gawk
            gitMinimal
            gnugrep
            gnused
            gnutar
            gzip
            less
            which
          ];

          # seed.py itself, unchanged except for its shebang: `uv run --script`
          # becomes the bundled interpreter, so neither the first launch nor a
          # planted ./run_seed.sh needs uv or a network fetch of dependencies.
          seed =
            pkgs.runCommand "seed-${version}"
              {
                meta = {
                  description = "A seed agent: the smallest starting point from which an agent can grow";
                  homepage = "https://github.com/vivekhaldar/seed";
                  mainProgram = "seed";
                };
              }
              ''
                install -Dm755 ${./seed.py} $out/bin/seed
                substituteInPlace $out/bin/seed \
                  --replace-fail '#!/usr/bin/env -S uv run --script' '#!${pythonEnv.interpreter}'
              '';

          seed-start = pkgs.writeShellApplication {
            name = "seed-start";
            runtimeInputs = [
              seed
              pythonEnv
            ]
            ++ tools;
            text = builtins.readFile ./nix/seed-start.sh;
            meta.description = "Plant or resume a seed, prompting for a model API key if none is set";
          };

          # The single store path a TryNix link names.
          seed-env = pkgs.buildEnv {
            name = "seed-env";
            paths = [
              seed-start
              seed
              pythonEnv
            ]
            ++ tools;
            pathsToLink = [ "/bin" ];
            meta = {
              description = "seed, its Python environment, and the tools it uses";
              mainProgram = "seed-start";
            };
          };
        in
        {
          inherit
            seed
            seed-start
            seed-env
            pythonEnv
            ;
        };
    in
    {
      packages = forAllSystems (
        system: pkgs:
        let
          inherit (seedPackages pkgs) seed seed-start seed-env;
        in
        {
          inherit seed seed-start seed-env;
          default = seed-env;
        }
      );

      apps = forAllSystems (
        system: pkgs: {
          default = {
            type = "app";
            program = lib.getExe self.packages.${system}.seed-start;
            meta.description = "Plant or resume a seed in ~/my-seed";
          };
        }
      );

      checks = forAllSystems (
        system: pkgs:
        let
          inherit (self.packages.${system}) seed-env;
        in
        {
          inherit seed-env;

          # Plant offline with a placeholder key: no uv, no git identity, no
          # HOME. Each REPL ends at EOF on stdin, so nothing reaches a model.
          plant =
            pkgs.runCommand "seed-plant-test"
              {
                nativeBuildInputs = [ seed-env ];
              }
              ''
                export LLM_GEMINI_KEY=placeholder
                env -u HOME seed-start --no-verify --dir "$TMPDIR/plant" </dev/null
                export HOME="$TMPDIR/seed-home"
                test -d "$HOME"

                cd "$TMPDIR/plant"
                test -x seed.py
                test -x run_seed.sh
                test -f self/SELF.md
                head -n 1 seed.py | grep -qx '#!/nix/store/.*/bin/python3[.0-9]*'
                grep -qx 'DEFAULT_MODEL=gemini-flash-latest' run_seed.sh
                test "$(git log --format=%s)" = genesis
                test "$(git log --format='%an <%ae>')" = 'seed <seed@localhost>'
                test "$(git ls-files | tr '\n' ' ')" = 'run_seed.sh seed.py self/SELF.md '

                # Resume through the planted runner, then through seed-start.
                bash ./run_seed.sh </dev/null
                seed-start --dir "$TMPDIR/plant" </dev/null

                # Regression check: newer Claude models reject an unsolicited
                # default temperature in extra_body.
                python3 - <<'PY'
                import llm
                model = llm.get_model("claude-sonnet-5.5")
                p_default = llm.Prompt("hi", model=model, options=model.Options())
                kw_default = model.build_kwargs(p_default, None)
                assert "temperature" not in kw_default.get("extra_body", {}), kw_default
                p_explicit = llm.Prompt("hi", model=model, options=model.Options(temperature=0.5))
                kw_explicit = model.build_kwargs(p_explicit, None)
                assert kw_explicit["extra_body"]["temperature"] == 0.5, kw_explicit
                PY

                touch $out
              '';
        }
      );
    };
}

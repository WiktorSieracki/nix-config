{
  config,
  lib,
  inputs,
  ...
}: let
  # What differs between agents, and the only place that knows it:
  #   command       the binary its feature installs
  #   package       where it comes from, in llm-agents (for the check below)
  #   ask           arguments that open an interactive session with a first
  #                 request (the request follows as one argument)
  #   instructions  the file in $HOME it reads in every session
  agents = {
    claude-code = {
      command = "claude";
      package = "claude-code";
      ask = [];
      instructions = ".claude/CLAUDE.md";
    };
    codex = {
      command = "codex";
      package = "codex";
      ask = [];
      instructions = ".codex/AGENTS.md";
    };
    antigravity = {
      command = "agy";
      package = "antigravity-cli";
      ask = ["--prompt-interactive"];
      instructions = ".gemini/GEMINI.md";
    };
    opencode = {
      command = "opencode";
      package = "opencode";
      ask = ["--prompt"];
      instructions = ".config/opencode/AGENTS.md";
    };
  };

  wanted = config.flake.meta.programs.agent;
  chosen =
    lib.throwIfNot (agents ? ${wanted})
    "flake.meta.programs.agent is \"${wanted}\", which is not an agent. Choose one of: ${lib.concatStringsSep ", " (lib.attrNames agents)}"
    wanted;
  agent = agents.${chosen};

  # `main-agent` opens the agent here; `main-agent <request>` opens it with that
  # request. The agent comes from PATH: `requires` guarantees it is installed.
  mkCommand = pkgs: {
    command,
    ask,
    ...
  }:
    pkgs.writeShellScriptBin "main-agent" ''
      [ $# -eq 0 ] && exec ${command}
      exec ${command} ${lib.escapeShellArgs ask} "$*"
    '';
in {
  # Mod+C drops straight into a session on this repo. --working-directory so it
  # starts in the checkout regardless of where niri was launched from.
  flake.niriBinds.main-agent = {
    pkgs,
    lib,
  }: {
    "Mod+C" = _: {
      props."hotkey-overlay-title" = "Open nix-config in the main agent";
      content."spawn-sh" = "${lib.getExe pkgs.${config.flake.meta.programs.terminal}} --working-directory=$HOME/.config/nix-config -e ${lib.getExe (mkCommand pkgs agent)}";
    };
  };

  flake.menuEntries.main-agent = {
    pkgs,
    lib,
  }: [
    {
      group = "Agent";
      label = "Ask the agent about this system";
      command = ''exec ${lib.getExe pkgs.${config.flake.meta.programs.terminal}} --working-directory="$HOME/.config/nix-config" -e main-agent'';
    }
  ];

  # `base` brings the chosen agent along, so changing the setting is enough.
  flake.bundles.base.user = ["main-agent" chosen];

  flake.modules.nixos.main-agent = {pkgs, ...}: {
    environment.systemPackages = [(mkCommand pkgs agent)];
  };

  # The user-global instructions come from the shared, agent-agnostic
  # ../AGENTS.md. Linked out of the store into this account's own checkout, so
  # edits there are live in the next session without a rebuild, and tools that
  # append to it (e.g. `graphify install`) write straight into the repo.
  flake.modules.homeManager.main-agent = {config, ...}: {
    home.file.${agent.instructions}.source =
      config.lib.file.mkOutOfStoreSymlink
      "${config.home.homeDirectory}/.config/nix-config/modules/features/programming/AI/AGENTS.md";
  };

  flake.featureMeta.main-agent = {
    requires = [chosen];
    kind = "cli";
    provides.systemBins = ["main-agent" agent.command];
  };

  # Not in provides.userFiles: its `test -e` follows the link, and the test
  # account has no checkout of the repo, so the link is dangling there.
  flake.featureTests.main-agent.testScript = ''
    machine.succeed("su - tester -c 'readlink -m ~/${agent.instructions}' | grep -qx /home/tester/.config/nix-config/modules/features/programming/AI/AGENTS.md")
  '';

  # Every agent, also those nobody chose: the command gets the request as
  # one argument, and its own --help still knows the option (an update may
  # rename it).
  perSystem = {pkgs, ...}: {
    checks.main-agent-requests = pkgs.runCommand "main-agent-requests-ok" {} ''
      export HOME=$PWD
      ${lib.concatStrings (lib.mapAttrsToList (name: spec: ''
          echo "== ${name}"
          mkdir -p ${name}
          printf '#!${pkgs.runtimeShell}\nprintf "[%%s]" "$@"\n' > ${name}/${spec.command}
          chmod +x ${name}/${spec.command}
          got=$(PATH=$PWD/${name}:$PATH ${lib.getExe (mkCommand pkgs spec)} say "hello there")
          want=${lib.escapeShellArg (lib.concatMapStrings (a: "[${a}]") (spec.ask ++ ["say hello there"]))}
          [ "$got" = "$want" ] || { echo "got $got, want $want" >&2; exit 1; }
        '')
        agents)}
      ${lib.concatStrings (lib.mapAttrsToList (name: spec:
          lib.optionalString (spec.ask != []) ''
            ${inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.${spec.package}}/bin/${spec.command} --help > help 2>&1 || true
            grep -q -- ${lib.escapeShellArg (lib.head spec.ask)} help || { cat help; echo "${name} no longer has ${lib.head spec.ask}" >&2; exit 1; }
          '')
        agents)}
      touch $out
    '';
  };
}

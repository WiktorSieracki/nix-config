{lib, ...}: {
  # Not a feature — it defines no `flake.modules.*`, so `feature-coverage` never
  # sees it and it needs no featureMeta/feature test of its own. It is the shared
  # half of every feature that ships agent skills (`mattpocock-skills`,
  # `local-skills`, `pstack`, `todoist-cli`), which otherwise would hold a copy
  # each of the same discovery + fan-out logic.
  #
  # Declared as its own option rather than added to `flake.lib`: `flake.lib` is an
  # undeclared freeform output with a single writer already (mkHostUser in
  # hosts/configurations.nix) and flake-parts won't merge a second definition.
  options.flake.agentSkillsLib = lib.mkOption {
    type = lib.types.attrsOf lib.types.anything;
    default = {};
    description = "Helpers shared by the skill features: agent skill roots, disk discovery, link fan-out.";
  };

  config.flake.agentSkillsLib = rec {
    # `SKILL.md` is a cross-agent standard; only the directory each agent reads
    # differs. This list is the single place that knowledge lives — teaching the
    # config about another agent is one line here, not one per skill feature.
    #   ~/.claude/skills  — Claude Code
    #   ~/.agents/skills  — Codex (also scans $CWD and the repo root)
    #   ~/.gemini/skills  — Gemini CLI
    roots = [".claude/skills" ".agents/skills" ".gemini/skills"];

    # A skill is any directory containing a SKILL.md. Discovered from disk rather
    # than listed by hand, so a `nix flake update` that adds, renames or drops an
    # upstream skill is reflected automatically instead of leaving the linked set
    # silently stale (or dangling) — see mattpocock-skills/notes.md, 2026-08-05.
    discover = root:
      lib.mapAttrs (name: _: root + "/${name}")
      (lib.filterAttrs
        (name: type: type == "directory" && builtins.pathExists (root + "/${name}/SKILL.md"))
        (builtins.readDir root));

    # A store copy of one skill folder or agent file, under the store name `name`.
    # A plain path into a flake input, e.g. `inputs.cua + "/libs/…"`, lands
    # inside that input's store path, so the closure would hold the whole
    # upstream repository (cua: 380 MB, for two skills of 12 files).
    # `builtins.path` copies only the given subtree, so the copy references
    # nothing upstream.
    #
    # Symlinks are refused: one pointing outside its folder would dangle in the
    # copy, and none of the shipped skills has one today.
    storeCopy = name: src: let
      hasSymlink = dir: let
        entries = builtins.readDir dir;
      in
        lib.any (
          entry: let
            type = entries.${entry};
          in
            type == "symlink" || (type == "directory" && hasSymlink (dir + "/${entry}"))
        ) (builtins.attrNames entries);
    in
      if builtins.readFileType src == "directory" && hasSymlink src
      then throw "${name} contains a symlink; copying it would leave the link dangling. Vendor it without symlinks."
      else
        builtins.path {
          inherit name;
          path = src;
        };

    # { <name> = <path>; } → home.file entries linking every skill into every
    # agent root. Each link is a symlink to the store copy of the skill folder.
    links = skills: let
      copies = lib.mapAttrs (name: storeCopy "skill-${name}") skills;
    in
      lib.listToAttrs (lib.concatMap (
          root:
            lib.mapAttrsToList
            (name: src: lib.nameValuePair "${root}/${name}" {source = src;})
            copies
        )
        roots);

    # The assertions every skill feature's feature test repeats: nothing dangles,
    # every linked directory really is a skill, and its frontmatter parses. Each
    # test VM contains only the feature under test, so sweeping the whole root is
    # exactly right. Needs `testModules` in the test's extraNixosModules.
    testScript = ''
      for root in ["~tester/.claude/skills", "~tester/.agents/skills", "~tester/.gemini/skills"]:
          dangling = machine.succeed(f"find -L {root} -maxdepth 1 -type l -print").strip()
          assert dangling == "", f"dangling skill symlinks in {root}: {dangling}"
          machine.succeed(
              f"for s in {root}/*/; do test -f \"$s/SKILL.md\" || "
              f"{{ echo \"missing SKILL.md: $s\"; exit 1; }}; done"
          )
          machine.succeed(f"check-skill-frontmatter {root}/*/SKILL.md")
          # Each skill must be its own small store copy ("<hash>-skill-<name>"),
          # not a folder inside a flake input ("<hash>-source/...").
          for link in machine.succeed(f"find {root} -mindepth 1 -maxdepth 1 -type l").split():
              target = machine.succeed(f"readlink -f {link}").strip()
              store_name = target.split("/")[3].split("-", 1)[1]
              assert store_name.startswith("skill-"), f"{link} links into {target}, not a skill copy"
    '';

    # The description is what makes an agent pick a skill up, and the
    # frontmatter is YAML: an unquoted `: ` inside it ("todo: …") is a parse
    # error, after which Claude Code silently loads the skill with no
    # description and it stops triggering. So parse it for real.
    #
    # A list, not a bare module: this option is `attrsOf anything`, and
    # `anything` re-wraps every function it merges as `arg: …`, dropping the
    # `{pkgs, ...}` formals — the module system then never passes `pkgs`. Lists
    # with a single definition pass through untouched.
    testModules = [
      ({pkgs, ...}: {
        environment.systemPackages = [
          (pkgs.writers.writePython3Bin "check-skill-frontmatter" {
              libraries = [pkgs.python3Packages.pyyaml];
            } ''
              import sys
              import yaml

              for path in sys.argv[1:]:
                  text = open(path).read()
                  if not text.startswith("---\n"):
                      sys.exit(f"{path}: no frontmatter")
                  try:
                      meta = yaml.safe_load(text.split("---", 2)[1])
                  except yaml.YAMLError as e:
                      sys.exit(f"{path}: frontmatter is not valid YAML: {e}")
                  desc = meta.get("description") if isinstance(meta, dict) else None
                  if not isinstance(desc, str) or not desc.strip():
                      sys.exit(f"{path}: no description")
                  if len(desc) > 1024:
                      sys.exit(f"{path}: description is {len(desc)} chars, max 1024")
            '')
        ];
      })
    ];
  };
}

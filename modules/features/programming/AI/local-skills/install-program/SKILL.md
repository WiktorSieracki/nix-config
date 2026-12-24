---
name: install-program
description: Find, start or install a program on this NixOS machine. Use whenever the user needs a program ("I need Blender", "install LMMS", "zainstaluj…", "potrzebuję programu do…", "is there something for editing PDFs here?"), wants to know what can be installed, or wants a program gone. Covers starting it once, keeping it for good through features.json, and removing it.
---

# Install a program

This machine is described by a git repository, `~/.config/nix-config`. Programs
are never installed with `nix-env`, `nix profile`, `apt` or a downloaded
installer: the next rebuild would not know about them. If the repository is not
there, clone it first: `git clone https://github.com/WiktorSieracki/nix-config ~/.config/nix-config`.

A program with settings in this repository is a **feature**. Its version here
comes with the user's own configuration, so prefer it to the plain package.

## 1. Look for a feature

```bash
cd ~/.config/nix-config
nix eval .#featureMeta --json --apply 'builtins.mapAttrs (_: m: { inherit (m) kind requires; onDemand = m.onDemand != null; })'
nix eval .#bundles --json                    # what "@base", "@workstation"… stand for
cat modules/hosts/*/features.json            # what each machine has
```

The machine you are on is `hostname`.

## 2. Pick the smallest step that does the job

| The user wants | Do |
| --- | --- |
| to use it now, and it is on demand on this machine | start its command; it downloads itself on first start and stays for a month |
| to use it once, no feature needed | `nix run nixpkgs#<package>` (`nix search nixpkgs <word>` finds the name) |
| to keep it, and a feature exists | step 3 |
| to keep it, and there is no feature | say so, and offer to write one: a folder in `modules/features/` with a feature test, like its neighbours |

## 3. Keep a feature for good

1. Work on a branch.
2. Edit `modules/hosts/<host>/features.json`. A feature that has a home-manager
   part goes into the account's list, everything else may go into `system`:
   `nix eval .#modules.homeManager --apply 'm: m ? "<feature>"'`.
3. Add everything in its `requires` that is not listed yet, also through a
   bundle. The loader refuses to build otherwise and names what is missing.
4. If it is rarely used and `onDemand` is true above, put its name into the
   file's `onDemand` list too: enabled, but downloaded on first start.
   To have it always installed, take it out of `onDemand`.
5. Check: `nix eval --raw .#nixosConfigurations.<host>.config.system.build.toplevel.drvPath`.
6. Show the user the change. Switch (`nh os switch`) and open a pull request
   only after they agree; `main` accepts changes through pull requests only.

Removing works the same way backwards. A feature that came from a bundle cannot
be taken out alone: replace the bundle's name by the features it stands for,
without that one.

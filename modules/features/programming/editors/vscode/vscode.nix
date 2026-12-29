{
  inputs,
  self,
  ...
}: let
  # Installed by hand, not by home-manager — see home.activation.noctaliaVscodeTheme.
  themeId = "noctalia.noctaliatheme";

  # Extension = the file of nix4vscode's index that lists it (data/vscode/data_<n>.json).
  # Reading 15 files instead of all 128 saves 1.5 s on every evaluation. `null`
  # reads them all, so a new extension works before its number is known:
  #   nix eval --raw .#vscodeExtensionShard --apply 'f: f "publisher.name"'
  extensions = {
    ${themeId} = 109;
    # nix
    "bbenoist.nix" = 18;
    "jnoortheen.nix-ide" = 127;
    # frontend
    "bradlc.vscode-tailwindcss" = 36;
    "esbenp.prettier-vscode" = 119;
    "dsznajder.es7-react-js-snippets" = 125;
    "formulahendry.auto-rename-tag" = 42;
    # typst
    "myriad-dreamin.tinymist" = 32;
    # latex — toolchain comes from the `latex` feature
    "James-Yu.latex-workshop" = 94;
    "iamhyc.overleaf-workshop" = 29;
    # misc
    "ms-vscode-remote.remote-containers" = 76;
    "ms-vscode-remote.remote-ssh" = 107;
    "eamodio.gitlens" = 55;
    "GitHub.vscode-pull-request-github" = 100;
    "usernamehw.errorlens" = 67;
  };
in {
  # Looked up here, once, for all accounts and hosts, and with our own pkgs:
  # nix4vscode's overlay parses its whole index (132 MB) again on every call and
  # brings its own instance of nixpkgs.
  perSystem = {
    pkgs,
    lib,
    ...
  }: let
    index = inputs.nix4vscode + "/data/vscode";
    shards = lib.attrValues extensions;
  in {
    legacyPackages = {
      vscodeExtensions = import (inputs.nix4vscode + "/nix/forVscodeVersionRaw.nix") {
        inherit pkgs;
        extensions = lib.attrNames extensions;
        dataPath =
          if builtins.elem null shards
          then index
          else
            # The name shows up in "Extension … not found in …", the error a
            # wrong number gives.
            builtins.path {
              name = "vscode-index-shards-from-vscode.nix";
              path = index;
              filter = file: _: builtins.elem (baseNameOf file) (map (n: "data_${toString n}.json") shards);
            };
      };

      vscodeExtensionShard = id:
        lib.findFirst (file: lib.importJSON (index + "/${file}") ? ${lib.toLower id})
        (throw "nix4vscode does not know the extension '${id}'")
        (lib.attrNames (builtins.readDir index));
    };
  };

  flake.menuEntries.vscode = _: [
    {
      group = "System";
      label = "Open nix-config in VS Code";
      command = ''code "$HOME/.config/nix-config"'';
    }
  ];

  flake.modules = {
    nixos.vscode = {pkgs, ...}: {
      environment.systemPackages = with pkgs; [
        alejandra
      ];
    };

    homeManager.vscode = {
      pkgs,
      lib,
      ...
    }: let
      byTheme =
        lib.partition (e: e.vscodeExtUniqueId == themeId)
        self.legacyPackages.${pkgs.stdenv.hostPlatform.system}.vscodeExtensions;
      noctaliaTheme = lib.head byTheme.right;
    in {
      programs.vscode = {
        enable = true;

        profiles.default = {
          extensions = byTheme.wrong;
          userSettings = {
            "nix.serverPath" = "nixd";
            "nix.enableLanguageServer" = true;
            "nix.serverSettings" = {
              nixd = {
                formatting = {
                  command = [
                    "alejandra"
                  ];
                };
              };
            };
            "editor.formatOnSave" = true;
            "files.autoSave" = "onFocusChange";
            "git.autofetch" = true;
            "git.confirmSync" = false;
            "explorer.confirmDragAndDrop" = false;
            "[typescriptreact]" = {
              "editor.defaultFormatter" = "esbenp.prettier-vscode";
            };
            # latex — the toolchain (latexmk, latexindent) comes from the
            # `latex` feature. Build artifacts go to a build/ subdir so .aux
            # droppings don't end up synced back to an Overleaf project.
            "latex-workshop.latex.outDir" = "%DIR%/build";
            "latex-workshop.latex.autoBuild.run" = "onSave";
            "latex-workshop.view.pdf.viewer" = "tab";
            "[latex]" = {
              "editor.defaultFormatter" = "James-Yu.latex-workshop";
            };
            "workbench.colorTheme" = "NoctaliaTheme";
            "workbench.editor.tabSizing" = "fixed";
            "remote.SSH.connectTimeout" = 30;
            "remote.SSH.showLoginTerminal" = true;
            "remote.SSH.useExecServer" = false;
            "remote.SSH.useLocalServer" = false;
            "remote.SSH.remotePlatform" = {
              "laptopnixos" = "linux";
              "desktopnixos" = "linux";
            };
            "github.copilot.enable" = {
              "*" = true;
              "plaintext" = false;
              "markdown" = true;
              "scminput" = false;
            };
          };
        };
      };

      # The Noctalia VS Code theme is a *rendered* artifact, not a static
      # extension: noctalia's `code` template rewrites the extension's
      # NoctaliaTheme-color-theme.json with the active colour scheme. Two things
      # make the plain HM install useless for that:
      #   - noctalia only looks at dirs matching `noctalia.noctaliatheme-`
      #     (Scripts/python/src/theming/vscode-helper.py, trailing dash), while
      #     HM installs to the unversioned `noctalia.noctaliatheme`;
      #   - the HM entry is a symlink into the store, so the render can't write.
      # Result on a fresh home: VS Code loads the theme's shipped placeholder
      # navy (#070722) instead of the scheme's colours, forever.
      # So we install this one extension ourselves, as a writable versioned copy.
      # The colour file is only seeded when missing — an activation must never
      # clobber what noctalia already rendered into it.
      home.activation = {
        noctaliaVscodeTheme = lib.hm.dag.entryAfter ["writeBoundary"] ''
          src=${noctaliaTheme}/share/vscode/extensions/noctalia.noctaliatheme
          dst="$HOME/.vscode/extensions/noctalia.noctaliatheme-${noctaliaTheme.version}"
          theme="$dst/themes/NoctaliaTheme-color-theme.json"

          run rm -rf "$dst.new"
          if [ -e "$theme" ]; then
            run cp -r --no-preserve=mode,ownership -T "$src" "$dst.new"
            run rm -f "$dst.new/themes/NoctaliaTheme-color-theme.json"
            run cp -a "$theme" "$dst.new/themes/NoctaliaTheme-color-theme.json"
            run rm -rf "$dst"
            run mv "$dst.new" "$dst"
          else
            run rm -rf "$dst"
            run cp -r --no-preserve=mode,ownership -T "$src" "$dst"
          fi
          run chmod -R u+w "$dst"
        '';
      };
    };
  };

  flake.featureMeta.vscode = {
    requires = ["desktop"];
    kind = "gui";
    provides.userBins = ["code"];
  };

  # nix4vscode extensions are fetched from the VS Code marketplace as
  # fixed-output derivations — skip them in the feature test to keep the VM lean
  # and avoid marketplace network deps at test-build time.
  flake.featureTests.vscode = {
    launch = {
      command = "code";
      window = "code";
    };
    extraHmModules = [
      ({lib, ...}: {
        programs.vscode.profiles.default.extensions = lib.mkForce [];
        home.activation.noctaliaVscodeTheme = lib.mkForce "";
      })
    ];
  };
}

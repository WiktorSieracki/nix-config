{
  # Modrinth App — Minecraft launcher with built-in mod/modpack browser
  # (https://modrinth.com/app). nixpkgs' wrapper already ships JDK 8/17/21/25
  # and the GLFW/OpenAL/LWJGL runtime libraries the game needs.
  flake.modules.homeManager.modrinth = {
    pkgs,
    lib,
    onDemand,
    ...
  }: let
    # nixpkgs' wrapper *sets* LD_LIBRARY_PATH to a GLFW-era list. Minecraft
    # 26.x opens its window through SDL3 and can render with Vulkan, so the game
    # died with "No supported graphics backend was found": no libvulkan.so.1,
    # and SDL could not load OpenGL without its X11/Wayland deps (libXi, …).
    gameLibs = with pkgs; [
      vulkan-loader
      libglvnd
      libxkbcommon
      wayland
      libdecor
      libxcb
      libxi
      libxfixes
      libxinerama
      libxscrnsaver
      libxtst
      libxrender
      dbus
    ];
    # turbo (only a build tool here) uses `box` patterns, which rustc 1.100
    # removed. Same rewrite as upstream's, not released yet:
    # https://github.com/vercel/turborepo/pull/14365
    # `--replace-fail` stops the build once nixpkgs has it; drop this then.
    turbo-unwrapped = pkgs.turbo-unwrapped.overrideAttrs (old: {
      postPatch =
        (old.postPatch or "")
        + ''
          substituteInPlace crates/turborepo-{cache,lsp}/src/lib.rs \
            --replace-fail '#![feature(box_patterns)]' '#![feature(deref_patterns)]'
          substituteInPlace crates/turborepo-cache/src/multiplexer.rs \
            --replace-fail 'box turborepo_api_client::Error::CacheDisabled { .. }' \
              'deref!(turborepo_api_client::Error::CacheDisabled { .. })'
          substituteInPlace crates/turborepo-lsp/src/lib.rs \
            --replace-fail 'box DaemonError::VersionMismatch(message)' \
              'deref!(DaemonError::VersionMismatch(message))'
        '';
    });
    modrinth-app-unwrapped = pkgs.modrinth-app-unwrapped.override {
      turbo = pkgs.turbo.override {inherit turbo-unwrapped;};
    };
    modrinth-app = (pkgs.modrinth-app.override {inherit modrinth-app-unwrapped;}).overrideAttrs (old: {
      runtimeDependencies = old.runtimeDependencies + ":" + lib.makeLibraryPath gameLibs;
    });
    # The UI is a Tauri (WebKitGTK) app; on NVIDIA + Wayland its DMA-BUF
    # renderer gives a blank/white window, so fall back to the shm renderer.
    # pciutils: the game probes the GPU with `lspci`.
    # SDL_VIDEO_DRIVER=wayland: niri lacks the fifo-v1 protocol, so SDL falls
    # back to XWayland (xwayland-satellite), where mouse grab does not work —
    # the camera would not follow the mouse. The game inherits this from the
    # launcher.
    modrinth = pkgs.symlinkJoin {
      name = "modrinth-app-wrapped";
      paths = [modrinth-app];
      nativeBuildInputs = [pkgs.makeWrapper];
      postBuild = ''
        rm $out/bin/ModrinthApp
        makeWrapper ${modrinth-app}/bin/ModrinthApp $out/bin/ModrinthApp \
          --set-default WEBKIT_DISABLE_DMABUF_RENDERER 1 \
          --set-default SDL_VIDEO_DRIVER wayland \
          --prefix PATH : ${lib.makeBinPath [pkgs.pciutils]}
      '';
    };
  in {
    home.packages = [(onDemand "modrinth" modrinth)];
  };

  flake.featureMeta.modrinth = {
    requires = ["desktop"];
    kind = "gui";
    provides.userBins = ["ModrinthApp"];
    onDemand.entries = [
      {
        icon = {
          url = "https://raw.githubusercontent.com/modrinth/code/v0.24.0/apps/app/icons/128x128%402x.png";
          name = "ModrinthApp.png";
          hash = "sha256-nPKbazPvvMX79paKu943Swv0mmWO/tY9RgZshY/8cpw=";
        };
        desktopName = "Modrinth App";
        comment = "Modrinth's game launcher";
        categories = ["Game" "ActionGame" "AdventureGame" "Simulation"];
        keywords = ["game" "minecraft" "mc"];
        # %u: modrinth:// links, which the site opens the app with.
        exec = "ModrinthApp %u";
        mimeTypes = ["application/x-modrinth-modpack+zip" "x-scheme-handler/modrinth"];
        startupWMClass = "ModrinthApp";
      }
    ];
  };

  flake.featureTests.modrinth = {
    testScript = ''
      wrapper = machine.succeed("readlink -f /etc/profiles/per-user/tester/bin/ModrinthApp").strip()
      machine.succeed(f"grep -q WEBKIT_DISABLE_DMABUF_RENDERER {wrapper}")
      machine.succeed(f"grep -q 'SDL_VIDEO_DRIVER.*wayland' {wrapper}")
      # The inner nixpkgs wrapper must hand the game Vulkan + SDL's X11 deps.
      inner = machine.succeed(
          f"grep -o '/nix/store/[^ \"]*-modrinth-app-[^/ \"]*/bin/ModrinthApp' {wrapper} | head -1"
      ).strip()
      # nixpkgs uses makeBinaryWrapper here, hence grep -a.
      ld = machine.succeed(f"grep -a -o 'LD_LIBRARY_PATH=[^ ]*' {inner} | head -1")
      for lib in ["vulkan-loader", "libxi", "libxkbcommon"]:
          assert lib in ld.lower(), f"{lib} missing from LD_LIBRARY_PATH: {ld}"
      machine.succeed("ls /etc/profiles/per-user/tester/share/applications/ | grep -i modrinth")
    '';
  };
}

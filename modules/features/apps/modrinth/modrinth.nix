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
    # Upstream's own static binary: only a build tool here, and nixpkgs' turbo
    # 2.11.14 does not compile with rustc 1.100. Patching it worked, but then
    # every build of the desktop compiled it, for up to 40 minutes. See notes.md.
    turbo-unwrapped = pkgs.stdenvNoCC.mkDerivation (finalAttrs: {
      pname = "turbo-bin";
      version = "2.11.14";
      src = pkgs.fetchurl {
        url = "https://registry.npmjs.org/@turbo/linux-64/-/linux-64-${finalAttrs.version}.tgz";
        hash = "sha512-AqmDeAQy8w4ABe4PQ9letFbE6OW/2VZu+O6yG9mxTPoXtc4kMR3sG6k4oJnzrt01bc7S5csVgxL80zqbp8NMOA==";
      };
      dontStrip = true;
      installPhase = ''
        runHook preInstall
        install -Dm755 bin/turbo $out/bin/turbo
        runHook postInstall
      '';
      doInstallCheck = true;
      installCheckPhase = ''
        [ "$($out/bin/turbo --version)" = ${finalAttrs.version} ]
      '';
      meta = {
        inherit (pkgs.turbo-unwrapped.meta) description homepage changelog license mainProgram maintainers;
        platforms = ["x86_64-linux"];
        sourceProvenance = [lib.sourceTypes.binaryNativeCode];
      };
    });
    # doCheck: upstream's check compiles the app a second time, ten minutes, to
    # run its single unit test.
    modrinth-app-unwrapped = (pkgs.modrinth-app-unwrapped.override {
      turbo = pkgs.turbo.override {inherit turbo-unwrapped;};
    }).overrideAttrs {doCheck = false;};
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

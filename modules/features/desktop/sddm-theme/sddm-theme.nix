{
  # Opt-in greeter skin. `desktop` ships the stock SDDM greeter; this feature
  # swaps it for "forest-steps", our own theme in ./theme: the desktop wallpaper
  # shown whole, with the clock, login and power actions resting on its dark
  # lowest steps. Enable it by listing "sddm-theme" in a host's features.json
  # `system` list; remove it to go back to native.
  flake.modules.nixos.sddm-theme = {
    config,
    lib,
    pkgs,
    ...
  }: let
    forest-steps = pkgs.runCommandLocal "sddm-theme-forest-steps" {} ''
      theme=$out/share/sddm/themes/forest-steps
      mkdir -p $theme/fonts
      cp --no-preserve=mode ${./theme}/* $theme/
      ${lib.optionalString config.services.fprintd.enable ''echo "fingerprint=true" >> $theme/theme.conf''}
      # The same file the `wallpapers` feature installs, so the two can't drift.
      cp ${../wallpapers/wallhaven_p92g1m.jpg} $theme/background.jpg
      fonts=${pkgs.fraunces}/share/fonts/opentype
      cp $fonts/Fraunces144ptSuperSoft-Light.otf $theme/fonts/clock.otf
      cp $fonts/Fraunces9ptSuperSoft-Regular.otf $theme/fonts/text.otf
    '';
  in {
    services.displayManager.sddm.theme = "forest-steps";
    # SDDM looks themes up under /run/current-system/sw/share/sddm/themes.
    environment.systemPackages = [forest-steps];
  };

  flake.featureMeta.sddm-theme = {
    requires = ["desktop"];
    kind = "config";
    provides.files = map (f: "/run/current-system/sw/share/sddm/themes/forest-steps/${f}") [
      "Main.qml"
      "background.jpg"
      "fonts/clock.otf"
      "fonts/text.otf"
    ];
  };

  # feature test: the theme is selected, the greeter loads it without a single
  # QML complaint (a broken theme is otherwise silent — SDDM just falls back to
  # its built-in screen), and a person can log in through it.
  flake.featureTests.sddm-theme = {
    extraNixosModules = [
      {
        # Something to log in to; the theme works with any session.
        services.xserver.desktopManager.xterm.enable = true;
        users.users.tester = {
          isNormalUser = true;
          password = "forest";
        };
      }
    ];
    testScript = ''
      theme = "/run/current-system/sw/share/sddm/themes/forest-steps"
      machine.succeed("grep -q 'Current=forest-steps' /etc/sddm.conf.d/00-nixos.conf")

      # QML diagnostics read "file:///…/Main.qml:12:3: …". Test mode never
      # exits, hence the timeout.
      status, output = machine.execute(
          "QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software QT_FORCE_STDERR_LOGGING=1 "
          f"timeout 15 sddm-greeter-qt6 --test-mode --theme {theme} 2>&1"
      )
      assert status == 124, f"greeter exited early ({status}): {output}"
      assert f"{theme}/Main.qml" in output, f"greeter did not load the theme: {output}"
      assert ".qml:" not in output, f"theme has QML problems: {output}"

      # The real greeter: a wrong password is refused and the field is usable
      # again straight away, then the right one opens a session.
      machine.wait_until_succeeds("pgrep -f sddm-greeter-qt6", timeout=120)
      machine.wait_until_succeeds("journalctl -b | grep -q 'Adding view for'", timeout=120)
      machine.sleep(10)
      machine.screenshot("greeter")
      machine.send_chars("wrong\n")
      machine.wait_until_succeeds("journalctl -b -u display-manager | grep -qi 'authentication failure'", timeout=60)
      machine.sleep(5)
      machine.screenshot("wrong-password")
      machine.send_chars("forest\n")
      machine.wait_until_succeeds("journalctl -b | grep -q 'sddm:session): session opened for user tester'", timeout=60)
    '';
  };
}

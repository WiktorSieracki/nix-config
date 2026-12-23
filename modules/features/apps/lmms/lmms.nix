{
  # LMMS — free digital audio workstation (https://lmms.io/).
  flake.modules.homeManager.lmms = {pkgs, ...}: let
    # The bundled demo projects (and many community ones) use the SWH LADSPA
    # effects (fastLookaheadLimiter, retroFlange, lowpass_iir, …). nixpkgs'
    # lmms only finds its own plugins, so point LADSPA_PATH at swh-plugins.
    lmms = pkgs.symlinkJoin {
      name = "lmms-with-ladspa";
      paths = [pkgs.lmms];
      nativeBuildInputs = [pkgs.makeWrapper];
      postBuild = ''
        rm $out/bin/lmms
        makeWrapper ${pkgs.lmms}/bin/lmms $out/bin/lmms \
          --prefix LADSPA_PATH : ${pkgs.ladspaPlugins}/lib/ladspa
      '';
    };
  in {
    home.packages = [lmms];
  };

  flake.featureMeta.lmms = {
    requires = ["desktop"];
    kind = "gui";
    provides.userBins = ["lmms"];
  };

  flake.featureTests.lmms = {
    # The wrapper must expose the SWH LADSPA effects the demo projects need.
    testScript = ''
      machine.fail("command -v lmms")  # probe
      machine.succeed("false")
      wrapper = machine.succeed("readlink -f /etc/profiles/per-user/tester/bin/lmms").strip()
      ladspa = machine.succeed(
          f"grep -o '/nix/store/[^ :\"]*swh-plugins[^ :\"]*/lib/ladspa' {wrapper} | head -1"
      ).strip()
      machine.succeed(f"test -f {ladspa}/fast_lookahead_limiter_1913.so")
      machine.succeed(f"test -f {ladspa}/retro_flange_1208.so")
    '';
  };
}

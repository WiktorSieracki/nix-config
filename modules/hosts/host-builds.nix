{
  lib,
  config,
  ...
}: {
  # checks.system-<host> — the whole system of every real host, built. A host can
  # evaluate and still fail at `nh os switch`; this finds it before the merge.
  #
  # The result is only a size report, never the system: it fits in the 5 GB cache,
  # and CI sees from it that this exact system was already built. So a change that
  # does not touch a host does not build it again.
  config.perSystem = {pkgs, ...}: {
    checks =
      lib.mapAttrs' (
        host: _: let
          system = config.flake.nixosConfigurations.${host}.extendModules {
            # Otherwise every commit would be a different system.
            modules = [{system.configurationRevision = lib.mkForce null;}];
          };
        in
          lib.nameValuePair "system-${host}" (pkgs.runCommand "system-${host}-size" {
              toplevel = system.config.system.build.toplevel;
              # Fetching tens of GiB onto another builder would gain nothing.
              preferLocalBuild = true;
            } ''
              test -x "$toplevel/init"
              # The sandbox contains exactly the closure of $toplevel (and stdenv).
              # `<bytes> <name>` per store path, biggest first. Names go in without
              # the hash, or the report would drag the whole system into the cache.
              du --summarize --apparent-size --block-size=1 /nix/store/*-* 2>/dev/null |
                sed -E 's|/nix/store/[a-z0-9]{32}-||' | sort -rn > "$out"
              test -s "$out"
            '')
      )
      config.flake.hostSpecs;
  };
}

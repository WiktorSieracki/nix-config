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
  #
  # `budgets` (GiB): a profile above its budget is red, with the numbers.
  options.flake.budgets = lib.mkOption {
    type = lib.types.attrsOf lib.types.float;
    default = {};
    description = "The most a host's system may weigh, in GiB: { <host> = 2.5; }. Checked by checks.system-<host>.";
  };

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
              ${lib.optionalString (config.flake.budgets ? ${host}) ''
                awk -v budget=${toString config.flake.budgets.${host}} '
                  NR <= 15 { printf "%6.0f MiB  %s\n", $1 / 2^20, $2 }
                  { total += $1 }
                  END {
                    printf "${host}: %.2f GiB, budget %.2f GiB\n", total / 2^30, budget
                    if (total > budget * 2^30) { print "OVER BUDGET: remove something, or raise flake.budgets.${host} on purpose"; exit 1 }
                  }' "$out"
              ''}
            '')
      )
      config.flake.hostSpecs;
  };
}

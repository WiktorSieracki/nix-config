{
  lib,
  config,
  ...
}: {
  # Programs we compile ourselves, so no public cache has them. CI and
  # `cache-push` upload these to our own cache and nothing else. That cache is
  # public: whatever is in it, we redistribute. Hence the rule below, which a
  # package has to pass; "no license stated" is not "free".
  options.flake.cachePackages = lib.mkOption {
    type = lib.types.lazyAttrsOf (lib.types.functionTo lib.types.package);
    default = {};
    description = "Own compiled packages to upload to the binary cache: { <name> = pkgs: package; }.";
  };

  config.perSystem = {pkgs, ...}: let
    isFree = package: let
      licenses = lib.toList (package.meta.license or []);
    in
      licenses != [] && lib.all (l: l.free or false) licenses;
    packages = lib.mapAttrs (_: package: package pkgs) config.flake.cachePackages;
    rejected = lib.attrNames (lib.filterAttrs (_: p: !(isFree p)) packages);
  in {
    legacyPackages.cachePackages =
      lib.throwIf (rejected != [])
      "cachePackages without a free meta.license may not go to the public cache: ${lib.concatStringsSep ", " rejected}"
      packages;

    # The rule itself, on packages whose answer is known.
    checks.cache-packages =
      assert isFree pkgs.hello;
      assert !(isFree pkgs.discord);
      assert !(isFree (pkgs.writeShellScriptBin "no-license" ""));
        pkgs.writeText "cache-packages-ok" (lib.concatStringsSep "\n"
          (map lib.getName (lib.attrValues (lib.throwIf (rejected != []) "not free: ${toString rejected}" packages))));
  };
}

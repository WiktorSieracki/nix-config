{
  # The ordinary command line tools that scripts and agents expect to find. In
  # `@base`, so a command that works on one host works on the next. Compilers and
  # media tools stay out on purpose (notes.md).
  flake.modules.nixos.cli-tools = {pkgs, ...}: {
    environment.systemPackages = with pkgs; [
      bc
      fd
      file
      jq
      lsof
      ripgrep
      sqlite
      tmux
      unzip
    ];
  };

  flake.featureMeta.cli-tools = {
    kind = "cli";
    provides.systemBins = ["bc" "fd" "file" "jq" "lsof" "rg" "sqlite3" "tmux" "unzip"];
  };

  # feature test: fully covered by `provides`.
  flake.featureTests.cli-tools = {};
}

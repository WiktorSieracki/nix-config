{
  description = "LaTeX document";

  inputs.nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";

  outputs = {nixpkgs, ...}: let
    pkgs = nixpkgs.legacyPackages.x86_64-linux;
    # A small TeX Live plus what this document needs. A missing `foo.sty` is
    # usually the package `foo`; `texliveFull` has everything (5 GiB).
    tex = pkgs.texliveMedium.withPackages (ps: [ps.biber ps.biblatex]);
  in {
    devShells.x86_64-linux.default = pkgs.mkShell {packages = [tex];};
  };
}

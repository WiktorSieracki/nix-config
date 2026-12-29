{
  description = "Java project";

  inputs.nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";

  outputs = {nixpkgs, ...}: let
    pkgs = nixpkgs.legacyPackages.x86_64-linux;
    jdk = pkgs.zulu25;
  in {
    devShells.x86_64-linux.default = pkgs.mkShell {
      packages = [jdk pkgs.gradle_9];
      JAVA_HOME = jdk;
    };
  };
}

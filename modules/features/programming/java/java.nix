{
  flake.modules.nixos.java = {
    pkgs,
    lib,
    onDemand,
    ...
  }: let
    toolchain = onDemand "java" (pkgs.symlinkJoin {
      name = "java-toolchain";
      paths = [pkgs.zulu25 pkgs.gradle_9];
    });
  in {
    environment = {
      systemPackages = [toolchain];
      # On demand there is no JDK to point at; tools fall back to `java` on PATH.
      sessionVariables = lib.mkIf (!(toolchain ? onDemand)) {
        JAVA_HOME = "${pkgs.zulu25}";
      };
    };
  };

  # Pure system feature: zulu25 JDK + gradle on PATH, no user config.
  flake.featureMeta.java = {
    requires = [];
    kind = "cli";
    provides.systemBins = ["java" "gradle"];
    onDemand.commands = ["javac" "jar" "javadoc" "javap" "jshell" "keytool" "jps" "jstack" "jcmd"];
  };

  # feature test: `provides` covers PATH; the version calls are the smoke that a
  # toolchain actually runs (a broken JDK is on PATH but won't start).
  flake.featureTests.java = {
    testScript = ''
      machine.succeed("java -version")
      machine.succeed("gradle --version")
    '';
  };
}

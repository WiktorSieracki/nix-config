{
  # Project tools belong to the project, in the version it needs:
  #   nix flake init -t github:WiktorSieracki/nix-config#latex && direnv allow
  flake.templates = {
    latex = {
      path = ../templates/latex;
      description = "LaTeX document with latexmk and biber";
    };
    java = {
      path = ../templates/java;
      description = "Java with a pinned JDK and Gradle";
    };
  };
}

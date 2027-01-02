{lib, ...}: {
  # Not a feature, like `agentSkillsLib`: Python code that turns an executable
  # into the name a person knows, for every feature that talks about programs.
  options.flake.programNames = lib.mkOption {
    type = lib.types.path;
    description = "The module program_names.py; put it next to the script that imports it.";
  };

  config.flake.programNames = ./program_names.py;
}

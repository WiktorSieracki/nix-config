{lib, ...}: let
  odf = "application/vnd.oasis.opendocument";
  ooxml = "application/vnd.openxmlformats-officedocument";

  # Module of LibreOffice → its launcher entry. `mimeTypes` are the formats
  # people actually send; LibreOffice opens more from its own dialog.
  modules = {
    writer = {
      genericName = "Word Processor";
      categories = ["Office" "WordProcessor"];
      mimeTypes = ["${odf}.text" "${odf}.text-template" "application/msword" "${ooxml}.wordprocessingml.document" "${ooxml}.wordprocessingml.template" "application/rtf"];
    };
    calc = {
      genericName = "Spreadsheet";
      categories = ["Office" "Spreadsheet"];
      mimeTypes = ["${odf}.spreadsheet" "${odf}.spreadsheet-template" "application/vnd.ms-excel" "${ooxml}.spreadsheetml.sheet" "${ooxml}.spreadsheetml.template" "text/csv"];
    };
    impress = {
      genericName = "Presentation";
      categories = ["Office" "Presentation"];
      mimeTypes = ["${odf}.presentation" "${odf}.presentation-template" "application/vnd.ms-powerpoint" "${ooxml}.presentationml.presentation" "${ooxml}.presentationml.slideshow"];
    };
    draw = {
      genericName = "Drawing Program";
      categories = ["Office" "Graphics"];
      mimeTypes = ["${odf}.graphics" "application/vnd.visio"];
    };
    base = {
      genericName = "Database Development";
      categories = ["Office" "Database"];
      mimeTypes = ["${odf}.base"];
    };
    math = {
      genericName = "Formula Editor";
      categories = ["Office" "Math"];
      mimeTypes = ["${odf}.formula"];
    };
  };
in {
  # LibreOffice, for every account of the machine.
  flake.modules.nixos.office = {
    pkgs,
    onDemand,
    ...
  }: {
    environment.systemPackages = [(onDemand "office" pkgs.libreoffice-stable)];
  };

  flake.featureMeta.office = {
    requires = ["desktop"];
    kind = "gui";
    provides.systemBins = ["libreoffice" "soffice"];
    # Named like the package's own entries, so file associations stay valid
    # whichever of the two is installed.
    onDemand.entries =
      [
        {
          name = "startcenter";
          icon = "libreoffice-startcenter";
          desktopName = "LibreOffice";
          genericName = "Office";
          categories = ["Office"];
          startupWMClass = "libreoffice-startcenter";
        }
      ]
      ++ map (name:
        modules.${name}
        // {
          inherit name;
          icon = "libreoffice-${name}";
          desktopName = "LibreOffice ${lib.toSentenceCase name}";
          exec = "libreoffice --${name} %U";
          startupWMClass = "libreoffice-${name}";
        }) (builtins.attrNames modules);
  };

  # The names the on-demand entries copy must keep existing upstream.
  flake.featureTests.office.testScript = ''
    for name in ["startcenter", "writer", "calc", "impress", "draw", "base", "math"]:
        machine.succeed(f"test -e /run/current-system/sw/share/applications/{name}.desktop")
  '';
}

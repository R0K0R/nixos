{ config, lib, pkgs, ... }:

let
  cfg = config.my.firefox;
in
{
  options.my.firefox = {
    enable = lib.mkEnableOption "Firefox";

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.firefox-bin;
      defaultText = lib.literalExpression "pkgs.firefox-bin";
      description = ''
        Defaults to the Mozilla binary build rather than the source build: on a
        tuned host the source build is a multi-hour compile for no runtime gain
        this config cares about.
      '';
    };

    defaultHandler = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Open links, web pages and PDFs with Firefox unless the user chose
        something else. Without a default the first app by file name wins:
        com.google.Chrome.desktop for links, Rnote for PDFs. System-wide
        rather than in a home, because ~/.config/mimeapps.list must stay
        writable (Claude Code registers its login links there at run time).
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    xdg.mime = lib.mkIf cfg.defaultHandler {
      defaultApplications = lib.genAttrs [
        "text/html"
        "application/xhtml+xml"
        "x-scheme-handler/http"
        "x-scheme-handler/https"
        "x-scheme-handler/about"
        "x-scheme-handler/unknown"
        "application/pdf"
      ] (_: "firefox.desktop");
      # firefox.desktop does not claim PDFs, though it opens them.
      addedAssociations."application/pdf" = "firefox.desktop";
    };
    my.state.user.state.directories = [
      ".mozilla/firefox" # profiles: bookmarks, logins, extensions, history
    ];
    programs.firefox = {
      enable = true;
      inherit (cfg) package;
    };
  };
}

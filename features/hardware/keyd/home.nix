/*
  The user's half of my.keyd: their own key layout, in keyd's terms. The system
  half (./nixos.nix) loads it whenever this user's session is in front, on hosts
  with my.keyd.enable; elsewhere the file is inert. No system rebuild: a home
  switch is enough.
*/
{ config, lib, ... }:

let
  cfg = config.my.keyd;
in
{
  options.my.keyd.settings = lib.mkOption {
    type = with lib.types; attrsOf (attrsOf (either str int));
    default = { };
    example = lib.literalExpression ''
      {
        main = {
          capslock = "overload(control, esc)";
          rightalt = "layer(nav)";
        };
        nav.h = "left";
      }
    '';
    description = ''
      keyd sections and their keys, as in keyd(1), for this user's sessions.
      Not `ids`: which keyboards is the system's business. command() runs as
      this user, in their session, not as root. A layout keyd does not accept
      is ignored; journalctl -u keyd-layout says why.
    '';
  };

  config = lib.mkIf (cfg.settings != { }) {
    xdg.configFile."keyd/layout.json".text = builtins.toJSON cfg.settings;
  };
}

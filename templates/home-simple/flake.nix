# You normally never touch this file: your settings are in home.nix.
{
  description = "Home configuration";

  # The machine's own configuration. Programs come from its package set.
  inputs.system.url = "github:R0K0R/nixos";

  outputs =
    { system, ... }:
    let
      username = "CHANGEME";
      host = "CHANGEME";
    in
    {
      homeConfigurations."${username}@${host}" = system.homeLib.${host}.mkHome {
        inherit username;
        modules = [ ./home.nix ];
      };
    };
}

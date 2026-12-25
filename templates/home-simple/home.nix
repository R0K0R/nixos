/*
  Your home. Edit this file, then run:  hm-switch

  Programs:  https://search.nixos.org/packages
  Settings:  https://home-manager-options.extranix.com
  Undo:      home-manager generations, then run <path>/activate of an older one
*/
{ pkgs, ... }:

{
  # Programs only you get. For example: [ pkgs.htop pkgs.ripgrep ]
  home.packages = [ ];

  programs.bash = {
    enable = true;
    historyControl = [ "ignoredups" "ignorespace" ];
    shellAliases = {
      ll = "ls -lh";
      la = "ls -lAh";
    };
  };

  programs.git = {
    enable = true;
    # settings.user.name = "Your Name";
    # settings.user.email = "you@example.com";
  };
}

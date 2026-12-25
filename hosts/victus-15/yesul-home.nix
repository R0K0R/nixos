/*
  yesul's home: a small one, kept here because they have no home repo.
  Integrated (homeActivation = "system"), so every system switch activates it.
  A home repo of their own later: homeActivation = "standalone" in
  registry/users/yesul.nix, and this file goes.
*/
{
  home-manager.users.yesul = {
    programs.bash = {
      enable = true;
      historyControl = [ "ignoredups" "ignorespace" ];
      shellAliases = {
        ll = "ls -lh";
        la = "ls -lAh";
      };
    };
    # No identity set: git asks for one at the first commit.
    programs.git.enable = true;
  };
}

{
  uid = 1004;
  # sudo on victus-15 (r0k0r, 2026-12-25). The home is their own: a plain folder
  # (no git), ~/config/home, started from templates/home-simple; hm-switch.
  type = "admin";
  homeActivation = "standalone";
  overrides.grants = [ "sudo" "network" ];
  # Set on victus-15 with ~r0k0r/yesul-password.sh, then rebuild there (users
  # are declared: passwd does not last). Without the file the account exists
  # but is locked.
  passwordSecret =
    if builtins.pathExists ../../age/hashed-password-yesul.age then
      ../../age/hashed-password-yesul.age
    else
      null;
}

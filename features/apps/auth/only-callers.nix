/*
  Python lines for the top of a credential helper that runs through sudo as its own system user
  (features/apps/{auth,copykiller-login,kaistlib-login}): exit unless one of `users` called sudo.

  The sudo rules already give only these users the command without a password. This adds the other admins of a
  shared host (victus-15: benjamin, yesul), whose general sudo rule covers every command as every user. sudo
  sets SUDO_USER itself, whatever the caller's environment says.

  Not a wall against root: an admin who becomes root can read the decrypted secret, or set SUDO_USER by hand.
*/
{ lib }:
users: ''
  import os, sys
  if os.environ.get("SUDO_USER") not in ${builtins.toJSON users}:
      sys.exit("this login helper is only for: ${lib.concatStringsSep ", " users}")
''

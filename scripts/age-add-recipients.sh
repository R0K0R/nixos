#!/usr/bin/env bash
# Re-encrypt secrets to the recipients secrets.nix lists for them now (after adding a host there).
#   scripts/age-add-recipients.sh age/a.age [age/b.age ...]
# The plaintext only passes through a pipe from one age process to the next: never on screen, never on disk.
# Reading this host's identity needs root, so sudo asks for the password. Run it as yourself.
set -euo pipefail
cd "$(dirname "$0")/.."
id=/etc/agenix/identity-ed25519
age=$(command -v age || echo "$(nix build --no-link --print-out-paths nixpkgs#age)/bin/age")
sudo -v
for f in "$@"; do
  mapfile -t keys < <(nix eval --json -f secrets.nix "\"$f\".publicKeys" | jq -r '.[]')
  [ ${#keys[@]} -gt 0 ] || { echo "$f: no recipients in secrets.nix" >&2; exit 1; }
  args=(); for k in "${keys[@]}"; do args+=(-r "$k"); done
  new=$(mktemp "$f.XXXXXX"); trap 'rm -f "$new"' EXIT
  sudo "$age" -d -i "$id" "$f" | "$age" "${args[@]}" -o "$new"
  # same content? compared as hashes, inside pipes
  a=$(sudo "$age" -d -i "$id" "$f" | sha256sum); b=$(sudo "$age" -d -i "$id" "$new" | sha256sum)
  [ "$a" = "$b" ] || { echo "$f: the new file does not decrypt to the same content; left as it was" >&2; exit 1; }
  chmod 644 "$new"; mv -f "$new" "$f"; trap - EXIT # -f: some files are root's, and mv would stop to ask
  echo "$f: ${#keys[@]} recipients"
done

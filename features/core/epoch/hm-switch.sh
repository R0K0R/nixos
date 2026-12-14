# hm-switch [--update] [--force] [--repo DIR] [--on PEER | --local] [--eval-on PEER]
#           [-b EXT] [-- home-manager switch args...]
#
# `home-manager switch` of a home repo built on this system flake's homeLib
# (default ~/config/home, configuration "$USER@<host>"), with two additions.
#
# 1. THE EPOCH QUESTION, asked first when my.epoch is on: was the system
#    revision this home is locked to deployed HERE, with the epoch the machine
#    is running now? If not, the home would be built against a different
#    system surface (graphics driver, PAM modules, ...) than the one it will
#    run on. ADVISORY BY DESIGN: --force, or `home-manager switch` run
#    directly, skips it; the enforcing half is system-side (session-epoch-check
#    at login). With my.epoch off there is nothing to compare, and hm-switch
#    says so and goes on.
#
# 2. WHERE IT BUILDS, the variations the system's nixos-rebuild-<peer> /
#    -local wrappers have:
#      --on PEER       only PEER builds (max-jobs 0 here)
#      --local         no remote builders
#      --eval-on PEER  evaluate on PEER (copy the repo there, `nix eval` the
#                      activationPackage's .drvPath, copy back the .drv files
#                      this store lacks), then build as above
#    Pinning builders is a trusted-user setting, and people are untrusted on
#    the shared daemon, so HOW depends on the host:
#      class daemon    (features/nix/class-daemons) the user's class has a
#                      socket per variant; picking the variant is picking the
#                      socket (NIX_REMOTE), no trust needed. Evaluation goes
#                      through the same socket, so an import-from-derivation
#                      build is pinned too.
#      sudo            otherwise, for a user with the registry's sudo grant:
#                      evaluation stays the user's, only the BUILD of the
#                      finished .drv runs as root with the wrappers' options
#                      (never evaluating a user repo as root: its lock may
#                      name root-only paths, which would land in the store).
#      neither         the shared daemon ignores the pin; hm-switch says so and
#                      builds with the system's builders.
#    Activation always runs as the user: the activationPackage's ./activate,
#    exactly as home-manager runs it (profile link first when the generation
#    has a gen-version file).
#
# The variations only build and activate; extra home-manager arguments (after
# --) are for the plain path. -b EXT works for both.

usage() {
  cat <<'EOF'
usage: hm-switch [--update] [--force] [--repo DIR] [--on PEER | --local]
                 [--eval-on PEER] [-b EXT] [-- home-manager switch args...]

  --update        relock the repo's `system` input to the newest revision
                  deployed on this machine with the current epoch, then switch
                  (needs my.epoch)
  --force         switch even if the locked system revision's epoch is unknown
                  or different (you get a home built for another system surface)
  --repo DIR      the home repo (default: $HM_REPO or ~/config/home)
  --on PEER       build on PEER only
  --local         build without remote builders
  --eval-on PEER  evaluate on PEER, copy the derivations back, build as chosen
  -b EXT          back up files in the way with this extension
EOF
  if [ -n "$HM_PEERS" ]; then printf '\npeers: %s\n' "$HM_PEERS"; fi
}

update=0 force=0 repo="${HM_REPO:-$HOME/config/home}"
build=system peer='' evalon='' backup=''
while [ $# -gt 0 ]; do
  case $1 in
    --update) update=1 ;;
    --force) force=1 ;;
    --repo) [ $# -ge 2 ] || { usage >&2; exit 2; }; repo=$2; shift ;;
    --on) [ $# -ge 2 ] || { usage >&2; exit 2; }; [ "$build" = system ] || { echo "hm-switch: --on and --local exclude each other" >&2; exit 2; }; build=peer peer=$2; shift ;;
    --local) [ "$build" = system ] || { echo "hm-switch: --on and --local exclude each other" >&2; exit 2; }; build=local ;;
    --eval-on) [ $# -ge 2 ] || { usage >&2; exit 2; }; evalon=$2; shift ;;
    -b) [ $# -ge 2 ] || { usage >&2; exit 2; }; backup=$2; shift ;;
    -h | --help) usage; exit 0 ;;
    --) shift; break ;;
    *) usage >&2; exit 2 ;;
  esac
  shift
done

die() { printf 'hm-switch: %s\n' "$*" >&2; exit 1; }
note() { printf 'hm-switch: %s\n' "$*" >&2; }
is_peer() { case " $HM_PEERS " in *" $1 "*) return 0 ;; esac; return 1; }

# epoch_of_rev REV: the history's record first; else this user's cache of
# earlier evaluations; else EVALUATE that commit of the system flake. The
# history only learns revisions that nixos-rebuild deployed, but a commit that
# changes nothing a home sees (a fork fix, a cache relock) is never deployed,
# and both --update and the plain check then refused it until someone appended
# a record by hand with sudo (twice on 2026-11-27). Evaluating the committed
# tree is what the switch would compute, so the answer is the same one.
# Here and not in epoch-lib.sh: that is also sourced as root by the PAM
# banner, which must never evaluate a repo.
epoch_of_rev() {
  local e cache
  e=$(history_epoch_of_rev "$1")
  if [ -n "$e" ]; then printf '%s\n' "$e"; return 0; fi
  cache=$(hm_switch_state)/evaluated-epochs
  e=$(grep -F "$1 " "$cache" 2>/dev/null | tail -n 1 | cut -d' ' -f2 | tr -cd 'a-z0-9')
  if [ -n "$e" ]; then printf '%s\n' "$e"; return 0; fi
  git -C "$HM_SYSTEM_FLAKE" cat-file -e "$1^{commit}" 2>/dev/null || return 0
  note "system revision ${1:0:12} is not in the epoch history: evaluating its epoch (about a minute)"
  e=$("$HM_NIX" eval --raw "git+file://$HM_SYSTEM_FLAKE?rev=$1#nixosConfigurations.\"$host\".config.system.build.epoch" 2>/dev/null | tr -cd 'a-z0-9')
  [ -n "$e" ] || return 0
  mkdir -p "$(dirname "$cache")" && printf '%s %s\n' "$1" "$e" >>"$cache"
  printf '%s\n' "$e"
}

# newer_head_of_epoch EPOCH BASE: the system flake's HEAD, when it is pushed
# (the home locks `system` from its github remote, which cannot fetch a local
# commit), not behind BASE (never relock backwards), and evaluates to EPOCH.
newer_head_of_epoch() {
  local h
  h=$(git -C "$HM_SYSTEM_FLAKE" rev-parse --verify -q HEAD 2>/dev/null) || return 0
  [ "$h" != "$2" ] || return 0
  [ -n "$(git -C "$HM_SYSTEM_FLAKE" branch -r --contains "$h" 2>/dev/null)" ] || return 0
  if [ -n "$2" ] && ! git -C "$HM_SYSTEM_FLAKE" merge-base --is-ancestor "$2" "$h" 2>/dev/null; then return 0; fi
  [ "$(epoch_of_rev "$h")" = "$1" ] && printf '%s\n' "$h"
  return 0
}

if [ "$build" = peer ] && ! is_peer "$peer"; then die "--on $peer: not a peer of this host (peers: ${HM_PEERS:-none})"; fi
if [ -n "$evalon" ] && ! is_peer "$evalon"; then die "--eval-on $evalon: not a peer of this host (peers: ${HM_PEERS:-none})"; fi
if { [ "$build" != system ] || [ -n "$evalon" ]; } && [ $# -gt 0 ]; then
  die "extra home-manager arguments ($*) only go with the plain path, not --on/--local/--eval-on"
fi

host=$(system_host)
[ -n "$host" ] || host=$(cat /proc/sys/kernel/hostname)
name="$USER@$host"
lock=$repo/flake.lock
[ -r "$lock" ] || die "no flake.lock in $repo"

# --- 1. the epoch check (advisory) --------------------------------------
cur=$(system_epoch)
rev=
if [ -z "$cur" ]; then
  [ "$update" = 1 ] && die "--update relocks to a revision recorded in the epoch history, and my.epoch is off on $host"
  note "my.epoch is off on $host: the lock is not checked against the running system"
else
  node=$(lock_system_node "$lock")
  [ -n "$node" ] || die "$lock has no plain 'system' input (missing, or a follows)"

  if [ "$update" = 1 ]; then
    target=$(newest_rev_of_epoch "$cur")
    head=$(newer_head_of_epoch "$cur" "$target")
    if [ -n "$head" ]; then
      note "the system flake's HEAD ${head:0:12} is newer than the newest recorded revision${target:+ ${target:0:12}} and has the running epoch: using it"
      target=$head
    fi
    if [ -z "$target" ]; then
      r=$(system_rev)
      case $r in
        "" | *-dirty)
          die "no clean revision with epoch $cur is recorded on this machine.
The running system was deployed from ${r:-an unknown revision} (an uncommitted tree?).
Ask the admin to commit, push and redeploy -- or use --force at your own risk." ;;
      esac
      target=$r
    fi
    # Rebuild the input's URL around the new rev from the lock's own `original`,
    # so a github input stays github and a git+file checkout stays local.
    url=$(jq -r --arg n "$node" --arg rev "$target" '
      .nodes[$n].original as $o
      | if $o.type == "github" then "github:\($o.owner)/\($o.repo)/\($rev)"
        elif $o.type == "gitlab" then "gitlab:\($o.owner)/\($o.repo)/\($rev)"
        elif $o.type == "git" then "git+\($o.url)?rev=\($rev)"
        else empty end' "$lock")
    [ -n "$url" ] || die "cannot pin the 'system' input to a revision: its type is $(jq -r --arg n "$node" '.nodes[$n].original.type' "$lock"). Point system.url at github: or git+file: instead."
    printf 'hm-switch: relocking system -> %s (epoch %s)\n' "$target" "$cur"
    (cd "$repo" && nix flake lock --override-input system "$url") || die "relock failed"
  fi

  rev=$(lock_system_rev "$lock")
  [ -n "$rev" ] || die "the locked 'system' input has no rev (a path: input?); cannot look up its epoch"
  locked_epoch=$(epoch_of_rev "$rev")

  if [ "$locked_epoch" != "$cur" ] && [ "$force" != 1 ]; then
    if [ -z "$locked_epoch" ]; then
      why="system revision $rev (locked in $lock) was never deployed on $host,
and evaluating its epoch failed (a commit not in $HM_SYSTEM_FLAKE, or an
evaluation error -- try: nix eval --raw 'git+file://$HM_SYSTEM_FLAKE?rev=$rev#nixosConfigurations.\"$host\".config.system.build.epoch')."
    else
      why="system revision $rev (locked in $lock) has epoch $locked_epoch,
but $host is running epoch $cur."
    fi
    newest=$(newest_rev_of_epoch "$cur")
    cat >&2 <<EOF
hm-switch: refusing to switch.
$why
A home built against it may load system code (graphics driver, PAM modules,
locale archive) that does not match the running system.

Fix: hm-switch --update${newest:+   (relocks system to $newest)}
     or hm-switch --force to switch anyway.
EOF
    exit 1
  fi
fi

# --- 2. where it builds ---------------------------------------------------
# Sets: route (class | sudo | system), buildopts, and NIX_REMOTE for a class
# daemon. A class socket counts only if it is WRITABLE: right after the switch
# that made the user a member of nix-class-<class>, a running session does not
# have the group yet.
usable() { [ -S "$1" ] && [ -w "$1" ]; }
route=system
buildopts=()
cdir=$(hm_class_dir "$USER") || cdir=
if [ -n "$cdir" ] && ! usable "$cdir/default"; then
  note "your class daemon ($cdir/default) is not usable from this session (log in again after the switch that added you to its group); falling back"
  cdir=
fi
use_class() { route=class; export NIX_REMOTE="unix://$cdir/$1"; }

case $build in
  system)
    [ -n "$cdir" ] && use_class default
    ;;
  peer)
    if [ -n "$cdir" ] && usable "$cdir/$peer"; then
      use_class "$peer"
    elif [ -n "$cdir" ]; then
      die "$peer is not a builder of your class on $host (sockets: $(cd "$cdir" && echo *))"
    elif hm_sudo_user "$USER" && hm_pin "$peer"; then
      route=sudo
      # shellcheck disable=SC2154 # pin_* are set by hm_pin (generated)
      buildopts=(--option max-jobs 0 --option builders "$pin_builders" --option substituters "$pin_substituters")
    else
      note "no class daemon and no sudo grant: the shared daemon ignores a pinned builder from an untrusted user -- building with the system's builders"
    fi
    ;;
  local)
    if [ -n "$cdir" ] && usable "$cdir/local"; then
      use_class local
    elif [ -n "$cdir" ]; then
      use_class default
      buildopts=(--option builders "")
      [ "$HM_HOST_MAX_JOBS" = 0 ] && note "your class has no local variant and $host builds nothing locally (max-jobs = 0): only what substitutes will succeed"
    elif hm_sudo_user "$USER" && [ -n "$HM_LOCAL_JOBS" ]; then
      route=sudo
      buildopts=(--option builders "" --option max-jobs "$HM_LOCAL_JOBS" --option cores "$HM_LOCAL_CORES" --option substituters "$HM_LOCAL_SUBST")
    else
      # An empty builders list is the one builder setting an untrusted client may pass.
      buildopts=(--option builders "")
      note "untrusted on the shared daemon: remote builders off, but max-jobs stays the host's ($HM_HOST_MAX_JOBS)"
    fi
    ;;
esac

attr="homeConfigurations.\"$name\".activationPackage"

# Evaluate on a peer: the same steps and the same reasons as the system's
# remoteEval (features/nix/remote-builder/wrappers.nix), as the user. Prints
# the .drv path; returns 2 when the peer cannot be used (caller evaluates here).
remote_eval() {
  local p=$1 ruser="${HM_SWITCH_REMOTE_USER:-$USER}" store src drv list missing tmp
  store="ssh-ng://$ruser@$p"
  ssh -o BatchMode=yes -o ConnectTimeout=5 "$ruser@$p" true 2>/dev/null || { note "$p is unreachable as $ruser"; return 2; }
  note "copying $repo to $p"
  src=$(nix flake archive --json --to "$store" "$repo" | jq -r .path) && [ -n "$src" ] \
    || { note "nix flake archive to $p failed"; return 2; }
  note "evaluating on $p"
  eval_cmd="nix eval --raw '$src#$attr.drvPath'"
  if [ -t 0 ] && [ -t 2 ]; then
    tmp=$(ssh -o BatchMode=yes "$ruser@$p" mktemp) || { note "mktemp on $p failed"; return 2; }
    ssh -qtt -o BatchMode=yes "$ruser@$p" "$eval_cmd > $tmp" >&2 \
      || { ssh -o BatchMode=yes "$ruser@$p" rm -f "$tmp"; note "evaluation failed on $p (see above)"; return 1; }
    drv=$(ssh -o BatchMode=yes "$ruser@$p" "cat $tmp; rm -f $tmp")
  else
    drv=$(ssh -o BatchMode=yes "$ruser@$p" "$eval_cmd") || { note "evaluation failed on $p (see above)"; return 1; }
  fi
  case $drv in /nix/store/*.drv) ;; *) note "no .drv from $p: $drv"; return 1 ;; esac
  note "copying the derivations back"
  # Only what is missing, listed on the peer in one call (see wrappers.nix for
  # the measurements). As the user: .drv files are content-addressed, which a
  # daemon accepts from untrusted clients without signatures.
  list=$(ssh -o BatchMode=yes "$ruser@$p" nix-store -qR "'$drv'") || { note "listing the derivations on $p failed"; return 2; }
  missing=$(printf '%s\n' "$list" | while read -r d; do [ -e "$d" ] || printf '%s\n' "$d"; done)
  if [ -n "$missing" ]; then
    printf '%s\n' "$missing" | nix copy --no-recursive --from "$store" --stdin \
      || { note "copying the derivations back from $p failed"; return 2; }
  fi
  printf '%s\n' "$drv"
}

switch_plain() {
  printf 'hm-switch: %s, system %s, epoch %s, %s\n' "$name" "${rev:-unchecked}" "${cur:-off}" \
    "$([ "$route" = class ] && echo "via $NIX_REMOTE" || echo "shared daemon")"
  local hmargs=()
  if [ -n "$backup" ]; then hmargs=(-b "$backup"); fi
  # stderr to the terminal (fd 3, see below) so the build inside draws nix's
  # progress bar instead of the full derivation list. home-manager writes its
  # activation messages to stdout, which is still logged; on a terminal, its
  # errors show there and not in last.log.
  home-manager switch "${hmargs[@]}" --flake "$repo#$name" "$@" 2>&"$buildfd"
}

switch_variant() {
  local drv out profiles s
  printf 'hm-switch: %s, system %s, epoch %s, build %s%s via %s%s\n' "$name" "${rev:-unchecked}" "${cur:-off}" \
    "$build" "${peer:+ ($peer)}" "$route" "${evalon:+, evaluated on $evalon}"
  if [ -n "$evalon" ]; then
    drv=$(remote_eval "$evalon")
    s=$?
    [ "$s" = 1 ] && return 1
    [ "$s" = 0 ] || { note "falling back to evaluating here"; drv=; }
  fi
  if [ -z "${drv:-}" ]; then
    drv=$(nix eval --raw "$repo#$attr.drvPath") || { note "evaluation failed"; return 1; }
  fi
  # Already built? Ask this store alone. `nix build` of a generation that is
  # already here still queries every substituter about each of the ~1600 CA
  # derivations before concluding there is nothing to do: 40 s against 5.8 s
  # for this local lookup, measured 2026-11-17 (and minutes when nothing is
  # cached). A miss, or anything odd, falls through to the normal build.
  out=$(nix realisation info --offline --option substituters "" "$drv^out" 2>/dev/null | tail -n1 | awk '{print $NF}')
  if [ -n "$out" ] && [ -x "$out/activate" ]; then
    note "already built: $out"
  elif [ "$route" = sudo ]; then
    note "building as root (sudo): pinning builders is a trusted-user setting"
    out=$(sudo -- "$HM_NIX" build --no-link --print-out-paths "$drv^out" "${buildopts[@]}" 2>&"$buildfd") || { note "build failed"; return 1; }
  else
    out=$(nix build --no-link --print-out-paths "$drv^out" "${buildopts[@]}" 2>&"$buildfd") || { note "build failed"; return 1; }
  fi
  out=$(printf '%s\n' "$out" | tail -n1)
  [ -x "$out/activate" ] || { note "no activate script in $out"; return 1; }
  # --local and no builder: the activation's installPackages runs
  # `nix-env -i <home-path>` as the user, and the user-environment it builds
  # is a builtin derivation, which only ever runs locally -- refused under
  # the daemon's max-jobs = 0 ("required (system, features): (builtin, [])",
  # 2026-12-15, yulee down). Its path depends on the current profile, so try
  # the install once: with a builder it just succeeds (the activation then
  # repeats it as a no-op); without, it fails with the profile untouched and
  # names the derivation, which root builds here like the generation above.
  if [ "$build" = local ] && [ "$route" = sudo ] && [ ! -e "$HOME/.nix-profile/manifest.json" ] \
     && [ -e "$out/home-path" ]; then
    envdrv=$(nix-env -i "$(readlink -f "$out/home-path")" ${HM_LOCAL_SUBST:+--option substituters "$HM_LOCAL_SUBST"} 2>&1 >/dev/null \
      | grep -o '/nix/store/[a-z0-9]*-user-environment\.drv' | head -n1)
    if [ -n "$envdrv" ]; then
      note "building the profile's $(basename "$envdrv") locally as root"
      sudo -- "$HM_NIX" build --no-link "$envdrv^*" "${buildopts[@]}" 2>&"$buildfd" \
        || { note "building the profile environment failed"; return 1; }
    fi
  fi
  # As home-manager's own switch: link the profile, then activate. A
  # generation without gen-version is a legacy one whose activation links the
  # profile itself.
  if [ -e "$out/gen-version" ]; then
    profiles=$(hm_profile_dir) || profiles=${XDG_STATE_HOME:-$HOME/.local/state}/nix/profiles
    mkdir -p "$profiles"
    nix-env --profile "$profiles/home-manager" --set "$out" || { note "setting the profile failed"; return 1; }
  fi
  if [ -n "$backup" ]; then export HOME_MANAGER_BACKUP_EXT="$backup"; fi
  "$out/activate" --driver-version 1
}

state=$(hm_switch_state)
mkdir -p "$state"
log=$state/last.log
# The tee below turns stderr into a pipe, and nix shows its progress bar only
# on a terminal: through the pipe it prints the full "these N derivations will
# be built" list instead (with CA derivations, an upper bound of thousands of
# lines) and no progress at all. Keep the terminal on fd 3 and give it to the
# build (switch_variant's nix build, switch_plain's home-manager), so the bar
# draws there; everything else is still logged. Not a terminal (a script, a
# cron job): fd 2, the log, as before.
exec 3>&2
if [ -t 3 ]; then buildfd=3; else buildfd=2; fi
if [ "$build" = system ] && [ -z "$evalon" ]; then
  switch_plain "$@" 2>&1 | tee "$log"
else
  switch_variant 2>&1 | tee "$log"
fi
status=${PIPESTATUS[0]}
if [ "$status" != 0 ]; then
  cp -f "$log" "$state/last-failed.log"
  printf 'hm-switch: switch failed (exit %s); log in %s\n' "$status" "$state/last-failed.log" >&2
  exit "$status"
fi
rm -f "$state/last-failed.log"

# The new generation should carry its epoch; say so if the repo does not
# include homeLib.<host>.epochModule, since rollback checks depend on it.
if [ -n "$cur" ]; then
  g=$(current_home_gen "$USER" "$HOME") || true
  if [ -n "$g" ] && [ -z "$(gen_epoch "$g")" ]; then
    echo "hm-switch: note: this generation records no epoch; add system.homeLib.$host.epochModule to your modules" >&2
  fi
fi

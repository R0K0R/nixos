/*
  Per-unit speaker calibration for the MAX98390 amps (speakerFix = "kernel").

  The amps' DSM protects each voice coil thermally by comparing its live DC
  resistance with a reference, DSM_TPROT_RECIP_RDC_ROOM. The patch's tuning
  blob ships that reference from a Google Redrix Chromebook (7.09 ohm woofers,
  6.39 ohm tweeters), and the blob rewrites it at every probe; this unit's
  woofers measure about 3.4 ohm (2026-12-10), so the protection judged them
  against someone else's speakers and would practically never act.

  Samsung's Windows does the same job at runtime: its Maxim service measures
  each amp's Rdc (getRdc), refuses implausible results, and persists them in
  the UEFI variable MaximRDC (GUID F4AEA3DA-0640-41E3-922F-AFCECB588349).
  This machine's Windows never ran that service, so there is no stored value
  to read (~/git_shit/dsm-extract/samsung/README.md). Here:

    speaker-calibrate      (the user) pink noise for a few seconds -- it
                           reaches woofers AND tweeters; a sine only reached
                           the band it was in -- and, while it plays,
                           `sudo max98390-cal calibrate`
    max98390-cal calibrate (root) the patch's dsm_calibrate on each amp, a
                           pair check (the two woofers, and the two tweeters,
                           must agree within 20 %, like the service's "Do not
                           Normal apply"), then the references saved
    max98390-cal apply     (root) the saved references written back: at boot,
                           and after every resume AFTER fixes.nix's rebind,
                           which reloads the blob and with it the Chromebook
                           reference

  Calibrate cold: the reference means "resistance at room temperature", so
  run it after the laptop has been quiet for a while, not after loud music.
*/
{ config, lib, pkgs, ... }:

let
  stateDir = "/var/lib/max98390-calibration";
  amps = "/sys/bus/i2c/devices/i2c-MAX98390:00-max98390-hda";

  cal = pkgs.writeShellApplication {
    name = "max98390-cal";
    runtimeInputs = [ pkgs.coreutils pkgs.gawk ];
    text = ''
      state=${stateDir}/ref_rdc
      amp() { echo "${amps}.$1"; }
      case "''${1:-}" in
        apply)
          [ -r "$state" ] || exit 0
          # each line: <amp index> <raw reference>
          while read -r i ref; do
            f="$(amp "$i")/dsm_ref_rdc"
            if [ -w "$f" ]; then echo "$ref" > "$f" || echo "amp $i: writing $ref failed" >&2; fi
          done < "$state"
          ;;
        calibrate)
          [ "$(id -u)" = 0 ] || { echo "max98390-cal calibrate: run as root" >&2; exit 1; }
          declare -A rdc ref
          for i in 0 1 2 3; do
            if ! echo 1 > "$(amp "$i")/dsm_calibrate"; then
              echo "amp $i: calibration failed (idle amp, or Rdc out of 2-16 ohm; see journalctl -k)" >&2
              exit 1
            fi
            rdc[$i]=$(cat "$(amp "$i")/dsm_rdc")
            ref[$i]=$(cat "$(amp "$i")/dsm_ref_rdc")
          done
          # Pairs: 0/1 and 2/3 are the same speaker type (woofers, tweeters).
          # Rejected: the amps already hold the new references, so put the
          # previously saved ones back (apply) instead of keeping them.
          for p in 01 23; do
            a=''${p:0:1} b=''${p:1:1}
            awk -v x="''${rdc[$a]}" -v y="''${rdc[$b]}" 'BEGIN { d = (x > y ? x - y : y - x) / (x > y ? x : y); exit !(d <= 0.20) }' \
              || { echo "amps $a/$b disagree: ''${rdc[$a]} vs ''${rdc[$b]} mohm -- not saved" >&2; exec "$0" apply; }
          done
          mkdir -p ${stateDir}
          tmp=$(mktemp ${stateDir}/.ref_rdc.XXXXXX)
          for i in 0 1 2 3; do echo "$i ''${ref[$i]}" >> "$tmp"; done
          mv "$tmp" "$state"
          for i in 0 1 2 3; do echo "amp $i: Rdc ''${rdc[$i]} mohm, reference ''${ref[$i]}"; done
          echo "saved to $state"
          ;;
        *) echo "usage: max98390-cal apply|calibrate" >&2; exit 2 ;;
      esac
    '';
  };

  calibrate = pkgs.writeShellApplication {
    name = "speaker-calibrate";
    runtimeInputs = [ pkgs.sox pkgs.coreutils ];
    text = ''
      echo "Calibrating the speakers: a few seconds of quiet noise. Unplug headphones;"
      echo "best with a cold laptop (no loud audio for the last 10 minutes)."
      play -q -n synth 6 pinknoise vol 0.3 >/dev/null 2>&1 &
      noise=$!
      sleep 2
      rc=0
      sudo ${cal}/bin/max98390-cal calibrate || rc=$?
      wait "$noise" || true
      exit "$rc"
    '';
  };
in
{
  config = lib.mkIf (config.my.samsung-galaxybook.enable && config.my.samsung-galaxybook.speakerFix == "kernel") {
    environment.systemPackages = [ cal calibrate ];

    my.state.system.state.directories = [ stateDir ];

    # At boot, once the amps exist (the driver is a module, bound after udev).
    systemd.services.max98390-calibration = {
      description = "Restore the MAX98390 speaker calibration";
      wantedBy = [ "multi-user.target" ];
      after = [ "systemd-modules-load.service" ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = pkgs.writeShellScript "max98390-cal-boot" ''
          for _ in $(seq 1 30); do
            [ -e ${amps}.3/dsm_ref_rdc ] && break
            sleep 1
          done
          exec ${cal}/bin/max98390-cal apply
        '';
      };
    };

    # After fixes.nix's rebind (mkAfter), which reloads the blob's reference.
    powerManagement.resumeCommands = lib.mkAfter ''
      ${cal}/bin/max98390-cal apply || true
    '';
  };
}

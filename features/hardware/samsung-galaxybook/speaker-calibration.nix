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

    max98390-autocalibrate (service) does it without the user, from whatever
                           is playing, as Samsung's Windows does: see its
                           comment below. speaker-calibrate is for redoing it
                           by hand

  By hand, calibrate cold: the reference means "resistance at room temperature", so
  run it after the laptop has been quiet for a while, not after loud music.
*/
{ config, lib, pkgs, ... }:

let
  stateDir = "/var/lib/max98390-calibration";
  amps = "/sys/bus/i2c/devices/i2c-MAX98390:00-max98390-hda";
  # Woofer DC resistance measured on this laptop (2026-12-10), in milliohm:
  # the "default" the first automatic calibration is checked against.
  wooferRdc = 3400;

  cal = pkgs.writeShellApplication {
    name = "max98390-cal";
    runtimeInputs = [ pkgs.coreutils pkgs.gawk ];
    text = ''
      dir=''${MAX98390_CAL_STATE:-${stateDir}}
      state=$dir/ref_rdc
      amp() { echo "''${MAX98390_CAL_AMPS:-${amps}}.$1"; }
      save() {   # stdin: the lines "<amp> <raw reference>"
        mkdir -p "$dir"
        tmp=$(mktemp "$dir/.ref_rdc.XXXXXX")
        cat > "$tmp"
        mv "$tmp" "$state"
      }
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
          declare -A rdc ref old
          for i in 0 1 2 3; do old[$i]=$(cat "$(amp "$i")/dsm_ref_rdc"); done
          # A failed or rejected run must not leave its references in the amps.
          restore() { for i in 0 1 2 3; do echo "''${old[$i]}" > "$(amp "$i")/dsm_ref_rdc" || true; done; }
          for i in 0 1 2 3; do
            if ! echo 1 > "$(amp "$i")/dsm_calibrate"; then
              echo "amp $i: calibration failed (idle amp, or Rdc out of 2-16 ohm; see journalctl -k)" >&2
              restore; exit 1
            fi
            rdc[$i]=$(cat "$(amp "$i")/dsm_rdc")
            ref[$i]=$(cat "$(amp "$i")/dsm_ref_rdc")
          done
          # Pairs: 0/1 and 2/3 are the same speaker type (woofers, tweeters).
          for p in 01 23; do
            a=''${p:0:1} b=''${p:1:1}
            awk -v x="''${rdc[$a]}" -v y="''${rdc[$b]}" 'BEGIN { d = (x > y ? x - y : y - x) / (x > y ? x : y); exit !(d <= 0.20) }' \
              || { echo "amps $a/$b disagree: ''${rdc[$a]} vs ''${rdc[$b]} mohm -- not saved" >&2; restore; exit 1; }
          done
          for i in 0 1 2 3; do echo "$i ''${ref[$i]}"; done | save
          cp "$state" "$dir/first_ref_rdc"
          for i in 0 1 2 3; do echo "amp $i: Rdc ''${rdc[$i]} mohm, reference ''${ref[$i]}"; done
          echo "saved to $state"
          ;;
        auto)
          # One pass of the service below. 12 samples, a second apart, all
          # while the amps are on; reading Rdc fails as soon as they go off.
          samples=""
          for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do
            line=""
            for i in 0 1 2 3; do
              v=$(cat "$(amp "$i")/dsm_rdc" 2>/dev/null) || exit 0
              line="$line $v"
            done
            samples="$samples$line"$'\n'
            sleep "''${MAX98390_CAL_STEP:-1}"
          done
          cur=""
          for i in 0 1 2 3; do cur="$cur $(cat "$(amp "$i")/dsm_ref_rdc")"; done
          first=$dir/first_ref_rdc
          [ -e "$first" ] || first=/dev/null
          saved=$state
          [ -e "$saved" ] || saved=/dev/null
          if new=$(printf '%s' "$samples" | awk -v cur="$cur" -v first="$first" -v saved="$saved" -v woofer=${toString wooferRdc} '
            function mohm(ref) { return 268435456 / ref * 937000 / 65536 }
            function no(why) { print why > "/dev/stderr"; bad = 1; exit 1 }
            BEGIN {
              while ((getline l < saved) > 0) { split(l, a, " "); s[a[1]] = a[2]; have = 1 }
              while ((getline l < first) > 0) { split(l, a, " "); f[a[1]] = a[2] }
              split(cur, c, " ")
            }
            { for (i = 0; i < 4; i++) { v = $(i + 1); sum[i] += v; if (NR == 1 || v < lo[i]) lo[i] = v; if (v > hi[i]) hi[i] = v } }
            END {
              if (bad) exit 1
              for (i = 0; i < 4; i++) {
                m[i] = sum[i] / NR
                if (m[i] < 2000 || m[i] > 16000) no("amp " i ": " m[i] " mohm is out of range")
                if (hi[i] > 1.2 * m[i] || lo[i] < 0.8 * m[i]) no("amp " i ": unstable, " lo[i] "-" hi[i] " mohm")
              }
              for (i = 0; i < 4; i += 2) if (m[i] > 1.2 * m[i+1] || m[i+1] > 1.2 * m[i]) no("amps " i "/" i+1 " disagree: " m[i] " vs " m[i+1] " mohm")
              for (i = 0; i < 4; i++) {
                out[i] = s[i]
                if (!have) {
                  # The first one. The reference itself coming back would be
                  # no measurement (the blob has 7.09 and 6.39 ohm).
                  d = m[i] / mohm(c[i + 1])
                  if (d > 0.98 && d < 1.02) no("amp " i ": reads back the reference, not a measurement")
                  if (i < 2 && (m[i] > 1.2 * woofer || m[i] < 0.8 * woofer)) no("amp " i ": " m[i] " mohm, expected about " woofer)
                  out[i] = int(268435456 * 937000 / 65536 / m[i]); changed = 1
                } else {
                  old = mohm(s[i])
                  if (m[i] < 0.8 * mohm(f[i] ? f[i] : s[i])) no("amp " i ": " m[i] " mohm is under 80 % of the first calibration")
                  # A warm coil reads higher, so only a lower value is news.
                  if (m[i] < 0.99 * old && m[i] >= 0.9 * old) { out[i] = int(268435456 * 937000 / 65536 / m[i]); changed = 1 }
                }
              }
              if (!changed) exit 1
              for (i = 0; i < 4; i++) print i, out[i]
            }'); then
            echo "$new" | save
            [ -e "$dir/first_ref_rdc" ] || cp "$state" "$dir/first_ref_rdc"
            "$0" apply
            echo "new references: $(echo "$new" | awk '{ printf "amp %s %.0f mohm  ", $1, 268435456 / $2 * 937000 / 65536 }')"
          fi
          ;;
        *) echo "usage: max98390-cal apply|calibrate|auto" >&2; exit 2 ;;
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

    /*
      Calibration without the user, the way Samsung's Windows does it (the
      "smartcal" thread of Maxim's MaximAudioService64.exe, disassembled
      2026-12-25). It does not wait for cold coils. About every 70 s, while
      something is playing, it takes 12 samples and drops anything unstable
      or outside 80-120 % of what it expects; after the first calibration it
      only accepts a LOWER resistance, at most 10 % lower. A warm coil always
      reads higher, so the value settles on the coolest moment by itself.

      Windows also skips while the amp chip is above 50 C. The patch does not
      export that temperature; the lower-only rule covers it here.
    */
    systemd.services.max98390-autocalibrate = {
      description = "Keep the MAX98390 speaker calibration current from normal playback";
      wantedBy = [ "multi-user.target" ];
      after = [ "max98390-calibration.service" ];
      serviceConfig = {
        Restart = "on-failure";
        RestartSec = 60;
      };
      path = [ pkgs.coreutils ];
      script = ''
        while :; do
          ${cal}/bin/max98390-cal auto || true
          sleep 70
        done
      '';
    };

    # After fixes.nix's rebind (mkAfter), which reloads the blob's reference.
    powerManagement.resumeCommands = lib.mkAfter ''
      ${cal}/bin/max98390-cal apply || true
    '';
  };
}

{ lib, ... }:

{
  /*
    Samsung Galaxy Book4 Pro 360 hardware enablement, in one place:

      fixes.nix     speakers (max98390-hda) + internal mic
      maxim-dsm.nix Samsung's speaker DSM on the audio DSP (off by default)
      webcam.nix    IPU6 + libcamera
      webcam-intel.nix  IPU6's own image processor with Samsung's tuning
      hardware.nix  kernel params, i915 selection, ACPI table overrides
      acpi/         the compiled ACPI overrides those tables reference

    `imports` cannot be gated, so each file gates its own config on
    my.samsung-galaxybook.enable.

    This is the most portable feature in the repo: between them these files
    reference exactly one external -- inputs.feat-samsung-galaxybook.fixes --
    plus the stock config.boot.kernelPackages. No dependency on any other
    feature, so the directory can be handed to another Galaxy Book owner as-is.
  */
  imports = [
    ./fixes.nix
    ./speaker-calibration.nix
    ./maxim-dsm.nix
    ./webcam.nix
    ./webcam-intel.nix
    ./hardware.nix
  ];

  options.my.samsung-galaxybook.speakerFix = lib.mkOption {
    type = lib.types.enum [ "kernel" "dkms" ];
    default = "kernel";
    description = ''
      How to drive the four MAX98390 speaker amps.

      "kernel" carries thesofproject/linux PR #5616 as a kernel patch. This is
      the whole fix: the alc269 quirk, serial-multi-instantiate enumeration and
      the exported regmap all land in tree alongside the driver.

      "dkms" is the out-of-tree module the upstream project ships, kept as a
      fallback for when a kernel bump breaks the patch.

      PREFER "kernel", and the reason is power. The DKMS module cannot provide
      the alc269 quirk, so no HDA component MASTER is ever created; the
      driver's component never completes and its playback hook is never
      called. It compensates by enabling the amps at probe -- leaving four
      class-D amps powered on permanently, whether or not anything is playing.
      In tree, the master binds, the hook fires, and the amps idle properly.
      The same missing quirk is why the ALC298 never gets its correct mixer
      levels, which is the other half of the thin sound.

      COSTS NOTHING EXTRA HERE. A tuned host builds its kernel from source
      already -- linux-x86_64-unknown-linux-gnu-7.1.9 is a 404 on
      cache.nixos.org -- so patching only changes what goes into a build that
      was happening regardless. On an untuned host this would turn a
      substituted kernel into a source build, which is why it is an option
      rather than unconditional.
    '';
  };

  /*
    UPSTREAM TODO -- samsung-galaxybook logs ACPI notification 0x51 as unknown.

      samsung-galaxybook SAM0430:00: unknown ACPI notification event: 0x51

    It fires on every hinge transition into and out of tablet posture, several
    times per rotation, so the log fills up. 0x51 and 0x52 are Samsung's own
    announcement of the SAME transition Intel HID already reports: this
    machine's DSDT raises both from one branch --

        Notify (HIDD, 0xCD)     -> intel-hid  -> SW_TABLET_MODE
        NTCA (0x51)             -> Notify (SCAI, 0x51), gated on SCAI.DVLD

    (0x52 is the other direction; NTCA is at DSDT line ~70776, the caller at
    ~75096, on a Galaxy Book4 Pro 360, BIOS 20260408.)

    Handling it is cosmetic, NOT a fix for the input lock. Measured 2026-09-13:
    the EC cuts the internal keyboard and touchpad in hardware when the panel
    passes the transition point. The touchpad ran at ~870 events/s, went to
    EXACTLY zero for 12s with a finger still moving, and resumed the same
    second the next 0x51 arrived -- with no kernel-side device change logged.
    The notification is the EC reporting what it already did.

    So do not reach for libinput quirks (ModelTabletModeNoSuspend,
    ModelTabletModeSwitchUnreliable) or an EVIOCGRAB on the switch: all three
    were tried and none can work, because the decision never passes through
    any layer Linux controls. The only conceivable lever is a sub-function
    behind the Samsung mailbox (CSFI -> SAWS -> SystemMemory 0x6CF6F029), whose
    function numbers are not enumerated in ACPI at all.
  */
  options.my.samsung-galaxybook.webcam = lib.mkOption {
    type = lib.types.enum [ "libcamera" "intel" ];
    default = "libcamera";
    description = ''
      What turns the webcam's raw sensor data into a picture. "libcamera":
      open source, nearly untuned, relayed by a script. "intel": the IPU6
      image processor through Intel's camera HAL with Samsung's tuning file,
      as on Windows; needs an out-of-tree module, Intel's closed libraries and
      Samsung's proprietary files in the store (webcam-intel.nix).
    '';
  };

  options.my.samsung-galaxybook.enable = lib.mkEnableOption ''
    Samsung Galaxy Book4 Pro 360 hardware support: speakers, internal mic,
    IPU6 webcam, and the ACPI/kernel-param workarounds this chassis needs
  '';
}

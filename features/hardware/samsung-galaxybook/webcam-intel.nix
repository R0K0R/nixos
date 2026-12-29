/*
  The webcam through the chip's own image processor, as Windows runs it
  (my.samsung-galaxybook.webcam = "intel").

    ov02c10 (raw Bayer) -> ipu6 isys -> ipu6 psys + Intel's camera HAL with
    Samsung's tuning -> icamerasrc -> v4l2-relayd -> v4l2loopback "Webcam"

  The sensor delivers undeveloped raw data. libcamera (webcam.nix, the other
  choice) develops it with an almost empty tuning; Windows uses the IPU6's
  processing system with a file tuned for this camera module, KBFC645. Intel
  ships the same processing for Linux, and the file is data, not a Windows
  driver: same CPFF container and LibIQ version (2.0.359.0) as the OV02C10
  files in ipu6-camera-hal. First run 2026-12-26: "looks like windows".

  Pieces that are not in the kernel or nixpkgs as needed:
    psys    intel-ipu6-psys, out of tree. ONLY that module is taken from
            ipu6-drivers: its own ov02c10 would replace the 26 MHz one.
    tuning  .aiqb and graph settings from Samsung's factory image, driver
            package ov02c10.inf_amd64_ad165bb12c0d82c8. PROPRIETARY, not in
            this repo; requireFile takes them from the store by hash (copies in
            ~/git_shit/dsm-extract/camera).

  v4l2-relayd holds the loopback open, shows black while idle and runs the
  camera only while an application streams (v4l2loopback's client events).
*/
{ config, lib, pkgs, ... }:

let
  cfg = config.my.samsung-galaxybook;
  inherit (config.boot) kernelPackages;
  kver = kernelPackages.kernel.modDirVersion;
  # Fixed, clear of the 48 raw IPU6 nodes.
  device = "/dev/video50";
  module = "OV02C10_KBFC645_MTL";

  samsungFile =
    name: sha256:
    pkgs.requireFile {
      inherit name sha256;
      message = ''
        ${name} (Samsung's webcam tuning) is not in the store. It is in the
        Windows driver package ov02c10.inf_amd64_ad165bb12c0d82c8; add it with

          nix-store --add-fixed sha256 ${name}
      '';
    };
  aiqb = samsungFile "${module}.aiqb" "fe8e523927ecdc18c8e6d12e7fe54a911ba3dc91a38590d8737255f4b6b54591";
  graph = samsungFile "graph_settings_${module}.xml" "63652b8f475e4f4f80bd202ba6f803723826b2ee4292a2472c15e45f336d96e7";

  drivers = kernelPackages.ipu6-drivers.overrideAttrs (old: {
    # Its sensor drivers are not used here and do not build on 7.4 yet
    # (v4l2_subdev_pad_ops.set_fmt took another argument).
    postPatch = (old.postPatch or "") + ''
      substituteInPlace Makefile --replace-fail 'obj-y += drivers/media/i2c/' ""
    ''
    # psys talks to the in-tree intel-ipu6 through that driver's private structs.
    # The patch above carries copies of its headers, from 6.10; 7.4 merged IPU7
    # into it and changed them (ipu6_device, ipu6_mmu, ipu6_auxdrv_data), so psys
    # read bus_ready_to_probe from the wrong place and deferred its probe for
    # ever. Use the kernel's own. hw_ver became a bit mask there: translate it to
    # the numbers psys still compares with.
    + lib.optionalString (lib.versionAtLeast kernelPackages.kernel.version "7.4") ''
      d=drivers/media/pci/intel/ipu6
      rm -f $d/ipu6.h $d/ipu6-*.h
      tar -xf ${kernelPackages.kernel.src} --strip-components=1 --wildcards \
        '*/drivers/media/pci/intel/ipu6/*.h'
      cat >> $d/ipu6.h <<'EOF_H'

      #ifndef IPU6_PSYS_HW_VER
      #define IPU6_PSYS_HW_VER
      enum ipu6_version {
      	IPU6_VER_INVALID = 0,
      	IPU6_VER_6 = 1,
      	IPU6_VER_6SE = 3,
      	IPU6_VER_6EP = 5,
      	IPU6_VER_6EP_MTL = 6,
      };

      static inline u8 ipu6_psys_hw_ver(const struct ipu6_device *isp)
      {
      	switch (isp->hw_ver) {
      	case IPU_VERSION_6:
      		return IPU6_VER_6;
      	case IPU_VERSION_6SE:
      		return IPU6_VER_6SE;
      	case IPU_VERSION_6EP:
      		return IPU6_VER_6EP;
      	case IPU_VERSION_6EP_MTL:
      		return IPU6_VER_6EP_MTL;
      	default:
      		return IPU6_VER_INVALID;
      	}
      }
      #endif
      EOF_H
      substituteInPlace $d/psys/ipu-psys.c \
        --replace-fail 'ipu_ver = adev->isp->hw_ver;' 'ipu_ver = ipu6_psys_hw_ver(adev->isp);'
      # The MMU tables left the public struct; this is what mmu_hw[0].offset was.
      substituteInPlace $d/psys/ipu6-psys.c \
        --replace-fail 'psys->pdata->ipdata->hw_variant.mmu_hw[0].offset +' 'IPU6_PSYS_IOMMU0_OFFSET +'
      ! grep -rn 'hw_ver' $d/psys/*.c | grep -v ipu6_psys_hw_ver
    '';
    version = "unstable-2026-11-04";
    src = pkgs.fetchFromGitHub {
      owner = "intel";
      repo = "ipu6-drivers";
      rev = "e52f5e8f1da6aac7063358ec85514d603e51e44e";
      hash = "sha256-946W86s8ZXzkF3k7jSF3m2MWCjAcnz+0R1RoXSIcbLU=";
    };
  });
  psys = pkgs.runCommandLocal "intel-ipu6-psys-${kver}" { } ''
    install -Dm444 -t $out/lib/modules/${kver}/extra \
      ${drivers}/lib/modules/${kver}/updates/drivers/media/pci/intel/ipu6/psys/intel-ipu6-psys.ko*
  '';

  hal = pkgs.ipu6epmtl-camera-hal.overrideAttrs (old: {
    postInstall = (old.postInstall or "") + ''
      d=$out/etc/camera/ipu6epmtl
      install -m444 ${aiqb} $d/${module}.aiqb
      install -m444 ${graph} $d/gcss/graph_settings_${module}.xml
      substituteInPlace $d/sensors/ov02c10-uf.xml --replace-fail OV02C10_1BG203N3_ADL ${module}
      # The HAL lists this sensor once per possible CSI port; here it is on 4.
      sed -i -z 's/<availableSensors value="[^"]*"/<availableSensors value="ov02c10-uf-4"/' $d/libcamhal_profile.xml
      grep -q '"ov02c10-uf-4"' $d/libcamhal_profile.xml
    '';
  });
  icamerasrc = pkgs.gst_all_1.icamerasrc-ipu6epmtl.override { ipu6-camera-hal = hal; };

  size = "width=1920,height=1080,framerate=30/1";
  relay = pkgs.writeShellScript "webcam-relay" ''
    exec ${pkgs.v4l2-relayd}/bin/v4l2-relayd \
      -i "icamerasrc ! video/x-raw,format=NV12,${size} ! queue max-size-buffers=3 leaky=downstream" \
      -o "appsrc name=appsrc caps=video/x-raw,format=NV12,${size} ! videoconvert ! video/x-raw,format=YUY2 ! v4l2sink name=v4l2sink device=${device}"
  '';
in
{
  config = lib.mkIf (cfg.enable && cfg.webcam == "intel") {
    boot.extraModulePackages = [ psys ];
    boot.kernelModules = [ "intel-ipu6-psys" ];

    services.udev.extraRules = ''
      SUBSYSTEM=="intel-ipu6-psys", MODE="0660", GROUP="video"
    '';

    # See webcam.nix on why the format is declared at load time.
    environment.etc."modprobe.d/99-camera-relay-loopback.conf".text = ''
      options v4l2loopback devices=1 video_nr=50 exclusive_caps=0 card_label="Webcam" width=1920 height=1080 max_width=1920 max_height=1080
    '';

    systemd.services.webcam = {
      description = "Webcam (Intel IPU6 image processor to v4l2loopback)";
      wantedBy = [ "multi-user.target" ];
      after = [ "systemd-modules-load.service" ];
      startLimitIntervalSec = 0;
      # Between a switch that changes the loopback and the next boot the device
      # does not exist: skip, instead of failing every 2 s (16,426 times on
      # 2026-12-26).
      unitConfig.ConditionPathExists = device;
      environment.GST_PLUGIN_SYSTEM_PATH_1_0 = lib.makeSearchPath "lib/gstreamer-1.0" (
        map (lib.getOutput "out") (
          (with pkgs.gst_all_1; [ gstreamer gst-plugins-base gst-plugins-good ]) ++ [ icamerasrc ]
        )
      );
      environment.GST_REGISTRY_1_0 = "/run/camera/gst-registry.bin";
      serviceConfig = {
        ExecStart = relay;
        Restart = "always";
        RestartSec = 2;
        DynamicUser = true;
        SupplementaryGroups = [ "video" ];
        # The HAL keeps its learned exposure and white balance here.
        RuntimeDirectory = "camera";
        PrivateNetwork = true;
        ProtectHome = true;
      };
    };
  };
}

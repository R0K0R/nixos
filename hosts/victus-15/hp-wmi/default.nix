/*
  hp-wmi with the four fixes for exactly this board (Victus 15-fb0xxx, DMI
  8A3D) that went upstream on 2026-12-18, for Linux 7.5:

    0001 profile-values  f139f0874b1a  platform profiles read and written wrong
    0002 fan-freeze      fcd004a14aeb  going back to automatic (pwm1_enable = 2)
                                       can stop the fans at 0 rpm under load
    0003 boot-order      3f4a1704c626  boots in low-power mode
    0004 resume          86e09e200127  profile lost over suspend

  Only this module is built, not the kernel: the module goes to extra/, which
  depmod prefers over the in-tree one. It is built from the kernel's source and
  config after `make modules_prepare`, NOT against kernel.dev: that output is
  not kept on this host, and asking for it would rebuild the whole kernel. This
  kernel has no MODVERSIONS, so Module.symvers is not needed; symbols are
  checked when the module loads.

  Until it is loaded, nbfc (fan-and-power.nix) must keep running: it is what
  sets the fans after the freeze in 0002.
*/
{ config, lib, pkgs, ... }:

let
  inherit (config.boot.kernelPackages) kernel;
  cc = kernel.stdenv.cc;

  hp-wmi = kernel.stdenv.mkDerivation {
    pname = "hp-wmi-8a3d";
    version = kernel.modDirVersion;
    inherit (kernel) src;
    patches = kernel.patches ++ [
      ./0001-profile-values.patch
      ./0002-fan-freeze.patch
      ./0003-boot-order.patch
      ./0004-resume.patch
    ];

    # The kernel's own tools, and the libraries its host programs (objtool,
    # resolve_btfids) link. BTF stays on although this module gets none: it is
    # part of struct module's layout.
    depsBuildBuild = kernel.depsBuildBuild ++ (with pkgs.pkgsBuildBuild; [ zlib elfutils openssl ]);
    nativeBuildInputs = kernel.nativeBuildInputs ++ kernel.moduleBuildDependencies ++ [ pkgs.buildPackages.python3Minimal ];
    # Kernel code: the wrapper's userspace hardening does not apply.
    hardeningDisable = [ "all" ];
    enableParallelBuilding = true;

    postPatch = "patchShebangs --build scripts tools";
    configurePhase = ''
      runHook preConfigure
      cp ${kernel.configfile} .config
      chmod u+w .config
      export HOSTCFLAGS="-I${lib.getDev pkgs.buildPackages.openssl}/include" HOSTLDFLAGS="-L${lib.getLib pkgs.buildPackages.openssl}/lib"
      makeFlagsArray+=(ARCH=x86_64 CROSS_COMPILE=${cc.targetPrefix} HOSTCC=gcc HOSTLD=ld KBUILD_BUILD_VERSION=1-NixOS KBUILD_MODPOST_WARN=1)
      make "''${makeFlagsArray[@]}" olddefconfig
      make "''${makeFlagsArray[@]}" -j$NIX_BUILD_CORES modules_prepare
      runHook postConfigure
    '';
    buildPhase = ''
      runHook preBuild
      [ "$(make -s "''${makeFlagsArray[@]}" kernelrelease)" = ${kernel.modDirVersion} ]
      make "''${makeFlagsArray[@]}" -j$NIX_BUILD_CORES M=drivers/platform/x86/hp modules
      runHook postBuild
    '';
    installPhase = ''
      d=$out/lib/modules/${kernel.modDirVersion}/extra
      install -Dm644 -t $d drivers/platform/x86/hp/hp-wmi.ko
      # hp-wmi.ko.cer, which the module tree collects from every module; the
      # kernel's own modules_install makes it the same way.
      ${lib.getExe pkgs.buildPackages.kmodigest} $d/hp-wmi.ko
      [ -s $d/hp-wmi.ko.cer ]
    '';
    dontFixup = true;

    meta = {
      description = "hp-wmi with the Victus 15-fb0xxx (8A3D) fixes from Linux 7.5";
      license = lib.licenses.gpl2Only;
      platforms = lib.platforms.linux;
    };
  };
in
{
  # 7.5 has them: drop this directory then.
  boot.extraModulePackages = lib.optional (lib.versionOlder kernel.version "7.5") hp-wmi;
}

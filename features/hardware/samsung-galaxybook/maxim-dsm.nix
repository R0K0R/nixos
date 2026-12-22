/*
  Samsung's speaker DSM (Maxim, from the Windows driver) on the audio DSP,
  where Windows runs it: SOF loads it as an external IADK library and the
  topology puts it in the analog speaker path.

    drc.2.1 -> module-copier.2.20 (32 -> 16 bit) -> maxim-dsm.2.1
            -> HDA analog DAI copier (16 in, 32 out)

  Three pieces, all here:

    library   dsm_mtl_lib.bin from Samsung's IntcOED_OEMLibPath driver,
              installed as intel/sof-ipc4-lib/mtl/<module UUID>.bin, which
              is where SOF looks when a topology names a module the base
              firmware does not have. PROPRIETARY: it is not in this repo.
              requireFile takes it from the store by hash; add it once with
                nix-store --add-fixed sha256 dsm_mtl_lib.bin
              (the copy kept in ~/git_shit/dsm-extract/samsung/driverstore).
    topology  sof-hda-generic-2ch built from SOF v2.14.1 sources -- the
              version of the signed sof-mtl.ri in sof-firmware 2025.12.2 --
              with maxim-dsm-topology.patch, under its own file name, chosen
              with snd_sof tplg_filename so the stock file stays untouched.
              Unpatched, this build is byte-identical to the shipped one.
    no IMR    snd_sof sof_debug=0x80 (SOF_DBG_IGNORE_D3_PERSISTENT): after
              runtime suspend the DSP cold-boots and the kernel resends the
              library. With the IMR fast boot, SOF 2.14.1 (and main as of
              2026-12-23) drops IADK library contexts on restore while
              reporting FW_READY_LIB_RESTORED, so every DSM instance after
              the first suspend fails with error 104. Costs ~115 ms per DSP
              wake. Drop it once a sof-firmware with the fix ships
              (~/git_shit/dsm-extract/samsung/upstream/).

  What the module needs, read from its Create() (disassembly, same README):
  16-bit stereo, equal input/output rates; two input pins (the second is
  presumably the amps' I/V feedback, left unconnected here). Without
  Samsung's SPK\EFX parameters it runs on its defaults.

  Bring-up, logs and the reasoning behind each choice:
  ~/git_shit/dsm-extract/samsung/README.md.
*/
{ config, lib, pkgs, ... }:

let
  cfg = config.my.samsung-galaxybook;
  uuid = "C75061F3-F2B2-4DCC-8F9F-82ABB4131E66";
  tplgName = "sof-hda-generic-2ch-maximdsm.tplg";

  dsmLibrary = pkgs.requireFile {
    name = "dsm_mtl_lib.bin";
    sha256 = "0beb44ed98550e8ed531556b0a5610007066d0c3468e7236772effee3de6221e";
    message = ''
      Samsung's Maxim DSM library for the Meteor Lake audio DSP is not in the
      store. It comes from the Windows driver package
      intcoed_oemlibpath.inf_amd64_fec19c63b21b84b7; add it with

        nix-store --add-fixed sha256 dsm_mtl_lib.bin
    '';
  };

  topology = pkgs.stdenvNoCC.mkDerivation {
    pname = "sof-topology-maximdsm";
    version = "2.14.1";
    src = pkgs.fetchFromGitHub {
      owner = "thesofproject";
      repo = "sof";
      rev = "v2.14.1";
      hash = "sha256-5lzCeUmxx/bmdq9+aCFPdX1JE6I8mYXtZRnQ6bB1+I8=";
    };
    patches = [ ./maxim-dsm-topology.patch ];
    nativeBuildInputs = [ pkgs.alsa-utils ];
    dontConfigure = true;
    # The defines of sof-hda-generic-2ch, from
    # tools/topology/topology2/production/tplg-targets-hda-generic.cmake.
    buildPhase = ''
      runHook preBuild
      t=$PWD/tools/topology/topology2
      bash $t/get_abi.sh "$PWD" ipc4 > abi.conf
      cat abi.conf $t/sof-hda-generic.conf > in.conf
      ALSA_CONFIG_DIR=$t alsatplg -I $t \
        -D 'HDA_CONFIG=mix,NUM_DMICS=2,DMIC0_ENHANCED_CAPTURE=true,EFX_DMIC0_TDFB_PARAMS=line2_generic_pm10deg,EFX_DMIC0_DRC_PARAMS=dmic_default' \
        -p -c in.conf -o ${tplgName}
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      install -Dm444 ${tplgName} $out/lib/firmware/intel/sof-ipc4-tplg/${tplgName}
      install -Dm444 ${dsmLibrary} $out/lib/firmware/intel/sof-ipc4-lib/mtl/${uuid}.bin
      runHook postInstall
    '';
  };
in
{
  options.my.samsung-galaxybook.maximDsm.enable = lib.mkEnableOption ''
    Samsung's Maxim speaker DSM on the audio DSP (SOF external library plus a
    patched topology). Needs Samsung's proprietary dsm_mtl_lib.bin in the
    store, so it is off by default
  '';

  config = lib.mkIf (cfg.enable && cfg.maximDsm.enable) {
    hardware.firmware = [ topology ];
    boot.extraModprobeConfig = ''
      options snd_sof tplg_filename=${tplgName} sof_debug=0x80
    '';
  };
}

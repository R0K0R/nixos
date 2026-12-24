{ config, ... }:

{
  hardware.graphics.enable = true;

  hardware.nvidia = {
    # nvidia-powerd: moves unused CPU power to the GPU, up to its 75 W maximum
    # (60 W without it). The driver reports "Notebook Dynamic Boost: Supported".
    dynamicBoost.enable = true;
    modesetting.enable = true;
    open = true;
    nvidiaSettings = false;
    package = config.boot.kernelPackages.nvidiaPackages.stable;
  };

  services.xserver.videoDrivers = [ "nvidia" ];
}

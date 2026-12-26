{ pkgs }:
{
  system = with pkgs; [
    ffmpeg-full

    # Generic MPRIS CLI. `dms ipc call mpris ...` already drives playback, but
    # it only exists while the shell is running and speaks DMS's own verbs.
    # playerctl talks to the session bus directly, so it works from scripts,
    # from a TTY, and against any player -- including the
    # org.mpris.MediaPlayer2.kdeconnect.mpris_* proxies KDE Connect publishes
    # for the phone and Waydroid.
    playerctl
    moonlight-qt
  ];
}

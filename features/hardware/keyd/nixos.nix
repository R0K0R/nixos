{ config, lib, pkgs, ... }:

let
  cfg = config.my.keyd;

  # Per-layout keyd main-section remaps. keyd rewrites at the evdev/uinput layer, so whichever is
  # chosen applies EVERYWHERE -- TTY, greetd, the compositor, Emacs. WHO it applies to is decided per
  # session: see layout.py.
  layouts = {
    # An ordinary keyboard.
    none = { };
    # HHKB-style: Caps = tap Escape / hold Control; physical Escape = Caps Lock; Right Alt = Hangul,
    # so apps never receive an Alt-modifier from RAlt -- fcitx5 binds IME switching to the Hangul key
    # instead (see the fcitx feature's home half). Verify names with `sudo keyd monitor`; list codes
    # with `sudo keyd list-keys | rg hangeul`.
    hhkb = {
      capslock = "overload(control, esc)";
      esc = "capslock";
      rightalt = "hangeul";
    };
    # Caps alone emits Hangul, nothing else. PLAIN remap, NOT timeout(hangeul, 200, capslock): a
    # tap-hold macro makes keyd hold events for up to 200ms to disambiguate tap vs hold, which lags
    # every Caps press. The plain remap fires instantly and never buffers; the hold-for-real-capslock
    # is dropped, which is fine -- this key is never used for Caps Lock here.
    capsHangul = {
      capslock = "hangeul";
    };
  };

  homes = lib.mapAttrs (n: _: "${config.users.users.${n}.home}/.config/keyd/layout.json") config.my.users;

  spec = pkgs.writeText "keyd-layout.json" (
    builtins.toJSON {
      default = {
        main = layouts.${cfg.layout};
      };
      inherit homes;
      inherit (cfg) users;
      boards = lib.mapAttrs (name: k: {
        inherit (k) ids;
        # The board's own remaps only; the layout under them is per user.
        main = cfg.perDevice.${lib.replaceStrings [ "_" ] [ ":" ] (lib.removePrefix "dev-" name)} or { };
      }) config.services.keyd.keyboards;
    }
  );

  layoutTool = pkgs.writeShellScript "keyd-layout" ''
    export PATH=${lib.makeBinPath [ pkgs.coreutils pkgs.util-linux config.systemd.package ]}
    exec ${pkgs.python3}/bin/python3 -I ${
      pkgs.replaceVars ./layout.py {
        inherit spec;
        keyd = lib.getExe config.services.keyd.package;
        systemdRun = "${config.systemd.package}/bin/systemd-run";
      }
    } "$@"
  '';
in
{
  options.my.keyd = {
    enable = lib.mkEnableOption ''
      key remapping via keyd. Applies everywhere -- TTY, greetd, the compositor, Emacs -- because it
      rewrites at the evdev/uinput layer rather than per-session. Pick the remap with my.keyd.layout
    '';

    layout = lib.mkOption {
      type = lib.types.enum (lib.attrNames layouts);
      default = "hhkb";
      description = ''
        The layout of the login screen and of every session whose user has none
        of their own (my.keyd.settings in their home, or my.keyd.users):
          "none"       - no remaps.
          "hhkb"       - Caps = tap Esc / hold Ctrl, Esc = Caps Lock, Right Alt = Hangul (HHKB feel).
          "capsHangul" - Caps emits Hangul (plain, instant remap), nothing else.
      '';
    };

    users = lib.mkOption {
      type = with lib.types; attrsOf (attrsOf (attrsOf (either str int)));
      default = { };
      description = ''
        A user's layout for as long as their home provides none
        (my.keyd.settings in the home, which wins).
      '';
    };

    perDevice = lib.mkOption {
      type = lib.types.attrsOf (lib.types.attrsOf lib.types.str);
      default = { };
      example = lib.literalExpression ''{ "001f:0b26" = { leftalt = "leftmeta"; leftmeta = "leftalt"; }; }'';
      description = ''
        Per-keyboard `main`-section remaps, keyed by the device's `vendor:product` id (find it in the
        `keyd` journal's DEVICE lines or `sudo keyd list-keyboards` -- NOT /proc, whose name<->id
        pairing can mislead). Each listed id is EXCLUDED from the default `*` config and instead gets
        the chosen `layout` MERGED WITH these remaps (a key here overrides the same key in `layout`),
        so one external board can tweak a few keys while still inheriting the rest of the layout --
        e.g. keep capslock=hangeul and only swap Alt<->Win. Values are keyd key names; note it is
        `leftcontrol`, NOT `leftctrl` (keyd silently rejects the latter as "not a valid key").
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    services.keyd = {
      enable = true;
      # command() is handed to keyd-command below instead of run as root.
      package = pkgs.keyd.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [ ./command-user.patch ];
      });
      keyboards =
        {
          # Everything EXCEPT the per-device boards below. keyd's `[ids]` takes `*` plus `-<id>`
          # exclusions, so excluding here is order-independent (no reliance on config filename sort).
          default = {
            ids = [ "*" ] ++ map (id: "-${id}") (lib.attrNames cfg.perDevice);
            settings.main = layouts.${cfg.layout};
          };
        }
        # One keyd config per per-device board (its own [ids] + [main]). Name is derived from the id
        # (":" -> "_") only to form a valid attr/filename; keyd matches on the `ids` value, not the name.
        // lib.mapAttrs'
          (id: remaps: lib.nameValuePair "dev-${lib.replaceStrings [ ":" ] [ "_" ] id}" {
            ids = [ id ];
            # Inherit the chosen layout, then overlay this device's remaps (device keys win).
            settings.main = layouts.${cfg.layout} // remaps;
          })
          cfg.perDevice;
    };

    /*
      One keyd serves the whole seat, so its config files are written at run
      time: layout.py renders them for the session in front, from the ids above
      and that user's layout. keyd itself reads them through /etc/keyd.
    */
    environment.etc = lib.mapAttrs' (
      name: _: lib.nameValuePair "keyd/${name}.conf" { source = lib.mkForce "/run/keyd-layout/${name}.conf"; }
    ) config.services.keyd.keyboards;

    systemd.services.keyd.serviceConfig.ExecStartPre = [ "+${layoutTool} render" ];

    systemd.sockets.keyd-command = {
      description = "Commands from keyd layouts";
      wantedBy = [ "sockets.target" ];
      socketConfig = {
        ListenStream = "/run/keyd-command.sock";
        SocketMode = "0600"; # keyd is root
        Accept = true;
      };
    };
    systemd.services."keyd-command@" = {
      description = "Run a layout's command as its user";
      serviceConfig = {
        ExecStart = "${layoutTool} run";
        StandardInput = "socket";
        StandardOutput = "journal";
      };
    };

    systemd.services.keyd-layout = {
      description = "Load the active user's keyd layout";
      after = [ "keyd.service" ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${layoutTool} apply";
      };
    };
    # logind rewrites the seat file at every session change. Its content is
    # private to logind, so it is only the trigger; layout.py asks loginctl.
    systemd.paths.keyd-layout = {
      description = "Watch for session changes and edited keyd layouts";
      wantedBy = [ "multi-user.target" ];
      pathConfig.PathChanged = [ "/run/systemd/seats/seat0" ] ++ lib.attrValues homes;
    };
  };
}

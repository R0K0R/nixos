{ pkgs, ... }:

{
  imports = [
    ./hardware-configuration.nix
    ./hardware.nix
    ./fan-and-power.nix
    ./hp-wmi
    ./filesystems.nix
    ./llm-completion.nix
  ];

  networking.hostName = "victus-15";

  /*
    Wi-Fi power save off. This box is on mains and its one radio is both the
    upstream station and globaltun's AP: 230 of 244 disconnects from
    2026-11-10 to 11-17 were the station dropping itself (`reason=4
    locally_generated=1`), and mt7921 power save is a known source of exactly
    that. Unmeasured how many it accounts for -- compare the share-watch log
    before and after.
  */
  networking.networkmanager.wifi.powersave = false;

  my = {
    emacs = {
      # /run/agenix/authinfo, r0k0r's: the `mail` CLI in the home (and Gnus).
      authinfoSecret = ../../age/authinfo.age;
      enable = true;
      # No display manager and no compositor: terminal-only build, daemon on
      # default.target, reached with `emacsclient -nw` over ssh.
      headless = true;
    };

    # Was reaching this host via modules/nixos/packages/common.nix, which
    # victus-15 imports for its "complex derivations shared across both hosts"
    # list. Now an explicit feature, so it has to be asked for.
    claude-code.enable = true;

    # Siril is a home feature (astro); astropy goes into the shared python-dev
    # environment, which is the system's.
    python-dev.packages = [ (ps: [ ps.astropy ]) ];
    # Toolkit (nvcc, CUDA_PATH). 8.6 is the RTX 3050 Laptop; a different card
    # means changing it. cudaSupport OFF for now: on, it rebuilds every
    # CUDA-aware package in the closure (ffmpeg, gstreamer, obs, ...) with CUDA.
    cuda = {
      enable = true;
      cudaSupport = true;
      capabilities = [ "8.6" ];
    };
    # numpy/scipy/OpenCV/Pillow (+ astropy from astro). cuda follows my.cuda:
    # CuPy and OpenCV with cv2.cuda, opted in per package.
    python-dev.enable = true;

    /*
      Same shape as galaxybook: yulee is the gateway and there are no jumps.
      `sudo globaltun up` -- nothing starts on its own.

      The key is r0k0r's own ~/ssh_key, spelled absolutely because the script
      runs under sudo, where ~ is /root.
    */
    globaltun = {
      enable = true;
      # Up for KSA's 02:00-06:00 curfew, on KSA only (01:50-06:10 by default).
      schedule.enable = true;
      # and gt-router with it, so devices on it get through the curfew too.
      schedule.share = true;
      jumps = [ ];
      remote = "r0k0r@172.30.0.215";
      sshKey = "/home/r0k0r/ssh_key";
      # Distinct from galaxybook's 1080: one relay per client on the gateway,
      # or `up` here kills theirs.
      remoteSocksPort = 1082;
      remotePort = 22;
      # Headless -- keep the admin LAN off the tunnel.
      keepDirect = [ "172.20.0.0/21" ];
      # QUIC alongside ssh, as on galaxybook; 41082 = 40000 + remoteSocksPort.
      quic = {
        enable = true;
        port = 41082;
      };
      # Stationary: hold the AP it is on while the tunnel is up, instead of
      # roaming between KSA's APs (each roam is a gap). Released on down.
      pinAccessPoint = true;

      /*
        This host is the better router of the two: its MT7921 allows
        `#{ managed, P2P-client } <= 2, #{ AP } <= 1`, where galaxybook's Intel
        allows only one managed interface -- the limit that makes a second vif
        fail with EBUSY there.

        Distinct SSID and subnet from galaxybook's AP so the two never look
        like one roaming network while handing out addresses on different
        subnets.

        The passphrase lives outside the store, in a root-only file ON THIS
        HOST:
          printf '%s' 'the-passphrase' | sudo tee /etc/globaltun-psk
          sudo chmod 600 /etc/globaltun-psk
      */
      share = {
        enable = true;
        ssid = "gt-router";
        passwordFile = "/etc/globaltun-psk";
        stationInterface = "wlo1";
        countryCode = "KR";
        address = "10.43.0.1/24";
        dhcpRange = "10.43.0.50,10.43.0.150,12h";
      };
    };

    /*
      Both humans on this machine (r0k0r primary, benjamin) come from
      registry/hosts.nix + registry/users/ -- see lib/registry-users.nix.

      Password hashes come from agenix. users.mutableUsers = false below makes a
      password source mandatory on every declared account, which features/users
      asserts. That also makes this the one migration on this host that can
      lock you out: prove decryption works BEFORE a switch that depends on it,

        sudo age -d -i /etc/ssh/ssh_host_ed25519_key age/hashed-password-r0k0r.age

      r0k0r's file is SHARED with galaxybook -- one account, one password.
      benjamin exists only on this host, so his is victus-15-only.
    */

    /*
      Its own ed25519 identity, NOT a copy of galaxybook's -- see the
      ONE IDENTITY PER HOST note in secrets.nix.

      The ssh HOST key, which is agenix's documented default and exists here
      only because this host runs sshd. galaxybook has to generate a standalone
      key precisely because it does not. Nothing to create, nothing to back up:
      every secret encrypted to this key is re-derivable elsewhere (the
      password hashes also live on galaxybook, the signing key can be
      regenerated and re-trusted, the tailscale key reissued), which is the
      condition that makes a non-recoverable identity acceptable.
    */
    agenix = {
      enable = true;
      identityPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
    };

    # Notion for the planner server (the phone's MCP endpoint, the home's my.planner-server): the token is the
    # `auth` user's, reached only through `auth notion` (features/apps/auth), as on galaxybook.
    auth = {
      enable = true;
      services.notion.credentialsFile = ../../age/notion-credentials.age;
      # `ksa` (ksain.kr, my.ksa.hs.kr) in r0k0r's home.
      services.ksa.credentialsFile = ../../age/ksa-credentials.age;
    };
    # The copykiller and kaistlib MCP servers' logins, as on galaxybook: r0k0r may use them, not read them.
    copykiller-login = {
      enable = true;
      credentialsSecret = ../../age/copykiller-credentials.age;
    };
    kaistlib-login = {
      enable = true;
      credentialsSecret = ../../age/kaistlib-credentials.age;
    };

    /*
      r0k0r's login shell here is zsh (above), matching galaxybook.

      BOTH halves, which is a departure from how fish sat on this host. fish
      ran with systemIntegration only and no my.fish.enable, because fish needs
      no configuration to be pleasant -- autosuggestions, syntax highlighting,
      prefix history search and ctrl+arrow word movement are all fish defaults,
      so the home-manager half was genuinely optional here.

      None of that is true of zsh. Bare zsh has no autosuggestions, no syntax
      highlighting, up/down walk the whole history instead of filtering on what
      is typed, and ctrl+arrow is unbound -- the exact gaps that had to be
      fixed on galaxybook. Taking only the NixOS module would leave this host
      with a shell meaningfully worse than the fish it replaced, so the
      preference fish could decline is one zsh has to have.

      fish is dropped rather than left at systemIntegration = true: its only
      job was vendor completion paths for a fish login shell, and there is no
      longer one.
    */

    zsh = {
      systemIntegration = true;
      systemPlugins = true;
      root = {
        enable = true;
        # shareHistoryWith deliberately unset, unlike galaxybook: benjamin is a
        # second human here, so root's history stays in /root and out of any
        # account's home.
      };
    };

    /*
      benjamin keeps fish. systemIntegration stays on because there is a fish
      login shell wanting vendor completion paths; his fish config is his
      home's (my.fish there).
    */
    fish.systemIntegration = true;

    # btop with CUDA is r0k0r's home's (hosts/victus-15.nix there).

    locale = {
      enable = true;
      # Fixed installation -- no geoclue2 here and nothing to gain from
      # relocating the clock, unlike the travel laptop.
      automatic = false;
      extraLocaleSettings = {
        LC_ADDRESS = "en_US.UTF-8";
        LC_IDENTIFICATION = "en_US.UTF-8";
        LC_MEASUREMENT = "en_US.UTF-8";
        LC_MONETARY = "en_US.UTF-8";
        LC_NAME = "en_US.UTF-8";
        LC_NUMERIC = "en_US.UTF-8";
        LC_PAPER = "en_US.UTF-8";
        LC_TELEPHONE = "en_US.UTF-8";
        LC_TIME = "en_US.UTF-8";
      };
    };

    # Record each account's deployed type (/var/lib/nixos-users/<user>.type)
    # and refuse a dangerous move away from it without acceptTypeChange.
    registry.recordTypes.enable = true;
    nix-settings = {
      enable = true;
      substituters = [
        "https://cache.nixos.org"
        # Not cuda-maintainers.cachix.org: it answers 401 "doesn't exist"
        # (2026-11-18): every lookup an error, up to 3 s each from this host,
        # and no help. It was in this list all along but
        # dropped by a mkDefault bug until 3ba7289 brought it back.
        # yulee's store (harmonia, features/nix/binary-cache/yulee.md), asked
        # before the public caches: it holds the tuned outputs those lack.
        # By address: "yulee" does not resolve on this host (no MagicDNS in
        # its resolver; ssh reaches it through its own alias), 2026-11-18.
        # Out while yulee is down (since mid-December 2026): an unreachable
        # substituter cost every build here 75 s of connect timeouts. Put it
        # back when yulee returns.
        # "http://100.64.0.1:5000?priority=11"
      ];
      trustedPublicKeys = [
        "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
        # yulee's store key, for its cache above and for copies from it.
        "yulee-1:KgdwkCN5m+hewJTk+A05PjwI3BbnZAE9NW2n634N7vM="
      ];
      # Was /etc/nix/signing-key.pem, untracked. Per host by definition: the
      # public half is what galaxybook lists in trusted-public-keys, so the
      # key's whole job is to say WHICH store vouched for a path.
      signingKeySecret = ../../age/nix-signing-key-victus-15.age;
    };
    # This store as http://victus-15:5000 for galaxybook's substituters, signed
    # with the key above (features/nix/binary-cache has the measurements).
    binary-cache.enable = true;
    # The system epoch and with it hm-switch / hm-rollback, as on galaxybook:
    # this host's home (~/config/home, r0k0r@victus-15) switches the same way
    # instead of by hand from a bundle (its last home was 2026-11-09).
    epoch.enable = true;

    network.enable = true;
    boot.enable = true;
    base.enable = true;

    /*
      One-offs that do not justify a feature. Literal list -- see
      my.packages.extra's own docs on why lookup.nix cannot read a mkIf here.
    */
    packages.extra.system = with pkgs; [
      vim
      git
      gh
      tailscale
      nbfc-linux   # fan control, driven by fan-and-power.nix
      ryzenadj     # power limits, same
    ];

    /*
      Same IntraISACross arrangement as galaxybook4-pro360, only the
      arch differs. It used to be ~50 lines duplicated in this file, including
      its own copy of the i686 escape hatch guarded on "znver3" rather than
      "meteorlake" -- the same fix written twice because there was nowhere
      shared to put it.

      qtPatches stays off: pkgs-config.nix is meteorlake-specific qtbase
      patching and yulee-sandbox test exclusions, none of which applies here.
    */
    tuning = {
      # build-time accelerators for the whole tuned host set (tuning/heavy.nix).
      # Content addressing is its own feature now, my.ca-derivations below.
      heavy.enable = true;
      # The per-user half of the classifier (/var/lib/tuning-cache/<host>,
      # tuning-refresh); its one-time migration runs after this switch,
      # victus-15 first (docs/multiuser-design.md, Running the migration).
      userCache.enable = true;
      # Literal, and it must stay one -- see the note in galaxybook4-pro360.
      enable = true;
      march = "znver3";
      intraISACross.enable = true;
      o3.enable = true;
      lto.enable = true;
      upstreamTools.enable = true;
      refreshTool.enable = true;
    };
    # Step 1 (the daemon flag) and step 2 (the tuned host set content-
    # addressed). Set explicitly: tuning no longer implies it.
    ca-derivations.enable = true;
    # Needs ca-derivations ALREADY live on the daemon that evaluates and on
    # every builder -- forcing drvPath writes the derivation through the
    # daemon, which is what rejects it, so no client flag helps. yulee has it
    # in nix.conf; galaxybook and victus-15 need the transient drop-in in
    # features/nix/ca-derivations' header before their first switch with this on.
    # ON together: packages = "tuned" needs stripRefChecks, because a derivation
    # anywhere downstream of a CA one gets a deferred output path and any
    # reference check naming it then holds a placeholder nix rejects. 36 of
    # 919 candidates carry such a check; clearing them is the price.
    ca-derivations.packages = "tuned";
    ca-derivations.stripRefChecks = true;
    ccache.enable = true;
    # Cross-derivation reuse: patched ccache + per-package random seed. Pairs
    # with ca-derivations.packages rather than competing with it -- CA cuts off when a
    # dependency rebuilds to identical BYTES, this one when it rebuilds to
    # different bytes but identical HEADERS.
    ccache.crossDerivation.enable = true;
    # sccache for the tuned set's Rust packages, shared across packages through
    # a fixed vendor path (features/nix/ccache/sccache.nix).
    ccache.rust.enable = true;
    # Builds for galaxybook's daemon as the trusted "nix-ssh" account; the
    # people on this machine are untrusted (registry).
    remote-builder.server = {
      enable = true;
      # Further clients' builder keys, one per client host (a client with its
      # own hand-installed key, sshKeySecret = null). dell-latitude's is
      # /etc/nix/remote-builder/ssh_key.pub there; benjamin has to provide it.
      # Not invented, so the list stays empty until he does:
      #   extraKeys = [ "ssh-ed25519 AAAA... root@dell-latitude" ];
      extraKeys = [ ];
    };
    ccache.builder = {
      enable = true;
      # yulee's write-behind stage, mounted read-only over Tailscale, so a
      # build interrupted there resumes warm here. yulee mounts ours the same
      # way by hand (features/ccache/yulee.md §5).
      peers.yulee = { host = "100.64.0.1"; };
    };
    # sccache's cap on this builder (sccache.toml). Kept at the 10G default on
    # purpose: NVMe wear on this machine is a concern.
    ccache.rust.maxSize = "10G";
  };

  /*
    Declared accounts are the whole truth here, so every one of them needs a
    hashedPasswordFile or it becomes unloginnable at the first switch --
    features/users asserts exactly that. root is not a my.users account (it is
    not a human), so its hash is set directly.
  */
  users.mutableUsers = false;
  # Same hash as r0k0r, from the same secret -- my.users declares it, so this
  # only has to name the path it decrypts to. root is not a my.users account
  # (it is not a human), which is why it is set directly here.
  users.users.root.hashedPasswordFile = "/run/agenix/hashed-password-r0k0r";

  networking.firewall.enable = false;
  services.openssh.enable = true;
  /*
    Drop clients that have gone away. Remote builds arrive as ssh-ng sessions, each
    with a root nix-daemon worker behind it; when the laptop's end vanished without a
    FIN (suspend, lid close, a network/route change), sshd kept the half-open session
    -- TCP keepalive alone waits 2h+ -- and its worker kept its store path locks. On
    2026-10-08 one such worker held basedpyright's .lock for 2.5h while four new
    workers queued behind it, and the laptop's build sat on "waiting for the upload
    lock" indefinitely. 30s x 4 unanswered probes: a dead client is gone in ~2min.
  */
  services.openssh.settings = {
    ClientAliveInterval = 30;
    ClientAliveCountMax = 4;
  };

  /*
    Plain Tailscale, not features/headscale -- this talks to Tailscale's own
    coordination server. The pre-auth key was an untracked
    /var/lib/tailscale/authkey; declared here rather than behind a feature
    option because services.tailscale is configured raw here too.

    Lowest-risk of the four secrets on this host: the key is read once by
    `tailscale up` and is inert while the node stays authenticated, so a
    failure costs a re-auth rather than access.
  */
  age.secrets.tailscale-authkey.file = ../../age/tailscale-authkey-victus-15.age;

  services.tailscale = {
    enable = true;
    authKeyFile = "/run/agenix/tailscale-authkey";
    # Declared, not a hidden pref: it was off on this node ("Tailscale DNS:
    # disabled"), so tailnet names did not resolve here at all.
    extraSetFlags = [ "--accept-dns=true" ];
  };

  /*
    DNS through systemd-resolved, as on galaxybook4-pro360 (see the reasoning
    there): tailscale registers MagicDNS on tailscale0 through resolved's API
    and NetworkManager hands each link's servers to resolved, instead of both
    rewriting /etc/resolv.conf. NetworkManager switches to resolved by itself
    when this is on. globaltun's DNS takeover then uses the same resolved
    drop-in as on galaxybook (openresolv was the fallback for this host).
  */
  services.resolved.enable = true;

  # Clamshell mode -- this host runs closed-lid as a remote builder.
  services.logind.settings.Login = {
    HandleLidSwitch = "ignore";
    HandleLidSwitchExternalPower = "ignore";
  };

  boot.kernelPackages = pkgs.linuxPackages_latest;

  /*
    This host builds its own tuned toolchain, which no public cache has: a GC
    without keep-outputs deletes it, and the next change to a tuned package
    compiles LLVM again. Costs about 110 GiB of store (2026-12-26). To drop it
    all once: `sudo nix-collect-garbage --option keep-outputs false`.
  */
  nix.settings.keep-outputs = true;

  system.stateVersion = "26.05";
}

{ config, pkgs, ... }:
{
  nixpkgs.hostPlatform = "x86_64-linux";
  system.stateVersion = "26.05";

  boot.loader.systemd-boot = {
    enable = true;
    # a kernel+initrd pair is ~56M and the ESP 500M; a full ESP makes every auto-upgrade fail
    configurationLimit = 6;
  };
  boot.loader.efi.canTouchEfiVariables = true;
  boot.tmp.cleanOnBoot = true;

  users.mutableUsers = false;
  users.users.root.hashedPassword = "!";
  users.users.leier = {
    isNormalUser = true;
    extraGroups = [ "wheel" ];
    # doas prompts for it; sshd stays key-only
    hashedPasswordFile = config.secrets.secrets."leier/password_hash".path;
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICKkHlDWS9S4YWSPSah1Pea5Jpt6+zasaPed0cR2FFhh"
    ];
  };

  services.openssh = {
    enable = true;
    openFirewall = false;
    # wg0 only, so sshd never listens on the LAN interface
    listenAddresses = [
      {
        addr = "10.0.0.1";
        port = 22;
      }
    ];
    hostKeys = [
      {
        path = "/etc/ssh/ssh_host_ed25519_key";
        type = "ed25519";
      }
    ];
    settings = {
      PermitRootLogin = "no";
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      AllowUsers = [ "leier" ];
    };
  };

  # else sshd can start before 10.0.0.1 is on wg0, fail to bind and hit its start limit
  systemd.services.sshd = {
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
  };

  security.sudo.enable = false;
  security.doas = {
    enable = true;
    extraRules = [
      {
        groups = [ "wheel" ];
        # no noPass (code running as leier would be root), no keepEnv (it leaks XDG_RUNTIME_DIR)
        setEnv = [
          "LANG"
          "NIX_PATH"
        ];
      }
    ];
  };

  security.auditd = {
    enable = true;
    # NixOS sets no log-size limit by default, so audit.log grows unbounded
    settings = {
      max_log_file = 50;
      num_logs = 5;
      max_log_file_action = "rotate";
    };
  };
  # the kernel queues events until auditd starts, and 1024 overflowed at boot (audit_lost)
  security.audit.backlogLimit = 8192;
  # targeted, not a blanket execve rule: a busy k8s node would drown in those
  security.audit.rules = [
    # drop unconditional kernel BPF/netfilter chatter (~95% of audit volume from systemd, Cilium and runc)
    "-a exclude,always -F msgtype=BPF"
    "-a exclude,always -F msgtype=NETFILTER_CFG"
    "-a always,exit -F arch=b64 -S execve -F euid=0 -F auid>=1000 -F auid!=unset -k root_exec"
    # the two ways to own this host: the secrets file and the doas policy
    "-w /var/lib/secrets.yaml -p rwa -k secrets_file"
    "-w /etc/doas.conf -p wa -k privilege"
    "-a always,exit -F arch=b64 -S init_module,finit_module,delete_module -k modules"
  ];

  programs.nano.enable = false;
  programs.neovim = {
    enable = true;
    defaultEditor = true;
  };

  console.keyMap = "no";
  i18n.defaultLocale = "en_DK.UTF-8";
  time.timeZone = "Europe/Oslo";
  services.timesyncd.servers = [
    "0.no.pool.ntp.org"
    "1.no.pool.ntp.org"
    "2.no.pool.ntp.org"
    "3.no.pool.ntp.org"
  ];
  # gate time-sync.target on NTP sync with a timeout so a skewed RTC is fixed before k3s starts without blocking offline boots
  systemd.additionalUpstreamSystemUnits = [ "systemd-time-wait-sync.service" ];
  systemd.services.systemd-time-wait-sync = {
    wantedBy = [ "time-sync.target" ];
    wants = [ "network-online.target" ];
    after = [
      "network-online.target"
      "systemd-timesyncd.service"
    ];
    serviceConfig.TimeoutStartSec = "60s";
  };

  documentation.enable = false;
  documentation.man.enable = false;

  nix = {
    channel.enable = false;
    settings = {
      experimental-features = [
        "nix-command"
        "flakes"
      ];
      flake-registry = "";
      auto-optimise-store = true;
      # not trusted-users: that is root without doas
      allowed-users = [ "@wheel" ];
    };
    gc = {
      automatic = true;
      dates = "weekly";
      options = "--delete-older-than 30d";
    };
  };

  system.autoUpgrade = {
    enable = true;
    flake = "git+https://github.com/leierx/homelab.git?ref=main#loft01";
    # --upgrade is a no-op with flakes; nixpkgs moves via Renovate's flake.lock PRs
    upgrade = false;
    flags = [ "-L" ];
    dates = "Fri 02:00";
    randomizedDelaySec = "30min";
    fixedRandomDelay = true;
    allowReboot = true;
    # kernel updates finishing after `upper` are only staged until next week; 04:00 keeps the house asleep
    rebootWindow = {
      lower = "02:00";
      upper = "04:00";
    };
  };

  programs.git.enable = true;
  programs.tmux.enable = true;
  environment.systemPackages = with pkgs; [
    doas-sudo-shim
    jq
    kubevirt
    wireguard-tools
  ];

  secrets.secrets = {
    # users are updated before other secrets are installed
    "leier/password_hash".neededForUsers = true;
    "ssh/host_ed25519_key" = {
      mode = "0600";
      path = "/etc/ssh/ssh_host_ed25519_key";
    };
  };
}

{ config, ... }:
{
  hardware.cpu.intel.updateMicrocode = true;
  hardware.enableRedistributableFirmware = true;
  boot.kernelModules = [
    "kvm-intel"
    "hpwdt"
  ];
  # not modules_disabled: k8s loads modules on demand
  boot.kernel.sysctl = {
    "kernel.kexec_load_disabled" = 1;
    "fs.suid_dumpable" = 0;
    # NixOS only sets kptr_restrict=1, and these are unset
    "kernel.kptr_restrict" = 2;
    "kernel.dmesg_restrict" = 1;
    "kernel.perf_event_paranoid" = 3;
    "kernel.unprivileged_bpf_disabled" = 1;
    # the usual primitives behind a kernel privilege escalation, and nothing here uses either
    "kernel.io_uring_disabled" = 2;
    "vm.unprivileged_userfaultfd" = 0;
    "kernel.yama.ptrace_scope" = 1;
    "net.core.bpf_jit_harden" = 1;
  };
  boot.kernelParams = [
    "slab_nomerge"
    "init_on_alloc=1"
    "page_alloc.shuffle=1"
    "randomize_kstack_offset=on"
    "vsyscall=none"
    "debugfs=off"
    # the file hashes in Tetragon's exec tripwire events; the kernel defaults to sha1
    "ima_hash=sha256"
    # kubelet doesn't count ARC as reclaimable, so an uncapped ARC triggers pod evictions
    "zfs.zfs_arc_max=68719476736"
    # the BIOS Power Regulator is in OS Control mode, so this governor alone decides P-states;
    # not powerManagement.cpuFreqGovernor, which tries to load schedutil as a module, but it is built in
    "cpufreq.default_governor=schedutil"
  ];
  # stops unprivileged socket() from autoloading them; root can still modprobe
  boot.blacklistedKernelModules = [
    "appletalk"
    "atm"
    "ax25"
    "can"
    "llc2"
    "n_hdlc"
    "netrom"
    "psnap"
    # the unused Fibre Channel HBA, whose driver only logs errors under debugfs=off
    "qla2xxx"
    "rds"
    "rose"
    "tipc"
    "x25"
  ];
  # iLO resets the box if systemd stops petting the watchdog
  systemd.settings.Manager.RuntimeWatchdogSec = "30s";

  services.smartd = {
    enable = true;
    # clear of the Friday upgrade window
    defaults.monitored = "-a -s (S/../.././05|L/../../3/03)";
  };
  services.irqbalance.enable = true;

  networking.hostId = builtins.substring 0 8 (
    builtins.hashString "sha256" config.networking.hostName
  );
  boot.supportedFilesystems = [ "zfs" ];
  boot.zfs.extraPools = [ "tank" ];
  boot.zfs.forceImportRoot = false;
  services.zfs.autoScrub.enable = true;
  # tank is all spinning disks, which can't trim; fstrim still covers the NVMe
  services.zfs.trim.enable = false;

  # node-exporter sees pool health but not fill: every dataset mounts under the kubelet dir it skips
  systemd.services.zpool-metrics = {
    description = "ZFS pool capacity for node-exporter's textfile collector";
    path = [ config.boot.zfs.package ];
    serviceConfig = {
      Type = "oneshot";
      StateDirectory = "node-exporter";
      StateDirectoryMode = "0755";
      CapabilityBoundingSet = "";
      LockPersonality = true;
      NoNewPrivileges = true;
      PrivateNetwork = true;
      PrivateTmp = true;
      ProtectClock = true;
      ProtectControlGroups = true;
      ProtectHome = true;
      ProtectHostname = true;
      ProtectKernelLogs = true;
      ProtectKernelModules = true;
      ProtectKernelTunables = true;
      ProtectSystem = "strict";
      RestrictNamespaces = true;
      RestrictRealtime = true;
      RestrictSUIDSGID = true;
      SystemCallArchitectures = "native";
    };
    script = ''
      out=/var/lib/node-exporter/zpool.prom
      # captured first, so a failing zpool fails the unit instead of writing an empty file
      pools=$(zpool list -Hp -o name,size,allocated)
      while read -r name size allocated; do
        echo "zpool_size_bytes{zpool=\"$name\"} $size"
        echo "zpool_allocated_bytes{zpool=\"$name\"} $allocated"
      done <<<"$pools" > "$out.tmp"
      mv "$out.tmp" "$out"
    '';
  };
  systemd.timers.zpool-metrics = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "1min";
      OnUnitActiveSec = "5min";
    };
  };
}

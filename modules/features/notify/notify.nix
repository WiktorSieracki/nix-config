let
  scripts = pkgs: rec {
    notify-phone = pkgs.writeShellApplication {
      name = "notify-phone";
      runtimeInputs = [pkgs.coreutils pkgs.curl];
      text = builtins.readFile ./notify-phone.sh;
    };
    notify-failure = pkgs.writeShellApplication {
      name = "notify-failure";
      runtimeInputs = [notify-phone pkgs.coreutils];
      text = builtins.readFile ./notify-failure.sh;
    };
    smartd-mailer = pkgs.writeShellApplication {
      name = "smartd-mailer";
      runtimeInputs = [notify-phone pkgs.coreutils];
      text = builtins.readFile ./smartd-mailer.sh;
    };
  };

  # systemd applies `service.d` to every service, also to ones other packages
  # bring and to `systemd-run`. The same file name in a more specific directory
  # wins, and an empty file takes the setting away again.
  dropIns = pkgs:
    pkgs.runCommand "notify-drop-ins" {} ''
      for manager in system user; do
        dir=$out/etc/systemd/$manager
        mkdir -p $dir/service.d $dir/notify-failure@.service.d
        printf '[Unit]\nOnFailure=notify-failure@%%n.service\n' > $dir/service.d/50-notify-failure.conf
        touch $dir/notify-failure@.service.d/50-notify-failure.conf
      done
      # Programs from the launcher or autostart: `crash-report` watches those,
      # and closing one is no reason for a message.
      mkdir -p $out/etc/systemd/user/app-.service.d
      touch $out/etc/systemd/user/app-.service.d/50-notify-failure.conf
    '';
in {
  # Failed services, dying disks and anything a script wants to say reach the
  # phone. A host needs a topic to send to before it enables this: see notes.md.
  flake.modules.nixos.notify = {
    lib,
    pkgs,
    hostUsers ? {},
    ...
  }: let
    inherit (scripts pkgs) notify-phone notify-failure smartd-mailer;
    sender = {
      description = "Tell the phone that %i failed";
      # systemd-run in a loop must not turn the sender into a failed unit.
      startLimitIntervalSec = 0;
      # Without this the sender asks for sysinit.target. When a part of that very
      # target fails, asking again starts that part again, which fails again: the
      # machine never finishes booting.
      unitConfig.DefaultDependencies = false;
      conflicts = ["shutdown.target"];
      before = ["shutdown.target"];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${lib.getExe notify-failure} %i";
        RuntimeDirectory = "notify-failure";
        RuntimeDirectoryPreserve = true;
      };
    };
  in {
    environment.systemPackages = [notify-phone];

    systemd = {
      packages = [(dropIns pkgs)];
      services."notify-failure@" = sender;
      user.services."notify-failure@" = sender;
    };

    # Harmless without `hardware-health`, which is what turns smartd on.
    services.smartd.notifications.mail = {
      enable = true;
      mailer = lib.getExe smartd-mailer;
    };

    # User services send as their own account.
    users.groups.notify.members = builtins.attrNames hostUsers;
    sops.secrets.notifyUrl = {
      group = "notify";
      mode = "0440";
    };
  };

  flake.featureMeta.notify = {
    requires = ["sops"];
    kind = "cli";
    provides = {
      systemBins = ["notify-phone"];
      files = [
        "/etc/systemd/system/service.d/50-notify-failure.conf"
        "/etc/systemd/user/service.d/50-notify-failure.conf"
      ];
    };
  };

  # feature test: the receiver is a real ntfy server inside the VM.
  flake.featureTests.notify = {
    # A home-manager part, so that the VM has the `tester` account.
    extraHmModules = [{}];
    extraNixosModules = [
      ({
        lib,
        pkgs,
        ...
      }: {
        # What the loader passes on a host.
        _module.args.hostUsers = lib.mkForce {tester = ["notify"];};
        sops.secrets = lib.mkForce {};
        sops.templates = lib.mkForce {};
        sops.age.sshKeyPaths = lib.mkForce [];
        # Where sops would put it, with the same owner and mode.
        systemd.tmpfiles.rules = [
          "d /run/secrets 0751 root root -"
          "f /run/secrets/notifyUrl 0440 root notify - http://127.0.0.1:2586/stand-in-topic"
        ];

        environment.systemPackages = [pkgs.curl pkgs.jq];
        users.users.tester.linger = true;
        services = {
          ntfy-sh = {
            enable = true;
            settings = {
              base-url = "http://127.0.0.1:2586";
              listen-http = "127.0.0.1:2586";
            };
          };
          smartd.enable = true;
        };
        virtualisation.qemu.options = [
          "-blockdev driver=null-co,node-name=smartnvme,size=1073741824"
          "-device nvme,serial=notify0,drive=smartnvme"
        ];

        # The real sender keeps trying for about a minute.
        systemd.services."notify-failure@".environment.NOTIFY_RETRY_DELAY = "2";

        # Fails, waits, starts again, for ever: the shape of the T3 Code unit.
        systemd.services.crash-loop = {
          startLimitIntervalSec = 0;
          serviceConfig = {
            ExecStart = "${pkgs.coreutils}/bin/false";
            Restart = "on-failure";
            RestartSec = 1;
          };
        };
        # Instances 130 and 143: what they answer SIGTERM with.
        systemd.services."polite@".serviceConfig.ExecStart = "${pkgs.writeShellScript "polite" ''
          trap "exit $1" TERM
          while true; do ${pkgs.coreutils}/bin/sleep 0.2; done
        ''} %i";
      })
    ];
    testScript = builtins.readFile ./test.py;
  };
}

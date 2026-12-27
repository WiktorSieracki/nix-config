{config, ...}: {
  # Fingerprint at the login screen. Enter on an empty password field asks for
  # the finger; a typed password works exactly as before and never waits for the
  # reader.
  flake.modules.nixos.fingerprint = {
    config,
    lib,
    pkgs,
    utils,
    ...
  }: let
    pam = "${config.security.pam.package}/lib/security";
    emptyPassword = pkgs.writeShellScript "empty-password" ''
      [ "$(${pkgs.coreutils}/bin/tr -d '\0' | ${pkgs.coreutils}/bin/wc -c)" -eq 0 ]
    '';

    # A finger gives no password, so the login keyring would stay locked and ask
    # for one right after login. Its password can be stored encrypted by the TPM
    # instead (`fingerprint-keyring`, once per account).
    credential = ''"''${XDG_CONFIG_HOME:-$HOME/.config}/fingerprint/login-keyring.cred"'';
    locked = ''
      locked() {
        [ "$(busctl --user get-property org.freedesktop.secrets \
          /org/freedesktop/secrets/collection/login \
          org.freedesktop.Secret.Collection Locked 2>/dev/null)" = "b true" ]
      }
    '';
    fingerprint-keyring = pkgs.writeShellApplication {
      name = "fingerprint-keyring";
      runtimeInputs = [config.systemd.package pkgs.coreutils];
      text = ''
        credential=${credential}
        if [ "''${1:-}" = remove ]; then
          rm -f "$credential"
          echo "Removed. After a fingerprint login the keyring asks for its password again."
          exit
        fi
        IFS= read -rsp "Password you log in with: " password && echo
        # The keyring's password is the login password; refuse a typo now rather
        # than fail silently at the next login.
        # unix_chkpwd wants it terminated by a zero byte.
        if ! printf '%s\0' "$password" | /run/wrappers/bin/unix_chkpwd "$(id -un)" nullok; then
          echo "That is not your login password, nothing was saved." >&2
          exit 1
        fi
        umask 077
        mkdir -p "$(dirname "$credential")"
        printf '%s' "$password" | systemd-creds encrypt --user --with-key=host+tpm2 --name=login-keyring - "$credential.new"
        mv "$credential.new" "$credential"
        echo "Saved. Run this again after changing your password."
      '';
    };
    unlock = pkgs.writeShellApplication {
      name = "fingerprint-keyring-unlock";
      runtimeInputs = [config.systemd.package pkgs.python3];
      text = ''
        ${locked}
        # Already open: this login used the password.
        locked || exit 0
        systemd-creds decrypt --user --name=login-keyring ${credential} - \
          | python3 ${./unlock-keyring.py}
      '';
    };
  in {
    config = lib.mkIf config.services.displayManager.sddm.enable {
      # Instead of the `login` substack, which a tty login uses too.
      security.pam.services.sddm.rules.auth = lib.mkForce (utils.pam.autoOrderRules [
        {
          name = "unix-early";
          control = "optional";
          modulePath = "${pam}/pam_unix.so";
          settings.likeauth = true;
        }
        {
          # Nothing typed: jump over the next two, to the finger.
          name = "empty-password";
          control = "[success=2 default=ignore]";
          modulePath = "${pam}/pam_exec.so";
          args = ["quiet" "expose_authtok" "${emptyPassword}"];
        }
        {
          name = "gnome_keyring";
          control = "optional";
          modulePath = "${pkgs.gnome-keyring}/lib/security/pam_gnome_keyring.so";
        }
        {
          name = "unix";
          control = "[success=done new_authtok_reqd=done default=die]";
          modulePath = "${pam}/pam_unix.so";
          settings = {
            likeauth = true;
            try_first_pass = true;
          };
        }
        {
          name = "fprintd";
          control = "sufficient";
          modulePath = "${config.services.fprintd.package}/lib/security/pam_fprintd.so";
          settings = {
            max-tries = 5;
            timeout = 15;
          };
        }
        {
          name = "deny";
          control = "required";
          modulePath = "${pam}/pam_deny.so";
        }
      ]);

      environment.systemPackages = [fingerprint-keyring];
      systemd.user.services.fingerprint-keyring = {
        description = "Unlock the login keyring after a fingerprint login";
        # Before the session's programs, which ask for their secrets at once.
        wantedBy = ["graphical-session-pre.target"];
        before = ["graphical-session-pre.target"];
        unitConfig.ConditionPathExists = "%E/fingerprint/login-keyring.cred";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe unlock;
          TimeoutStartSec = 20;
        };
      };
    };
  };

  # The real greeter with a virtual reader and a virtual TPM. Not the feature
  # test: that one runs without a desktop.
  perSystem = {pkgs, ...}: {
    checks.fingerprint-login = config.flake.featureTestLib.mkFeatureTest {
      inherit pkgs;
      feature = "fingerprint";
      requires = ["desktop" "sddm-theme"];
      extraNixosModules = [
        {
          virtualisation = {
            memorySize = 3072;
            cores = 2;
            tpm.enable = true;
          };
          security.tpm2.enable = true;
          services.gnome.gnome-keyring.enable = true;
          services.xserver.desktopManager.xterm.enable = true;
          environment.systemPackages = [pkgs.socat];
          systemd.services.fprintd.environment.FP_VIRTUAL_DEVICE = "/var/lib/fprint/virtual.sock";
          users.users.tester = {
            isNormalUser = true;
            password = "forest";
          };
        }
      ];
      testScript = ''
        def scan(finger):
            machine.wait_until_succeeds(
                f"echo 'SCAN {finger}' | socat -t2 - UNIX-CONNECT:/var/lib/fprint/virtual.sock", timeout=30
            )

        def user(command):
            return "systemd-run -M tester@ --user --wait --pipe --quiet -E PATH=$PATH " + command

        def sessions():
            return int(machine.succeed("journalctl -b | grep -c 'sddm:session): session opened for user tester' || true"))

        def greeter():
            machine.wait_until_succeeds("pgrep -f sddm-greeter-qt6", timeout=120)
            machine.sleep(15)

        def logged_in(count):
            machine.wait_until_succeeds(
                f"[ $(journalctl -b | grep -c 'sddm:session): session opened for user tester') -eq {count} ]", timeout=40
            )
            machine.wait_until_succeeds("pgrep -u tester -f keyring-daemon", timeout=60)
            machine.sleep(5)

        def log_out():
            machine.succeed("loginctl terminate-user tester")
            machine.wait_until_fails("pgrep -u tester -f keyring-daemon", timeout=60)
            machine.succeed("systemctl restart display-manager")
            greeter()

        def keyring_locked():
            return "true" in machine.succeed(user(
                "busctl --user get-property org.freedesktop.secrets /org/freedesktop/secrets/collection/login "
                "org.freedesktop.Secret.Collection Locked"
            ))

        machine.wait_for_unit("multi-user.target")
        machine.succeed("systemd-run --unit=enroll --remain-after-exit $(command -v fprintd-enroll) -f right-index-finger tester")
        for _ in range(5):
            scan("right")
            machine.sleep(1)
        machine.wait_until_succeeds("journalctl -u enroll | grep enroll-completed", timeout=30)
        greeter()
        machine.screenshot("greeter")

        with subtest("a wrong password is refused without waiting for a finger"):
            machine.send_chars("wrong\n")
            machine.sleep(8)
            machine.fail("journalctl -b -u display-manager | grep -i 'finger'")
            assert sessions() == 0
            machine.screenshot("wrong-password")

        with subtest("a password logs in and opens the keyring"):
            machine.send_chars("forest\n")
            logged_in(1)
            assert not keyring_locked(), "keyring locked after a password login"

        with subtest("foreign fingers are refused, the password still works after them"):
            log_out()
            machine.send_chars("\n")
            for _ in range(5):
                scan("stranger")
                machine.sleep(1)
                machine.screenshot("refused-finger")
            machine.sleep(8)
            assert sessions() == 1, "a foreign finger logged in"
            machine.screenshot("finger-gave-up")
            machine.send_chars("forest\n")
            logged_in(2)

        with subtest("the finger logs in, also after a refused touch"):
            log_out()
            machine.send_chars("\n")
            machine.sleep(3)
            machine.screenshot("waiting-for-finger")
            scan("stranger")
            machine.sleep(1)
            scan("right")
            logged_in(3)
            assert keyring_locked(), "nothing should have opened the keyring yet"

        with subtest("the stored password opens the keyring"):
            bash = "/run/current-system/sw/bin/bash -c "
            refused = machine.fail(user(bash + "'echo nope | fingerprint-keyring 2>&1'"))
            assert "nothing was saved" in refused, refused
            print(machine.succeed(user(bash + "'echo forest | fingerprint-keyring 2>&1'")))
            machine.fail("grep -a forest /home/tester/.config/fingerprint/login-keyring.cred")
            machine.succeed(user("systemctl --user start fingerprint-keyring.service"))
            assert not keyring_locked(), "keyring still locked"

        with subtest("no finger: the field is usable again after a while"):
            log_out()
            machine.send_chars("\n")
            machine.sleep(25)
            machine.send_chars("forest\n")
            logged_in(4)
      '';
    };
  };
}

import json

TOPIC = "http://127.0.0.1:2586/stand-in-topic/json?poll=1"


def messages():
    out = machine.succeed(f"curl -sf '{TOPIC}'")
    return [json.loads(line) for line in out.splitlines() if line]


def titles():
    return [m["title"] for m in messages()]


def wait_for(title):
    machine.wait_until_succeeds(f"curl -sf '{TOPIC}' | jq -e 'select(.title == \"{title}\")'", timeout=30)


machine.wait_for_open_port(2586)
machine.wait_for_unit("default.target", "tester")
assert titles() == [], f"a plain boot sent {titles()}"

# By hand, as an ordinary account.
machine.succeed("su - tester -c 'notify-phone Done \"the switch has finished\"'")
wait_for("Done")

# A failing system service and a failing user service: one message each.
machine.succeed("systemd-run --unit=broken false")
wait_for("machine: broken.service failed")
machine.succeed("systemd-run --user --machine=tester@ --unit=broken-user /run/current-system/sw/bin/false")
wait_for("machine: broken-user.service failed")
by_title = {m["title"]: m["message"] for m in messages()}
print(json.dumps(by_title, indent=2))
assert by_title["machine: broken.service failed"] == "system service. Result: exit-code (exited, 1)"
assert by_title["machine: broken-user.service failed"] == "service of tester. Result: exit-code (exited, 1)"

# A service that fails again and again sends one message.
machine.succeed("systemctl start --no-block crash-loop.service")
machine.wait_until_succeeds("test $(systemctl show -P NRestarts crash-loop.service) -ge 10", timeout=40)
assert titles().count("machine: crash-loop.service failed") == 1, titles()
machine.succeed("systemctl stop crash-loop.service")

# A stop is not a failure, not even for a program that answers it with an error.
for status in [130, 143]:
    unit = f"polite@{status}.service"
    machine.succeed(f"systemctl start {unit} && sleep 1 && systemctl stop {unit}")
    machine.wait_until_succeeds(f"journalctl -u 'notify-failure@{unit}.service' | grep -q Finished", timeout=10)

# A program somebody started from the launcher is not a service to report.
machine.succeed("systemd-run --user --machine=tester@ --unit=app-editor /run/current-system/sw/bin/false")

# smartd's own hook, fired with a fake warning.
conf = machine.succeed("systemctl cat smartd.service | grep -o '/nix/store/[^ ]*smartd.conf' | head -1").strip()
hook = machine.succeed(f"grep -o '/nix/store/[^ ]*smartd-notify.sh' {conf} | head -1").strip()
machine.succeed(
    "SMARTD_DEVICE=/dev/nvme0 SMARTD_DEVICETYPE=nvme SMARTD_DEVICESTRING=/dev/nvme0"
    f" SMARTD_FAILTYPE=Health SMARTD_MESSAGE=staged {hook}"
)
wait_for("machine: disk problem")

# A reboot sends nothing, with a program running that answers SIGTERM with an error.
machine.succeed("systemctl start polite@130.service")
before = titles()
machine.shutdown()
machine.start()
machine.wait_for_unit("multi-user.target")
machine.wait_for_unit("default.target", "tester")
machine.wait_for_open_port(2586)
assert titles() == before, f"the reboot sent {titles()[len(before):]}"

# No receiver: the sender gives up by itself, and is not a failure to report.
machine.succeed("systemctl stop ntfy-sh.service")
machine.succeed("systemd-run --unit=broken-offline false")
sender = "notify-failure@broken-offline.service.service"
machine.wait_until_succeeds(f"journalctl -u {sender} | grep -q 'could not send'", timeout=70)
machine.wait_until_succeeds(f"test $(systemctl show -P ActiveState {sender}) = inactive", timeout=10)
machine.fail("systemctl list-units --all --plain | grep 'notify-failure@notify-failure'")

machine.succeed("systemctl start ntfy-sh.service")
machine.wait_for_open_port(2586)
print("sent:", titles())
assert sorted(titles()) == sorted([
    "Done",
    "machine: broken.service failed",
    "machine: broken-user.service failed",
    "machine: crash-loop.service failed",
    "machine: disk problem",
]), titles()

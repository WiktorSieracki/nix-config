import json
import shlex


def sample():
    machine.succeed("systemctl start usage-history.service")


def ask(sql):
    code = f"import sqlite3; print(sqlite3.connect('/var/lib/usage-history/history.db').execute({sql!r}).fetchall())"
    return machine.succeed(f"python3 -c {shlex.quote(code)}")


def history():
    out = machine.succeed("su - tester -c 'usage-history --json'")
    return json.loads(out)


with subtest("the accounting runs and a first sample is taken"):
    sample()
    machine.succeed("test -s /run/usage-history/accounting")

with subtest("a command that runs for a moment is noticed"):
    machine.succeed("su - tester -c 'tree /etc/usage-history'")
    machine.succeed("cp $(readlink -f /run/current-system/sw/bin/sleep) /tmp/private-project")
    machine.execute("/tmp/private-project 0.1 --token=hunter2")
    machine.succeed("systemd-run --unit=long-one sleep 98765 && systemd-run --unit=eater sh -c 'while :; do :; done'")
    machine.execute("systemctl start broken.service")
    machine.succeed("sleep 5")
    sample()
    result = history()
    print(json.dumps(result, indent=1))
    [tree] = [one for one in result["programs"] if one["package"] == "tree"]
    assert tree["last_used"] and tree["features"], tree

with subtest("CPU time and memory of services and programs"):
    cpu = {one["name"]: one["cpu_hours"] for one in result["last_24_hours"]["most_cpu"]}
    assert "eater.service" in list(cpu)[:5], cpu
    seconds = ask("SELECT cpu FROM usage WHERE span = 'hour' AND name = 'eater.service'")
    assert 2 < float(seconds.strip("[](), \n")) < 60, seconds

with subtest("what fails is listed, now and in the past"):
    assert "broken.service" in [one["name"] for one in result["failing"]["services"]], result["failing"]
    assert any("broken.service" in one["text"] for one in result["failing"]["now"]), result["failing"]
    assert not result["unused"]["ready"] and not result["unused"]["programs"], result["unused"]
    assert not [note for note in result["notes"] if "history" in note], result["notes"]

with subtest("no arguments and no names of private programs"):
    for secret in ["hunter2", "private-project", "98765"]:
        machine.fail(f"grep -r {secret} /var/lib/usage-history")
    machine.fail("grep -rE 'hunter2|private-project' /run/usage-history/state.json")
    assert "hunter2" not in json.dumps(result) and "private-project" not in json.dumps(result)

with subtest("only root and wheel can read it, and nobody writes by asking"):
    machine.fail("su - stranger -c 'cat /var/lib/usage-history/history.db'")
    machine.fail("su - stranger -c 'ls /run/usage-history'")
    before = machine.succeed("sha256sum /var/lib/usage-history/history.db; ls /var/lib/usage-history")
    machine.succeed("usage-history")
    after = machine.succeed("sha256sum /var/lib/usage-history/history.db; ls /var/lib/usage-history")
    assert before == after

with subtest("the collector has no network"):
    shown = machine.succeed("systemctl show usage-history.service -p PrivateNetwork -p RestrictAddressFamilies")
    assert "PrivateNetwork=yes" in shown, shown

with subtest("old data goes"):
    machine.succeed(
        "python3 -c \"import sqlite3; db = sqlite3.connect('/var/lib/usage-history/history.db');"
        " db.execute('INSERT INTO used VALUES (?, 1)', ('ancient',)); db.commit()\""
    )
    sample()
    assert "ancient" not in ask("SELECT name FROM used")
    machine.fail("grep ancient /var/lib/usage-history/history.db")

with subtest("turning it off turns the kernel's accounting off"):
    machine.succeed("systemctl stop usage-history-accounting.service")
    size = "stat -c %s /run/usage-history/accounting"
    first = machine.succeed(size)
    machine.succeed("for i in 1 2 3; do sleep 0; done")
    assert machine.succeed(size) == first

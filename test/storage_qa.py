"""Opt-in storage QA. See docs/M5-QA.md for expected results and prerequisites."""
import argparse
import contextlib
import datetime
import errno
import json
import os
from pathlib import Path
import shlex
import shutil
import sqlite3
import statistics
import subprocess
import sys
import tempfile
import time


def run(*args, **kwargs):
    return subprocess.run(args, check=True, capture_output=True, text=True,
                          timeout=60, **kwargs).stdout.strip()


def wait(probe, timeout=15):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if probe():
            return
        time.sleep(.05)
    raise TimeoutError("condition not met")


@contextlib.contextmanager
def small_volume(root):
    if sys.platform != "darwin":
        raise RuntimeError("disk test needs a macOS disk image")
    mount = root / "volume"
    mount.mkdir()
    image = root / "scratch.dmg"
    run("hdiutil", "create", "-size", "64m", "-fs", "HFS+", "-volname", "par-qa", image)
    run("hdiutil", "attach", "-nobrowse", "-noautoopen", "-mountpoint", mount, image)
    try:
        yield mount
    finally:
        run("hdiutil", "detach", mount)


def fill(mount):
    # Never write to the parent filesystem, even on a failed mount.
    if (not os.path.ismount(mount) or mount.stat().st_dev == mount.parent.stat().st_dev
            or shutil.disk_usage(mount).total > 64 * 1024 * 1024):
        raise RuntimeError("expected the dedicated 64 MiB volume")
    filler = mount / "filler"
    with filler.open("xb", buffering=0) as out:
        # Some filesystems reject large writes while WAL-sized writes still fit.
        remaining = 65 * 1024 * 1024
        for size in (1024 * 1024, 4096):
            block = b"x" * size
            try:
                while remaining >= size:
                    written = out.write(block)
                    if not written:
                        raise RuntimeError("no progress filling volume")
                    remaining -= written
                os.fsync(out.fileno())
            except OSError as exc:
                if exc.errno != errno.ENOSPC:
                    raise
                if size == 4096:
                    print("ENOSPC", shutil.disk_usage(mount).free, "bytes free")
                    return filler
    raise RuntimeError("could not reproduce ENOSPC")


class Case:
    def __init__(self, root, home, binary):
        self.root = root
        self.home = home
        self.binary = binary
        self.socket = str(root / "tmux")
        self.project = root / "project"
        self.project.mkdir()
        self.log = root / "requests"
        self.port = root / "port"
        self.status = root / "exit-code"
        self.db = home / ".par" / "par.db"
        self.db.parent.mkdir(parents=True)
        self.env = dict(HOME=str(home), TMPDIR=str(root), PATH=os.environ["PATH"],
                        TERM="screen-256color", PAR_NO_UPDATE_CHECK="1",
                        PAR_NO_MODEL_REFRESH="1", PAR_NO_AUTO_EXTRACT="1",
                        PAR_NO_CHECKPOINT="1", PAR_EMBEDDING_AUTO_DETECT="0")

        run("git", "init", "-q", self.project, env=self.env)

    def tmux(self, *args):
        return run("tmux", "-S", self.socket, *args)

    def pane(self):
        return self.tmux("capture-pane", "-p", "-t", "qa")

    def see(self, text):
        try:
            wait(lambda: text in self.pane())
        except TimeoutError:
            print(self.pane())
            raise

    def start(self, *args):
        self.status.unlink(missing_ok=True)
        cmd = shlex.join(["env", "-i", *[k+"="+v for k, v in self.env.items()],
                          str(self.binary), *args])
        self.tmux("-f", "/dev/null", "new-session", "-d", "-s", "qa", "-c", str(self.project),
                  "-x", "120", "-y", "36", cmd + "; echo $? >" + shlex.quote(str(self.status)))

    def send(self, line):
        self.tmux("send-keys", "-t", "qa", "-l", line)
        self.tmux("send-keys", "-t", "qa", "Enter")

    def quit(self):
        self.send("/quit")
        wait(lambda: not self.alive())
        code = self.status.read_text().strip()
        if code != "0":
            raise RuntimeError("unexpected exit status " + code)

    def alive(self):
        try:
            self.tmux("has-session", "-t", "qa")
            return True
        except subprocess.CalledProcessError:
            return False

    def queries(self):
        return self.log.read_text().count('/chat/completions')

    def sql(self, statement, args=()):
        with contextlib.closing(sqlite3.connect(self.db)) as db, db:
            return db.execute(statement, args).fetchall()

    def setup(self):
        wait(lambda: self.port.exists() and self.port.stat().st_size)
        base = "http://127.0.0.1:" + self.port.read_text().strip() + "/v1"
        cfg = dict(provider="local", api_key="", api_base=base, model="mock-chat",
                   language="en", auto_extract=False, checkpoint_enabled=False,
                   snapshot_enabled=True, providers=[dict(name="local", api="openai",
                   api_base=base, api_key="", model="mock-chat", models=["mock-chat"])])
        (self.db.parent / "config.json").write_text(json.dumps(cfg))
        run(self.binary, "ask", "M1_seed", env=self.env, cwd=self.project)
        assert self.sql("SELECT count(*) FROM invoke_checkpoints") == [(0,)]
        if self.sql("PRAGMA journal_mode") != [("wal",)]:
            raise RuntimeError("WAL required for test")

    def ask(self):
        with subprocess.Popen([self.binary, "ask", "M1_hold_script"], env=self.env,
                              cwd=self.project, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              text=True) as proc:
            try:
                wait(lambda: "M1_hold_script" in self.log.read_text())
                filler = fill(self.home.parent)
                (self.root / "requests.go").touch()
                stdout, stderr = proc.communicate(timeout=30)
            finally:
                if proc.poll() is None:
                    proc.kill()
        print("ask", proc.returncode, "stdout", repr(stdout), "stderr", repr(stderr))
        filler.unlink()
        assert proc.returncode == 1
        assert stdout.strip() == "DONE_M1_hold_script"
        assert "Free up space" in stderr and ": FULL" in stderr
        assert "Conversation not saved" in stderr and "press r" not in stderr
        assert self.queries() == 2
        assert self.sql("PRAGMA integrity_check") == [("ok",)]
        assert self.sql("SELECT count(*) FROM conversation_messages WHERE text='DONE_M1_seed'") == [(1,)]
        print("ask PASS")

    def disk(self):
        self.start("-c")
        self.see("DONE_M1_seed")
        self.send("M1_hold_disk")
        wait(lambda: "M1_hold_disk" in self.log.read_text())
        before = self.queries()
        filler = fill(self.home.parent)
        (self.root / "requests.go").touch()
        self.see("automation paused")
        self.see(": FULL")
        self.see("Free up space")
        self.see("press r to retry")
        print(self.pane())
        self.tmux("send-keys", "r")
        self.see("save attempt 2")
        self.tmux("send-keys", "e")
        self.see("Exported to")
        self.see("automation paused")
        exported, = self.root.glob("par-unsaved-*.md")
        assert exported.read_text().count("DONE_M1_hold_disk") == 1
        assert exported.stat().st_mode & 0o077 == 0
        assert self.queries() == before == 2
        assert self.db.with_name("par.db-wal").exists()
        filler.unlink()
        self.tmux("send-keys", "r")
        self.see("Conversation saved")
        self.quit()
        self.start("-c")
        self.see("DONE_M1_hold_disk")
        print("After reopen", self.pane())
        self.quit()
        assert self.queries() == before
        assert self.sql("PRAGMA integrity_check") == [("ok",)]
        assert self.sql("SELECT count(*) FROM conversation_messages WHERE text='DONE_M1_hold_disk'") == [(1,)]
        print("save recovery PASS", self.queries(), "requests, clean exits")
        self.check_recovery()

    def team(self):
        # Block an investigation after plan commit. Require a new WAL frame
        # for the result and ensure no writer starts if persistence fails.
        self.start("-c")
        self.see("DONE_M1_seed")
        self.send("/team team hold")
        self.see("Start team")
        self.tmux("send-keys", "y")
        wait(lambda: "Task explore1" in self.log.read_text() and
             "Task explore2" in self.log.read_text())
        before = self.queries()
        assert self.sql("PRAGMA wal_checkpoint(TRUNCATE)")[0][0] == 0
        filler = fill(self.home.parent)
        (self.root / "requests.go").touch()
        self.see("Team paused")
        self.see("SQLite error: FULL")
        print(self.pane())
        assert not (self.project / "one.txt").exists()
        filler.unlink()
        self.quit()
        self.start("-c")
        self.see("DONE_M1_seed")
        self.send("/agents resume")
        self.see("Cannot safely resume")
        self.quit()
        assert self.queries() == before
        assert self.sql("PRAGMA integrity_check") == [("ok",)]
        assert not (self.project / "one.txt").exists()
        print("team pause PASS", before, "requests, no automatic replay")

    def check_recovery(self):
        rows = self.sql("SELECT invoke_id FROM invoke_checkpoints")
        if rows:
            raise AssertionError(f"unexpected checkpoints after completed turn: {rows}")
        print("checkpoint cleanup PASS")

    def cleanup_failure(self):
        # Isolate a failed terminal checkpoint delete from conversation writes.
        self.sql("""CREATE TRIGGER fail_cleanup BEFORE DELETE ON invoke_checkpoints
                    BEGIN SELECT RAISE(ABORT, 'test checkpoint cleanup'); END""")
        self.start("-c")
        self.see("DONE_M1_seed")
        self.send("M1_cleanup")
        self.see("DONE_M1_cleanup")
        self.quit()
        self.sql("DROP TRIGGER fail_cleanup")
        self.start("-c")
        self.see("DONE_M1_cleanup")
        print("After reopen", self.pane())
        self.quit()
        assert self.queries() == 2
        assert self.sql("SELECT count(*) FROM conversation_messages WHERE text='DONE_M1_cleanup'") == [(1,)]
        self.check_recovery()

    def history(self):
        if shutil.disk_usage(self.root).free < 3 * 1024**3:
            raise RuntimeError("need 3 GiB free for this opt-in benchmark")
        # Keep the active session identical across measurements. Only the
        # amount of unrelated saved conversation data changes.
        with contextlib.closing(sqlite3.connect(self.db)) as db, db:
            sid, = db.execute("SELECT session_id FROM conversations").fetchone()
            def row(i, text):
                role = "User" if i % 2 == 0 else "Assistant"
                message = dict(role=[role], tool_calls=None, tool_call_id=None, name=None,
                               content_blocks=[["Text_block", dict(text=text, cache_control=None)]])
                return (i, text, json.dumps(message))
            db.executemany("INSERT INTO conversation_messages(session_id,seq,text,message_json) VALUES(?,?,?,?)",
                           ((sid, *row(i, "ROW_%d" % i)) for i in range(3, 10000)))
            db.execute("UPDATE conversations SET turn_count=5000 WHERE session_id=?", (sid,))
        self.measure("small")
        with contextlib.closing(sqlite3.connect(self.db)) as db, db:
            db.execute("PRAGMA wal_autocheckpoint=1000")
            for group in range(64):
                other = "other-%04d" % group
                db.execute("""INSERT INTO conversations
                    (session_id,messages_json,metadata_json,updated_at,turn_count,scope,storage_version)
                    SELECT ?,messages_json,metadata_json,updated_at-100,500,scope,storage_version
                    FROM conversations WHERE session_id=?""", (other, sid))
                db.executemany("INSERT INTO conversation_messages(session_id,seq,text,message_json) VALUES(?,?,?,?)",
                               ((other, *row(i, "archive %d %d " % (group, i) + "x" * 4800))
                                for i in range(1000)))
                db.commit()
        self.measure("large")
        # Grow just the active session by ~16 MiB of text (also stored in JSON).
        with contextlib.closing(sqlite3.connect(self.db)) as db, db:
            def expanded(i):
                _, text, payload = row(i, "ROW_%d " % i + "x" * 1600)
                return text, payload, sid, i

            db.executemany("UPDATE conversation_messages SET text=?,message_json=? WHERE session_id=? AND seq=?",
                           (expanded(i) for i in range(3, 9999)))
        self.measure("large + expanded active")
        # Start a fresh session in the large database for the sustained run.
        self.start()
        self.see("›")
        before = self.queries()
        samples = []
        for i in range(30):
            tag = "M1_round_%02d" % i
            start = time.monotonic()
            self.send(tag)
            self.see("DONE_" + tag)
            wait(lambda: self.sql("""SELECT count(*) FROM conversation_messages
                                  WHERE session_id=(SELECT session_id FROM conversations
                                                    ORDER BY updated_at DESC LIMIT 1)
                                  AND text=?""",
                                  ("DONE_" + tag,)) == [(1,)])
            samples.append(time.monotonic() - start)
        self.quit()
        self.start("-c")
        self.see("DONE_M1_round_29")
        self.quit()
        assert self.queries() == before + len(samples)
        assert self.sql("""SELECT count(*), count(DISTINCT text) FROM conversation_messages
                         WHERE text GLOB 'DONE_M1_round_[0-9][0-9]'""") == [(30, 30)]
        assert self.sql("PRAGMA integrity_check") == [("ok",)]
        assert self.sql("SELECT count(*) FROM invoke_checkpoints") == [(0,)]
        print("30 turns PASS, seconds to reply and save", stats(samples))

    def measure(self, name):
        before = self.queries()
        state = self.sql("SELECT session_id,updated_at,turn_count FROM conversations ORDER BY session_id")
        starts, exits = [], []
        for _ in range(5):
            start = time.monotonic()
            self.start("-c")
            self.see("ROW_9999")
            starts.append(time.monotonic() - start)
            start = time.monotonic()
            self.quit()
            exits.append(time.monotonic() - start)
        assert self.queries() == before
        assert state == self.sql("SELECT session_id,updated_at,turn_count FROM conversations ORDER BY session_id")
        print(name, self.db.stat().st_size, "bytes. Seconds to first frame", stats(starts), "quit", stats(exits))


def stats(samples):
    return dict(median=round(statistics.median(samples), 3), worst=round(max(samples), 3))


def main():
    if not __debug__:
        raise RuntimeError("run without -O to enable test assertions")
    print(datetime.datetime.now().astimezone().isoformat())
    p = argparse.ArgumentParser()
    p.add_argument("binary", type=Path)
    p.add_argument("mode", choices=("disk", "ask", "team", "history", "cleanup_failure"))
    args = p.parse_args()
    binary = args.binary.resolve(strict=True)
    if shutil.disk_usage("/tmp").free < 256 * 1024**2:
        raise RuntimeError("need 256 MiB free for temporary storage")
    mock = Path(__file__).resolve().parent / "integration/lib/openai_mock.py"

    with contextlib.ExitStack() as stack:
        root = Path(tempfile.mkdtemp(dir="/tmp", prefix="par-storage-")).resolve()
        # Avoid recursively deleting a mount on cleanup failure.
        def cleanup():
            if not os.path.ismount(root / "volume"):
                shutil.rmtree(root)
        stack.callback(cleanup)
        volume = stack.enter_context(small_volume(root)) if args.mode in ("disk", "ask", "team") else root
        case = Case(root, volume / "home", binary)
        print(binary, run(binary, "--version", env=case.env, cwd=case.project))
        server = subprocess.Popen([sys.executable, mock, case.port, case.log],
                                  env=dict(case.env, MOCK_M1="1"))
        try:
            case.setup()
            getattr(case, args.mode)()
        finally:
            subprocess.run(["tmux", "-S", case.socket, "kill-server"], capture_output=True)
            server.terminate()
            server.wait(timeout=5)


if __name__ == "__main__":
    main()

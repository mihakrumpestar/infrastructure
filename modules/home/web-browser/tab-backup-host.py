"""Write one Helium native-messaging snapshot to a private, bounded directory."""

import fcntl
import json
import os
from pathlib import Path
import struct
import sys
import tempfile


def save():
    size, = struct.unpack("=I", sys.stdin.buffer.read(4))
    if not 0 < size <= 32 * 1024 * 1024:
        raise ValueError("Invalid snapshot size")
    data = sys.stdin.buffer.read(size)
    if len(data) != size:
        raise ValueError("Truncated snapshot")
    snapshot = json.loads(data)
    if snapshot["version"] != 1 or not any(w["tabs"] for w in snapshot["windows"]):
        raise ValueError("Empty or unsupported snapshot")

    hostname = os.uname().nodename
    if not hostname or hostname in (".", "..") or "/" in hostname:
        raise ValueError("Invalid machine hostname")
    directory = Path.home() / "Documents" / "Backups" / "Browse" / hostname
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (directory / ".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        slots = [directory / f"helium-tabs-{i:03}.json" for i in range(1, 121)]
        target = next((p for p in slots if not p.exists()), None)
        if target is None:
            target = min(slots, key=lambda p: p.stat().st_mtime_ns)
        with tempfile.NamedTemporaryFile(dir=directory, delete_on_close=False) as tmp:
            tmp.write(data)
            tmp.flush()
            os.fsync(tmp.fileno())
            tmp.close()
            os.replace(tmp.name, target)
    return {"ok": True, "filename": str(target.relative_to(Path.home()))}


if __name__ == "__main__":
    os.umask(0o077)
    try:
        response = save()
    except (OSError, ValueError, KeyError, TypeError, struct.error) as error:
        response = {"ok": False, "error": f"Cannot save tab backup: {error}"}
    payload = json.dumps(response).encode()
    sys.stdout.buffer.write(struct.pack("=I", len(payload)) + payload)

"""Check the live Odin-owned directory handles before removing a run."""
import os
import re
import shutil
import sys


def require_identity(info, dev, ino):
    if (info.st_dev, info.st_ino) != (int(dev), int(ino)):
        raise ValueError("verification directory was replaced")


def finish(action, name, slot_dev, slot_ino, dev, ino, child_dev, child_ino):
    if not re.fullmatch(r"run\.[0-9a-f]{16}", name) or action not in ("keep", "remove"):
        raise ValueError("invalid run name or action")
    require_identity(os.lstat(".raven"), slot_dev, slot_ino)
    parent = os.open(".raven", os.O_RDONLY | os.O_DIRECTORY)
    try:
        require_identity(os.fstat(parent), dev, ino)
        require_identity(os.stat(name, dir_fd=parent, follow_symlinks=False), child_dev, child_ino)
        if action == "remove":
            if not shutil.rmtree.avoids_symlink_attacks:
                raise ValueError("descriptor-relative cleanup unavailable")
            shutil.rmtree(name, dir_fd=parent)
    finally:
        os.close(parent)


if __name__ == "__main__":
    try:
        finish(*sys.argv[1:])
    except (OSError, ValueError) as error:
        sys.exit(f"Raven verification storage: {error}")

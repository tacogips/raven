"""Expose only the pinned Lean tools in a test driver's child environment."""

import os
import shutil
import tempfile
from collections.abc import MutableMapping
from pathlib import Path


_alias_dirs: list[tempfile.TemporaryDirectory[str]] = []


def pin_lean_path(env: MutableMapping[str, str], distribution: str, root: Path) -> None:
    if not distribution:
        return
    pinned_bin = Path(distribution).absolute() / "bin"
    tools = [
        tool for tool in (pinned_bin / "lean", pinned_bin / "lake")
        if tool.is_file() and os.access(tool, os.X_OK)
    ]
    if not tools:
        return

    inherited_path = env.get("PATH")
    if inherited_path is None:
        # Match shutil.which's default without consulting the process PATH.
        try:
            inherited_path = os.confstr("CS_PATH") or os.defpath
        except (AttributeError, ValueError):
            inherited_path = os.defpath
    for tool in tools:
        current = shutil.which(tool.name, path=inherited_path)
        try:
            if current is None or not tool.samefile(current):
                break
        except OSError:
            break
    else:
        return

    aliases_root = root.absolute() / "bin"
    aliases_root.mkdir(exist_ok=True)
    aliases = tempfile.TemporaryDirectory(prefix="lean-path.", dir=aliases_root)
    try:
        for tool in tools:
            (Path(aliases.name) / tool.name).symlink_to(tool)
        env["PATH"] = aliases.name + (os.pathsep + inherited_path if inherited_path else "")
    except BaseException:
        aliases.cleanup()
        raise
    # Retain the owner until the driver and all of its children are done.
    _alias_dirs.append(aliases)

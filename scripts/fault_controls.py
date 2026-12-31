"""Check the targets of source mutations even when their controls are disabled."""

from dataclasses import dataclass

from check_modes import controls


@dataclass(frozen=True)
class Anchor:
    control: str
    path: str
    text: str
    count: int = 1


class AnchorError(Exception):
    pass


def check_anchors(anchors, root):
    sources = {}
    errors = []
    total = 0
    for anchor in anchors:
        total += 1
        if anchor.path not in sources:
            try:
                sources[anchor.path] = (root / anchor.path).read_text(encoding="utf-8")
            except OSError:
                sources[anchor.path] = None
        source = sources[anchor.path]
        if source is None:
            errors.append(f"{anchor.control}: cannot read {anchor.path}")
        else:
            actual = source.count(anchor.text)
            if actual != anchor.count:
                errors.append(f"{anchor.control}: {anchor.path}: expected {anchor.count} matches, found {actual}")
    if not total:
        raise AnchorError("no source anchors")
    if errors:
        raise AnchorError("\n".join(errors))
    return total


def gate(task, real, anchors, body, *, root, env=None):
    if real < 1:
        raise AnchorError(f"{task}: no ordinary checks ran")
    enabled = controls(env)
    total = check_anchors(anchors, root)
    if enabled:
        body()
    else:
        print(f"{task}: fault controls left out ({total} source anchors checked); "
              f"run ODIN_CHECK_CONTROLS=1 mise run {task}", flush=True)
    return enabled

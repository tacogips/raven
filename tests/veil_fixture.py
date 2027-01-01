"""Private ready installation for Quint fakes."""
import json
import platform
import sys
from pathlib import Path

COMPILED = Path(__file__).resolve().parents[1] / "formal/veil_fixture.json"
TOOLCHAIN = "veil/elan/toolchains/leanprover--lean4---v4.35.0/bin"
PACKAGES = ("Lasso", "Loom", "Qq", "VerifiedHAMT", "aesop", "auto", "batteries", "cvc5",
            "lentil", "proofwidgets", "smt", "veil")
LAKE_DEFAULT = "  moreLeanArgs := #[]\n"
LAKE_ARGS = '  moreLeanArgs := #["-DmaxRecDepth=4096"] -- Raven Veil\n'


def fake_dependencies(home: Path) -> None:
    for name in ("veil/elan/bin/elan", f"{TOOLCHAIN}/lean", f"{TOOLCHAIN}/lake", "tools/git"):
        tool = home / name
        tool.parent.mkdir(parents=True, exist_ok=True)
        if not tool.is_symlink() and not tool.exists():
            tool.symlink_to("/usr/bin/true")
    workspace = home / "veil/workspace-0123456789abcdef"
    for package in PACKAGES:
        (workspace / ".lake/packages" / package).mkdir(parents=True, exist_ok=True)
    (workspace / ".quint-built").touch()
    if not (workspace / "lakefile.lean").exists():
        (workspace / "lakefile.lean").write_text(LAKE_DEFAULT)


def fake_home(root: Path, config: dict, *, ready: bool = True) -> Path:
    arch = "arm64" if platform.machine() in ("arm64", "aarch64") else "x64"
    home = root / f"quint-0.35.1-{sys.platform}-{arch}"
    home.mkdir(parents=True, exist_ok=True)
    (home / "fake.json").write_text(json.dumps(dict(config, compiled=str(COMPILED), fixture=__file__)))
    if ready:
        fake_dependencies(home)
        (home / "veil/workspace-0123456789abcdef/lakefile.lean").write_text(LAKE_ARGS)
        (home / ".raven-ready").write_text("0.35.1\n" + LAKE_ARGS)
        home.with_suffix(home.suffix + ".lock").touch()
    return home

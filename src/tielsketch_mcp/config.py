"""Windows discovery directory, limited to the current user's SID."""

import math
import os
import stat
from dataclasses import dataclass
from pathlib import Path

import win32api
import win32con
import win32security as sec

from .errors import Fault


@dataclass(frozen=True)
class Settings:
    root: Path
    timeout: float = 5.0

    def __post_init__(self):
        if not math.isfinite(self.timeout) or not 0.25 <= self.timeout <= 30:
            raise ValueError("TIELSKETCH_TIMEOUT must be between 0.25 and 30 seconds")

    @classmethod
    def load(cls):
        return cls(
            Path(os.environ["LOCALAPPDATA"]) / "TielSketch" / "runtime",
            float(os.environ.get("TIELSKETCH_TIMEOUT", "5")),
        )


def user_sid():
    token = sec.OpenProcessToken(win32api.GetCurrentProcess(), win32con.TOKEN_QUERY)
    return sec.GetTokenInformation(token, sec.TokenUser)[0]


def reject_link(path: Path):
    if path.lstat().st_file_attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT:
        raise Fault("INSECURE_STORAGE")


def private(path: Path):
    reject_link(path)
    info = sec.OWNER_SECURITY_INFORMATION | sec.DACL_SECURITY_INFORMATION
    sd = sec.GetFileSecurity(str(path), info)
    acl = sd.GetSecurityDescriptorDacl()
    sid = user_sid()
    if sd.GetSecurityDescriptorOwner() != sid or not acl or acl.GetAceCount() != 1:
        raise Fault("INSECURE_STORAGE")
    (kind, flags), mask, owner = acl.GetAce(0)
    if (
        kind != 0
        or owner != sid
        or mask != 0x1F01FF
        or (path.is_dir() and flags & 3 != 3)
    ):
        raise Fault("INSECURE_STORAGE")


def provision(root: Path):
    """Only create product directories. Never rewrite a pre-existing ACL."""
    if not root.is_absolute() or root.drive.startswith("\\\\"):
        raise Fault("INSECURE_STORAGE")
    reject_link(root.parent.parent)
    sid = sec.ConvertSidToStringSid(user_sid())
    sd = sec.ConvertStringSecurityDescriptorToSecurityDescriptor(
        f"O:{sid}D:P(A;OICI;FA;;;{sid})", 1
    )
    attrs = sec.SECURITY_ATTRIBUTES()
    attrs.SECURITY_DESCRIPTOR = sd
    import win32file

    for path in (root.parent, root, root.parent / "logs"):
        if not path.exists():
            win32file.CreateDirectory(str(path), attrs)
        private(path)

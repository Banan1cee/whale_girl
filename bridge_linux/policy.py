"""Security policy for the Linux WeChat bridge.

The Linux bridge may use AT-SPI, read database files, and read ``/proc/<pid>/mem``
for SQLCipher key discovery. It must never write process memory, attach a
debugger, inject code, stop WeChat, or import the Windows UIA stack.
"""

from __future__ import annotations

import ast
from pathlib import Path

FORBIDDEN_MODULES = {
    "ctypes",
    "pywin32",
    "win32api",
    "win32con",
    "win32gui",
    "win32process",
    "uiautomation",
    "wechatauto",
}
FORBIDDEN_CALLS = {
    "ReadProcessMemory",
    "WriteProcessMemory",
    "OpenProcess",
    "VirtualQueryEx",
    "CreateRemoteThread",
    "ptrace",
    "process_vm_readv",
    "process_vm_writev",
    "kill",
    "killpg",
    "pkill",
}


def scan_source(root: str | Path) -> list[str]:
    root = Path(root)
    violations: list[str] = []
    for file in sorted(root.glob("*.py")):
        if file.name == "policy.py":
            continue
        rel = file.name
        try:
            tree = ast.parse(file.read_text("utf-8"), filename=str(file))
        except SyntaxError as exc:
            violations.append(f"{rel}: syntax error: {exc.msg}")
            continue
        for node in ast.walk(tree):
            if isinstance(node, ast.Import):
                for alias in node.names:
                    if alias.name.split(".", 1)[0] in FORBIDDEN_MODULES:
                        violations.append(f"{rel}:{node.lineno}: forbidden import {alias.name}")
            elif isinstance(node, ast.ImportFrom):
                module = node.module or ""
                if module.split(".", 1)[0] in FORBIDDEN_MODULES:
                    violations.append(f"{rel}:{node.lineno}: forbidden import from {module}")
            elif isinstance(node, ast.Call):
                name = ""
                if isinstance(node.func, ast.Name):
                    name = node.func.id
                elif isinstance(node.func, ast.Attribute):
                    name = node.func.attr
                if name in FORBIDDEN_CALLS:
                    violations.append(f"{rel}:{node.lineno}: forbidden call {name}")
    return violations


def assert_safe(root: str | Path) -> None:
    violations = scan_source(root)
    if violations:
        raise RuntimeError("Linux bridge policy violation: " + "; ".join(violations))

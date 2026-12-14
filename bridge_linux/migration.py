"""Migration compatibility matrix for the six required deployment paths."""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
from typing import Any

from .backup import BackupManager


class MigrationError(RuntimeError):
    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code


@dataclass(frozen=True)
class MigrationRoute:
    source: str
    target: str
    target_profile: str
    notes: tuple[str, ...]


ROUTES = (
    MigrationRoute("windows", "ubuntu-desktop", "desktop", (
        "Unsupported platform-specific plugin paths must be reported.",
        "Windows credentials and WeChat login state are not exported by default.",
    )),
    MigrationRoute("windows", "docker", "server-headless", (
        "Docker volume ownership is checked by PUID/PGID.",
        "Credentials are re-entered in the Web console.",
    )),
    MigrationRoute("ubuntu-desktop", "docker", "server-headless", (
        "Desktop-only launcher settings are skipped.",
        "The target does not require Flutter.",
    )),
    MigrationRoute("docker", "native-server", "server-headless", (
        "Data is mapped to the dedicated service user.",
        "Systemd restart must prove read/write access.",
    )),
    MigrationRoute("native-server", "docker", "server-headless", (
        "Only the mount point may need ownership repair.",
        "The old native instance must remain stopped.",
    )),
    MigrationRoute("docker-headless", "docker-browser", "server-browser", (
        "Headless and browser modes share the same volume format.",
        "Only one container may control the WeChat account at a time.",
    )),
    MigrationRoute("docker-browser", "docker-headless", "server-headless", (
        "Streaming is removed without rewriting business data.",
        "Only one container may control the WeChat account at a time.",
    )),
)


def _route(source: str, target: str) -> MigrationRoute:
    for route in ROUTES:
        if route.source == source and route.target == target:
            return route
    raise MigrationError("migration_path_unsupported", "migration path is not supported")


class MigrationManager:
    def __init__(self, backup: BackupManager | None = None):
        self.backup = backup or BackupManager()

    def preflight(
        self,
        archive: Path,
        *,
        source: str,
        target: str,
        running_instances: int = 0,
    ) -> dict[str, Any]:
        route = _route(str(source or "").strip(), str(target or "").strip())
        inspection = self.backup.inspect(archive)
        if running_instances > 0:
            raise MigrationError(
                "migration_source_running",
                "stop all instances that can write the source data before migration",
            )
        manifest = inspection["manifest"]
        source_platform = str(manifest.get("platform") or "")
        warnings = list(route.notes)
        if source.startswith("windows") and source_platform != "windows":
            warnings.append("The archive platform does not match the declared Windows source.")
        return {
            "ok": True,
            "route": {
                "source": route.source,
                "target": route.target,
                "targetProfile": route.target_profile,
            },
            "archive": str(Path(archive).resolve()),
            "archivePlatform": source_platform,
            "includeSecrets": bool(manifest.get("includeSecrets", False)),
            "entries": inspection["entryCount"],
            "warnings": warnings,
            "requiresReauthorization": True,
            "requiresPluginVerification": True,
            "requiresAccountResumeCheck": True,
            "autoSend": False,
            "willNotRestore": [
                "runtime locks",
                "sockets and PID files",
                "manual control leases",
                "QR codes",
                "temporary files",
            ],
        }

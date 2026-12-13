import tempfile
import unittest
import socketserver
from pathlib import Path

from bridge_linux.runtime_control import (
    ControlClient,
    ControlError,
    ControlLease,
    ControlServer,
)


class LinuxControlLeaseTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="whale-linux-control-"))
        self.path = self.root / "lease.json"

    def test_manual_control_is_exclusive_and_expires_into_recovery(self):
        lease = ControlLease(self.path)
        first = lease.claim("flutter", ttl_seconds=30, now=100.0)
        self.assertFalse(first["autoAllowed"])
        with self.assertRaises(ControlError) as raised:
            lease.claim("web", ttl_seconds=30, now=101.0)
        self.assertEqual(raised.exception.code, "control_busy")
        self.assertFalse(lease.auto_allowed(now=129.0))
        self.assertTrue(lease.auto_allowed(now=131.0) is False)
        state = lease.snapshot(now=131.0)
        self.assertTrue(state["recoveryRequired"])
        self.assertEqual(state["recoveryReason"], "control_lease_expired")

    def test_release_does_not_restore_automatic_control(self):
        lease = ControlLease(self.path)
        lease.claim("skelies", ttl_seconds=30, now=10.0)
        released = lease.release("skelies", now=12.0)
        self.assertFalse(released["autoAllowed"])
        self.assertTrue(released["recoveryRequired"])
        with self.assertRaises(ControlError):
            lease.recover({"account": True, "target": True}, now=13.0)
        recovered = lease.recover({
            "account": True,
            "target": True,
            "focus": True,
            "draft": True,
            "queue": True,
            "control": True,
        }, now=14.0)
        self.assertTrue(recovered["autoAllowed"])

    def test_state_survives_restart_without_preserving_auto_permission(self):
        lease = ControlLease(self.path)
        lease.claim("obs", ttl_seconds=30, now=20.0)
        reopened = ControlLease(self.path)
        state = reopened.snapshot(now=21.0)
        self.assertEqual(state["owner"], "obs")
        self.assertFalse(state["autoAllowed"])

    def test_invalid_owner_and_ttl_are_rejected(self):
        lease = ControlLease(self.path)
        with self.assertRaises(ControlError):
            lease.claim("bad\nowner")
        with self.assertRaises(ControlError):
            lease.claim("ok", ttl_seconds=5)

    def test_unix_socket_is_token_authenticated_and_whitelisted(self):
        if not hasattr(socketserver, "ThreadingUnixStreamServer"):
            self.skipTest("Unix stream socket server unavailable")
        socket_path = self.root / "runtime.sock"
        token_path = self.root / "runtime.token"
        server = ControlServer(
            lambda action, payload: {"action": action, "payload": payload},
            socket_path=socket_path,
            token_path=token_path,
        )
        try:
            server.start()
            client = ControlClient(socket_path=socket_path, token_path=token_path)
            self.assertEqual(client.request("status")["action"], "status")
            with self.assertRaises(ControlError):
                client.request("run-shell")
        finally:
            server.stop()


if __name__ == "__main__":
    unittest.main()

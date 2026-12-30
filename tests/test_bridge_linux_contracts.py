import json
import unittest
from pathlib import Path

from bridge_linux.contracts import (
    ProfileError,
    control_paths,
    recommend_profile,
    validate_linux_config,
)
from bridge_linux.runtime_control import CONTROL_ACTIONS, RECOVERY_CHECKS
from bridge_linux.supervisor import affects_runtime_config


class LinuxProfileContractTests(unittest.TestCase):
    def test_headless_server_requires_xvfb_and_managed_wechat(self):
        profile = validate_linux_config({"profile": "server-headless"}, environ={})
        self.assertEqual(profile["session"], "xvfb")
        self.assertEqual(profile["wechat"]["mode"], "managed")
        self.assertTrue(profile["web"]["enabled"])
        self.assertFalse(profile["browserDesktop"])
        self.assertNotEqual(profile["ports"]["kernel"], profile["ports"]["web"])

    def test_desktop_can_use_host_x11_and_attached_wechat(self):
        profile = validate_linux_config(
            {"profile": "desktop"},
            environ={"DISPLAY": ":0", "DBUS_SESSION_BUS_ADDRESS": "unix:path=/run/user/1000/bus"},
        )
        self.assertEqual(profile["profile"], "desktop")
        self.assertEqual(profile["session"], "host-x11")
        self.assertEqual(profile["wechat"]["mode"], "attached")
        self.assertEqual(profile["desktop"]["closeAction"], "keep-running")

    def test_browser_profile_cannot_drop_streaming(self):
        with self.assertRaises(ProfileError) as raised:
            validate_linux_config(
                {"profile": "server-browser", "browserDesktop": False},
                environ={},
            )
        self.assertEqual(raised.exception.code, "profile_conflict")

    def test_xvfb_rejects_attached_wechat(self):
        with self.assertRaises(ProfileError) as raised:
            validate_linux_config(
                {
                    "profile": "server-headless",
                    "session": "xvfb",
                    "wechat": {"mode": "attached"},
                },
                environ={},
            )
        self.assertEqual(raised.exception.code, "profile_conflict")

    def test_environment_overrides_saved_profile_and_ports(self):
        profile = validate_linux_config(
            {"profile": "desktop", "ports": {"kernel": 8787}},
            environ={
                "WHALE_LINUX_PROFILE": "server-headless",
                "WHALE_KERNEL_PORT": "19000",
                "WHALE_CONSOLE_PORT": "19001",
                "WHALE_LINUX_WEB": "1",
            },
        )
        self.assertEqual(profile["profile"], "server-headless")
        self.assertEqual(profile["ports"]["kernel"], 19000)
        self.assertEqual(profile["ports"]["web"], 19001)

    def test_auto_recommendation_does_not_treat_ssh_as_a_desktop(self):
        self.assertEqual(recommend_profile({}), "server-headless")
        self.assertEqual(
            recommend_profile({"DISPLAY": ":0", "DBUS_SESSION_BUS_ADDRESS": "unix:path=/tmp/bus"}),
            "desktop",
        )

    def test_unsupported_session_is_rejected(self):
        with self.assertRaises(ProfileError) as raised:
            validate_linux_config({"profile": "desktop", "session": "wayland-native"}, environ={})
        self.assertEqual(raised.exception.code, "session_invalid")

    def test_machine_contract_matches_runtime_actions(self):
        root = Path(__file__).resolve().parents[1]
        contract = json.loads((root / "linux" / "runtime-contract.json").read_text("utf-8"))
        self.assertEqual(set(contract["control"]["actions"]), set(CONTROL_ACTIONS))
        self.assertEqual(contract["controlRecoveryChecks"], list(RECOVERY_CHECKS))

    def test_control_paths_expand_xdg_without_duplicating_whale_girl(self):
        socket, token = control_paths(
            {"profile": "desktop"},
            environ={"HOME": "/home/test", "XDG_RUNTIME_DIR": "/run/user/1000"},
        )
        self.assertEqual(socket, Path("/run/user/1000/whale-girl/runtime.sock"))
        self.assertEqual(token, Path("/run/user/1000/whale-girl/runtime.token"))
        socket, token = control_paths(
            {"profile": "desktop"},
            environ={"HOME": "/home/test", "WHALE_DATA_HOME": "/data/whale"},
        )
        self.assertEqual(socket, Path("/data/whale/runtime/runtime.sock"))
        self.assertEqual(token, Path("/data/whale/runtime/runtime.token"))
        socket, token = control_paths(
            {"profile": "desktop"},
            environ={"HOME": "/home/test", "XDG_DATA_HOME": "/mnt/storage"},
        )
        self.assertEqual(socket, Path("/mnt/storage/whale-girl/runtime/runtime.sock"))
        self.assertEqual(token, Path("/mnt/storage/whale-girl/runtime/runtime.token"))

    def test_runtime_config_patch_is_detected_without_restarting_other_settings(self):
        self.assertTrue(affects_runtime_config({"linux": {"profile": "desktop"}}))
        self.assertTrue(affects_runtime_config({"patch": {"linux.profile": "server-headless"}}))
        self.assertFalse(affects_runtime_config({"patch": {"chat.maxBubbles": 2}}))
        self.assertFalse(affects_runtime_config(None))


if __name__ == "__main__":
    unittest.main()

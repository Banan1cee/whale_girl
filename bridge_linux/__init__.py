"""Linux-native WeChat bridge for Whale Girl."""

from .version_gate import SUPPORTED_WECHAT_VERSION, VersionGateError, check_client_version

__all__ = ["SUPPORTED_WECHAT_VERSION", "VersionGateError", "check_client_version"]

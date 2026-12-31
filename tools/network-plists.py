"""Keep local networking in Debug only. Verify actual Release bundles before signing."""
from pathlib import Path
import plistlib
import sys

ROOT = Path(__file__).resolve().parents[1]
RELEASE_ENDPOINT = "https://agreement.pdd88.top:53605"


def debug(root):
    for target in ("App", "Extensions/Monitor"):
        folder = root / target
        info = plistlib.loads((folder / "Info.plist").read_bytes())
        info["NSAppTransportSecurity"] = {"NSAllowsArbitraryLoads": True}
        info["NSLocalNetworkUsageDescription"] = "连接本地开发服务器，测试学习任务和闸门。"
        output = root / "GeneratedConfig" / folder.name
        output.mkdir(parents=True, exist_ok=True)
        (output / "Debug-Info.plist").write_bytes(plistlib.dumps(info))


def verify(app):
    monitor = app / "PlugIns" / "QuizGateMonitor.appex"
    for bundle in {app, monitor, *(app / "PlugIns").glob("*.appex")}:
        info = plistlib.loads((bundle / "Info.plist").read_bytes())
        if bundle in (app, monitor) or "QUIZGATE_API_BASE" in info:
            if info.get("QUIZGATE_API_BASE") != RELEASE_ENDPOINT:
                raise SystemExit(f"{bundle.name}: missing or unexpected production endpoint")
        if info.get("NSAppTransportSecurity") or "NSLocalNetworkUsageDescription" in info:
            raise SystemExit(f"{bundle.name}: unexpected networking override")


if __name__ == "__main__":
    if sys.argv[1:] == ["debug"]:
        debug(ROOT)
    elif len(sys.argv) == 3 and sys.argv[1] == "verify":
        verify(Path(sys.argv[2]))
    else:
        raise SystemExit("Usage: network-plists.py debug | verify <built QuizGate.app>")

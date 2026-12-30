"""在独立的限时子进程里只读检查微信会话控件。"""
import argparse
import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
PY = os.path.join(ROOT, "runtime", "python", "python.exe")
DIAG = os.path.join(ROOT, "scripts", "tools", "uia-diag.py")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--wechat-pid', type=int)
    expected = parser.parse_args().wechat_pid
    args = [PY, "-s", "-B", DIAG]
    if expected is not None:
        if not 0 < expected < 2**32:
            print("微信进程编号无效，请重新确认账号。")
            return 2
        args.extend(["--wechat-pid", str(expected)])
    if not os.path.isfile(PY):
        print("[错误] 找不到内置 Python：runtime\\python\\python.exe。请重新安装或修复鲸鲸运行时。")
        return 2
    if not os.path.isfile(DIAG):
        print("[错误] 缺少诊断脚本：scripts\\tools\\uia-diag.py。")
        return 2
    env = dict(os.environ)
    env["PYTHONUTF8"] = "1"
    env["PYTHONIOENCODING"] = "utf-8"
    env["PYTHONNOUSERSITE"] = "1"
    for key in ("HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"):
        env.pop(key, None)
    env["NO_PROXY"] = "*"
    try:
        # COM 调用本身可能不返回。超时销毁整个诊断子进程，不让它遗留在后台。
        result = subprocess.run(args, cwd=ROOT, env=env, timeout=12, capture_output=True,
                                encoding="utf-8", errors="replace", check=False,
                                creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    except subprocess.TimeoutExpired:
        print("读取微信控件超时，已结束本次自检。请确认微信可以正常操作后重试。")
        return 1
    except OSError:
        print("内置 Python 未能启动 UIA 自检，请检查运行库。")
        return 2
    message = result.stdout.strip()
    if not message:
        print("自检未取得有效结果，请检查内置 Python 和 UIA 运行库。")
        return 1
    print(message)
    return 0 if result.returncode == 0 else 1


if __name__ == "__main__":
    if hasattr(sys.stdout, 'reconfigure'):
        sys.stdout.reconfigure(encoding='utf-8', errors='replace')
    sys.exit(main())

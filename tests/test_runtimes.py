#!/usr/bin/env python3
"""外部工具和 AI 运行环境的无界面测试（NOTCH_RUNTIME_TEST）。

默认只跑 unit：用临时目录里的假命令核对统一查找、各运行环境的参数、默认 AI 怎么选、助手能切哪些、
安装命令怎么拼、失败原因、输出判断。不联网、不调 AI、不动本机安装。

用法：python3 tests/test_runtimes.py            只跑 unit
      python3 tests/test_runtimes.py --install  再用本机 npm 把 lingee-cli 装到临时目录（npm --prefix，不动全局），并看官方安装脚本地址能不能打开
      python3 tests/test_runtimes.py --real     再让本机装了的每个 AI 真跑一次只读问答（只报告）
      python3 tests/test_runtimes.py --acp      再对支持 ACP 的每个底层做握手（只报告）
      python3 tests/test_runtimes.py --health   再真跑本机每个 AI 的「能不能用」检测（只报告）
"""
import os, shutil, subprocess, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
EXE = os.path.join(ROOT, "App/.build/debug/NotchWork")


def run(mode, extra=None, timeout=600):
    home = tempfile.mkdtemp(prefix="nw-rt-", dir="/tmp")
    env = dict(os.environ, NOTCH_HOME=home, NOTCH_RUNTIME_TEST=mode)
    env.update(extra or {})
    try:
        r = subprocess.run([EXE], env=env, timeout=timeout, capture_output=True, text=True)
        print("\n".join(l for l in r.stdout.splitlines() if l.strip()))
        return r.returncode
    finally:
        shutil.rmtree(home, ignore_errors=True)


def main():
    subprocess.run(["swift", "build"], cwd=os.path.join(ROOT, "App"), check=True, capture_output=True)
    codes = [run("unit"), run("popup"), run("docsgate")]
    if "--install" in sys.argv:
        prefix = tempfile.mkdtemp(prefix="nw-rt-prefix-", dir="/tmp")
        try:
            codes.append(run("install", {"NOTCH_INSTALL_PREFIX": prefix}))
        finally:
            shutil.rmtree(prefix, ignore_errors=True)
    if "--real" in sys.argv:
        run("real", timeout=1500)
    if "--health" in sys.argv:
        run("health", timeout=900)
    if "--acp" in sys.argv:
        run("acp", timeout=900)
    bad = [c for c in codes if c != 0]
    print("全部通过" if not bad else "有没通过的")
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Arm one outbound call on an explicitly paired Air6. No dial or modem changes."""
import argparse
import getpass
import hashlib
import ipaddress
import os
import plistlib
import re
import signal
import stat
import subprocess
import sys
import time
from pathlib import Path

TRIAL = "Library/Application Support/Air6Phone/Trial"
MARKER = ".opus-once"


def require(value, message):
    if not value:
        raise RuntimeError(message)


def resolve(home, name):
    require(isinstance(name, str) and re.fullmatch(r"[A-Za-z0-9_./ -]+", name)
            and len(name.split("/")) < 24
            and all(part not in ("", ".", "..") for part in name.split("/")),
            "SSH 路径需要使用主目录内的相对路径。")
    path = (home / name).resolve(strict=True)
    require(home in path.parents and not set(str(path)).intersection('"\n\r%$\\'),
            "SSH 路径不符合要求。")
    st = path.stat()
    require(stat.S_ISREG(st.st_mode) and st.st_uid == os.getuid() and not st.st_mode & 0o022,
            "请核对 SSH 文件类型、属主和写入权限。")
    return path


def client(pair):
    home = Path.home().resolve()
    cfg = plistlib.loads(pair.read_bytes())
    ip = ipaddress.IPv4Address(cfg["address"])
    require(any(ip in ipaddress.IPv4Network(net) for net in
                ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"))
            and cfg.get("port", 443) == 443 and
            re.fullmatch("[a-f0-9]{64}", cfg["certificateSHA256"]), "需要有效的局域网配对。")
    key = resolve(home, cfg.get("opusKeyFile", ".ssh/air6phone_trial"))
    pin = resolve(home, cfg.get("opusHostFile", TRIAL + "/known_hosts"))
    require(key != pin and not key.stat().st_mode & 0o077, "私钥权限过宽或与主机清单相同。")
    opts = ["BatchMode=yes", "IdentitiesOnly=yes", "PreferredAuthentications=publickey",
            "IdentityAgent=none", "ControlPath=none", "StrictHostKeyChecking=yes",
            "HostKeyAlgorithms=ssh-ed25519", 'UserKnownHostsFile="' + str(pin) + '"',
            "ClearAllForwardings=yes", "UpdateHostKeys=no", "GlobalKnownHostsFile=/dev/null",
            "ConnectTimeout=4", "LogLevel=ERROR", "ServerAliveInterval=3", "ServerAliveCountMax=2"]
    return (["/usr/bin/ssh", "-F", "/dev/null", "-T"] +
            [x for item in opts for x in ("-o", item)] + ["-i", str(key), "root@" + str(ip)])


def run(args, command, data=b"", timeout=15):
    proc = subprocess.run(args + [command], input=data, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL, timeout=timeout, check=False)
    require(proc.returncode == 0, "预检或 SSH 操作失败，请核对配对、线路状态与临时目录。")
    return proc.stdout.strip()


def layout(digest):
    require(re.fullmatch("[a-f0-9]{64}", digest), "需要 64 位小写 SHA-256。")
    directory = "/tmp/koala-a6-" + digest[:16]
    path = directory + "/air6opus"
    guard = (f'test ! -L {directory} && test ! -L {path} && test -f {path} && '
             f'test "$(sha256sum {path} | cut -d" " -f1)" = "{digest}"')
    return directory, path, guard


IDLE = """test "$(uname -m)" = aarch64 && grep -q ' /tmp tmpfs ' /proc/mounts &&
test ! -e /var/run/air6_voice_active.flag && ! pidof air6opus >/dev/null &&
grep -q '^closed' /proc/asound/card0/pcm6c/sub0/status &&
grep -q '^closed' /proc/asound/card0/pcm2p/sub0/status &&
status="$(mipc_wan_cli --get_call_status 2>/dev/null | grep -Eo '(count|result):[0-9]+' | sort)" &&
test "$status" = "$(printf 'count:0\\nresult:0')" """


def clean(args, digest):
    directory, path, guard = layout(digest)
    # No wildcards or recursive deletes. Leave unidentified or busy files intact.
    result = run(args, f"""if test -L {directory}; then exit 3; fi
if ! test -d {directory}; then echo absent; exit; fi
if pidof air6opus >/dev/null; then echo busy; exit; fi
if test -e {path}; then {guard} && rm {path} || exit 4; fi
rmdir {directory} && echo removed""")
    require(result in (b"removed", b"absent"), "桥接仍在执行。请在通话结束后再运行 --cleanup。")


def stage(args, digest, data):
    directory, path, guard = layout(digest)
    # mkdir must win exclusively. A partial copy is removed by the creating shell.
    cmd = f"""umask 077
{IDLE} && mkdir {directory} || exit 2
if cat > {path} && {guard} && chmod 700 {path} && {path} --probe >/dev/null; then
    echo staged
else
    rm -f {path}; rmdir {directory}; exit 3
fi"""
    require(run(args, cmd, data) == b"staged", "设备未确认临时文件。")


def marker():
    home = Path.home().resolve()
    path = home / TRIAL
    require(path.resolve() == path, "试验目录不能是符号链接。")
    path.mkdir(mode=0o700, parents=True, exist_ok=True)
    st = path.stat()
    require(st.st_uid == os.getuid() and not st.st_mode & 0o022, "试验目录权限不合适。")
    return path / MARKER


def disarm(path, digest):
    if not os.path.lexists(path):
        return
    st = path.lstat()
    require(stat.S_ISREG(st.st_mode) and st.st_uid == os.getuid() and
            stat.S_IMODE(st.st_mode) == 0o600 and st.st_size < 128 and
            re.fullmatch(r"[0-9]+ [0-9]{4} " + digest, path.read_text()),
            "发现其他试验标记，已保留。")
    path.unlink()


def main():
    os.umask(0o077)
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--pair", required=True, type=Path)
    ap.add_argument("--sha256", required=True)
    group = ap.add_mutually_exclusive_group(required=True)
    group.add_argument("--bridge", type=Path)
    group.add_argument("--cleanup", action="store_true")
    a = ap.parse_args()
    digest = a.sha256
    directory, _, _ = layout(digest)
    args = client(a.pair)
    if a.cleanup:
        disarm(marker(), digest)
        clean(args, digest)
        print("已核验并清理对应试验。")
        return
    data = a.bridge.read_bytes()
    require(hashlib.sha256(data).hexdigest() == digest and data[:4] == b"\x7fELF" and
            data[18:20] == b"\xb7\x00", "桥接文件的 SHA-256 或架构不匹配。")
    require(sys.stdin.isatty(), "请在本机交互式终端中执行。")
    print("将临时启用一次配对设备的 Opus 音频。请保持终端打开，通话仍由你在 App 中发起。")
    suffix = getpass.getpass("请输入要测试的号码末四位，回车取消（不回显）  ")
    if not suffix:
        return
    require(re.fullmatch("[0-9]{4}", suffix), "只接受四位数字。")
    once = marker()
    require(not os.path.lexists(once), "存在未消费的试验标记。请先核对该次试验。")
    stage(args, digest, data)
    armed = False
    try:
        require(run(args, IDLE + " && echo idle") == b"idle", "线路已占用。")
        expires = int(time.time()) + 480
        with once.open("x", encoding="ascii") as f:
            f.write(f"{expires} {suffix} {digest}")
        armed = True
        print("已准备好。请在 8 分钟内用 Beta 手动拨号并接通，终端会等待音频结束。", flush=True)
        until = time.monotonic() + 480
        while once.exists() and time.time() < expires and time.monotonic() < until:
            time.sleep(0.35)
        if not once.exists():
            # The app consumes the marker just before launching ssh.
            time.sleep(4)
            while run(args, "if pidof air6opus >/dev/null || test -e /var/run/air6_voice_active.flag; "
                           "then echo busy; else echo idle; fi") != b"idle":
                time.sleep(3)
        else:
            print("本次标记已过期。")
    finally:
        try:
            if armed:
                disarm(once, digest)
        finally:
            clean(args, digest)
            print("试验开关已关闭，临时桥接已清理。")


if __name__ == "__main__":
    def interrupt(*_):
        raise KeyboardInterrupt
    signal.signal(signal.SIGHUP, interrupt)
    signal.signal(signal.SIGTERM, interrupt)
    try:
        main()
    except KeyboardInterrupt:
        sys.exit("操作中断。若中断时线路忙或网络不可达，空闲后请使用 --cleanup 核验。")
    except (ValueError, RuntimeError, OSError, KeyError, TypeError, subprocess.SubprocessError,
            plistlib.InvalidFileException) as exc:
        detail = str(exc) if isinstance(exc, RuntimeError) else type(exc).__name__
        sys.exit(detail + " 若有中断，网络恢复且通话结束后请运行 --cleanup。")

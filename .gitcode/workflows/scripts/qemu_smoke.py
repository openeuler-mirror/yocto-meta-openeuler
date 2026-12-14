#!/usr/bin/env python3
"""Boot a freshly built QEMU image and run a minimal serial smoke test.

The script drives poky's runqemu over a serial PTY using pexpect, waits
for the login prompt, logs in as root, runs the TuxRun/LKFT-style
baseline checks plus a systemd health check, and powers the VM off.
"""

import argparse
import configparser
import glob
import os
import re
import shlex
import signal
import sys
import time

try:
    import pexpect
except ImportError:
    sys.stderr.write(
        "qemu_smoke.py requires pexpect "
        "(pip3 install --user pexpect)\n"
    )
    sys.exit(2)

DEFAULT_PASSWORD = "openEuler@2021"

EXPECTED_ARCHES = {
    "qemu-aarch64": {"aarch64"},
    "qemu-arm": {"armv7l", "armv8l", "arm"},
    "qemu-riscv64": {"riscv64"},
    "generic-x86-64": {"x86_64", "x86-64"},
}

# Environmental failures expected in the CI slirp sandbox (not image defects).
ALLOWED_FAILED_UNITS = {
    "systemd-networkd-wait-online.service",
}

ANSI_RE = re.compile(
    r"\x1b(?:\[[0-9;?]*[ -/]*[@-~]|\][^\x07]*(?:\x07|\x1b\\)|[()].|[0-9])"
)
CONTROL_RE = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]")

LOGIN_PROMPT_RE = re.compile(r"login:[ \t\r]*")
PASSWORD_PROMPT_RE = re.compile(r"Password:[ \t\r]*")
LOGIN_FAILED_RE = re.compile(r"Login incorrect|Login timed out")
SHELL_PROMPT_RE = re.compile(r"[#$][ \t\r]*")
PANIC_RE = re.compile(
    r"Kernel panic - not syncing|end Kernel panic|Unable to mount root fs|"
    r"No working init found|Attempted to kill init"
)


class SmokeError(Exception):
    def __init__(self, stage, reason, context=""):
        super().__init__(reason)
        self.stage = stage
        self.reason = reason
        self.context = context


def positive_int(value):
    number = int(value)
    if number <= 0:
        raise argparse.ArgumentTypeError("must be > 0")
    return number


def env_default(name, fallback):
    value = os.environ.get(name, "").strip()
    if not value:
        return fallback
    try:
        return positive_int(value)
    except (ValueError, argparse.ArgumentTypeError):
        return fallback


def parse_args():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--qemuboot", required=True,
                        help="path to the deployed *.qemuboot.conf")
    parser.add_argument("--src-dir", required=True,
                        help="oebuild workspace src directory")
    parser.add_argument("--log", default="",
                        help="optional serial log file path")
    parser.add_argument("--boot-timeout", type=positive_int,
                        default=env_default("GATE_SMOKE_BOOT_TIMEOUT", 300))
    parser.add_argument("--command-timeout", type=positive_int,
                        default=env_default("GATE_SMOKE_COMMAND_TIMEOUT", 180))
    parser.add_argument("--total-timeout", type=positive_int,
                        default=env_default("GATE_SMOKE_TOTAL_TIMEOUT", 600))
    return parser.parse_args()


def read_machine(qemuboot):
    parser = configparser.RawConfigParser(interpolation=None)
    if not parser.read(qemuboot, encoding="utf-8"):
        raise SmokeError("setup", "cannot read qemuboot.conf: %s" % qemuboot)
    try:
        machine = parser.get("config_bsp", "machine").strip().strip('"')
    except (configparser.NoSectionError, configparser.NoOptionError) as exc:
        raise SmokeError("setup", "qemuboot.conf has no machine: %s" % exc)
    if not machine:
        raise SmokeError("setup", "qemuboot.conf machine is empty")
    return machine


def find_build_dir(qemuboot):
    path = os.path.dirname(os.path.abspath(qemuboot))
    while True:
        if os.path.isfile(os.path.join(path, "conf", "local.conf")):
            return path
        parent = os.path.dirname(path)
        if parent == path:
            raise SmokeError(
                "setup", "cannot locate conf/local.conf above %s" % qemuboot
            )
        path = parent


def resolve_native_sysroot(qemuboot, build_dir):
    """Find the preserved qemu-helper-native sysroot for OECORE_NATIVE_SYSROOT.

    rm_work drops the image recipe's staging_dir_native, which sends
    runqemu into its bitbake -e fallback; the qemu-helper-native sysroot
    referenced by staging_bindir_native is preserved and works directly.
    """
    parser = configparser.RawConfigParser(interpolation=None)
    if parser.read(qemuboot, encoding="utf-8"):
        bindir_raw = ""
        try:
            bindir_raw = parser.get(
                "config_bsp", "staging_bindir_native"
            ).strip()
        except (configparser.NoSectionError, configparser.NoOptionError):
            pass
        if bindir_raw:
            bindir = bindir_raw
            if not os.path.isabs(bindir):
                bindir = os.path.abspath(
                    os.path.join(os.path.dirname(qemuboot), bindir)
                )
            candidate = os.path.dirname(os.path.dirname(bindir))
            if os.path.isdir(bindir) and os.path.isdir(candidate):
                return candidate

    pattern = os.path.join(
        build_dir, "tmp", "work", "*", "qemu-helper-native", "*",
        "recipe-sysroot-native",
    )
    for candidate in sorted(glob.glob(pattern)):
        if os.path.isdir(os.path.join(candidate, "usr", "bin")):
            return candidate
    return ""


def strip_ansi(text):
    return CONTROL_RE.sub("", ANSI_RE.sub("", text))


def context_around(text, needle, radius=15):
    if not needle:
        return ""
    index = text.rfind(needle)
    if index < 0:
        return ""
    lines = text.splitlines()
    line_no = text[:index].count("\n")
    start = max(0, line_no - radius)
    end = min(len(lines), line_no + radius + 1)
    return "\n".join(lines[start:end])


class OutputCollector:
    """Redact/strip pexpect output before writing it to the log."""

    def __init__(self, log_file, password):
        self.log_file = log_file
        self.password = password
        self.text = ""

    def write(self, data):
        if isinstance(data, bytes):
            data = data.decode("utf-8", errors="replace")
        clean = strip_ansi(data)
        if self.password:
            clean = clean.replace(self.password, "********")
        self.text += clean
        if self.log_file:
            self.log_file.write(clean)
            self.log_file.flush()

    def flush(self):
        if self.log_file:
            self.log_file.flush()


class SmokeSession:
    def __init__(self, child, collector, deadline, password):
        self.child = child
        self.collector = collector
        self.deadline = deadline
        self.password = password

    def _remaining(self, limit):
        return min(limit, self.deadline - time.monotonic())

    def expect(self, patterns, timeout, stage):
        remaining = self._remaining(timeout)
        if remaining <= 0:
            raise SmokeError(
                stage, "total timeout reached", self.tail_lines(100)
            )
        try:
            return self.child.expect(patterns, timeout=remaining)
        except pexpect.TIMEOUT:
            raise SmokeError(
                stage,
                "timeout after %ss waiting for console pattern" % timeout,
                self.tail_lines(100),
            )
        except pexpect.EOF:
            raise SmokeError(
                stage,
                "runqemu exited early (rc=%s)" % self.child.exitstatus,
                self.tail_lines(100),
            )

    def fail_match(self, stage):
        matched = (self.child.after or "").strip()
        return SmokeError(
            stage,
            "matched fatal console pattern: %s" % matched,
            context_around(self.collector.text, matched),
        )

    def sendline(self, line):
        try:
            self.child.sendline(line)
        except pexpect.ExceptionPexpect as exc:
            raise SmokeError(
                "console", "serial write failed: %s" % exc, self.tail_lines(80)
            )

    def tail_lines(self, count):
        return "\n".join(self.collector.text.splitlines()[-count:])

    def terminate(self):
        child = self.child
        pid = child.pid
        if child.isalive():
            self._signal_group(pid, signal.SIGTERM)
            try:
                child.expect(pexpect.EOF, timeout=3)
            except (pexpect.TIMEOUT, pexpect.EOF):
                pass
        if child.isalive():
            self._signal_group(pid, signal.SIGKILL)
        try:
            child.close(force=True)
        except pexpect.ExceptionPexpect:
            pass

    @staticmethod
    def _signal_group(pid, sig):
        try:
            pgid = os.getpgid(pid)
        except ProcessLookupError:
            return
        try:
            if pgid == pid:
                os.killpg(pgid, sig)
            else:
                os.kill(pid, sig)
        except ProcessLookupError:
            pass


def parse_output(output):
    values = {}
    failed_units = []
    in_failed = False
    for raw_line in output.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        if line == "FAILED_BEGIN":
            in_failed = True
            continue
        if line == "FAILED_END":
            in_failed = False
            continue
        if in_failed:
            if line != "0 loaded units listed":
                failed_units.append(line)
            continue
        match = re.match(r"^([A-Z0-9_]+)=(.*)$", line)
        if match:
            values[match.group(1)] = match.group(2).strip()
    return values, failed_units


def validate_output(machine, values, failed_units):
    expected_arches = EXPECTED_ARCHES[machine]
    errors = []

    arch = values.get("ARCH", "")
    if arch not in expected_arches:
        errors.append(
            "uname -m=%r not in expected %s" % (arch, sorted(expected_arches))
        )
    if not values.get("KREL"):
        errors.append("uname -r is empty")
    uname_all = values.get("UNAME_ALL", "")
    if "Linux" not in uname_all:
        errors.append("uname -a output missing Linux: %r" % uname_all)
    if values.get("PROC_INTERRUPTS_RC") != "0":
        errors.append(
            "cat /proc/interrupts rc=%s" % values.get("PROC_INTERRUPTS_RC")
        )
    if values.get("PROC_SELF_MAPS_RC") != "0":
        errors.append(
            "cat /proc/self/maps rc=%s" % values.get("PROC_SELF_MAPS_RC")
        )
    if values.get("OS_ID", "").strip("\"'") != "openeuler":
        errors.append("/etc/os-release ID=%r" % values.get("OS_ID"))
    if "openEuler" not in values.get("OS_NAME", ""):
        errors.append("/etc/os-release NAME=%r" % values.get("OS_NAME"))
    if (
        values.get("SSHD_STATE") != "active"
        and values.get("SSHD_SOCKET") != "active"
    ):
        errors.append(
            "sshd inactive (service=%r socket=%r)"
            % (values.get("SSHD_STATE"), values.get("SSHD_SOCKET"))
        )
    if values.get("FAILED_RC") != "0":
        errors.append(
            "systemctl list-units --failed rc=%s" % values.get("FAILED_RC")
        )

    unexpected_units = []
    allowed_units = []
    for line in failed_units:
        tokens = line.split()
        if tokens and tokens[0] == "●":
            tokens = tokens[1:]
        unit = tokens[0] if tokens else line
        if unit in ALLOWED_FAILED_UNITS:
            allowed_units.append(unit)
        else:
            unexpected_units.append(line)
    if allowed_units:
        print(
            "QEMU smoke: allowing environmental failed units: %s"
            % ", ".join(allowed_units)
        )
    if unexpected_units:
        errors.append("failed systemd units: %s" % "; ".join(unexpected_units))
    if (
        values.get("MULTI_USER") != "active"
        or values.get("SYSTEM_STATE") not in ("running", "degraded")
    ):
        print(
            "QEMU smoke: note: MULTI_USER=%s NETWORKD_STATE=%s "
            "SYSTEM_STATE=%s (slirp wait-online may still be activating)"
            % (
                values.get("MULTI_USER", ""),
                values.get("NETWORKD_STATE", ""),
                values.get("SYSTEM_STATE", ""),
            )
        )
    if errors:
        detail = ["  - " + item for item in errors]
        detail.extend(
            [
                "observed values:",
                "  ARCH=%s KREL=%s OS_ID=%s OS_NAME=%s"
                % (
                    values.get("ARCH", ""),
                    values.get("KREL", ""),
                    values.get("OS_ID", ""),
                    values.get("OS_NAME", ""),
                ),
                "  MULTI_USER=%s SSHD_STATE=%s SSHD_SOCKET=%s "
                "NETWORKD_STATE=%s SYSTEM_STATE=%s"
                % (
                    values.get("MULTI_USER", ""),
                    values.get("SSHD_STATE", ""),
                    values.get("SSHD_SOCKET", ""),
                    values.get("NETWORKD_STATE", ""),
                    values.get("SYSTEM_STATE", ""),
                ),
                "  SSHD_POLLS=%s BOOT_FINISHED=%s"
                % (
                    values.get("SSHD_POLLS", ""),
                    values.get("BOOT_FINISHED", ""),
                ),
            ]
        )
        raise SmokeError("checks", "\n".join(detail))


def run_smoke(args):
    qemuboot = os.path.abspath(args.qemuboot)
    if not os.path.isfile(qemuboot):
        raise SmokeError("setup", "qemuboot.conf not found: %s" % qemuboot)
    machine = read_machine(qemuboot)
    if machine not in EXPECTED_ARCHES:
        raise SmokeError(
            "setup", "unsupported QEMU machine in qemuboot.conf: %s" % machine
        )
    build_dir = find_build_dir(qemuboot)
    src_dir = os.path.abspath(args.src_dir)
    runqemu = os.path.join(src_dir, "yocto-poky", "scripts", "runqemu")
    if not os.path.isfile(runqemu):
        raise SmokeError("setup", "required file not found: %s" % runqemu)

    password = os.environ.get("GATE_SMOKE_ROOT_PASSWORD") or DEFAULT_PASSWORD
    runqemu_shell = (
        'cd "$1" || exit 1; '
        'exec python3 "$2" "$3" nographic slirp '
        'qemuparams="-no-reboot" bootparams="panic=1"'
    )
    reproducer = (
        "cd %s && python3 %s %s nographic slirp "
        'qemuparams="-no-reboot" bootparams="panic=1"'
        % (
            shlex.quote(build_dir),
            shlex.quote(runqemu),
            shlex.quote(qemuboot),
        )
    )

    log_file = None
    if args.log:
        log_path = os.path.abspath(args.log)
        log_dir = os.path.dirname(log_path)
        if log_dir and not os.path.isdir(log_dir):
            os.makedirs(log_dir, exist_ok=True)
        log_file = open(log_path, "w", encoding="utf-8", errors="replace")
        log_file.write(
            "# QEMU smoke test\n"
            "# machine: %s\n"
            "# qemuboot: %s\n"
            "# build_dir: %s\n"
            "# src_dir: %s\n"
            "# reproducer: %s\n"
            "# timeouts: boot=%ss command=%ss total=%ss\n"
            "# --- serial output ---\n"
            % (
                machine,
                qemuboot,
                build_dir,
                src_dir,
                reproducer,
                args.boot_timeout,
                args.command_timeout,
                args.total_timeout,
            )
        )
        log_file.flush()

    print("QEMU smoke: machine=%s qemuboot=%s" % (machine, qemuboot))
    print("QEMU smoke: reproducer: %s" % reproducer)
    native_sysroot = resolve_native_sysroot(qemuboot, build_dir)
    if native_sysroot:
        print("QEMU smoke: native sysroot: %s" % native_sysroot)
    sys.stdout.flush()

    start = time.monotonic()
    deadline = start + args.total_timeout
    child = None
    session = None
    try:
        child_env = os.environ.copy()
        if native_sysroot:
            child_env["OECORE_NATIVE_SYSROOT"] = native_sysroot
        child_env.setdefault("TERM", "xterm")
        try:
            child = pexpect.spawn(
                "bash",
                ["-c", runqemu_shell, "_", build_dir, runqemu, qemuboot],
                cwd=build_dir,
                encoding="utf-8",
                codec_errors="replace",
                timeout=args.boot_timeout,
                env=child_env,
            )
        except pexpect.ExceptionPexpect as exc:
            raise SmokeError("setup", "failed to spawn runqemu: %s" % exc)
        child.setwinsize(24, 100)
        collector = OutputCollector(log_file, password)
        child.logfile_read = collector
        session = SmokeSession(child, collector, deadline, password)

        index = session.expect(
            [LOGIN_PROMPT_RE, PANIC_RE], args.boot_timeout, "boot"
        )
        if index != 0:
            raise session.fail_match("boot")
        boot_elapsed = time.monotonic() - start
        print("QEMU smoke: login prompt reached in %.1fs" % boot_elapsed)

        session.sendline("root")
        index = session.expect(
            [PASSWORD_PROMPT_RE, LOGIN_FAILED_RE, PANIC_RE],
            min(args.command_timeout, 60),
            "login",
        )
        if index != 0:
            raise session.fail_match("login")

        session.sendline(password)
        index = session.expect(
            [SHELL_PROMPT_RE, LOGIN_FAILED_RE, PANIC_RE],
            min(args.command_timeout, 60),
            "login",
        )
        if index != 0:
            raise session.fail_match("login")

        nonce = os.urandom(4).hex()
        prompt_marker = "__QEMU_SMOKE_%s__# " % nonce
        prompt_prefix = "__QEMU_SMOKE_"
        prompt_tail = "%s__# " % nonce
        setup_cmd = (
            "export NO_COLOR=1 PAGER=cat; stty columns 200 2>/dev/null; "
            "PS1='%s'\"%s\"; PS2='%s'\"%s__+ \""
            % (prompt_prefix, prompt_tail, prompt_prefix, nonce)
        )
        session.sendline(setup_cmd)
        index = session.expect(
            [prompt_marker, LOGIN_FAILED_RE, PANIC_RE], 30, "setup"
        )
        if index != 0:
            raise session.fail_match("setup")

        begin_marker = "__QEMU_SMOKE_BEGIN_%s__" % nonce
        end_marker = "__QEMU_SMOKE_END_%s__" % nonce
        command = "; ".join([
            'B=__QEMU_SMOKE_""BEGIN_%s__; E=__QEMU_SMOKE_""END_%s__; echo "$B"'
            % (nonce, nonce),
            'echo "ARCH=$(uname -m)"',
            'echo "KREL=$(uname -r)"',
            'echo "UNAME_ALL=$(uname -a)"',
            "echo \"OS_ID=$(sed -n 's/^ID=//p' /etc/os-release 2>/dev/null)\"",
            "echo \"OS_NAME=$(sed -n 's/^NAME=//p' /etc/os-release 2>/dev/null)\"",
            'cat /proc/interrupts >/dev/null 2>&1; '
            'echo "PROC_INTERRUPTS_RC=$?"',
            'cat /proc/self/maps >/dev/null 2>&1; '
            'echo "PROC_SELF_MAPS_RC=$?"',
            "polls=0; ss=inactive; so=inactive; "
            "while [ $polls -lt 60 ]; do "
            "ss=$(systemctl is-active sshd.service 2>&1); "
            "so=$(systemctl is-active sshd.socket 2>&1); "
            'if [ "$ss" = active ] || [ "$so" = active ]; then break; fi; '
            "polls=$((polls+1)); sleep 1; done; "
            'echo "SSHD_STATE=$ss"; echo "SSHD_SOCKET=$so"; '
            'echo "SSHD_POLLS=$polls"; '
            'echo "MULTI_USER=$(systemctl is-active multi-user.target 2>&1)"; '
            'echo "NETWORKD_STATE=$(systemctl is-active systemd-networkd.service 2>&1)"; '
            'echo "SYSTEM_STATE=$(systemctl is-system-running 2>&1)"',
            'failed_out=$(SYSTEMD_COLORS=0 systemctl list-units --failed '
            '--no-pager --no-legend --plain 2>/dev/null); failed_rc=$?; '
            'echo "FAILED_RC=$failed_rc"; echo "FAILED_BEGIN"; '
            '[ -n "$failed_out" ] && echo "$failed_out"; echo "FAILED_END"',
            "echo \"BOOT_FINISHED=$(journalctl -b -o cat 2>/dev/null | "
            "grep -m1 'Startup finished' || true)\"",
            'echo "$E"',
        ])
        session.sendline(command)
        index = session.expect(
            [begin_marker, PANIC_RE], args.command_timeout, "checks"
        )
        if index != 0:
            raise session.fail_match("checks")
        index = session.expect(
            [end_marker, PANIC_RE], args.command_timeout, "checks"
        )
        if index != 0:
            raise session.fail_match("checks")
        output = child.before
        values, failed_units = parse_output(output)
        validate_output(machine, values, failed_units)

        session.sendline("poweroff -f")
        exit_timeout = max(30, min(60, deadline - time.monotonic()))
        try:
            child.expect(pexpect.EOF, timeout=exit_timeout)
            child.close(force=True)
        except pexpect.TIMEOUT:
            raise SmokeError(
                "shutdown",
                "QEMU did not exit within %ss after poweroff -f"
                % exit_timeout,
                session.tail_lines(100),
            )

        elapsed = time.monotonic() - start
        print(
            "QEMU smoke: PASSED machine=%s boot=%.1fs total=%.1fs"
            % (machine, boot_elapsed, elapsed)
        )
        return 0
    finally:
        if session is not None:
            if child.isalive():
                session.terminate()
        elif child is not None:
            try:
                child.close(force=True)
            except pexpect.ExceptionPexpect:
                pass
        if log_file is not None:
            log_file.close()


def print_failure(args, exc):
    print("smoke: FAILED at %s: %s" % (exc.stage, exc.reason), file=sys.stderr)
    if exc.context:
        print("----- console context (+/-15 lines) -----", file=sys.stderr)
        print(exc.context, file=sys.stderr)
        print("----- end console context -----", file=sys.stderr)
    if args.log and os.path.isfile(args.log):
        password = os.environ.get("GATE_SMOKE_ROOT_PASSWORD") or DEFAULT_PASSWORD
        try:
            with open(args.log, "r", encoding="utf-8", errors="replace") as log:
                lines = log.read().splitlines()
            lines = [strip_ansi(line) for line in lines]
            if password:
                lines = [line.replace(password, "********") for line in lines]
            print("----- last 100 lines of %s -----" % args.log, file=sys.stderr)
            print("\n".join(lines[-100:]), file=sys.stderr)
            print("----- end log tail -----", file=sys.stderr)
        except OSError:
            pass


def _handle_term(_signum, _frame):
    raise SystemExit(130)


def main():
    args = parse_args()
    signal.signal(signal.SIGTERM, _handle_term)
    try:
        return run_smoke(args)
    except SmokeError as exc:
        print_failure(args, exc)
        return 1
    except KeyboardInterrupt:
        print("smoke: interrupted", file=sys.stderr)
        return 130


if __name__ == "__main__":
    sys.exit(main())

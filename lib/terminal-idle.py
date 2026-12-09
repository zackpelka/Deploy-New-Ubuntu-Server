#!/usr/bin/env python3
"""Run an interactive text login shell with an input-based idle deadline."""
import errno
import fcntl
import math
import os
import pty
import select
import signal
import sys
import termios
import time
import tty

IDLE_SECONDS = 3600
GRACE_SECONDS = 10


def message(text):
    os.write(1, text.encode())


def relay(master):
    deadline = time.monotonic() + IDLE_SECONDS
    logout_at = None
    last_count = None
    while True:
        now = time.monotonic()
        if logout_at is None and now >= deadline:
            logout_at = now + GRACE_SECONDS
            message("\r\nSession idle for one hour. Press any key to stay logged in.\r\n")
        if logout_at is not None:
            count = math.ceil(logout_at - now)
            if count <= 0:
                message("\r\nLogging out due to inactivity.\r\n")
                return True
            if count != last_count:
                message(f"\rLogging out in {count:2d} seconds. Press any key to cancel. ")
                last_count = count

        wait = max(0, deadline - now) if logout_at is None else min(1, logout_at - now)
        ready, _, _ = select.select((0, master), (), (), wait)
        if 0 in ready:
            data = os.read(0, 4096)
            if not data:
                return True
            deadline = time.monotonic() + IDLE_SECONDS
            if logout_at is not None:
                logout_at = last_count = None
                message("\r\nLogout canceled.\r\n")
            else:
                while data:
                    data = data[os.write(master, data):]
        if master in ready:
            try:
                data = os.read(master, 65536)
            except OSError as error:
                if error.errno == errno.EIO:
                    return False
                raise
            if not data:
                return False
            while data:
                data = data[os.write(1, data):]


def main():
    original = termios.tcgetattr(0)
    os.environ["DEPLOY_TERMINAL_IDLE_ACTIVE"] = "1"
    child, master = pty.fork()
    if child == 0:
        os.execl("/bin/bash", "bash", "--login")

    def resize(_signal=None, _frame=None):
        try:
            size = fcntl.ioctl(0, termios.TIOCGWINSZ, bytes(8))
            fcntl.ioctl(master, termios.TIOCSWINSZ, size)
        except OSError:
            pass

    signal.signal(signal.SIGWINCH, resize)
    resize()
    disconnected = True
    try:
        tty.setraw(0, termios.TCSANOW)
        disconnected = relay(master)
    finally:
        os.close(master)
        termios.tcsetattr(0, termios.TCSANOW, original)
        if disconnected:
            try:
                os.kill(child, signal.SIGHUP)
            except ProcessLookupError:
                pass
    if disconnected:
        return 0
    _, status = os.waitpid(child, 0)
    return os.waitstatus_to_exitcode(status)


if __name__ == "__main__":
    sys.exit(main())

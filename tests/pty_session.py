"""Drive an interactive shell through a pseudo-terminal, as a person would."""
import os
import sys
import pty
import select
import time


def run(argv, env, lines, cwd, pause=0.5):
    pid, fd = pty.fork()
    if pid == 0:
        os.chdir(cwd)
        os.execvpe(argv[0], argv, env)
    out = bytearray()

    def pump(wait):
        end = time.time() + wait
        while True:
            left = end - time.time()
            r, _, _ = select.select([fd], [], [], max(0.05, left))
            if r:
                try:
                    chunk = os.read(fd, 65536)
                except OSError:
                    return
                if not chunk:
                    return
                out.extend(chunk)
            elif left <= 0:
                return

    pump(0.8)
    for line in lines:
        if callable(line):          # a side effect between keystrokes (e.g. append to a file)
            line()
            continue
        wait = pause
        if isinstance(line, tuple):
            line, wait = line
        os.write(fd, line if isinstance(line, bytes) else (line + "\n").encode())   # bytes: sent raw, e.g. Ctrl-C
        pump(wait)
    os.write(fd, b"exit\n")
    pump(1.0)
    try:
        os.waitpid(pid, 0)
    except ChildProcessError:
        pass
    return out.decode("utf-8", "replace")


def bash_supported():
    """worklog.bash needs bash 4.2+; macOS ships 3.2 (tests skip it there)."""
    import shutil
    import subprocess
    if not shutil.which("bash"):
        return False
    out = subprocess.run(["bash", "-c", "echo ${BASH_VERSINFO[0]} ${BASH_VERSINFO[1]}"],
                         capture_output=True, text=True).stdout.split()
    return len(out) == 2 and (int(out[0]), int(out[1])) >= (4, 2)


# A UTF-8 locale that exists here: Linux has C.UTF-8, macOS has en_US.UTF-8.
UTF8 = "en_US.UTF-8" if sys.platform == "darwin" else "C.UTF-8"

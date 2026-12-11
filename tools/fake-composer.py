#!/usr/bin/env python3
"""For UITests/WalkProbe: a Claude-shaped screen: output on top, a multi-row composer below, the
cursor on the composer's last row. Logs every byte it receives (repr) to argv[1]."""
import os, signal, sys, termios, tty, time

log = open(sys.argv[1], "a", buffering=1)
fd = sys.stdin.fileno()
old = termios.tcgetattr(fd)
tty.setraw(fd)

def draw(*_):
    rows, cols = os.get_terminal_size()
    out = ["\x1b[2J\x1b[H"]
    for i in range(12):
        out.append(f"⏺ output line {i} — tap me, nothing should happen\r\n")
    out.append("\r\n")
    out.append("─" * min(cols, 40) + "\r\n")
    out.append("❯ composer row one\r\n")
    for i in range(2, 10):
        out.append(f"  composer row {i}\r\n")
    out.append("─" * min(cols, 40) + "\r\n")
    # cursor at the end of the composer's last row (row 22)
    out.append(f"\x1b[23;{len('  composer row 9') + 1}H")
    sys.stdout.write("".join(out)); sys.stdout.flush()
    log.write(f"{time.time():.2f} DRAW {rows}x{cols}\n")

signal.signal(signal.SIGWINCH, draw)
draw()
try:
    while True:
        try:
            b = os.read(fd, 1024)
        except InterruptedError:
            continue
        if not b:
            break
        log.write(f"{time.time():.2f} IN {b!r}\n")
        if b == b"\x03":
            break
        # keep the cursor where the composer is, like an app redraw would not;
        # just echo nothing.
finally:
    termios.tcsetattr(fd, termios.TCSADRAIN, old)

#!/usr/bin/env python3
"""Offline deterministic AI CLI mock TUI for terminal-controller.nvim demos."""

from __future__ import annotations

import argparse
import os
import select
import signal
import sys
import termios
import tty

RESET = "\x1b[0m"
BOLD = "\x1b[1m"
DIM = "\x1b[2m"
CYAN = "\x1b[36m"
MAGENTA = "\x1b[35m"
GREEN = "\x1b[32m"
YELLOW = "\x1b[33m"
BLUE = "\x1b[34m"

BP_ON = "\x1b[?2004h"
BP_OFF = "\x1b[?2004l"
BP_START = b"\x1b[200~"
BP_END = b"\x1b[201~"


def write(text: str) -> None:
  sys.stdout.write(text)
  sys.stdout.flush()


def set_title(title: str) -> None:
  write(f"\x1b]0;{title}\x07")


def color_for(name: str) -> str:
  return MAGENTA if "agy" in name else CYAN


def read_byte(timeout: float = 0.05) -> bytes | None:
  rlist, _, _ = select.select([sys.stdin.fileno()], [], [], timeout)
  if not rlist:
    return None
  return os.read(sys.stdin.fileno(), 4096)


def parse_events(buf: bytearray, in_paste: bool, paste_buf: bytearray):
  """Yield ('paste', text) or ('key', bytes) from raw PTY input."""
  events = []
  while buf:
    if in_paste:
      end_idx = buf.find(BP_END)
      if end_idx == -1:
        # Keep potential partial end marker prefix.
        keep = min(len(buf), len(BP_END) - 1)
        paste_buf.extend(buf[:-keep] if keep else buf)
        del buf[: len(buf) - keep if keep else len(buf)]
        break
      paste_buf.extend(buf[:end_idx])
      del buf[: end_idx + len(BP_END)]
      events.append(("paste", paste_buf.decode("utf-8", errors="replace")))
      paste_buf.clear()
      in_paste = False
      continue

    start_idx = buf.find(BP_START)
    if start_idx == 0:
      del buf[: len(BP_START)]
      in_paste = True
      paste_buf.clear()
      continue

    if start_idx > 0:
      chunk = bytes(buf[:start_idx])
      del buf[:start_idx]
    else:
      # Check if buffer ends with a prefix of BP_START.
      hold = 0
      for n in range(min(len(buf), len(BP_START) - 1), 0, -1):
        if bytes(buf[-n:]) == BP_START[:n]:
          hold = n
          break
      if hold:
        chunk = bytes(buf[:-hold])
        del buf[:-hold]
      else:
        chunk = bytes(buf)
        buf.clear()

    i = 0
    while i < len(chunk):
      if chunk[i : i + 1] == b"\x1b" and i + 2 < len(chunk) and chunk[i + 1 : i + 2] == b"[":
        events.append(("key", chunk[i : i + 3]))
        i += 3
      else:
        events.append(("key", chunk[i : i + 1]))
        i += 1
    if hold if start_idx <= 0 else False:
      break

  return events, in_paste


def draw_send_prompt(accent: str, staged: str | None) -> None:
  write("\x1b[2K\r")
  if staged is None:
    write(f"{BOLD}{accent}>{RESET} {DIM}waiting for input...{RESET}")
    return
  lines = staged.split("\n")
  first = lines[0].strip()
  if len(first) > 18:
    first = first[:15] + "..."
  if len(lines) > 1:
    write(f"{BOLD}{accent}>{RESET} {YELLOW}[Pasted {len(lines)}L]{RESET} {first}")
  else:
    write(f"{BOLD}{accent}>{RESET} {first}")


def run_send_mode(name: str, title: str) -> None:
  accent = color_for(name)
  set_title(title)
  write(BP_ON + "\x1b[2J\x1b[H")
  write(f"{BOLD}{accent} {name}{RESET} {DIM}— assistant (paste: auto){RESET}\r\n")
  write(f"{DIM}{'─' * 40}{RESET}\r\n\r\n")

  staged: str | None = None
  draw_send_prompt(accent, staged)

  buf = bytearray()
  paste_buf = bytearray()
  in_paste = False
  count = 0

  while True:
    data = read_byte()
    if data is None:
      continue
    if data == b"":
      break
    buf.extend(data)
    events, in_paste = parse_events(buf, in_paste, paste_buf)
    for kind, val in events:
      if kind == "paste":
        staged = val if staged is None else staged + "\n" + val
        draw_send_prompt(accent, staged)
      elif kind == "key":
        if val == b"\x03":
          write(f"\r\n{DIM}[interrupted]{RESET}\r\n")
          staged = None
          draw_send_prompt(accent, staged)
        elif val in (b"\r", b"\n"):
          if staged is None:
            continue
          count += 1
          lines = staged.split("\n")
          preview = lines[0].strip()
          if len(preview) > 30:
            preview = preview[:27] + "..."
          write("\x1b[2K\r")
          write(f"{BOLD}{accent}>{RESET} {preview} {DIM}({len(lines)} lines){RESET}\r\n")
          write(
            f"{GREEN}●{RESET} Received {len(lines)} lines (#{count}). "
            f"Looks clean — adding nil guard next.\r\n\r\n"
          )
          staged = None
          draw_send_prompt(accent, staged)


def write_remote_choices(options: list[str], selected: list[bool], cursor: int) -> None:
  for idx, label in enumerate(options):
    mark = f"{GREEN}x{RESET}" if selected[idx] else " "
    pointer = f"{BOLD}{CYAN}❯{RESET}" if idx == cursor else " "
    highlight = f"{BOLD}" if idx == cursor else ""
    write(f"\x1b[2K\r{pointer} [{mark}] {highlight}{label}{RESET}\r\n")


def render_remote_choices(options: list[str], selected: list[bool], cursor: int, at_bottom: bool) -> bool:
  if at_bottom:
    write(f"\x1b[{len(options)}A")
  write_remote_choices(options, selected, cursor)
  return True


def run_remote_mode(name: str, title: str) -> None:
  accent = color_for(name)
  set_title(title)
  write(BP_ON + "\x1b[2J\x1b[H")
  write(f"{BOLD}{accent} {name}{RESET} {DIM}— migration planner{RESET}\r\n")
  write(f"{DIM}{'─' * 40}{RESET}\r\n")

  for step in range(1, 16):
    tag = "OK" if step % 5 != 0 else "INFO"
    color = GREEN if tag == "OK" else BLUE
    write(f"{DIM}{step:02d}{RESET} {color}[{tag:4s}]{RESET} Inspecting step_{step:02d}.lua\r\n")

  write(f"\r\n{BOLD}{YELLOW}? Select checks to run:{RESET}\r\n")
  options = [
    "Format with CodeFormat",
    "Run LuaLS diagnostics",
    "Run Neovim spec suite",
  ]
  selected = [True, False, False]
  cursor = 0
  write_remote_choices(options, selected, cursor)
  choices_at_bottom = True

  buf = bytearray()
  paste_buf = bytearray()
  in_paste = False

  while True:
    data = read_byte()
    if data is None:
      continue
    if data == b"":
      break
    buf.extend(data)
    events, in_paste = parse_events(buf, in_paste, paste_buf)
    for kind, val in events:
      if kind != "key":
        continue
      if val == b"\x1b[B":
        cursor = (cursor + 1) % len(options)
        choices_at_bottom = render_remote_choices(options, selected, cursor, choices_at_bottom)
      elif val == b"\x1b[A":
        cursor = (cursor - 1) % len(options)
        choices_at_bottom = render_remote_choices(options, selected, cursor, choices_at_bottom)
      elif val == b" ":
        selected[cursor] = not selected[cursor]
        choices_at_bottom = render_remote_choices(options, selected, cursor, choices_at_bottom)
      elif val in (b"\r", b"\n"):
        chosen = [opt for opt, on in zip(options, selected) if on]
        summary = ", ".join(chosen) if chosen else "none"
        write(f"\r\n{GREEN}✔ Confirmed:{RESET} {summary}\r\n")
        write(f"{DIM}  Ready to scroll output with j/k, C-u/d, G{RESET}\r\n")
        choices_at_bottom = False
      elif val == b"\x03":
        write(f"\r\n{DIM}[interrupted]{RESET}\r\n")
        choices_at_bottom = False


def run_multi_mode(name: str, title: str) -> None:
  accent = color_for(name)
  set_title(title)
  write(BP_ON + "\x1b[2J\x1b[H")
  write(f"{BOLD}{accent} {name}{RESET} {DIM}— {title}{RESET}\r\n")
  write(f"{DIM}{'─' * 40}{RESET}\r\n")
  write(f"{BOLD}{accent}>{RESET} {DIM}idle{RESET}")

  staged: str | None = None
  buf = bytearray()
  paste_buf = bytearray()
  in_paste = False
  count = 0

  while True:
    data = read_byte()
    if data is None:
      continue
    if data == b"":
      break
    buf.extend(data)
    events, in_paste = parse_events(buf, in_paste, paste_buf)
    for kind, val in events:
      if kind == "paste":
        staged = val if staged is None else staged + "\n" + val
        draw_send_prompt(accent, staged)
      elif kind == "key":
        if val in (b"\r", b"\n") and staged is not None:
          count += 1
          lines = staged.split("\n")
          write("\x1b[2K\r")
          write(f"{BOLD}{accent}>{RESET} [sent #{count}: {len(lines)} lines]\r\n")
          write(f"{GREEN}●{RESET} {BOLD}{accent}{name}{RESET}: handled prompt #{count}\r\n")
          staged = None
          write(f"{BOLD}{accent}>{RESET} {DIM}idle{RESET}")
        elif val == b"\x03":
          staged = None
          write(f"\r\n{DIM}[interrupted]{RESET}\r\n")
          write(f"{BOLD}{accent}>{RESET} {DIM}idle{RESET}")


def _handle_sigterm(_signum, _frame) -> None:
  raise SystemExit(0)


def main() -> int:
  parser = argparse.ArgumentParser()
  parser.add_argument("--name", default="claude")
  parser.add_argument("--mode", default=os.environ.get("DEMO_MODE", "send"))
  parser.add_argument("--title", default="")
  args = parser.parse_args()

  if not sys.stdin.isatty():
    sys.stderr.write("mock_ai_cli.py requires an interactive TTY\n")
    return 1

  signal.signal(signal.SIGTERM, _handle_sigterm)
  title = args.title or ("Refactor session" if "claude" in args.name else "Review session")
  fd = sys.stdin.fileno()
  old_attrs = termios.tcgetattr(fd)
  try:
    tty.setraw(fd)
    if args.mode == "remote":
      run_remote_mode(args.name, title)
    elif args.mode == "multi":
      run_multi_mode(args.name, title)
    else:
      run_send_mode(args.name, title)
  except (KeyboardInterrupt, EOFError, BrokenPipeError, SystemExit):
    pass
  finally:
    try:
      termios.tcsetattr(fd, termios.TCSADRAIN, old_attrs)
    except (OSError, termios.error):
      pass
    try:
      write(BP_OFF)
    except OSError:
      pass
  return 0


if __name__ == "__main__":
  raise SystemExit(main())

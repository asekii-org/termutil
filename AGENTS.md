# termutil for agents

## Install and require

```yaml
dependencies:
  termutil:
    github: asekii-org/termutil
```

- `require "termutil"`: `TermUtil::Terminal` (the emulator) and
  `TermUtil::PTY` (programs on a pseudo-terminal), plus the value types.
- `require "termutil/base"`: only the value types (`Cell`, `Attr`,
  `Palette`, `Color`, `Key`, `Mods`, `KeyEvent`, `PointerShape`,
  `Glyphs`, `PNG`), for drawing code.
- Links `libutil` (glibc). Linux only.

The full API is in `README.md` ("API reference").

## Terminal

- `Terminal.new(cols, rows, options = Options.new)`; `#feed(data)` parses
  program output; `#take_output` returns the bytes the program must get
  (replies, keys, mouse reports); `#each_event { |ev| }` drains
  `Terminal::Event`s.
- `#row_text(y)`, `#cell(x, y)`, `#text_range({x0, y0}, {x1, y1})`: rows
  count from the screen's top, negative rows are history.
  `row_text` and `cell` raise `IndexError` outside history and screen;
  `text_range` clamps.
- `#capture(format = :text, history = true)` returns `:text`, `:html` or
  `:vt`; feeding a `:vt` capture to a fresh terminal of the same size
  recreates screen, history and cursor (`state: true`, `images: true` add
  modes and images).
- `#reset` is RIS, `#reset(hard: false)` DECSTR.
- History compresses lazily: output leaves up to 16 MiB of it
  uncompressed (a flood spends no time on rows it soon drops);
  `#compact` compresses it all. Call it once output pauses.

## PTY

- `PTY.new.spawn(argv = nil, cols:, rows:, dir:, env:, term:)` starts
  *argv* (nil: the user's shell); `#read(buf)` blocks and returns 0 once
  the line closed; `#write(data)` never blocks (rest waits for `#flush`);
  `#resize`, `#wait`, `#close`.
- Programs get `TERM=xterm-256color`, `COLORTERM=truecolor`,
  `TERM_PROGRAM` and `TERM_PROGRAM_VERSION` (`Terminal.program_name`,
  `Terminal.program_version`); variables of other terminals (`KITTY_*`,
  `WEZTERM_*`, `WT_SESSION`, …) are dropped unless *env* sets them.
- `#foreground_pid`, `#foreground_argv`, `#foreground_cwd`,
  `PTY.process_argv(pid)`, `PTY.process_cwd(pid)` read `/proc`; nil when
  unknown.
- Handing programs to the next process image (`exec`, :nodoc:):
  `PTY#keep_across_exec(keep = true)` clears (or sets) `FD_CLOEXEC` on
  the master and returns its fd; after `exec`, `PTY.adopt(fd, pid)`
  takes the line over (the pid must be a child of the process, as it
  stays after `exec`) and sets `FD_CLOEXEC` again.
  `Terminal#take_over_resumes(token, records)` and
  `Terminal#take_over_statuses(statuses)` give the new terminal the old
  one's `resume_token`, records and program statuses (the latter emit
  `Event::StatusChanged`); feed it the old `capture(:vt, true, true,
  images: true)` first.

## Resume rules

- `Terminal#resume_verdict(record)` returns a `ResumeVerdict`
  (`trusted?`, rebuilt `argv`, `rule`, `reason`). Until
  `Terminal#resume_rules=` is set every record is `ConfigIncomplete`; as
  root every record is `Root`; a record with `tried` is `AlreadyTried`.
- `ResumeRules.builtin` covers claude, codex, copilot, crush, gemini,
  opencode and pi. Run `verdict.argv`, never the reported argv.
  `#command(name, id)` rebuilds a rule's command for a session id.
- `TermUtil::Report` (`src/termutil/report.cr`, requirable alone as
  `termutil/report`) writes the reports: `.status`/`.clear_status` (OSC
  7501, raises `ArgumentError` on what the parser would drop; it shares
  `Report.id?`/`.name?` with `ProgramStatus`), `.resume`/`.clear_resume`
  (OSC 7577 signed with `.token`, `OSC7577_TOKEN`). `ProgramStatus`
  lives in `terminal/program_status_record.cr` so the reporter needs no
  terminal.

## File transfer

- With `Options.new(file_transfer: true)` OSC 5113 arrives as
  `Event::FileTransfer`; `Terminal::FileTransfer.new { |r|
  term.file_transfer_reply(r) }` carries it out: `#handle(ev.command)`,
  `#on_request { |req| }` + `#answer(req.id, allowed)` (no block: every
  transfer refused), then `#pump` while `#pending?` to send file data.
- Gotchas: no rsync deltas; a program reads only the files listed for
  it; relative and `~` paths start in `$HOME`; `#password` nil refuses
  transfers that offer a bypass.

## Extension points

- `Terminal.image_decoder = ->(data : Bytes) { … }` decodes inline
  images that are not PNG (iTerm2 OSC 1337 files: JPEG, GIF, WebP, …);
  return a `Terminal::DecodedImage.new(width, height, frames, delays_ms)`
  or nil. Without it such images are dropped. mediautil's `Image.read`
  gives frames and delays to fill it.
- `Terminal#graphics.animate(now = TermUtil.now_ms) : Float64?`
  (`:nodoc:`) moves playing animations on to *now* and returns when the
  next frame is due (nil: none plays). Call it from your frame timer; a
  terminal never animates by itself.

## Gotchas

- Set `Terminal.program_name = "myapp"` and `Terminal.program_version`
  once at start-up: XTVERSION replies `myapp-term(<version>)` and spawned
  programs see `TERM_PROGRAM=myapp`. They default to `termutil` and the
  shard's version, and hold for every terminal and PTY.
- `Terminal` never sends `ForegroundChanged`; a host polling
  `PTY#foreground_pid` builds it for its own listeners.
- XTWINOPS 20 and 21 (title reports) get no answer unless
  `Options#report_titles`; window sizes and positions they report come
  from `Terminal#window_position`, `#screen_pixels`, `#iconified?` and
  `#cell_pixels`, which the host sets.
- `Terminal#shift_to_program?` (XTSHIFTESCAPE) only informs the host;
  `#mouse` reports Shift either way.
- `CommandFinished#exit_code` is nil when the shell sent none;
  `WorkingDirectory#path` is nil unless the URI is `file://`.
- Guides in `guides/` (reStructuredText): `terminal.rst`, `input.rst`,
  `events.rst`, `pty.rst`, `resume.rst`, `base.rst`, `protocols.rst` (every
  supported sequence); their examples run.

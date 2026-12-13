Events, shell integration and status
====================================

A ``TermUtil::Terminal`` reports what a program asks of its host as
events: a new title, a bell, a clipboard write, a notification, a new
working directory, a finished command. ``Terminal#each_event`` drains
them in the order they arrived. The host decides what each one does;
the terminal only records and reports.

.. code-block:: crystal

   require "termutil"
   include TermUtil

   term = Terminal.new(80, 24)
   term.feed("\a\e]7;file://box/home/ana/src\a")
   term.each_event do |ev|
     case ev
     when Terminal::Event::Bell             then puts "bell"
     when Terminal::Event::WorkingDirectory then puts ev.path
     end
   end
   # bell
   # /home/ana/src

Reading events
--------------

``Terminal#each_event { |ev| }`` yields every pending event once and
empties the queue. Call it after each ``feed``. Every event type lives
in ``Terminal::Event``; ``Terminal::Event::AnyEvent`` is their union.

- ``Bell``, ``Title(text)`` and ``IconTitle(text)`` (OSC 0, 1, 2).
- ``Notification(title, body)`` from OSC 9, 99 and 777; ``title`` may
  be empty.
- ``Clipboard(targets, text)`` and ``ClipboardRequest(targets)`` (OSC
  52), ``ClipboardRead(request)`` (OSC 5522).
- ``WorkingDirectory(uri, host, path)`` (OSC 7).
- ``Prompt`` and ``CommandFinished(exit_code, command_line)`` from shell
  integration.
- ``UserVar(name, value)`` (OSC 1337 ``SetUserVar``), ``Badge(format)``
  (``SetBadgeFormat``) and ``Attention(request)``
  (``RequestAttention``).
- ``WindowOp(action)`` and ``WindowMove(x, y)``: XTWINOPS asks to
  iconify, raise, maximize, go full screen or move the window; OSC 1337
  ``StealFocus`` is ``WindowOp(Focus)``.
- ``LedsChanged(leds)`` (DECLL).
- ``StatusChanged(id, status)``, the program status records below.
- ``ColorsChanged``, ``PointerChanged(shape)``, ``Resize(cols, rows)``
  (a program asked for a size, XTWINOPS 4 and 8 too), ``SizeChanged(cols, rows)`` (after
  ``Terminal#resize``) and ``ChildExited(status)`` (after
  ``Terminal#program_exited``).
- ``ResumeChanged(pid, cwd, reason)``; see the resume guide.
- ``TmuxStarted``, ``TmuxChanged`` and ``TmuxEnded``; see the tmux
  section below.
- ``ActivationRequest(id)``, the drag-and-drop events and
  ``FileTransfer(command)``.

.. code-block:: crystal

   term.feed("\e]9;Build done\a")
   term.feed("\e]777;notify;Tests;All passed\a")
   term.each_event do |ev|
     p({ev.title, ev.body}) if ev.is_a?(Terminal::Event::Notification)
   end
   # {"", "Build done"}
   # {"Tests", "All passed"}

The working directory
---------------------

OSC 7 sets ``Terminal#working_directory`` to the URI the shell sent and
sends ``WorkingDirectory``. Its ``path`` is the decoded path and its
``host`` the URI's host; ``path`` is nil unless the URI is ``file://``.

.. code-block:: crystal

   term.working_directory  # => "file://box/home/ana/src"

Clipboard
---------

A program that writes the clipboard sends ``Clipboard``: ``targets`` are
the OSC 52 selection letters (``c`` clipboard, ``p`` primary, ``s``
selection) and ``text`` the decoded text; empty text clears it.

A program that asks to read it sends ``ClipboardRequest``. Answer with
``Terminal#clipboard_reply(targets, text)``, or not at all to deny it.

.. code-block:: crystal

   term.feed("\e]52;c;?\a")
   term.each_event do |ev|
     if ev.is_a?(Terminal::Event::ClipboardRequest)
       term.clipboard_reply(ev.targets, "hello")
     end
   end
   String.new(term.take_output)  # => "\e]52;c;aGVsbG8=\e\\"

OSC 5522 reads come as ``ClipboardRead`` with a ``Terminal::ClipboardRead``
request (``mimes``, ``primary``, ``id``, ``name``, ``password``);
``Terminal#clipboard_read_reply(read, text)`` answers it, and nil text
refuses.

Shell integration
-----------------

Shells that send OSC 133 or VS Code's OSC 633 mark their prompts,
commands and output. The terminal sends ``Prompt`` at each prompt (A)
and ``CommandFinished`` when a command ends (D). ``exit_code`` is nil
when the shell sent none; ``command_line`` is the line the shell
reported for that command: OSC 633 E, or OSC 133 C with
``cmdline_url=`` (UTF-8, %-escaped, as fish 4 and asekii's scripts send
it) or ``cmdline=`` (quoted as ``printf %q`` quotes, as kitty's scripts
send it; it runs to the end of the mark). ``Terminal#command_line``
keeps it until the next prompt.

.. code-block:: crystal

   term = Terminal.new(80, 24)
   term.feed("\e]133;A\a$ make test\r\n\e]633;E;make test\a\e]133;C\a")
   term.feed("ok 1\r\nok 2\r\n\e]133;D;0\a")
   term.feed("\e]133;A\a$ ")
   term.each_event { |ev| p ev.class }
   # TermUtil::Terminal::Event::Prompt
   # TermUtil::Terminal::Event::CommandFinished
   # TermUtil::Terminal::Event::Prompt
   term.command_line         # => "make test"
   term.last_command_output  # => "ok 1\nok 2"

With the marks in place:

- ``Terminal#scroll_to_prompt(delta)`` moves the view to an earlier
  (negative) or later prompt and returns false when there is none.
- ``Terminal#last_command_output`` is the output of the last finished
  command, up to its OSC 133 D: what other programs print after that is
  left out. A reflow keeps the marks.
- ``Terminal#click_prompt(col, row)`` sends a click at or below the
  prompt to the shell as a mouse press, when the prompt asked for it
  with ``click_events=1`` or ``2``; it returns false otherwise.
- ``Terminal#features`` is the iTerm2 feature string; pass it to
  programs as ``TERM_FEATURES``.

User variables (OSC 1337 ``SetUserVar``, value in base64) land in
``Terminal#user_vars`` and send ``UserVar``.

.. code-block:: crystal

   term.feed("\e]1337;SetUserVar=job=#{Base64.strict_encode("build")}\a")
   term.user_vars  # => {"job" => "build"}

The other OSC 1337 commands: ``CurrentDir`` sends ``WorkingDirectory``
as OSC 7 does, ``ClearScrollback`` drops the history, ``SetMark`` marks
the cursor's row for ``Terminal#scroll_to_mark``, ``CursorShape`` sets
``Terminal#cursor_style``, text between ``CopyToClipboard`` and
``EndCopy`` goes to the clipboard as ``Clipboard("c", text)`` and is not
shown, and ``ReportVariable`` answers ``user.*``, ``session.columns``,
``session.rows`` and ``session.path``.

Titles are reported (XTWINOPS 20 and 21) only with
``Options.new(report_titles: true)``.

Program status
--------------

Programs report progress with OSC 9;4 (ConEmu) and richer records with
OSC 7501 (``key=value`` pairs joined by ``:``). Each record is a
``Terminal::ProgramStatus`` with ``id`` (``""`` for the program itself,
``build/test`` for a child task), ``state`` (``Idle``, ``Working``,
``Done``, ``Blocked`` or ``Error``), ``kind`` (``Permission``,
``Question`` or ``Auth`` for a blocked program), ``progress`` (0–100),
``app``, ``title`` and ``message``. Each change sends ``StatusChanged``.

.. code-block:: crystal

   term = Terminal.new(80, 24)
   term.feed("\e]9;4;1;75\a")
   term.program_status.try(&.progress)  # => 75
   term.feed("\e]7501;state=working:progress=40:app=make\a")
   term.feed("\e]7501;id=build/test:state=blocked:kind=question\a")
   term.program_statuses.map { |s| {s.id, s.state.to_s, s.progress} }
   # => [{"", "Working", 40}, {"build/test", "Blocked", nil}]
   term.program_status("build/test").try(&.kind)
   # => TermUtil::Terminal::ProgramStatus::Kind::Question
   term.program_app("build/test")  # => "make"

``TermUtil::Report.status(state, kind:, progress:, app:, id:, title:,
message:)`` writes such a record (``require "termutil/report"``) and
raises ``ArgumentError`` on a value the terminal would refuse;
``Report.clear_status(id)`` removes one:

.. code-block:: crystal

   STDOUT << TermUtil::Report.status(:blocked, kind: :question, app: "codex")
   # writes "\e]7501;state=blocked:kind=question:app=codex\e\\"

- ``Terminal#program_statuses`` lists the records, least recently
  updated first; ``#program_status(id = "")`` reads one.
- ``#program_app(id)`` is the record's own ``app``, else its nearest
  ancestor's.
- ``ProgramStatus#active?`` is true for ``Working`` and ``Blocked``;
  those records go when the program exits or the next prompt shows.
- ``#dismiss_program_statuses`` removes ``Done`` and ``Error`` records,
  for example when the pane gets the focus.
- ``#program_exited(status)`` removes ``Working``, ``Blocked`` and
  ``Idle`` records and sends ``ChildExited``. Call it when the program's
  process ends.

.. code-block:: crystal

   term.feed("\e]7501;state=done\a")
   term.dismiss_program_statuses
   term.program_statuses.map(&.id)  # => ["build/test"]
   term.program_exited
   term.program_statuses.size  # => 0

Colors
------

``Terminal#colors`` holds the palette a program sees. Set the defaults
the host draws with through ``Colors#set_default(index, rgb)``, using the
``Palette`` indexes (0–255, ``Palette::FOREGROUND``,
``Palette::BACKGROUND``, ``Palette::CURSOR``). Programs query them with
OSC 4, 10, 11 and 12 and change them, which sends ``ColorsChanged``;
``Colors#changed?(index)`` returns what a program set, and OSC 104
resets it.

.. code-block:: crystal

   term = Terminal.new(80, 24)
   term.colors.set_default(Palette::BACKGROUND, {0xfa_u8, 0xfa_u8, 0xfa_u8})
   term.dark?  # => false
   term.feed("\e]11;?\a")
   String.new(term.take_output)  # => "\e]11;rgb:fafa/fafa/fafa\a"
   term.feed("\e]4;1;#ff0000\a")
   term.colors.changed?(1)  # => {255, 0, 0}
   term.feed("\e]104\a")
   term.colors.changed?  # => false

``Terminal#dark?`` tells whether the background is dark. After changing
the defaults call ``Terminal#color_scheme_changed``: programs that set
mode 2031 then hear of it.

OSC 22 sets ``Terminal#pointer_shape`` (a ``TermUtil::PointerShape``)
and sends ``PointerChanged``.

.. code-block:: crystal

   term.feed("\e]22;text\a")
   term.pointer_shape  # => TermUtil::PointerShape::Text

Activation tokens
-----------------

A program that wants to raise its own window (OSC 5524) sends
``ActivationRequest(id)``. Answer with ``Terminal#activation_token(id,
token)`` or ``#activation_failed(id, error)`` (``ActivationError``:
``Unsupported``, ``NotFocused``, ``NoInput``, ``Failed``,
``TimedOut``). A token is given only after recent input: keys through
``#key`` count by themselves; call ``Terminal#pressed`` for mouse
presses. When the terminal lost the focus or saw no input in the last
ten seconds, the program gets the error instead of the token.

Drag and drop
-------------

Programs that accept drops or start drags (kitty's drag-and-drop
protocol) are driven with ``Terminal#drag_over``, ``#drop``,
``#drop_data`` and ``#drag_leave`` for drops coming in, and
``#drag_gesture``, ``#drag_started``, ``#drag_target``,
``#drag_dropped``, ``#drag_finished`` and ``#drag_request`` for drags
going out. ``#accepts_drops?`` and ``#offers_drags?`` tell whether the
program takes part. The program answers through ``DropAccept``,
``DropRead``, ``DropFinish`` and ``DragStart`` events.

tmux control mode
-----------------

When a program starts tmux control mode (``tmux -CC``), the terminal
reads the tmux protocol instead of showing it. ``Terminal#tmux`` is then
a ``TermUtil::Tmux::Session``, and ``TmuxStarted``, ``TmuxChanged`` and
``TmuxEnded`` events follow it. Each tmux pane is a ``TermUtil::Tmux::Pane``
whose ``terminal`` holds its screen.

.. code-block:: crystal

   term = Terminal.new(80, 24)
   term.feed("\eP1000p%begin 1 1 0\n%end 1 1 0\n")
   tmux = term.tmux.not_nil!
   String.new(term.take_output).lines.first  # => "refresh-client -C 80,24"
   tmux.send_keys(3, "ls\r".to_slice)
   String.new(term.take_output)  # => "send-keys -H -t %3 6c 73 0d\n"
   term.feed("%exit\n\e\\")
   term.tmux  # => nil

``Tmux::Session#command(line) { |reply| }`` sends a tmux command and calls the
block with its reply. ``Tmux::Layout.parse?(text)`` reads a tmux layout
string and returns nil when its checksum is wrong.

.. code-block:: crystal

   body = "80x24,0,0{40x24,0,0,1,39x24,41,0,2}"
   sum = TermUtil::Tmux::Layout.checksum(body).to_s(16).rjust(4, '0')
   layout = TermUtil::Tmux::Layout.parse?("#{sum},#{body}").not_nil!
   layout.horizontal?  # => true
   layout.each_pane { |id, cell| p({id, cell.x, cell.width}) }
   # {1, 0, 40}
   # {2, 41, 39}

Gotchas
-------

- Events queue until ``each_event`` drains them; a host that never
  calls it keeps them all.
- ``CommandFinished#exit_code`` is nil when the shell sent no code, and
  ``WorkingDirectory#path`` is nil unless the URI is ``file://``.
- ``ForegroundChanged(pid, argv, cwd)`` is in the event union, but a
  ``Terminal`` never sends it by itself: a host that polls
  ``PTY#foreground_pid`` sends its own.
- Unanswered clipboard requests are denied; there is no default reply.

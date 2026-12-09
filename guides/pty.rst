Running programs on a PTY
=========================

``TermUtil::PTY`` runs a program on a pseudo-terminal. The program sees
a real terminal of the size you give; you read what it writes, feed it
to a ``TermUtil::Terminal``, and write back the terminal's replies and
the user's input. The PTY never touches the screen itself, so the
terminal and the PTY are joined by a short loop.

.. code-block:: crystal

   require "termutil"

   term = TermUtil::Terminal.new(40, 5)
   pty = TermUtil::PTY.new
   pty.spawn(["sh", "-c", "printf 'cols=%s\\n' $(tput cols); echo $TERM_PROGRAM"],
     cols: 40, rows: 5)
   buf = Bytes.new(4096)
   while (n = pty.read(buf)) > 0
     term.feed(buf[0, n])
     pty.write(term.take_output)
   end
   status = pty.wait
   term.program_exited(status)
   pty.close
   status.try(&.exit_code)  # => 0
   term.row_text(0)  # => "cols=40"
   term.row_text(1)  # => "termutil"

Starting a program
------------------

``PTY#spawn(argv = nil, *, cols, rows, dir, env, term)`` starts *argv*
on a new pseudo-terminal and returns the PTY. A nil *argv* starts the
user's shell: ``PTY.user_shell`` returns the given shell, else
``$SHELL``, else the shell in the password database, else ``/bin/sh``.

.. code-block:: crystal

   TermUtil::PTY.user_shell("/bin/zsh")  # => "/bin/zsh"

*dir* is the working directory and *env* adds or replaces environment
variables. Every program gets ``TERM=xterm-256color`` (or *term*),
``COLORTERM=truecolor``, ``TERM_PROGRAM`` and ``TERM_PROGRAM_VERSION``
(``Terminal.program_name`` and ``Terminal.program_version``). The
variables other terminals set (``KITTY_*``, ``WEZTERM_*``,
``GHOSTTY_*``, ``WT_SESSION``, ``LC_TERMINAL*`` and the like) are
dropped, unless *env* sets them again.

``spawn`` raises ``IO::Error`` when the pseudo-terminal cannot be made.
A program that cannot be started still gives a PTY: its process exits
with code 127.

.. code-block:: crystal

   bad = TermUtil::PTY.new.spawn(["no-such-program-xyz"])
   while bad.read(buf) > 0
   end
   bad.wait.try(&.exit_code)  # => 127
   bad.close

Reading and writing
-------------------

- ``PTY#read(buf)`` blocks until the program writes and returns the
  number of bytes read; it returns 0 once the line closed, when the
  program and its children exited. Run it in its own fiber.
- ``PTY#write(data)`` never blocks: what the program does not take yet
  waits in the PTY. ``#flush`` writes what waits as far as the line
  takes it and returns whether all of it went; ``#write_pending?`` tells
  whether some is left. Call ``flush`` again when the program reads.
- ``PTY#fd`` is the descriptor, -1 before ``spawn`` and after ``close``.

.. code-block:: crystal

   term = TermUtil::Terminal.new(40, 5)
   pty = TermUtil::PTY.new.spawn(["cat"], cols: 40, rows: 5)
   term.text("hi\r")
   pty.write(term.take_output)
   pty.flush  # => true
   pty.write_pending?  # => false
   sleep 0.2.seconds
   n = pty.read(buf)
   String.new(buf[0, n])  # => "hi\r\nhi\r\n"

The line echoes the input, and ``cat`` writes it back. Reads return what
has arrived so far, so a read can end anywhere in the output.

Size and signals
----------------

``PTY#resize(cols, rows, width = 0, height = 0)`` sets the size the
program sees (in cells, and optionally in pixels) and sends it
``SIGWINCH``. Resize the ``Terminal`` to match.

``PTY#signal_for_key(byte)`` sends the signal the line's control
characters name (interrupt, quit, suspend) to the foreground group, for
programs that turned on mode 19997; join it to
``Terminal#on_signal_key``. The input guide shows how.

The foreground program
----------------------

``PTY#foreground_pid``, ``#foreground_argv`` and ``#foreground_cwd`` read
the process group that holds the terminal, such as an editor started
from the shell. ``PTY.process_argv(pid)`` and ``PTY.process_cwd(pid)``
read any process. Each reads ``/proc`` and returns nil when unknown.

.. code-block:: crystal

   pty.foreground_argv  # => ["cat"]

Ending
------

``PTY#wait`` waits for the program and returns its
``Process::Status``, nil when it cannot be read; ``wait(blocking:
false)`` returns nil while it runs. ``PTY#close`` closes the line, which
sends ``SIGHUP`` to what still runs on it.

.. code-block:: crystal

   pty.write(Bytes[4])  # ctrl+d ends cat's input
   while pty.read(buf) > 0
   end
   pty.wait.try(&.success?)  # => true
   pty.close

Pass the status to ``Terminal#program_exited`` so the terminal clears
the program's status records and sends ``ChildExited``.

Gotchas
-------

- Linux only: the PTY links ``libutil`` and reads ``/proc``.
- ``read`` blocks its fiber; keep it apart from the fiber that draws.
- The PTY installs no signal handlers. Reap the program with ``wait``.
- Set ``Terminal.program_name`` before the first ``spawn``: it is read
  for every program started.

The terminal
============

``require "termutil"`` gives ``TermUtil::Terminal``, a VT emulator with
no screen of its own. It reads what a program writes, keeps the screen,
the history and the modes, and hands back the bytes the program must get.
Drawing the cells, reading the keyboard and running the program are left
to the caller (see ``pty.rst`` for the last).

.. code-block:: crystal

   require "termutil"

   term = TermUtil::Terminal.new(20, 3)
   term.feed("\e]2;build\a")
   term.feed("\e[1;31mfail\e[0m: 2 tests\r\n")
   term.title        # => "build"
   term.row_text(0)  # => "fail: 2 tests"
   term.cursor       # => {0, 1}

Feeding and replies
-------------------

``Terminal#feed(data)`` takes program output as a ``String`` or ``Bytes``,
in chunks of any size; an escape sequence may be split between two calls.

Some sequences ask the terminal a question: the cursor position, the
colors, the version. The answers collect in an output buffer.
``#output?`` tells whether anything waits, and ``#take_output`` returns
the bytes and empties the buffer. Write them to the program after each
``feed``; keys, pastes and mouse reports go through the same buffer (see
``input.rst``).

.. code-block:: crystal

   term.feed("\e[6n")
   String.new(term.take_output)  # => "\e[2;1R"
   term.output?                  # => false

Events
------

What the program asks of the host (a new title, a bell, a clipboard
write) becomes an event. ``#each_event { |ev| }`` drains the events that
collected since the last call, oldest first; ``Terminal::Event`` lists
them all, and ``events.rst`` describes them.

.. code-block:: crystal

   term.resize(10, 3)
   term.each_event { |ev| puts ev.class }
   # TermUtil::Terminal::Event::Title
   # TermUtil::Terminal::Event::SizeChanged

Reading the screen
------------------

Rows count from the top of the screen: row 0 is the first screen row,
row -1 the newest line of history. ``#row_text(y)`` returns one row with
its trailing blanks removed, ``#cell(x, y)`` one ``TermUtil::Cell``. Both
raise ``IndexError`` outside history and screen.
``#text_range({x0, y0}, {x1, y1})`` returns the text between two cells,
both included, with rows joined by ``"\n"``; it clamps instead of
raising.

.. code-block:: crystal

   term = TermUtil::Terminal.new(20, 3)
   term.feed("\e[1mfail\e[0m\r\none\r\ntwo\r\nthree\r\nfour")
   term.history_size              # => 2
   term.line_count                # => 5
   term.row_text(-1)              # => "one"
   term.text_range({0, 0}, {2, 1})  # => "two\nthr"
   term.cell(0, -2).attr.bold?    # => true

A cell holds its character (``rune``, or ``cluster`` for several code
points), its ``attr`` flags and its colors as packed ``UInt32`` values;
``TermUtil::Color.new(cell.fg)`` reads one (see ``base.rst``). ``#cols``
and ``#rows`` give the size, ``#cursor`` the cursor as ``{col, row}``,
and ``#cursor_visible?`` whether the program hides it.

Scrolling the view
------------------

The view is what a host shows: the screen, or older lines when the user
scrolls back. ``#scroll_view(lines)`` moves it into history (negative
lines move it back), ``#view_offset`` tells how far it is, and
``#scroll_to_bottom`` returns. ``#line_count`` is history plus screen
rows. New output does not move a scrolled view.

.. code-block:: crystal

   term.scroll_view(1)
   term.view_offset  # => 1
   term.scroll_to_bottom
   term.view_offset  # => 0

Selection and search
--------------------

``#select(col, row, kind)`` starts a selection at a cell of the view;
``kind`` is a ``Terminal::SelectionKind`` (``Chars``, ``Words``,
``Lines``, ``Block``). ``#extend_selection(col, row)`` moves its other
end, ``#select_all`` and ``#clear_selection`` do what they say, and
``#selected_text`` returns the text, nil when nothing is selected. Word
selections stop at characters outside letters, digits and
``Options#word_chars``.

.. code-block:: crystal

   term.select(0, 1, :words)
   term.selected_text  # => "three"

``#search(pattern)`` finds a ``String`` or a ``Regex`` in screen and
history, selects the match and scrolls the view to it; it returns false
when nothing matches. A string matches literally and ignores case unless
it holds a capital letter. ``#search_next(backward = true)`` moves to the
next match, ``#search_pattern`` returns the pattern and
``#clear_search`` forgets it.

.. code-block:: crystal

   term.search("TWO")  # => false
   term.search("two")  # => true
   term.clear_search
   term.search_pattern  # => nil

Capturing
---------

``#capture(format = :text, history = true)`` returns the screen, with
the history unless ``history`` is false, as ``:text``, ``:html`` (a
``<pre>`` of styled ``<span>``) or ``:vt``. ``#capture(io, ...)`` writes
to an ``IO`` instead.

Feeding a ``:vt`` capture to a fresh terminal of the same size recreates
screen, history and cursor. ``state: true`` adds modes, the alternate
screen and the titles, ``images: true`` the images and their
animations.

.. code-block:: crystal

   copy = TermUtil::Terminal.new(20, 3)
   copy.feed(term.capture(:vt, state: true))
   copy.row_text(-1)  # => "one"
   term.capture       # => "fail\none\ntwo\nthree\nfour"

Size and reset
--------------

``#resize(cols, rows)`` changes the size, rewraps long lines unless
``Options#reflow`` is false, and sends ``Event::SizeChanged``. Tell the
program too: ``PTY#resize`` does it for a program on a pseudo-terminal.

``#reset`` resets the terminal as RIS does: screen and history are
cleared. ``#reset(hard: false)`` is a soft reset (DECSTR) that keeps the
screen.

.. code-block:: crystal

   term.reset
   term.row_text(0)    # => ""
   term.history_size   # => 0

Options and modes
-----------------

``Terminal::Options`` is a record passed to ``new``. Its fields:
``history`` (lines kept, 10 000), ``reflow`` (true), ``ambiguous`` (the
width of East Asian ambiguous characters, 1 or 2), ``answerback`` (sent
on ENQ), ``pages`` (1 to 6), ``level`` (the VT level reported, 1 to 5),
``word_chars``, ``resume`` (see ``resume.rst``) and ``file_transfer``.

.. code-block:: crystal

   opts = TermUtil::Terminal::Options.new(history: 1000, answerback: "hi")
   term = TermUtil::Terminal.new(80, 24, opts)
   term.feed("\x05")
   String.new(term.take_output)  # => "hi"

``#mode?(mode)`` reads a ``Terminal::Mode`` the program set or cleared:
``Autowrap``, ``CursorKeys``, ``AltScreen``, ``BracketedPaste``,
``MouseSgr``, ``FocusEvents`` and the others.

.. code-block:: crystal

   term.mode?(TermUtil::Terminal::Mode::Autowrap)  # => true
   term.feed("\e[?25l")
   term.cursor_visible?                            # => false

The program's name
------------------

``Terminal.program_name`` and ``Terminal.program_version`` name the host
application. XTVERSION replies ``<name>-term(<version>)``, and programs
started through ``PTY`` see ``TERM_PROGRAM`` and
``TERM_PROGRAM_VERSION``. They default to ``termutil`` and the shard's
version and hold for every terminal, so set them once at start-up.

.. code-block:: crystal

   TermUtil::Terminal.program_name  # => "termutil"
   TermUtil::Terminal.program_name = "myapp"

Images
------

Programs may show pictures with kitty graphics, sixel or iTerm2 inline
images. The terminal decodes PNG itself. For other formats set
``Terminal.image_decoder`` to a proc that takes the file's bytes and
returns a ``Terminal::DecodedImage.new(width, height, frames,
delays_ms)``, or nil; without it such images are dropped.

A terminal never animates by itself: call
``term.graphics.animate(now)`` from the host's frame timer. It returns
when the next frame is due, nil when nothing plays.

Gotchas
-------

- ``#feed`` never writes to the program: send ``#take_output`` after
  each call, or queries go unanswered.
- ``#row_text`` and ``#cell`` raise ``IndexError`` past history or
  screen; ``#text_range`` does not.
- ``#select`` takes rows of the view, so a scrolled view selects older
  lines.
- ``Terminal.program_name`` is shared by every terminal and PTY in the
  process.

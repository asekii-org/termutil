Keys, text, paste and the mouse
===============================

A ``TermUtil::Terminal`` turns what the user does into the bytes a
program expects: keys, typed and pasted text, focus changes and mouse
reports. Each method writes to the output buffer; send
``Terminal#take_output`` to the program afterwards. The encoding follows
the modes the program set: cursor keys, bracketed paste, the mouse
protocols and the kitty keyboard flags.

.. code-block:: crystal

   require "termutil"
   include TermUtil

   term = Terminal.new(80, 24)
   term.key(KeyEvent.new(Key::Up))
   term.key(KeyEvent.new(code: 'c'.ord.to_u32, mods: Mods::Control))
   term.key(KeyEvent.new(code: 'a'.ord.to_u32, text: "a"))
   String.new(term.take_output)  # => "\e[A\u0003a"

Keys
----

``TermUtil::KeyEvent`` describes one key: ``key`` (a ``TermUtil::Key``
for keys without a character, such as ``Up``, ``Escape`` or ``F5``),
``code`` (the Unicode code point of a character key, unshifted),
``mods`` (``TermUtil::Mods`` flags: ``Shift``, ``Control``, ``Alt``,
``Super``, ``Hyper`` and the lock keys), ``action`` (``Press``, ``Repeat`` or ``Release``),
``text`` (what the key types, as the keyboard layout gives it),
``shifted`` and ``base``.

``Terminal#key(event)`` encodes the event and returns true when it wrote
anything. Releases and bare modifier keys are reported only when the
program asked for them, so they usually return false.

.. code-block:: crystal

   term.feed("\e[?1h")  # the program sets application cursor keys
   term.key(KeyEvent.new(Key::Up))
   String.new(term.take_output)  # => "\eOA"
   term.key(KeyEvent.new(Key::Up, action: KeyAction::Release))  # => false
   term.key(KeyEvent.new(Key::LeftShift))                       # => false

``KeyEvent#text_input`` returns the text a key types into an input field,
nil for keys that type nothing, such as ctrl+c. Hosts use it to tell
typing from commands.

.. code-block:: crystal

   KeyEvent.new(code: 'c'.ord.to_u32, mods: Mods::Control).text_input  # => nil
   KeyEvent.new(code: 'x'.ord.to_u32, text: "x").text_input            # => "x"

The kitty keyboard protocol
---------------------------

A program that pushes kitty keyboard flags gets keys in the ``CSI u``
form. ``Terminal#keyboard_flags`` returns the flags in force, a
``Terminal::KeyboardFlags`` (``Disambiguate``, ``ReportEvents``,
``ReportAlternates``, ``ReportAll``, ``ReportText``).

.. code-block:: crystal

   term.feed("\e[>1u")
   term.keyboard_flags  # => TermUtil::Terminal::KeyboardFlags::Disambiguate
   term.key(KeyEvent.new(Key::Escape))
   String.new(term.take_output)  # => "\e[27u"

Text and paste
--------------

``Terminal#text(string)`` sends text as typed, unchanged. Use it for
input methods and for commands the host types on the user's behalf.

``Terminal#paste(string)`` sends pasted text. Line breaks become carriage
returns, and when the program enabled bracketed paste (mode 2004) the
text is wrapped in ``ESC [200~`` and ``ESC [201~``, so the program can
tell it from typing.

.. code-block:: crystal

   term = Terminal.new(80, 24)
   term.text("ls\r")
   String.new(term.take_output)  # => "ls\r"
   term.paste("one\ntwo")
   String.new(term.take_output)  # => "one\rtwo"
   term.feed("\e[?2004h")
   term.paste("one\ntwo")
   String.new(term.take_output)  # => "\e[200~one\rtwo\e[201~"

Focus
-----

``Terminal#focus(focused)`` reports that the host's view gained or lost
the focus. It writes only when the program enabled focus events (mode
1004).

.. code-block:: crystal

   term.focus(true)
   term.output?  # => false
   term.feed("\e[?1004h")
   term.focus(true)
   String.new(term.take_output)  # => "\e[I"

The mouse
---------

``Terminal#mouse_tracking?`` tells whether the program wants mouse
events; while it is false, a host uses the mouse for its own selection.
``Terminal#mouse(action, button, col, row, mods, held)`` reports a
``Terminal::MouseAction`` (``Press``, ``Release``, ``Motion``, ``Enter``,
``Leave``); ``button`` is 1 to 5, 0 for none, and ``col`` and ``row``
count cells from 0. ``Terminal#mouse_scroll(col, row, dx, dy)`` reports
the wheel. Both return false when the program does not track that event.

.. code-block:: crystal

   term = Terminal.new(80, 24)
   term.mouse(Terminal::MouseAction::Press, 1, 4, 2)  # => false
   term.feed("\e[?1000h\e[?1006h")  # button tracking, SGR encoding
   term.mouse(Terminal::MouseAction::Press, 1, 4, 2)
   term.mouse(Terminal::MouseAction::Release, 1, 4, 2)
   String.new(term.take_output)  # => "\e[<0;5;3M\e[<0;5;3m"
   term.mouse_scroll(4, 2, 0.0, 1.0)
   String.new(term.take_output)  # => "\e[<65;5;3M"

A shift-click usually stays with the host, as in other terminals: check
``mods`` before passing the event on.

Pixel positions
---------------

``mouse`` and ``mouse_scroll`` take an optional ``pixel`` position for
programs that ask for SGR pixel reports (mode 1016); without it those
programs get the cell's corner.

Signals from keys
-----------------

While a program asks for it (mode 19997), a one-byte key such as ctrl+c
can become a signal instead of a byte. ``Terminal#on_signal_key { |byte|
}`` sets the block that decides: it gets the byte and returns whether it
sent a signal. ``PTY#signal_for_key`` does this for a program on a PTY.

.. code-block:: crystal

   pty = PTY.new.spawn(["cat"])
   term.on_signal_key { |byte| pty.signal_for_key(byte) }
   pty.close

Gotchas
-------

- Every method only fills the output buffer: nothing reaches the program
  until the host writes ``take_output`` to it.
- ``code`` is the unshifted key; what the layout types goes in ``text``.
- ``mouse`` returns false while the program does not track the mouse;
  the host keeps the event then.

Cells, colors, keys and images
==============================

``require "termutil/base"`` gives the value types the rest of termutil
is built on, without the terminal: the cells a screen holds, colors and
palettes, key events, pointer shapes, a PNG codec and the glyph
protocol. A renderer, a widget toolkit or a test can use them alone.

.. code-block:: crystal

   require "termutil/base"
   include TermUtil

   c = Color.parse("#ff8800")
   c.true?  # => true
   c.rgb    # => {255, 136, 0}
   c.to_s   # => "#ff8800"

Cells
-----

A ``Cell`` is one column of a screen row: ``rune`` (the code point, or
``cluster`` when a grapheme has several), ``attr`` (an ``Attr`` flag
set), ``fg`` and ``bg`` (packed colors), ``ul_color`` (``Palette::UNSET``: the
foreground), ``link`` (an OSC 8 ``Link``), ``overline`` and
``multicell`` (kitty text sizing). ``Cell#to_s`` is its text. The first
cell of a row also carries the row's ``LineMark`` flags (``Prompt``,
``Output``, ``Failed`` and others), set by shell integration.

.. code-block:: crystal

   cell = Cell.new('é'.ord.to_u32, Attr::Bold | Attr::Italic)
   cell.to_s         # => "é"
   cell.attr.bold?   # => true

``Attr`` holds ``Bold``, ``Faint``, ``Italic``, ``Underline``,
``Blink``, ``Reverse``, ``Invisible`` and ``Struck``, plus ``Wide`` for
the first cell of a two-column character and ``Wdummy`` for the cell
after it. ``Attr#underline_style`` and ``#with_underline(style)`` read
and set the ``UnderlineStyle`` (``Single``, ``Double``, ``Curly``,
``Dotted``, ``Dashed``).

.. code-block:: crystal

   Attr::Bold.with_underline(UnderlineStyle::Curly).underline_style
   # => TermUtil::UnderlineStyle::Curly

Colors
------

A ``Color`` wraps the ``UInt32`` a cell stores: a palette index
(0–255), a true color, or the terminal's default foreground or
background. ``Color.new(cell.fg)`` reads a cell's color.

- ``Color.rgb(r, g, b)`` and ``Color.index(i)`` make one;
  ``Color.index`` raises ``ArgumentError`` outside 0–255.
- ``Color.parse?(spec)`` reads ``#rgb``, ``#rrggbb``, ``rgb:r/g/b`` and
  X11 color names and returns nil for anything else; ``Color.parse``
  raises.
- ``#true?``, ``#default?`` and ``#index`` tell the kind.
- ``#rgb(palette = nil)`` is the color's RGB, nil for a default color.
- ``Color::FOREGROUND`` and ``Color::BACKGROUND`` are the defaults.

.. code-block:: crystal

   Color.index(196).rgb       # => {255, 0, 0}
   Color.parse?("teal").to_s  # => "#008080"
   Color.parse?("nope")       # => nil
   Color::FOREGROUND.default? # => true
   Color::FOREGROUND.rgb      # => nil

Palettes
--------

``Palette`` works on plain ``Palette::RGB`` tuples
(``{UInt8, UInt8, UInt8}``). Indexes past 255 name the special colors:
``Palette::CURSOR``, ``FOREGROUND``, ``BACKGROUND``,
``SELECTION_BACKGROUND``, ``SELECTION_FOREGROUND`` and the like, the
same indexes ``Terminal#colors`` uses.

.. code-block:: crystal

   Palette.cube(196)                         # => {255, 0, 0}
   Palette.parse("rgb:ff/80/00")             # => {255, 128, 0}
   Palette.to_hex({255_u8, 128_u8, 0_u8})    # => "#ff8000"
   white = {255_u8, 255_u8, 255_u8}
   black = {0_u8, 0_u8, 0_u8}
   Palette.contrast(white, black)            # => 21.0
   Palette.ensure_contrast({100_u8, 100_u8, 100_u8}, black, 4.5)
   # => {117, 117, 117}

- ``Palette.contrast(a, b)`` is the WCAG contrast ratio, 1 to 21.
- ``Palette.ensure_contrast(fg, bg, ratio)`` moves *fg* until it reaches
  *ratio* against *bg*.
- ``Palette.mix(a, b, t)`` mixes in linear light and ``mix_oklab`` in
  OKLab.
- ``Palette.generate(base, bg, fg, harmonious) { |i, rgb| }`` makes
  colors 16–255 from the 16 base colors, background and foreground,
  blended in CIELAB.

Keys
----

A ``KeyEvent`` is one key press, repeat or release, as the terminal's
``key`` method takes it. ``key`` is a ``Key`` for named keys (arrows,
``Return``, ``F1``–``F35``, keypad keys, modifier keys) and nil for keys
that type text; ``code`` is then the code point. ``mods`` is a ``Mods``
flag set, ``action`` a ``KeyAction`` (``Press``, ``Repeat``,
``Release``), ``text`` the text the key types.

``KeyEvent#text_input`` is the text to insert: nil for releases, keys
without text, and keys held with ``Control``, ``Super`` or ``Hyper``
(``COMMAND_MODS``).

.. code-block:: crystal

   KeyEvent.new(code: 'q'.ord.to_u32, mods: Mods::Control).text_input  # => nil
   KeyEvent.new(code: 'q'.ord.to_u32, text: "q").text_input            # => "q"

``Keys.mods_param(mods)`` and ``Keys.mods_of(param)`` convert between
``Mods`` and the modifier number of xterm key sequences.

.. code-block:: crystal

   Keys.mods_param(Mods::Shift | Mods::Control)  # => 6
   Keys.mods_of(6)  # => TermUtil::Mods[Shift, Control]

Pointer shapes
--------------

``PointerShape`` lists the CSS cursor names a program may ask for with
OSC 22. ``PointerShape.parse_css?(name)`` reads one, ``#css`` writes it,
and ``#resolve(supported)`` picks the closest shape from the set a
platform has, nil when none fits.

.. code-block:: crystal

   PointerShape.parse_css?("ns-resize")  # => TermUtil::PointerShape::NsResize
   PointerShape::Grabbing.css  # => "grabbing"
   PointerShape::Grabbing.resolve(Set{PointerShape::Default, PointerShape::Pointer})
   # => TermUtil::PointerShape::Pointer

PNG
---

``PNG.decode(data, max_pixels)`` returns a ``PNG::Image`` (``width``,
``height`` and ``rgba``: straight RGBA, 8 bits a channel, rows top
first), or nil when the data is not a PNG or has more than *max_pixels*
pixels (4096 × 4096 by default). ``PNG.encode(rgba, width, height)``
writes one.

.. code-block:: crystal

   png = PNG.encode(Bytes.new(16, 255_u8), 2, 2)
   image = PNG.decode(png).not_nil!
   image.width      # => 2
   image.rgba.size  # => 16
   PNG.decode(Bytes[1, 2, 3])  # => nil

Glyphs
------

``Glyphs`` implements Rio's glyph protocol (APC ``25a1``), which lets a
program define vector glyphs for Private Use Area code points.
``Glyphs.pua?(cp)`` tells whether a code point is one of them;
``Glyphs::Vector.parse`` reads a glyph and raises ``Glyphs::Error``
(with a ``reason``) when it is malformed.

.. code-block:: crystal

   Glyphs.pua?(0xE0A0)  # => true
   Glyphs.pua?('a'.ord.to_u32)  # => false

Gotchas
-------

- ``Cell#fg`` and ``#bg`` are packed ``UInt32`` values, not ``Color``:
  wrap them with ``Color.new``.
- A color with ``default?`` true has no RGB of its own; the host's
  palette decides it.
- ``KeyEvent#key`` is nil for letters and other text keys; there is no
  ``Key`` member for them.

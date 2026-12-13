Protocols
=========

Every control sequence and protocol ``TermUtil::Terminal`` understands,
grouped by what it does. Sequences are written with spaces between
their parts: ``CSI Ps ; Ps H`` is ``"\e[5;10H"``. ``Ps`` is one number,
``Pm`` several joined by ``;``, ``Pt`` text; ``SP`` is a space. Replies
go to ``Terminal#take_output``; what the host must act on becomes an
event (see the events guide). Sequences not listed here are ignored.

.. code-block:: crystal

   require "termutil"
   include TermUtil

   term = Terminal.new(80, 24)
   term.feed("\e[c")             # DA1
   term.feed("\e[?2004$p")       # DECRQM: is bracketed paste on?
   String.new(term.take_output)  # => "\e[?65;1;4;6;9;15;17;21;22;28c\e[?2004;2$y"

The byte stream
---------------

- Text is UTF-8; a malformed sequence shows U+FFFD. Grapheme clusters
  (mode 2027, always on) take one cell, or two when wide; East Asian
  Ambiguous characters are as wide as ``Options#ambiguous`` says.
- C1 controls come in their 7-bit form (``ESC D`` for IND, ``ESC [``
  for CSI); bytes from 0x80 on are UTF-8. S7C1T and S8C1T choose 7- or
  8-bit controls for the replies.
- OSC strings end with BEL or ST, DCS and APC strings with ST. SOS and PM
  strings are dropped.

.. code-block:: text

   ENQ   0x05        sends Options#answerback
   BEL   0x07        Event::Bell
   BS    0x08        cursor left
   HT    0x09        next tab stop
   LF    0x0a        index; with LNM (mode 20) also carriage return
   VT    0x0b        as LF
   FF    0x0c        as LF
   CR    0x0d        carriage return
   SO    0x0e        LS1: G1 into GL
   SI    0x0f        LS0: G0 into GL

ESC sequences
-------------

.. code-block:: text

   ESC 7       DECSC    save cursor, pen, character sets and origin mode
   ESC 8       DECRC    restore them
   ESC =       DECKPAM  application keypad
   ESC >       DECKPNM  numeric keypad
   ESC D       IND      index
   ESC E       NEL      next line
   ESC H       HTS      set a tab stop
   ESC M       RI       reverse index
   ESC N       SS2      G2 for the next character
   ESC O       SS3      G3 for the next character
   ESC c       RIS      full reset
   ESC 6       DECBI    back index
   ESC 9       DECFI    forward index
   ESC n       LS2      G2 into GL
   ESC o       LS3      G3 into GL
   ESC ~       LS1R     G1 into GR
   ESC }       LS2R     G2 into GR
   ESC |       LS3R     G3 into GR
   ESC Z       DECID    as DA1
   ESC # 3     DECDHL   double height, top half
   ESC # 4     DECDHL   double height, bottom half
   ESC # 5     DECSWL   single width line
   ESC # 6     DECDWL   double width line
   ESC # 8     DECALN   fill the screen with E
   ESC SP F    S7C1T    7-bit controls in replies
   ESC SP G    S8C1T    8-bit controls in replies

Character sets
--------------

``ESC ( F``, ``ESC ) F``, ``ESC * F`` and ``ESC + F`` designate a
94-character set as G0 to G3; ``ESC - F``, ``ESC . F`` and ``ESC / F`` a
96-character set as G1 to G3. The shifts are SO, SI, LS2, LS3, LS1R,
LS2R, LS3R, SS2 and SS3 above.

.. code-block:: text

   B          ASCII
   0          DEC Special Graphics (line drawing)
   %5         DEC Supplemental
   <          the user-preferred supplemental set (DECAUPSS)
   >          DEC Technical
   A          UK (96-character: Latin-1)
   4          Dutch
   C, 5       Finnish
   R, f       French
   Q, 9       French Canadian
   K          German
   Y          Italian
   E, 6, `    Norwegian/Danish
   %6         Portuguese
   Z          Spanish
   H, 7       Swedish
   =          Swiss

DECAUPSS (``DCS Ps ! u D ST``, ``Ps`` 0 for a 94-character set, 1 for a
96-character one) chooses the user-preferred supplemental set;
DECRQUPSS (``CSI & u``) reports it.

VT52 mode
---------

Resetting DECANM (``CSI ? 2 l``) switches to VT52 mode until ``ESC <``.

.. code-block:: text

   ESC A, B, C, D    cursor up, down, right, left
   ESC F, ESC G      DEC Special Graphics in G0 on, off
   ESC H             cursor home
   ESC I             reverse line feed
   ESC J, ESC K      erase to the end of the screen, of the line
   ESC Y r c         move to row r - 32, column c - 32
   ESC Z             identify: ESC / Z
   ESC =, ESC >      application, numeric keypad
   ESC <             back to ANSI mode

Cursor and editing
------------------

.. code-block:: text

   CSI Ps A          CUU      cursor up
   CSI Ps B          CUD      cursor down
   CSI Ps C          CUF      cursor right
   CSI Ps D          CUB      cursor left
   CSI Ps E          CNL      next line
   CSI Ps F          CPL      previous line
   CSI Ps G          CHA      column
   CSI Ps ; Ps H     CUP      row and column (also CSI Ps ; Ps f, HVP)
   CSI Ps I          CHT      forward tab stops
   CSI Ps Z          CBT      backward tab stops
   CSI Ps `          HPA      column
   CSI Ps a          HPR      columns right
   CSI Ps d          VPA      row
   CSI Ps e          VPR      rows down
   CSI s             SCOSC    save cursor (DECSLRM when mode 69 is set)
   CSI u             SCORC    restore cursor
   CSI Ps SP q       DECSCUSR cursor shape: 0-1 blinking block, 2 block,
                              3 blinking underline, 4 underline,
                              5 blinking bar, 6 bar
   CSI Ps @          ICH      insert blanks
   CSI Ps P          DCH      delete characters
   CSI Ps L          IL       insert lines
   CSI Ps M          DL       delete lines
   CSI Ps X          ECH      erase characters
   CSI Ps J          ED       erase in display (3: the history)
   CSI ? Ps J        DECSED   selective erase in display
   CSI Ps K          EL       erase in line
   CSI ? Ps K        DECSEL   selective erase in line
   CSI Ps b          REP      repeat the last character
   CSI Ps ' }        DECIC    insert columns
   CSI Ps ' ~        DECDC    delete columns
   CSI Ps SP @       SL       scroll left
   CSI Ps SP A       SR       scroll right
   CSI Ps S          SU       scroll up
   CSI Ps T          SD       scroll down
   CSI Ps + T                 scroll down, bringing rows back from the
                              history (kitty; main screen only)
   CSI Ps g          TBC      clear tab stops (0 here, 3 all)
   CSI ? 5 W         DECST8C  tab stops every 8 columns
   CSI Ps ; Ps r     DECSTBM  top and bottom margins
   CSI Ps ; Ps s     DECSLRM  left and right margins (mode 69)
   CSI Ps " q        DECSCA   protect the characters written next

Rectangular areas
-----------------

Rectangles are ``Pt ; Pl ; Pb ; Pr`` (top, left, bottom, right). DECSACE
chooses whether they are rectangles (2) or a stream of characters (0, 1).

.. code-block:: text

   CSI Pt;Pl;Pb;Pr;Pm $ r            DECCARA  set attributes
   CSI Pt;Pl;Pb;Pr;Pm $ t            DECRARA  reverse attributes
   CSI Pt;Pl;Pb;Pr;Pp;Pt;Pl;Pp $ v   DECCRA   copy, between pages too
   CSI Pc;Pt;Pl;Pb;Pr $ x            DECFRA   fill with character Pc
   CSI Pt;Pl;Pb;Pr $ z               DECERA   erase
   CSI Pt;Pl;Pb;Pr $ {               DECSERA  erase the unprotected cells
   CSI Ps * x                        DECSACE  rectangle or stream extent

Pages, size and status line
---------------------------

``Options#pages`` sets how many VT pages there are (1-6).

.. code-block:: text

   CSI Ps U          NP       next page
   CSI Ps V          PP       previous page
   CSI Ps SP P       PPA      page, absolute
   CSI Ps SP Q       PPR      pages forward
   CSI Ps SP R       PPB      pages backward
   CSI Ps $ |        DECSCPP  columns per page (Event::Resize)
   CSI Ps * |        DECSNLS  lines per screen (Event::Resize)
   CSI Ps t          DECSLPP  lines per page, Ps 24 or more (Event::Resize)
   CSI Ps $ ~        DECSSDT  status line: 0 none, 1 indicator,
                              2 host-writable
   CSI Ps $ }        DECSASD  write to the main area (0) or the status
                              line (1)
   CSI Ps SP p       DECSSCLS scroll speed
   CSI Ps " p        DECSCL   conformance level (61-65) and 7- or 8-bit
                              controls
   CSI ! p           DECSTR   soft reset

Text attributes (SGR)
---------------------

``CSI Pm m``. Colors take ``38;5;n`` (palette) or ``38;2;r;g;b``, and
the same with colons (``38:2::r:g:b``, with an empty color space id).

.. code-block:: text

   0          reset
   1, 22      bold on, bold and faint off
   2          faint
   221, 222   bold off, faint off (each alone)
   3, 23      italic on, off
   4, 24      underline on, off; 4:0 to 4:5 none, single, double,
              curly, dotted, dashed
   21         double underline
   5, 6, 25   blink on (both), off
   7, 27      reverse on, off
   8, 28      invisible on, off
   9, 29      crossed out on, off
   53, 55     overline on, off
   30-37      foreground; 90-97 bright foreground
   38, 39     foreground color, default
   40-47      background; 100-107 bright background
   48, 49     background color, default
   58, 59     underline color, default

XTPUSHSGR (``CSI Pm # {``, also ``CSI Pm # p``) saves the pen, or the
parts ``Pm`` names, on a stack of 10; XTPOPSGR (``CSI # }``, also
``CSI # q``) restores it. XTREPORTSGR (``CSI Pt;Pl;Pb;Pr # |``) answers
``CSI Pm m`` with the attributes every cell of the rectangle shares.

Modes
-----

SM and RM (``CSI Pm h``, ``CSI Pm l``) set ANSI modes, DECSET and DECRST
(``CSI ? Pm h``, ``CSI ? Pm l``) DEC private ones. DECRQM (``CSI Ps $
p``, ``CSI ? Ps $ p``) reports one: 1 set, 2 reset, 3 always set, 4
always reset, 0 unknown. XTSAVE (``CSI ? Pm s``) and XTRESTORE
(``CSI ? Pm r``) save and restore private modes. ``Terminal#mode?``
reads them.

.. code-block:: text

   ANSI   2 KAM keyboard locked     4 IRM insert
          12 SRM no local echo      20 LNM new line

   DEC    1 DECCKM cursor keys      2 DECANM ANSI (reset: VT52)
          3 DECCOLM 132 columns     4 DECSCLM smooth scroll
          5 DECSCNM reverse video   6 DECOM origin
          7 DECAWM autowrap         8 DECARM autorepeat
          9 X10 mouse               12 cursor blink
          18 DECPFF print form feed 19 DECPEX print extent
          25 DECTCEM cursor shown   40 allow 80/132 columns
          42 DECNRCM national sets  45 reverse wrap
          60 DECHCCM horizontal coupling
          61 DECVCCM vertical coupling
          64 DECPCCM page coupling  66 DECNKM numeric keypad
          67 DECBKM backarrow sends BS
          68 DECKBUM keyboard usage 69 DECLRMM left and right margins
          73 DECXRLM transmit rate limit
          80 DECSDM sixel display   81 DECKPM key positions
          95 DECNCSM no clear on column change
          96 DECRLCM right-to-left copy
          97 DECCRTSM CRT saver     98 DECARSM auto resize
          99 DECMCM modem control   100 DECAAM auto answerback
          101 DECCANSM conceal answerback
          102 DECNULM ignore NUL    103 DECHDPXM half duplex
          104 DECESKM secondary keyboard
          106 DECOSCNM overscan

   xterm  1000 mouse buttons        1002 mouse drag
   and    1003 mouse motion         1004 focus events
   later  1005 UTF-8 mouse          1006 SGR mouse
          1007 alternate scroll     1015 urxvt mouse
          1016 SGR pixel mouse      47, 1047 alternate screen
          1048 save, restore cursor 1049 alternate screen, cursor saved
          1070 private sixel colors 2004 bracketed paste
          2026 synchronized output  2027 grapheme clusters (always on)
          2031 color scheme reports 2033 visibility reports
          2048 in-band resize       2501 bidi autodetect
          5522 paste events         5523 detailed mouse (kitty)
          8452 sixel cursor right   19997 termios signals

The older form of synchronized output, pending mode (``DCS = 1 s`` to
begin, ``DCS = 2 s`` to end), works as mode 2026.

Reports
-------

.. code-block:: text

   CSI c             DA1      CSI ? 65;1;4;6;9;15;17;21;22;28 c (VT525
                              level 5; CSI ? 1;2 c at level 1)
   CSI > c           DA2      CSI > 61 ; version ; 0 c
   CSI = c           DA3      DCS ! | 00000000 ST
   CSI 5 n           DSR      CSI 0 n
   CSI 6 n           CPR      CSI row ; col R
   CSI ? 6 n         DECXCPR  CSI ? row ; col ; page R
   CSI ? 15 n                 no printer: CSI ? 13 n
   CSI ? 25 n                 user-defined keys unlocked: CSI ? 20 n
   CSI ? 26 n                 keyboard: CSI ? 27;1;0;0 n
   CSI ? 53 n, ? 55 n         no locator: CSI ? 50 n
   CSI ? 56 n                 locator type: CSI ? 57;0 n
   CSI ? 62 n        DECMSR   macro space: CSI 0 * {
   CSI ? 63 ; Pid n  DECCKSR  memory checksum: DCS Pid ! ~ 0000 ST
   CSI ? 75 n                 data integrity: CSI ? 70 n
   CSI ? 85 n                 multiple sessions: CSI ? 83 n
   CSI ? 996 n                color scheme: CSI ? 997 ; 1 (dark) or 2 n
   CSI ? 998 n                visibility: CSI ? 999 ; 1 (seen) or 2 n
   CSI > q           XTVERSION  DCS > | name-term(version) ST
   CSI Ps $ w        DECRQPSR 1: cursor (DECCIR), 2: tab stops (DECTABSR)
   CSI Ps $ u        DECRQTSR 1: terminal state, 2: color table (DECCTR;
                              Ps 2 ; 1 in HLS, else RGB)
   CSI " v           DECRQDE  CSI rows ; cols ; 1 ; 1 ; page " w
   CSI Pi;Pg;Pt;Pl;Pb;Pr * y  DECRQCRA  rectangle checksum
   CSI Ps # y        XTCHECKSUM how DECRQCRA sums: 1 not negated, 2
                              without attributes, 16 whole code points
                              (4 and 8 change nothing)
   CSI ? Pi ; Pa ; Pv S  XTSMGRAPHICS  1: color registers (1024),
                              2: sixel area in pixels
   DCS $ q Pt ST     DECRQSS  the setting of m, r, s, " p, " q, SP q,
                              SP p, t, $ |, * |, $ }, $ ~, * x
   DCS + q Pt ST     XTGETTCAP  terminfo capabilities, hex-encoded names
   DCS + Q Pt ST     XTGETXRES  xterm resources (termName, geometry,
                              saveLines, colors, the allow* switches;
                              allowWindowOps is Options#report_titles)

DECRSPS (``DCS Ps $ t D ST``) restores the cursor (1) or the tab stops
(2) from a DECRQPSR reply.

Window and device
-----------------

XTWINOPS is ``CSI Ps ; Ps ; Ps t``. Requests to change the window become
events; reports take the sizes and places the host set
(``Terminal#cell_pixels``, ``#window_position``, ``#screen_pixels``,
``#iconified?``).

.. code-block:: text

   1, 2       de-iconify, iconify          Event::WindowOp
   3 ; x ; y  move the window              Event::WindowMove
   4 ; h ; w  size in pixels (0: screen)   Event::Resize
   5, 6, 7    raise, lower, refresh        Event::WindowOp
   8 ; r ; c  size in cells (0: screen)    Event::Resize
   9 ; Ps     0 restore, 1 maximize, 2 vertically, 3 horizontally
   10 ; Ps    full screen: 0 off, 1 on, 2 toggle
   11         CSI 1 t (open) or CSI 2 t (iconified)
   13         CSI 3 ; x ; y t
   14         CSI 4 ; height ; width t, the text area in pixels
   15         CSI 5 ; height ; width t, the screen in pixels
   16         CSI 6 ; height ; width t, a cell in pixels
   18         CSI 8 ; rows ; cols t
   19         CSI 9 ; rows ; cols t, the screen in cells
   20, 21     OSC L icon ST, OSC l title ST, only with
              Options#report_titles
   22, 23 ; Ps  save, restore 0 both titles, 1 the icon title, 2 the
              title
   24 and up  DECSLPP

XTSMTITLE (``CSI > Pm t``) and XTRMTITLE (``CSI > Pm T``) set and reset
how titles travel: 0 set in hex, 1 report in hex, 2 set in UTF-8, 3
report in UTF-8 (else Latin-1).

.. code-block:: text

   CSI Ps q          DECLL    keyboard LEDs: 0 all off, 1-3 Num, Caps,
                              Scroll Lock on, 21-23 off (Event::LedsChanged)
   CSI Ps SP t       DECSWBV  bell volume: 0-1 off, 2-4 low, 5-8 high
   CSI Ps SP u       DECSMBV  margin bell volume: 1 off, 2-4 low,
                              0 and 5-8 high
   CSI > Ps s        XTSHIFTESCAPE  1: Shift goes to the program with
                              mouse reports, 0: the host keeps it
   CSI > Ps ; ... SP q        extra cursors (kitty): add, remove, query
                              (100, 101), colors (30, 40)

Colors
------

.. code-block:: text

   OSC 4 ; n ; spec       palette entry n (spec ? asks)
   OSC 5 ; c ; spec       special colors: 0 bold, 1 underline, 2 blink,
                          3 reverse, 4 italic
   OSC 10 ; spec          default foreground; more specs set 11, 12, ...
   OSC 11 ; spec          default background
   OSC 12 ; spec          cursor color
   OSC 17 ; spec          selection background
   OSC 19 ; spec          selection foreground
   OSC 21 ; key=spec ...  kitty color control: set, ask (?) or reset
                          (empty) by name or palette number
   OSC 104 ; n ...        reset palette entries (none: all)
   OSC 105 ; c ...        reset special colors (none: all)
   OSC 110, 111, 112      reset foreground, background, cursor
   OSC 117, 119           reset selection background, foreground
   CSI Ps # P             XTPUSHCOLORS  save the colors (slot 1-10)
   CSI Ps # Q             XTPOPCOLORS   restore them
   CSI # R                XTREPORTCOLORS  top slot and slots used
   OSC 30001, OSC 30101   push, pop the colors

Specs are X11 forms (``rgb:rr/gg/bb``, ``#rrggbb`` and others) and
color names. Changes send ``Event::ColorsChanged``. With mode 2031 set,
``Terminal#color_scheme_changed`` sends ``CSI ? 997 ; 1 n`` (dark) or
``CSI ? 997 ; 2 n``.

Keyboard
--------

``Terminal#key`` encodes keys by the modes in force (see the input
guide):

- Legacy keys: cursor keys (mode 1), application keypad (DECKPAM, mode
  66), backarrow (mode 67), and modifyOtherKeys (XTMODKEYS
  ``CSI > 4 ; Ps m``, reset with ``CSI > 4 n``).
- kitty keyboard protocol: ``CSI > Ps u`` pushes flags, ``CSI < Ps u``
  pops, ``CSI = Ps ; Pm u`` sets, ``CSI ? u`` reports. Flags: 1
  disambiguate, 2 report events, 4 report alternate keys, 8 report all
  keys as escape codes, 16 report associated text.
- DECUDK (``DCS Pc ; Pl | keys ST``) defines what user-defined keys
  F6-F20 send.
- Mode 19997: the terminal turns the interrupt, quit and suspend keys
  into signals itself.

Mouse, focus, paste and size
----------------------------

- Tracking: X10 (9), buttons (1000), drag (1002), motion (1003).
  Motion goes out once per cell, except in the SGR pixel form.
- Encodings: X10 bytes, UTF-8 (1005), SGR (1006), urxvt (1015), SGR
  pixels (1016, the pointer leaving too) and kitty's detailed reports
  (5523).
- Alternate scroll (1007): the wheel sends cursor keys on the alternate
  screen.
- Focus events (1004): ``CSI I`` and ``CSI O``.
- Bracketed paste (2004): ``CSI 200 ~`` and ``CSI 201 ~`` around pasted
  text; paste events (5522) send pastes as OSC 5522.
- In-band resize (2048): ``CSI 48 ; rows ; cols ; height ; width t``
  after each resize.
- Visibility reports (2033): ``CSI ? 999 ; 1 n`` or ``2 n`` when
  ``Terminal#visible`` changes.

Titles, links and the clipboard
-------------------------------

.. code-block:: text

   OSC 0 ; Pt             icon title and title (Event::Title, IconTitle)
   OSC 1 ; Pt             icon title
   OSC 2 ; Pt             title
   OSC 8 ; params ; uri   hyperlink; an empty uri ends it (id= groups)
   OSC 52 ; c ; base64    clipboard; targets c, p (primary), s
                          (selection); ? asks (Event::ClipboardRequest)
   OSC 5522 ; meta ; data kitty clipboard by MIME type: read, write
                          (Event::ClipboardRead)
   OSC 22 ; shapes        pointer shape: = replace, > push, < pop,
                          ? ask (Event::PointerChanged)

Shell integration and the working directory
-------------------------------------------

.. code-block:: text

   OSC 7 ; uri            working directory (file://host/path)
   OSC 133 ; A            prompt starts (k=s: secondary;
                          click_events=1, 2: clicks move the cursor)
   OSC 133 ; P            one more prompt line
   OSC 133 ; B            prompt ends, command input starts
   OSC 133 ; C            output starts
   OSC 133 ; D ; code     command ends, with its exit code
   OSC 633 ; A, B, C, D   as OSC 133 (VS Code)
   OSC 633 ; E ; line     the command line
   OSC 633 ; P ; Cwd=dir  working directory
   OSC 9 ; 9 ; path       working directory (ConEmu)
   OSC 3008 ; ...         systemd context markers: accepted, unused

Notifications and status
------------------------

.. code-block:: text

   OSC 9 ; text           notification (iTerm2)
   OSC 9 ; 4 ; st ; pr    progress (ConEmu): 0 clear, 1 working, 2 error,
                          3 indeterminate, 4 paused; pr 0-100
   OSC 99 ; meta ; text   kitty notification: title and body, in chunks
   OSC 777 ; notify ; title ; body   notification (urxvt)
   OSC 7501 ; k=v:...     program status records (state, id, kind,
                          progress, app, title, msg)
   OSC 7577 ; k=v:...:mac=...   program resume records (resume guide)
   OSC 5524 ; i=id[...]   XDG activation token request
                          (Event::ActivationRequest)

iTerm2 (OSC 1337)
-----------------

``OSC 1337 ; command ST``:

.. code-block:: text

   File=k=v;...:base64     an image or file; inline=1 shows it (images)
   MultipartFile, FilePart, FileEnd   the same in parts
   SetUserVar=name=base64  Terminal#user_vars, Event::UserVar
   CurrentDir=path         working directory
   ClearScrollback         drops the history
   SetMark                 marks the row (Terminal#scroll_to_mark)
   CursorShape=n           0 block, 1 bar, 2 underline
   CopyToClipboard, EndCopy  the text between goes to the clipboard
   ReportVariable=base64   user.*, session.columns, session.rows,
                           session.path
   ReportCellSize          the cell's height and width in pixels
   Capabilities            Terminal#features
   RequestAttention=v      yes, no, once, fireworks (Event::Attention)
   StealFocus              Event::WindowOp(Focus)
   SetBadgeFormat=base64   Terminal#badge, Event::Badge

Images
------

kitty graphics protocol, ``APC G keys ; payload ST``:

- Actions: ``t`` transmit, ``T`` transmit and show, ``q`` query, ``p``
  place, ``d`` delete, ``f`` animation frame, ``a`` animation control,
  ``c`` compose frames.
- Formats: 24 (RGB), 32 (RGBA), 100 (PNG); ``o=z`` zlib-compressed.
- Media: ``d`` direct, ``f`` file, ``t`` temporary file, ``s`` shared
  memory; ``m=1`` sends a payload in chunks.
- Unicode placeholders (U+10EEEE with row and column diacritics) show
  virtual placements in the text.

Sixel, ``DCS P1 ; P2 ; P3 q data ST`` (P2 1: transparent background):

- Raster attributes, 1024 color registers in RGB or HLS.
- Mode 80 (DECSDM) puts the image at the top left without scrolling.
- Mode 1070 (set at power-on) gives each image the default registers;
  reset, images share theirs.
- Mode 8452 leaves the cursor right of the image, on its last row.

iTerm2 inline images, ``OSC 1337 ; File=inline=1;... : base64 ST``:
``width`` and ``height`` in cells, ``px``, ``%`` or ``auto``,
``preserveAspectRatio``, ``doNotMoveCursor``. PNG is decoded built in;
other formats need ``Terminal.image_decoder``.

Text, glyphs and scrolling
--------------------------

.. code-block:: text

   OSC 66 ; meta ; text   kitty text sizing: s scale 1-7, w width 0-7,
                          n/d fraction, v and h alignment
   APC 25a1 ; verb ...    glyph protocol (Rio): s support, q query,
                          r register (fmt=vg), c clear; code points
                          U+100000-U+1003FF; answered only when the
                          host draws the glyphs
   OSC 2254 ; a=...       regions scrolled by pixels: d define, s scroll,
                          r remove, q query

Drag and drop, file transfer, tmux
----------------------------------

- ``OSC 72`` is kitty's drag and drop: ``Event::DropAccept``,
  ``DropRead``, ``DropFinish`` and ``DragStart``.
- ``OSC 5113`` is kitty's file transfer; with ``Options#file_transfer``
  each command goes to the host as ``Event::FileTransfer``, which
  answers with ``Terminal#file_transfer_reply``. Otherwise it is
  ignored. ``Terminal::FileTransfer`` carries the commands out (both
  directions, zlib, directories, symlinks and hard links; no rsync
  deltas) and asks the host to allow each transfer. Replies write base64
  without padding, as kitty does: ``kitten transfer`` rejects ``=``.
- ``DCS 1000 p`` starts tmux control mode (``tmux -CC``); see the events
  guide.

Not supported
-------------

ReGIS graphics, printing (MC), SOS and PM strings, DEC locator input,
the downloadable character sets (DECDLD) and xterm's legacy modes 1001
(highlight tracking), 1034 and 1036 (meta key), 1039, 1050-1053 and
1060-1061 (function key styles). Their sequences are ignored.

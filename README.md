# termutil

A headless VT510-class terminal emulator for Crystal, and the
pseudo-terminals its programs run in. Feed it what a program writes; read
the screen, the history, the replies for the program and the events it
produced. No window or font code: draw the cells however you like.

It handles xterm's controls and modes, 24-bit color, OSC 8 hyperlinks,
shell integration (OSC 133, VS Code's OSC 633, OSC 7), kitty keyboard and
graphics (with animation), sixel and iTerm2 inline images, kitty's text
sizing, tmux control mode, clipboard, drag and drop, program status
(OSC 9;4) and rules for resuming programs (AI coding agents and others)
after a restart.

Linux; the PTY and the foreground-process info read `/proc`.

## Installation

Add the dependency to your `shard.yml`:

```yaml
dependencies:
  termutil:
    github: asekii-org/termutil
```

It links `libutil` (glibc) for `forkpty`.

## Usage

```crystal
require "termutil"

term = TermUtil::Terminal.new(80, 24)
term.feed("\e[1mhello\r\n")
term.row_text(0)           # => "hello"
term.cell(0, 0).attr.bold? # => true

pty = TermUtil::PTY.new.spawn(["sh", "-c", "echo hi"], cols: 80, rows: 24)
buf = Bytes.new(4096)
while (n = pty.read(buf)) > 0
  term.feed(buf[0, n])
  pty.write(term.take_output) # replies the program asked for
end
pty.close
```

`require "termutil/base"` loads only the value types (cells, colors,
keys, pointer shapes, glyphs, PNG) for code that draws terminal cells
without a terminal.

## API reference

Drawn from the doc comments; `crystal docs` has the same in HTML.

```text
Types (types.cr)
  alias Rune = UInt32        a code point; invalid values never raise
  TermUtil.now_ms : Float64    monotonic clock in milliseconds

Cells (cell.cr)
  enum Attr : UInt16 (flags): Bold Faint Italic Underline Blink Reverse
    Invisible Struck Ul1 Ul2 Wrap Wide Wdummy
    #underline_style : UnderlineStyle   the underline style they hold
    #with_underline(style) : Attr       these flags with *style*
  enum UnderlineStyle : UInt8: None Single Double Curly Dotted Dashed,
    numbered as in SGR `4:n`
  enum LineMark : UInt8 (flags): marks of a line from shell integration
    Prompt (OSC 133;A), Output (133;C), Continuation (133;A;k=s),
    Failed (133;D;status), ContextStart (OSC 3008;start), Elevated
    (an `elevate` context), Remote (`remote`, `container` or `vm`)
  struct Cell: one terminal cell as drawn and inspected
    .new(rune = 0x20, attr = Attr::None, fg = 0, bg = 0, cluster = nil,
      mark = LineMark::None, ul_color = Palette::UNSET, link = nil,
      overline = false, multicell = nil)
    rune : Rune              its first code point
    cluster : String?        its whole grapheme cluster when it has more
                             code points, else nil
    attr : Attr              its flags
    fg, bg : UInt32          palette index or `TrueColor`
    ul_color : UInt32        underline color (`Palette::UNSET`: the
                             foreground)
    link : Link?             its hyperlink
    overline : Bool
    multicell : MultiCell?   its place in a text sizing block
    mark : LineMark          the marks of its line (first cell)
    #underline : UnderlineStyle, #underline=(style)
    #to_s(io)                the cluster's text; nothing for the cells of
                             a text sizing block but its top left one
  record MultiCell(scale = 1, width = 0, num = 0, den = 0, valign = 0,
    halign = 0, cols = 1, dx = 0, dy = 0), all UInt8: a cell of a text
    sizing block (kitty's OSC 66). Text drawn *scale* times the font
    size (times num / den when den is set) in a block of cols x scale
    cells, aligned by valign (top, bottom, centered) and halign (left,
    right, centered); width is the requested width (0: from the text),
    dx, dy the cell's place in the block.
    #origin? (the top left cell, which holds the text), #rows : Int32,
    #text_scale : Float64 (factor of the font size)
  record Link(id : String, uri : String, serial : UInt32 = 0): an OSC 8
    hyperlink. A link started without an id has a serial of its own;
    links with an id have serial 0.

Colors (color/color.cr, color/palette.cr)
  struct Color: a cell color (true color, palette index or terminal
    default) wrapping the UInt32 a `Cell` holds in `fg` and `bg`
      TermUtil::Color.hex("#f25d94")
      TermUtil::Color.parse("orange")
      TermUtil::Cell.new('a'.ord.to_u32, fg: TermUtil::Color.rgb(255, 128, 0).value)
    FOREGROUND, BACKGROUND   the terminal's default colors
    .new(value : UInt32), #value : UInt32
    .rgb(r, g, b), .rgb(rgb : Palette::RGB)
    .index(index)            palette color; ArgumentError outside 0-255
    .parse?(spec) : Color?   `#rgb`, `#rrggbb` (up to four hex digits a
                             channel), `rgb:r/g/b` or an X11 name
    .parse(spec)             as .parse?; ArgumentError when it names none
    .hex(hex)                as .parse
    #true?, #default?, #index : Int32? (nil: a true or default color)
    #rgb(palette : Hash(UInt32, Palette::RGB)? = nil) : Palette::RGB?
                             palette colors as in *palette*, else
                             xterm's; nil for a default color
    #to_s                    `#rrggbb`, the index, or `foreground` or
                             `background`
  module TrueColor: a 24-bit color packed in a cell color, bit 24 set
    FLAG = 1 << 24, .pack(r, g, b) : UInt32, .true?(c),
    .red16(c), .green16(c), .blue16(c) : UInt16
  module Palette: default colors, color specs and color math. Indices
    0-15 named colors, 16-255 the xterm cube and grey ramp, 256+ extras.
    alias RGB = {UInt8, UInt8, UInt8}
    COLORS                   default colors 0-15
    CURSOR 256, REVERSE_CURSOR 257, FOREGROUND 258, BACKGROUND 259,
    SELECTION_BACKGROUND 260, SELECTION_FOREGROUND 261, CURSOR_TEXT 262,
    SPECIAL_BOLD, _UNDERLINE, _BLINK, _REVERSE, _ITALIC 263-267 (OSC 5
    0-4), POINTER_FOREGROUND 268, POINTER_BACKGROUND 269 (OSC 13, 14)
    EXTRA_COLORS             default extras in index order; nil: unset
    UNSET = 1 << 31          an unset entry in packed palettes
    enum Generation          how colors 16-255 are made: Fixed (the
                             xterm cube and ramp), Ordered (from the
                             theme, darkest to lightest on light themes
                             too), Harmonious (from the theme, from the
                             background to the foreground)
    .cube(i) : RGB           color i (16-255) of the cube and ramp
    .parse(spec, lenient = false) : RGB?
                             `#rgb`..., `rgb:r/g/b`, `rgbi:r/g/b` (as
                             XParseColor) and X names; *lenient* also
                             strips blanks and takes bare hex digits
    .to_hex(rgb) : String, .pack(rgb) : UInt32 (0xRRGGBB),
    .unpack(c) : RGB
    .linear(c : UInt8) : Float64, .encode(v : Float64) : UInt8
                             an sRGB channel to and from linear light
    .luminance(rgb)          relative luminance (WCAG 2), 0.0-1.0
    .contrast(a, b)          contrast ratio (WCAG 2), 1.0-21.0
    .perceived_luminance(rgb)  brightness (W3C AERT), 0.0-1.0
    .mix(a, b, t) : RGB      a moved towards b by t in linear light
    .mix_oklab(a, b, t)      the same in OKLab: equal steps look equal,
                             hues stay steady
    .oklab(rgb) : {Float64, Float64, Float64},
    .from_oklab(l, a, b) : RGB (clamped to the gamut)
    .ensure_contrast(fg, bg, ratio) : RGB
                             fg moved towards white or black just enough
                             for contrast *ratio* with bg
    struct Lab               CIELAB (D65 white): l, a, b, .from_rgb(rgb),
                             #to_rgb, #lerp(other, t)
    .generate(base : Indexable(RGB), bg, fg, harmonious) { |i, rgb| }
                             yields 16-255 interpolated in CIELAB between
                             bg, colors 1-6 of base and fg; light themes
                             keep a dark-to-light cube unless harmonious

Keys (keys.cr)
  enum Key: Up Down Left Right Home End Insert Delete PageUp PageDown
    Backspace Return BackTab Escape Tab; keypad KPHome KPUp KPDown
    KPLeft KPRight KPPageUp KPBegin KPEnd KPPageDown KPInsert KPDelete
    KPMultiply KPAdd KPEnter KPSubtract KPDecimal KPDivide KP0-KP9
    KPEqual KPSeparator; F1-F35; CapsLock ScrollLock NumLock PrintScreen
    Pause Menu; MediaPlay MediaPause MediaPlayPause MediaReverse
    MediaStop MediaFastForward MediaRewind MediaTrackNext
    MediaTrackPrevious MediaRecord LowerVolume RaiseVolume MuteVolume;
    LeftShift LeftControl LeftAlt LeftSuper LeftHyper LeftMeta, the same
    with Right, ISOLevel3Shift ISOLevel5Shift
  enum Mods : UInt8 (flags): Shift CapsLock Control Alt NumLock Hyper
    Super Level3
  enum KeyAction : UInt8: Press = 1, Repeat = 2, Release = 3 (numbered
    as in the kitty keyboard protocol)
  record KeyEvent(key : Key? = nil, code : Rune = 0, mods = Mods::None,
    action = KeyAction::Press, text = "", shifted : Rune = 0,
    base : Rune = 0): key is nil for a text key, code the code point
    without modifiers, mods with the locks, text what it types; shifted
    and base code points are 0 when unknown.
    COMMAND_MODS = Control | Super | Hyper (make a key a command)
    #text_input : String?    the text it types; nil for releases, events
                             without text and keys held with a
                             COMMAND_MODS modifier
  module Keys
    MODIFIER_KEYS            Key => the Mods it sets (None: none reported)
    LOCKS = CapsLock | NumLock
    MOD_BITS                 bit of each modifier in the kitty and xterm
                             modifier parameter
    .mods_param(mods) : Int32 (1 + the bits), .mods_of(param) : Mods

Pointer shapes (pointer.cr)
  enum PointerShape: the CSS `cursor` names (pointer shape protocol,
    OSC 22): Alias AllScroll Cell ColResize ContextMenu Copy Crosshair
    Default EResize EwResize Grab Grabbing Help Move NResize NeResize
    NeswResize NoDrop NotAllowed NsResize NwResize NwseResize Pointer
    Progress RowResize SResize SeResize SwResize Text VerticalText
    WResize Wait ZoomIn ZoomOut
    .parse_css?(name) : PointerShape?, #css : String (`ns-resize`)
    #resolve(supported : Set(PointerShape)) : PointerShape?
                             itself when supported, else the closest
                             supported (Copy → Default, Grabbing → Grab
                             → Pointer → Default); nil when none is

PNG (png.cr), module PNG: straight (not premultiplied) RGBA8
  record Image(width : Int32, height : Int32, rgba : Bytes): rows top
    first, four bytes a pixel
  .decode(data : Bytes, max_pixels = 4096 * 4096) : Image?
                             any color type, bit depth and interlace;
                             nil when malformed or over max_pixels
  .encode(rgba : Bytes, width, height) : Bytes

Glyphs (glyphs.cr, glyphs/vector.cr), module Glyphs: glyphs registered
by applications (Rio's glyph protocol, `APC 25a1`), vector outlines or
COLR color glyphs shown for Private Use Area code points
  .pua?(cp : UInt32) : Bool  whether glyphs can be registered for cp
  enum Format: Glyf COLRV0 COLRV1 Vg (payload formats)
  enum SizeMode: Height Advance Contain Cover Stretch (scaling into the
    span)
  enum HAlign: Start Center End; enum VAlign: Start Center End Baseline
  enum Reason: OutOfNamespace CompositeUnsupported HintingUnsupported
    MalformedPayload PayloadTooLarge OutlineTooLarge UnsupportedFormat
    NoSpace (why a registration failed: the reply's `reason`)
  class Vector: an outline placed by a viewBox
    .parse(payload : Bytes, vb : String?, fit : String?,
      align : String?, width = 1) : Vector
                             raises Error (#reason) at the first failure,
                             in the protocol's order: placement, size,
                             content
    layers : Array(Layer), view_box : {x, y, w, h}, fit : SizeMode,
    halign, valign, width : Int32, serial : UInt64 (unique per parsed
    glyph, for caches), foreground? (every colour is the foreground:
    drawn as a coverage mask), uses_foreground?
    #placement(w, h) : Matrix  viewBox to a span of w x h pixels, y down
    MAX_PAYLOAD 32 KiB, MAX_LAYERS 128, MAX_STOPS 16, MAX_SEGMENTS 2048,
    MAX_LENGTH 64.0, MAX_SCALE 4096.0, MAX_VIEW_BOX 1_000_000.0
  class Layer: a fill, a stroke, or a clip over the next #clips layers;
    its path goes through #matrix into the viewBox
    kind (Fill Stroke Clip), rule (NonZero EvenOdd),
    paint : Paint? (alias Paint = Color | Gradient), width,
    cap (Butt Round Square), join (Round Bevel Miter), miter_limit,
    clips, matrix, path
  class Path: path data in absolute coordinates
    ops : Array(Op) (Move Line Quad Cubic Close), points : Array(Float64)
    (each op's end point last, two values a point, none for Close)
    #each { |op, index| }    index of the op's first value in #points
    .values(op) : Int32
  class Gradient: linear (x1 y1 x2 y2) or radial (fx fy fr cx cy r) in
    its own coordinates, which #matrix maps to the layer's
    radial?, coords : StaticArray(Float64, 6), spread (Pad Reflect
    Repeat), matrix, stops
  record Color(fg : Bool, r, g, b, a : Float32): a vector glyph colour,
    not premultiplied, channels 0 to 1; the foreground with alpha a when
    fg, else sRGB
  record Matrix(a = 1.0, b = 0.0, c = 0.0, d = 1.0, e = 0.0, f = 0.0):
    SVG's `matrix(a b c d e f)`: x' = a·x + c·y + e, y' = b·x + d·y + f
    #apply(x, y) : {Float64, Float64}, #then(o) (this, then o),
    #invert : Matrix?, #singular_values (smaller and larger factor)

Internal (:nodoc:): `UTF8` (.decode, .encode, .next(bytes, index) :
{Rune, Int32} with a sequence cut short as one INVALID = 0xFFFD) and
`ColorNames.parse(name)` (X11 color names).
Terminal (terminal/terminal.cr, terminal/options.cr, terminal/capabilities.cr)
  class Terminal: a headless VT510 terminal; feed it what a program writes and
    read the screen, the replies and the events it produced. Keys, text,
    pastes, focus and mouse reports for the program also go to `#take_output`.
      term = TermUtil::Terminal.new(80, 24)
      term.feed("\e[1mhello\r\n")
      term.row_text(0)           # => "hello"
      term.cell(0, 0).attr.bold? # => true
      term.feed("\e[6n")
      String.new(term.take_output) # => "\e[2;1R"
    .new(cols : Int32, rows : Int32, options : Options = Options.new)
                             *cols* x *rows* cells
    options : Options
    title : String, icon_title : String
                             the titles the program set (OSC 0, 1, 2); `""`
                             before
    cursor_style : Int32     DECSCUSR (and OSC 1337 CursorShape): 0-1
                             blinking block, 2 block, 3 blinking underline, 4
                             underline, 5 blinking bar, 6 bar
    #cols : Int32, #rows : Int32
                             the main area, without a status line
    #height : Int32          the whole terminal, status line included
    #mode?(mode : Mode) : Bool
    #cursor : {Int32, Int32}
                             column and row in the main area (row `#rows` on
                             the status line)
    #cursor_visible? : Bool  DECTCEM set, the cursor's page shown and the view
                             at the bottom
    #feed(data : Bytes | String) : Nil
                             the program's output
    #take_output : Bytes     returns and clears what goes to the program:
                             replies, keys, text and reports
    #output? : Bool          whether any is waiting
    #each_event(& : AnyEvent ->) : Nil
                             yields and clears the events
    #row_text(y : Int32) : String
                             a row of the main area, trailing blanks dropped;
                             negative rows are history, IndexError outside
    #cell(x : Int32, y : Int32) : Cell
                             a cell, rows as for #row_text
    #status_text : String, #history_size : Int32
    #resize(cols : Int32, rows : Int32) : Nil
                             sends `Event::SizeChanged`; a status line takes
                             the last row
    #scroll_view(lines : Int32) : Nil
                             moves the view *lines* rows into history
                             (negative: back toward the bottom)
    #view_offset : Int32, #scroll_to_bottom : Nil
    #line_count : Int32      rows of history and of the main area
    #compact : Nil           compresses the history now; output keeps up to
                             16 MiB of it uncompressed, so call this once
                             output pauses
    #reset(hard : Bool = true) : Nil
                             RIS (`ESC c`); *hard* false: DECSTR (`CSI ! p`)
  record Options(history : Int32 = 10_000, reflow : Bool = true, ambiguous :
    Int32 = 1, answerback : String = "", pages : Int32 = 6, level : Int32 = 5,
    word_chars : String = "-_./~:@?&=%+#", resume : Bool = false,
    file_transfer : Bool = false, report_titles : Bool = false): settings
    fixed when a `Terminal` is made.
    *history* is the rows of history kept, *reflow* rewraps text when the
    columns change, *ambiguous* the width of East Asian Ambiguous characters
    (1 or 2), *answerback* what ENQ sends, *pages* the number of VT pages
    (1-6), *level* the power-on conformance level (1: VT100 to 5: VT500),
    *word_chars* the characters besides letters and digits a word selection
    takes. *resume* accepts OSC 7577 Program Resume reports (see
    `#resume_token`); *file_transfer* passes kitty file transfer commands (OSC
    5113) on as `Event::FileTransfer`, else they are ignored;
    *report_titles* answers XTWINOPS 20 and 21 with the icon title and the
    title, else they get no answer (a program could make a title the shell
    runs).
  VERSION                    the shard's version (from shard.yml at compile
                             time), the default of .program_version
  .program_name : String     (class property) the embedding program's name,
                             "termutil" by default: XTVERSION replies `DCS >
                             | name-term(version) ST`, PTY#spawn sets
                             TERM_PROGRAM; set it once, for every terminal
  .program_version : String  (class property) its version, VERSION by
                             default: XTVERSION, TERM_PROGRAM_VERSION

Modes (terminal/modes.cr)
  enum Mode: terminal modes, set and reset with SM/RM (ANSI) and DECSET/DECRST
    (DEC private); `Terminal#mode?` reads them. ANSI: KeyboardLock (KAM 2,
    keyboard locked), Insert (IRM 4), SendReceive (SRM 12, no local echo),
    Newline (LNM 20: LF, VT and FF also return; Return sends CR LF).
    DEC: CursorKeys 1, Ansi 2 (reset: VT52), Columns132 3, SmoothScroll 4,
      ReverseVideo 5, Origin 6, Autowrap 7, Autorepeat 8, MouseX10 9,
      CursorBlink 12, PrintFormFeed 18, PrintExtent 19, CursorVisible 25,
      AllowColumns 40, NationalCharsets 42, ReverseWrap 45, HorizontalCoupling
      60, VerticalCoupling 61, PageCoupling 64, NumericKeypad 66, BackarrowKey
      67 (BS instead of DEL), KeyboardUsage 68, LeftRightMargins 69,
      TransmitRateLimit 73, SixelDisplay 80 (DECSDM), KeyPosition 81,
      NoClearOnColumns 95, RightToLeftCopy 96, CrtSaver 97, AutoResize 98,
      ModemControl 99, AutoAnswerback 100, ConcealAnswerback 101, IgnoreNull
      102, HalfDuplex 103, SecondaryKeyboard 104, Overscan 106.
    Sixel: SixelPrivateColors 1070 (set at power-on: each image starts from
      the default color registers; reset, images share theirs),
      SixelCursorRight 8452 (the cursor goes right of an image on its last
      row, not below it).
    xterm and later: MouseButtons 1000, MouseDrag 1002, MouseMotion 1003,
      FocusEvents 1004, MouseUtf8 1005, MouseSgr 1006, AlternateScroll 1007,
      MouseUrxvt 1015, MouseSgrPixels 1016 (also the pointer leaving),
      AltScreen 1047/1049/47, BracketedPaste 2004, SynchronizedOutput 2026,
      ColorSchemeReports 2031 (`CSI ? 997 ; 1|2 n`), VisibilityReports 2033,
      InBandResize 2048 (`CSI 48 ; … t`), BidiAutodetect 2501, PasteEvents
      5522 (OSC 5522 pastes), MouseDetailed 5523 (kitty's detailed reports),
      TermiosSignals 19997 (the terminal handles the interrupt, quit and
      suspend keys).

Events (terminal/events.cr)
  module Event: what the program asks of the terminal's embedder, read with
    `Terminal#each_event`. Records:
    Bell                     BEL
    Title(text : String)     OSC 0, 2
    IconTitle(text : String)
                             OSC 0, 1
    Resize(cols : Int32?, rows : Int32?)
                             DECCOLM, DECSCPP, DECSLPP, DECSNLS, XTWINOPS 4
                             and 8; nil keeps that dimension
    ColorsChanged            OSC 4, 5, 10-12, 104, 105, 110-112; see
                             `Terminal#colors`
    Clipboard(targets : String, text : String)
                             OSC 52; targets `c` clipboard, `p` primary, `s`
                             selection; empty text clears
    ClipboardRequest(targets : String)
                             OSC 52 `?`; answer with
                             `Terminal#clipboard_reply`, or not at all to deny
    ClipboardRead(request : Terminal::ClipboardRead)
                             OSC 5522, by MIME type; answer with
                             `Terminal#clipboard_read_reply`
    WorkingDirectory(uri : String, host : String? = nil, path : String? = nil)
                             OSC 7; *host* and *path* decoded from a `file://`
                             URI, else nil (*host* also when it names none)
    TmuxStarted, TmuxChanged, TmuxEnded
                             `tmux -CC` started; its windows, panes or pane
                             screens changed; it ended. See `Terminal#tmux`
    StatusChanged(id : String, status : ProgramStatus?)
                             OSC 7501, OSC 9;4; nil when removed; see
                             `Terminal#program_statuses`
    ResumeChanged(pid : Int32, cwd : String?, reason : ResumeReason)
                             OSC 7577; read the record with
                             `Terminal#program_resumes`
    Prompt                   OSC 133 A, OSC 633 A
    CommandFinished(exit_code : Int32?, command_line : String?)
                             OSC 133 D, OSC 633 D; nil when none was
                             sent; the line is OSC 633 E's
    SizeChanged(cols : Int32, rows : Int32)
                             `Terminal#resize`
    ChildExited(status : Process::Status?)
                             `Terminal#program_exited`; nil when unreadable
    ForegroundChanged(pid : Int32?, argv : Array(String)?, cwd : String?)
                             another process group took the foreground; each
                             nil when unknown. `Terminal` never sends it:
                             a host that polls `PTY#foreground_pid` sends
                             it through its own listeners
    Notification(title : String, body : String)
                             OSC 9, 99, 777; *title* may be empty
    ActivationRequest(id : String)
                             OSC 5524, an XDG activation token; answer with
                             `Terminal#activation_token` or
                             `#activation_failed` and the same id
    PointerChanged(shape : PointerShape?)
                             OSC 22, or the screen in view changed; nil: the
                             terminal's own choice
    UserVar(name : String, value : String?)
                             OSC 1337 SetUserVar; nil unsets; see
                             `Terminal#user_vars`
    DropAccept(mimes : Array(String), action : DragAction)
                             OSC 72: whether the program takes a drag over the
                             terminal (`None`: no drop); tell the drag source
    DropRead(mime : String)  answer with `Terminal#drop_data`
    DropFinish(action : DragAction)
                             `None`: cancelled
    DragStart(mimes : Array(String), actions : DragAction)
                             start it, answer with `Terminal#drag_started`
    FileTransfer(command : String)
                             OSC 5113 with `Options#file_transfer`; *command*
                             is everything after `5113;`; answer with
                             `Terminal#file_transfer_reply`
    WindowOp(action : WindowAction)
                             XTWINOPS 1, 2, 5-7, 9, 10, OSC 1337 StealFocus
    WindowMove(x : Int32, y : Int32)
                             XTWINOPS 3: move the window to *x*, *y* pixels
    Attention(request : AttentionRequest)
                             OSC 1337 RequestAttention
    Badge(format : String)   OSC 1337 SetBadgeFormat; empty removes it; may
                             hold iTerm2 interpolations such as
                             `\(user.name)`; see `Terminal#badge`
    LedsChanged(leds : Leds) DECLL; see `Terminal#leds`
  alias AnyEvent: any `Event`, the union of the records above.
  enum WindowAction: Deiconify, Iconify, Raise, Lower, Refresh, Restore,
    Maximize, MaximizeVertically, MaximizeHorizontally, FullscreenOff,
    FullscreenOn, FullscreenToggle, Focus.
  enum AttentionRequest: Start (`yes`), Stop (`no`), Once, Fireworks.

Input (terminal/input.cr, terminal/keyboard.cr, terminal/mouse.cr)
  #key(event : KeyEvent) : Bool
                             sends a key event, in the kitty keyboard protocol
                             when asked; false when nothing went (releases and
                             modifier keys unless asked for, a locked
                             keyboard)
  #on_signal_key(&block : UInt8 -> Bool) : Nil
                             sets the block that turns a one-byte key into a
                             signal while the program asks (mode 19997); it
                             returns whether it sent one. `PTY#signal_for_key`
                             does this for a PTY
  #text(text : String) : Nil
                             types *text* as from the keyboard
  #paste(text : String) : Nil
                             bracketed in mode 2004
  #focus(focused : Bool) : Nil
                             reports the change in mode 1004
  enum KeyboardFlags : UInt8 (flags): the kitty keyboard protocol enhancements
    a program turned on (`CSI > flags u`): Disambiguate (escape codes for Esc
    and keys with Alt, Ctrl or Super), ReportEvents (repeat and release
    events), ReportAlternates (shifted and base layout keys), ReportAll (every
    key as an escape code, modifier keys too), ReportText (the text of keys,
    with ReportAll).
  #keyboard_flags : KeyboardFlags
                             the flags in effect
  enum MouseAction: what a mouse report is about: Press, Release, Motion,
    Enter (the pointer entered the terminal), Leave (left it).
  #mouse_tracking? : Bool    whether the program wants mouse reports
  #shift_to_program? : Bool  whether the program asked for Shift with its
                             mouse reports (XTSHIFTESCAPE 1); false (the
                             default) the host keeps Shift and the mouse for
                             itself, to select text
  #mouse(action : MouseAction, button : Int32, col : Int32, row : Int32, mods
      : Mods = Mods::None, held : Bool = false, pixel : {Int32, Int32}? = nil)
      : Bool
                             *button* 1-5: left, middle, right, back, forward,
                             0 none; *col*, *row* from 0; *held*: a button is
                             down during motion; *pixel* from the screen's top
                             left (the cell's corner when nil). Returns
                             whether a report went out. `Leave` goes out in
                             the SGR pixel and detailed forms only; the
                             detailed form reports `Enter` on its own before
                             the first event; motion within the cell of the
                             last report goes out only in the SGR pixel and
                             detailed forms
  #mouse_scroll(col : Int32, row : Int32, dx : Float64, dy : Float64, mods :
      Mods = Mods::None, pixel : {Int32, Int32}? = nil) : Bool
                             scrolling by *dx* columns, *dy* rows (right and
                             down positive); *pixel* as for `#mouse`; whether
                             a report went out

Selection, search, copy mode and capture (terminal/selection.cr,
terminal/search.cr, terminal/copy_mode.cr, terminal/capture.cr)
  enum SelectionKind: how a selection grows from where it started: Chars
    (character by character), Words (whole words), Lines (whole lines, wrapped
    lines as one), Block (a rectangle of columns).
  #select(col : Int32, row : Int32, kind : SelectionKind =
      SelectionKind::Chars) : Nil
                             starts a selection of *kind* at column *col*, row
                             *row* of the view
  #extend_selection(col : Int32, row : Int32) : Nil
                             moves the selection's end there (rows past either
                             edge are clamped)
  #select_all : Nil          selects the whole history and screen
  #clear_selection : Nil     drops the selection
  #selection? : Bool         whether something is selected
  #selected_text : String?   nil without a selection; wrapped rows join
                             without a line break, trailing blanks of each row
                             drop
  search_pattern : Regex?    the pattern searched for, nil when not searching
  #search(query : String | Regex) : Bool
                             searches the history and screen from the bottom
                             up and scrolls the view to the nearest match; a
                             `String` matches literally, ignoring case unless
                             it has capitals. Whether it found one
  #search_next(backward : Bool = true) : Bool
                             moves to the next match up (*backward*) or down;
                             whether there was one
  #clear_search : Nil        ends the search
  enum CopyMotion: where `#copy_move` moves copy mode's cursor: Left, Right,
    Up, Down; WordNext, WordPrevious, WordEnd (vi w, b, e, across rows, a
    row that did not wrap ending a word); LineStart, LineText, LineEnd (vi
    0, ^, $); ViewTop, ViewMiddle, ViewBottom (vi H, M, L); HalfPageUp,
    HalfPageDown, PageUp, PageDown (scrolling with it); Top (the history's
    first row), Bottom (the last row with text); PreviousPrompt, NextPrompt
    (OSC 133 A rows)
  #copy_start : Nil          starts copy mode: a cursor over the history and
                             screen, at the terminal's cursor while the view
                             is at the bottom, else at the start of the
                             view's last row
  #copy_stop : Nil           ends copy mode; the selection stays
  #copy_mode? : Bool         whether copy mode is on; it goes off when the
                             shown screen changes (the alternate screen)
  #copy_cursor : {Int32, Int32}?
                             its cursor's column and row of the view (outside
                             `0...rows` when out of view), nil when off
  #copy_move(motion : CopyMotion, count : Int32 = 1) : Nil
                             moves the cursor *count* times, scrolls the view
                             to show it and moves the selection's end with it
  #copy_point(col : Int32, row : Int32) : Nil
                             moves the cursor to a cell of the view (rows
                             outside it scroll toward them) and the
                             selection's end with it, as a pointer does
  #copy_select(kind : SelectionKind = SelectionKind::Chars) : Nil
                             starts a selection of *kind* at the cursor; the
                             same kind again drops it, another changes its
                             kind
  #copy_find(backward : Bool = true) : Bool
                             moves the cursor to the next match of `#search`
                             above (*backward*) or below it; whether there
                             was one
  enum CaptureFormat: the formats `#capture` writes. Text (one line per
    logical line, wrapped rows joined, trailing blanks dropped), Html (a
    `<pre>` element, colors and attributes as inline styles, hyperlinks as
    `<a>` elements, one line per row), Vt (an escape sequence stream that
    recreates the rows, their styles, hyperlinks, shell integration marks and
    line sizes, the cursor, its pen and its visibility and shape when fed to a
    fresh `Terminal` of the same size whose history holds the captured rows).
  #text_range(from : {Int32, Int32}, to : {Int32, Int32}) : String
                             the text from column *from*[0] of row *from*[1]
                             to column *to*[0] of row *to*[1], both included,
                             of the screen in use: rows count from the top of
                             the screen, negative ones go into history.
                             Wrapped rows join without a line break and
                             trailing blanks drop
      terminal.text_range({0, -terminal.history_size},
        {terminal.cols - 1, terminal.rows - 1})
  #capture(format : CaptureFormat = :text, history : Bool = true, state : Bool
      = false, images : Bool = false) : String
                             the screen in use as *format*, with the history
                             above it unless *history* is false; with
                             *images* a `Vt` capture also recreates the
                             images, placements and animations
      copy = TermUtil::Terminal.new(terminal.cols, terminal.rows)
      copy.feed(terminal.capture(:vt))
  #capture(io : IO, format : CaptureFormat = :text, history : Bool = true,
      state : Bool = false, images : Bool = false) : Nil
                             writes it to *io*. With *state*, a `Vt` stream
                             recreates the whole terminal a client needs to
                             mirror it: the main screen and, when in use, the
                             alternate screen above it, then the scroll
                             margins, the modes that differ from their
                             power-on values, the keyboard protocol flags and
                             the titles the program set; other formats ignore
                             *state* and *images*

Shell integration and reports (terminal/osc.cr, terminal/reports.cr,
terminal/pointer.cr, terminal/multi_cursor.cr, terminal/smooth_scroll.cr)
  working_directory : String?
                             the working directory the program told (OSC 7),
                             nil before
  user_vars : Hash(String, String)
                             the user variables the program set (OSC 1337
                             SetUserVar); `ReportVariable` answers `user.*`,
                             `session.columns`, `session.rows` and
                             `session.path`
  badge : String             the badge format the program set (OSC 1337
                             SetBadgeFormat), `""` without one
  command_line : String?     the command line the shell reported (OSC 633 E,
                             or 133 C cmdline_url= / cmdline=), nil before
                             one and from the next prompt on
  #click_prompt(col : Int32, row : Int32) : Bool
                             sends a left click at *col*, *row* to a shell
                             that asked for clicks in its prompt (OSC 133 A
                             `click_events`), when the cursor is at a prompt
                             on the main screen at or above *row*; whether it
                             did. `Terminal::View` calls it on a plain click
  #features : String         the features the terminal supports in iTerm2's
                             form (`TERM_FEATURES`, OSC 1337 Capabilities)
  #scroll_to_prompt(delta : Int32) : Bool
                             scrolls the view to the *delta*-th prompt above
                             (negative) or below (positive) the view's top
                             row; whether one was found
  #scroll_to_mark(delta : Int32) : Bool
                             the same for the rows OSC 1337 SetMark marked
  #last_command_output : String?
                             the text the last command printed: from the last
                             row marked as output (OSC 133 C) up to where it
                             finished (OSC 133 D), the prompt after it or the
                             cursor; nil without marks
  #visible(visible : Bool) : Nil
                             tells the terminal whether its window can be
                             seen; programs that set mode 2033 are told when
                             it changes
  #dark? : Bool              whether the background color is dark, the color
                             scheme reported to programs
  #color_scheme_changed : Nil
                             tells programs that set mode 2031 the color
                             scheme when it went from dark to light or back;
                             call it after changing `Colors#set_default`
  #pointer_shape : PointerShape?
                             the pointer shape the program asked for on the
                             screen in view (OSC 22), nil for the terminal's
                             own choice
  extra_cursor_text_color : UInt32?
                             the text color of extra cursors (`CSI > 30 SP
                             q`): a palette index or `TrueColor`, nil for the
                             cell's background
  extra_cursor_color : UInt32?
                             the color of extra cursors (`CSI > 40 SP q`), nil
                             for the cursor color
  SMOOTH_MAX = 4             the most pixel-scrolled regions (OSC 2254) a
                             screen holds; the `n=` of its query reply

Colors (terminal/colors.cr)
  class Colors: the 256 palette entries and the default foreground, background
    and cursor colors (`Palette::FOREGROUND`, `BACKGROUND`, `CURSOR`). Each is
    the program's change (OSC 4, 10, 11, 12), else the embedder's default,
    else the xterm color.
    #[](index : UInt32) : Palette::RGB
    #changed?(index : UInt32) : Palette::RGB?
                             the program's color, nil when none
    #changed? : Bool         whether the program changed any
    #set_default(index : UInt32, rgb : Palette::RGB) : Nil
                             the color used until the program sets one
  Terminal#colors : Colors   the terminal's colors

Clipboard (terminal/clipboard.cr, terminal/osc.cr)
  #clipboard_reply(targets : String, text : String) : Nil
                             answers an `Event::ClipboardRequest` for
                             *targets* with *text*
  record ClipboardRead(mimes : Array(String), primary : Bool, id : String,
    name : String, password : String): a program's request to read the
    clipboard (OSC 5522), answered with `#clipboard_read_reply`. *mimes* the
    types wanted, `.` for the list of types on offer; *name* and *password*
    what the program gave to identify itself.
  #clipboard_read_reply(read : ClipboardRead, text : String?) : Nil
                             answers it; nil refuses
  #file_transfer_reply(command : String) : Nil
                             a kitty file transfer response (OSC 5113);
                             *command* is what follows `5113;`

File transfer (terminal/file_transfer.cr)
  class FileTransfer: carries out kitty file transfers (OSC 5113): programs
    write files here and read files from here once the user allowed each
    transfer. Paths are absolute or taken from the home directory (`~`
    too). No delta (rsync) transfers: files arrive whole, and a delta
    request for a file read from here gets `EINVAL`. A program may read
    only the files listed for it; writes never go through a symlink the
    same transfer made. Its replies write base64 without padding, as kitty
    does; kitty's `kitten transfer` rejects padded values.
      transfer = TermUtil::Terminal::FileTransfer.new { |r| term.file_transfer_reply(r) }
      transfer.on_request { |req| transfer.answer(req.id, ask(req.access)) }
      term.each_event do |ev|
        transfer.handle(ev.command) if ev.is_a?(TermUtil::Terminal::Event::FileTransfer)
      end
      transfer.pump while transfer.pending?
    .new(&reply : String -> Nil)
                             *reply* gets the text after `5113;`
    CHUNK = 4096             bytes of file data per command
    EXPIRY = 10.minutes      idle transfers are dropped
    MAX_SESSIONS = 10        transfers each way; more are ignored
    enum Access: Write (the program sends files, kitty's `send`), Read (it
      receives them, kitty's `receive`)
    record Request(id : String, access : Access)
    #on_request(&block : Request -> Nil) : Nil
                             each new transfer; none set: all refused
    #answer(id : String, allowed : Bool) : Nil
                             refused: `EPERM` to the program
    #handle(command : String) : Nil
                             the text after `5113;`; bad commands ignored
    #pump(limit : Int32 = 1 << 20) : Bool
                             sends about *limit* bytes of file data to
                             programs reading files; returns `#pending?`
    #pending? : Bool         file data waits for `#pump`
    #password : String?      lets a program skip the question (the
                             protocol's `pw`); nil (default) refuses those
    #close : Nil             drops every transfer

Activation tokens (terminal/activation.cr)
  enum ActivationError: why there is no XDG activation token (OSC 5524):
    Unsupported (the host cannot give tokens), NotFocused, NoInput (no key or
    button recently), Failed (the host got no token), TimedOut. #code : String
    (`EUNSUPPORTED`, ...).
  #pressed : Nil             the user pressed a mouse button in the terminal;
                             key presses through `#key` count on their own.
                             Token requests need such input within the last
                             ten seconds
  #activation_token(id : String, token : String) : Nil
                             answers the token request *id*
                             (`Event::ActivationRequest`) with *token*. When
                             the terminal lost the focus or saw no recent
                             input since the request, the program gets that
                             error instead
  #activation_failed(id : String, error : ActivationError) : Nil
                             answers it with *error*. Answers to requests
                             already answered are ignored

Drag and drop (terminal/dnd.cr)
  enum DragAction (flags): the actions a drag and drop allows: Copy = 1, Move
    = 2.
  accepts_drops? : Bool      whether the program takes drops (OSC 72 `t=a`)
  offers_drags? : Bool       whether it starts drags (`t=o:x=1`)
  #drag_over(x : Int32, y : Int32, px : Int32, py : Int32, mimes :
      Array(String), actions : DragAction) : Nil
                             a drag of *mimes* allowing *actions* is over cell
                             *x*, *y* (pixel *px*, *py*); the program answers
                             with `Event::DropAccept`
  #drag_leave : Nil          the drag left without a drop
  #drop(x : Int32, y : Int32, px : Int32, py : Int32, mimes : Array(String),
      actions : DragAction) : Nil
                             data of *mimes* was dropped on cell *x*, *y*; the
                             program reads it through `Event::DropRead` and
                             ends with `Event::DropFinish`
  #drop_data(data : Bytes?) : Nil
                             answers the latest `Event::DropRead`, nil when it
                             could not be read
  #drag_gesture(x : Int32, y : Int32, px : Int32, py : Int32) : Bool
                             the user started dragging from cell *x*, *y* with
                             a button held; false when the program offers no
                             drags. It answers with `Event::DragStart`
  #drag_gesture_end : Nil    the button was released
  #drag_started(ok : Bool) : Nil
                             answers `Event::DragStart`: whether the drag
                             started
  #drag_target(mime : String?) : Nil
                             which of the program's types the target would
                             take, nil for none
  #drag_action(action : DragAction) : Nil
                             the action the target chose
  #drag_dropped : Nil        the program's drag was dropped
  #drag_finished(cancelled : Bool) : Nil
                             its drag is over, *cancelled* or not
  #drag_request(mime : String, &block : Bytes? ->) : Nil
                             gets the data of the program's drag as *mime*,
                             from what it pre-sent or by asking it, and calls
                             *block* with it, nil when it fails

Reporting (report.cr; `require "termutil/report"` alone suffices)
  module Report: the sequences a program writes to report itself
    .token : String?         OSC7577_TOKEN
    .status(state : State, *, kind : Kind? = nil, progress : Int32? = nil,
      app : String? = nil, id : String = "", title : String? = nil,
      message : String? = nil) : String
                             OSC 7501; raises ArgumentError on what the
                             terminal would refuse
    .clear_status(id : String = "") : String
    .resume(argv : Array(String), token : String, *, pid : Int32 = Process.pid,
      cwd : String? = nil, time : Time = Time.utc) : String
                             OSC 7577, signed; *pid* the program resumed
    .clear_resume(token : String, *, pid : Int32 = Process.pid,
      time : Time = Time.utc) : String

Program status (terminal/program_status.cr)
  record ProgramStatus(id : String, state : State, kind : Kind? = nil,
    progress : Int32? = nil, app : String? = nil, title : String? = nil,
    message : String? = nil): a program's status record (OSC 7501). *id* `""`
    for the root, else a `/` path such as `"build/test"`; *kind* only when
    Blocked; *progress* 0-100, only when Working or Blocked; *app* as reported
    (`Terminal#program_app` resolves an inherited one).
    enum State: Idle Working Done Blocked Error
    enum Kind: Permission Question Auth
    #active? : Bool          Working or Blocked: removed by the exit or the
                             next prompt
  #program_statuses : Array(ProgramStatus)
                             least recently updated first
  #program_status(id : String = "") : ProgramStatus?
  #program_app(id : String = "") : String?
                             the record's own app, else its nearest ancestor's
  #dismiss_program_statuses : Nil
                             removes Done and Error records, e.g. when the
                             pane got the focus
  #program_exited(status : Process::Status? = nil) : Nil
                             removes Working, Blocked and Idle records and the
                             resume records of owners gone; sends
                             `Event::ChildExited`

Resume (terminal/program_resume.cr)
  record ProgramResume(pid : Int32, time : Int64, argv : Array(String), cwd :
    String? = nil, owner_dir : String? = nil, first : Bool = false, start :
    UInt64? = nil, launch : Array(String)? = nil, parent : String? = nil,
    tried : Bool = false): a resume record (OSC 7577). *argv* as reported, its
    first element a bare name or an absolute path, trusted only through
    `ResumeRules`, which rebuilds it; *cwd* reported, *owner_dir* the owner's
    when the report came; *first*: the owner was the terminal's first process,
    else it ran from it (a shell); *launch* the owner's start command line and
    *parent* the name of the process that started it, nil when unknown;
    *tried* once used; *start* the owner's start time (`/proc/<pid>/stat`,
    0 without `/proc`), telling it from a later process with its pid.
    #directory : String?     *cwd*, else *owner_dir*
    #resumable? : Bool       false when *cwd* is gone
  enum ResumeReason: Report, Clear (`clear=1`), Rejected (a refused report
    removes the owner's record), OwnerExited.
  resume_grace : Time::Span  (property) how long a record outlives its owner;
                             2.seconds
  resume_rules : ResumeRules?
                             (property) nil until a config load completed;
                             then nothing is trusted
  #resume_token : String?    put in the environment of the first process as
                             `OSC7577_TOKEN`, nowhere else; nil unless
                             `Options#resume`
  #program_resumes : Array(ProgramResume)
                             records of owners still running; read them before
                             closing the processes
  #resume_verdict(record : ProgramResume) : ResumeVerdict
  #detect_verdict(argv : Array(String), dir : String?) : ResumeVerdict

Resume rules (terminal/resume_rules.cr)
  class ResumeRules: programs come back when reported with OSC 7577 and a rule
    names them, or when a `detect` rule matches the foreground command line.
    The command is always rebuilt from the rule: words from its matchers,
    flags only from its flag table.
      rules = TermUtil::Terminal::ResumeRules.builtin
      rules.check(record).argv
      # => ["claude", "--resume", "015d…", "--model", "opus"]
    .new(rules : Enumerable(Rule) = [] of Rule,
        wrappers : Enumerable(String) = [] of String)
                             wrappers: parent names trusted as a shell is
    .process_name(argv : Array(String)) : String?
                             the script an interpreter runs, else the
                             program's base name (login `-` dropped)
    .builtin : ResumeRules   claude, codex, copilot, crush, gemini, opencode,
                             pi
    .builtin_rules : Array(Rule)
                             in name order
    rules : Hash(String, Rule)
    wrappers : Set(String)
    #<<(rule : Rule) : self  replaces a rule of the same name
    #size : Int32, #[]?(name : String) : Rule?
    #command(name : String, id : String) : Array(String)?
                             the command rule *name* rebuilds for session
                             *id*; nil when it detects, is unknown or
                             rejects *id*
    #check(record : ProgramResume) : ResumeVerdict
                             the report matches a rule, started from the
                             shell (or the terminal's first process), in an
                             allowed directory, with listed flags
    #check(argv : Array(String), launch : Array(String)?, dir : String?,
        parent : String? = nil) : ResumeVerdict
    #detect(argv : Array(String), dir : String?) : ResumeVerdict
                             word for word, only listed flags
    enum Matcher: Uuid (8-4-4-4-12 hex), Id (1-128 letters, digits,
      underscores), Name (1-128 characters, no spaces, slashes or controls,
      not starting with `-`), Under (an absolute path inside *dir*), Any (a
      word not starting with `-`; detect rules only).
    record Match(kind : Matcher, prefix : String = "", dir : String? = nil);
      alias Word = String | Array(String) | Match.
    enum FlagAction: Keep, Drop, Refuse (the program is not started again).
      enum FlagValues: None, One (the next argument, even when it starts with
      `-`), Optional (the next unless it starts with `-`), Many (up to one
      starting with `-`). record Flag(action : FlagAction, values : FlagValues
      = FlagValues::None).
    record Rule(name : String, command : Array(Word), flags : Hash(String,
      Flag)? = nil, dir : Array(String)? = nil, except : Array(String) = [] of
      String, detect : Bool = false, run : Array(String)? = nil): the first
      word of *command* names the program (a name, an absolute path or a
      list); without *flags* it must launch with none; *dir* restricts the
      directory; *except* subcommands are never resumed; *detect* matches the
      foreground command line; *run* replaces the command of a detected
      program.
  enum UntrustedReason: NoRule, ProgramDiffers, Wrapped (started by other than
    the shell), FlagNotListed, FlagValue, WordExcepted, FlagsDiffer,
    ExtraArgument, DirNotAllowed, LaunchUnreadable, ConfigIncomplete,
    AlreadyTried, Root, UnsupportedShell.
  record ResumeVerdict(argv : Array(String)?, rule : String? = nil, reason :
    UntrustedReason? = nil), #trusted? : Bool.

Images (graphics/images.cr, graphics/placeholders.cr, graphics/decoder.cr)
  class Image: a picture a program sent (kitty graphics, sixel or an iTerm2
    inline image): straight RGBA, four bytes a pixel, rows top first.
    .new(id : UInt32, number : UInt32, width : Int32, height : Int32, pixels :
        Bytes)
    id : UInt32              the kitty image id, 0 for sixel images
    number : UInt32          the number the program chose (kitty `I`), 0 when
                             none
    width, height : Int32
    pixels : Bytes           the pixels of the frame shown
    frames : Array(Bytes)    every frame, the root frame first
    gaps : Array(Int32)      ms each frame shows while playing; 0 skips it
    current : Int32          the index of the frame shown
    version : Int32          changes whenever the pixels shown change
    animation : Image::Animation
                             Stopped, Loading (waits at the last frame) or
                             Running (loops)
    loops : Int32            loops played before it stops, 0 for no end
    #playing? : Bool         an animation that plays now
    #bytesize : Int32        the bytes the image holds
  class Placement: an image shown on the screen, anchored at a cell, scaled to
    #cols x #rows cells.
    image : Image, cols : Int32, rows : Int32
    id : UInt32              the kitty placement id, 0 when none was given
    source : {Int32, Int32, Int32, Int32}
                             the part of the image shown: x, y, width, height
                             in pixels
    offset : {Int32, Int32}  from the anchor cell's top left, in pixels
    z : Int32                the stacking order, below 0 under the text
    contain? : Bool          keeps its shape in its cells, centered (iTerm2),
                             else stretched over them
  class VirtualPlacement: an image placed without a place on the screen (kitty
    `U=1`): it shows in the cells holding its placeholder character, fitted to
    #cols x #rows. image, id (0: none), cols, rows, source as in Placement.
  cell_pixels : {Int32, Int32}
                             (property) the size of a cell in pixels, which
                             images are measured in; the embedder sets it. {8,
                             16}

Window and device (terminal/window.cr, terminal/device.cr)
  iconified? : Bool          (property) what XTWINOPS 11 reports; the
                             embedder sets it. false
  window_position : {Int32, Int32}
                             (property) the window's place on the screen in
                             pixels, for XTWINOPS 13. {0, 0}
  screen_pixels : {Int32, Int32}?
                             (property) the screen's size in pixels, for
                             XTWINOPS 15 and 19 and the 0 sizes of 4 and 8;
                             nil (unknown) reports the text area
  leds : Leds                the keyboard LEDs the program lit (DECLL)
  bell_volume : BellVolume, margin_bell_volume : BellVolume
                             DECSWBV and DECSMBV; BEL sends `Event::Bell`
                             whatever they are
  enum Leds (flags): NumLock, CapsLock, ScrollLock.
  enum BellVolume: Off, Low, High.
  Titles: XTWINOPS 22 and 23 save and restore the title (2), the icon title
    (1) or both (0); XTSMTITLE and XTRMTITLE (`CSI > Ps t`, `CSI > Ps T`)
    set titles and report them in hex (0, 1) and in UTF-8 (2, 3; else
    Latin-1).
  XTCHECKSUM (`CSI Ps # y`) changes how DECRQCRA sums: 1 not negated, 2
    without attributes, 16 whole code points and combining marks instead of
    their low 8 bits; 4 and 8 change nothing, termutil counts blank and
    unwritten cells. XTREPORTSGR (`CSI t ; l ; b ; r # |`) answers the SGR
    attributes every cell of the rectangle shares.
  #placements : Array(Placement)
                             the images showing on the screen in view
  record DecodedImage(width : Int32, height : Int32, frames : Array(Bytes),
    delays : Array(Int32)): an image file decoded for an inline image; delays
    in ms.
  .image_decoder : Proc(Bytes, DecodedImage?)?
                             (class property) decodes inline images that are
                             not PNG; nil drops them

tmux (tmux/session.cr, tmux/layout.cr, terminal/tmux.cr)
  Terminal#tmux : Tmux::Session?
                             the tmux control mode session running in this
                             terminal, nil when there is none
  class Tmux::Session: a tmux control mode session (`tmux -CC`) running in a
    terminal: its windows and panes, and commands to drive it.
    windows : Array(Window), panes : Hash(Int32, Pane), session_name : String?
    exit_reason : String?    why tmux ended control mode, once it did
    current_window : Int32?  the window the client shows
    generation : Int32       counts changes to the windows, the panes and
                             their screens
    #window(id : Int32) : Window?, #pane(id : Int32) : Pane?
    #window : Window?        the window the client shows, nil before tmux told
                             it
    #active_pane : Pane?     the pane with the focus in the window shown
    #command(line : String, &block : Notification::Reply ->) : Nil
                             runs a tmux command; *block* gets the reply
    #command(line : String) : Nil
    #resize(cols : Int32, rows : Int32) : Nil
                             tells tmux the size of the client
    #new_window : Nil        opens a new window
    #split(pane : Int32, horizontal : Bool) : Nil
                             side by side (*horizontal*) or stacked
    #select_pane(pane : Int32) : Nil
                             gives *pane* the focus in its window
    #select_window(window : Int32) : Nil
                             shows *window* in the client
    #kill_pane(pane : Int32) : Nil
                             closes *pane*
    #kill_window(window : Int32) : Nil
                             closes *window* and its panes
    #zoom(pane : Int32) : Nil
                             zooms *pane* to fill its window, or back
    #detach : Nil            detaches the client, ending control mode
    #send_keys(pane : Int32, data : Bytes) : Nil
                             sends *data* as typed keys
    #flush : Nil             sends what each pane's terminal has for its
                             program (replies, keys)
  class Tmux::Window: a tmux window, its panes laid out by #layout. .new(id :
    Int32); id : Int32, name : String, layout : Layout?, active_pane : Int32?
    (the pane that has the focus), zoomed? : Bool (one pane fills the window);
    #panes : Array(Int32) in layout order.
  class Tmux::Pane: a tmux pane, shown through its own `Terminal`. .new(id :
    Int32, window : Int32, cols : Int32, rows : Int32, options :
    Terminal::Options); id, window : Int32; terminal : Terminal (the emulator
    holding the pane's screen); #cols, #rows : Int32.
  struct Tmux::Layout: the layout of a tmux window (`#{window_layout}`): a
    pane, or cells side by side (#horizontal?) or stacked, each with its size
    and position in cells.
    .new(width, height, x, y, pane = nil, children = [] of Layout, horizontal
        = false)
    width, height, x, y : Int32
    pane : Int32?            the pane this cell shows, nil for a split
    children : Array(Layout)
                             the cells of a split, empty for a pane
    horizontal? : Bool       children side by side, else stacked
    .parse?(text : String) : Layout?
                             the layout *text* describes, checksum first; nil
                             when not valid or the checksum does not match
    .checksum(text : String) : UInt16
                             tmux's checksum
  module Tmux::Notification: what tmux tells a control client, one record
    per notification line or command reply.
    record Reply(ok : Bool, lines : Array(String))
                             a command's output; *ok* false on `%error`
    record Output(pane : Int32, data : Bytes)
                             pane output (`%output`, `%extended-output`)
    record LayoutChanged(window : Int32, layout : String, zoomed : Bool =
        false), WindowAdded(window), WindowClosed(window),
        WindowRenamed(window, name : String), WindowPaneChanged(window,
        pane), SessionChanged(session : Int32, name : String),
        SessionWindowChanged(session, window), PaneOutputPaused(pane,
        paused : Bool) (`%pause`/`%continue`), Exit(reason : String?)
    alias Any                every record above
    #each_pane(& : Int32, Layout ->) : Nil
                             each pane with its cell, in layout order
    #panes : Array(Int32)    the panes in layout order

PTY (pty/pty.cr)
  class PTY: a program on a pseudo-terminal: what it writes comes from
    `#read`, what it reads goes in with `#write`. Installs no signal handlers:
    reap the program with `#wait`.
      pty = TermUtil::PTY.new
      pty.spawn(["ls", "-l"], cols: 80, rows: 24)
      buf = Bytes.new(4096)
      while (n = pty.read(buf)) > 0
        term.feed(buf[0, n])
      end
      pty.wait
    fd : Int32               the line's descriptor, -1 before `#spawn` and
                             after `#close`
    pid : Int32?             the process id, nil before `#spawn` and once
                             reaped
    .user_shell(shell : String? = nil) : String
                             *shell* when given, else `SHELL`, else the passwd
                             entry's shell, else `/bin/sh`
    #spawn(argv : Array(String)? = nil, *, cols : Int32 = 80, rows : Int32 =
        24, dir : String? = nil, env : Hash(String, String)? = nil, term :
        String = "xterm-256color") : self
                             starts *argv* (nil: the user's shell) on a new
                             line of *cols* x *rows* cells, in *dir*, with
                             *env* added to the environment and `TERM` set to
                             *term*. Sets `COLORTERM=truecolor`,
                             `TERM_PROGRAM`, `TERM_PROGRAM_VERSION`
                             (Terminal.program_name, .program_version)
                             and drops other terminals' variables (`KITTY_*`,
                             `WEZTERM_*`, `WT_SESSION`, `LC_TERMINAL`,
                             `TERM_FEATURES`, …); *env* may set them. Raises
                             `IO::Error` when the line cannot be opened or
                             the process not started; a program
                             that cannot be executed exits with 127
    #read(buf : Bytes) : Int32
                             reads what the program wrote; the bytes read, 0
                             once the line closed. Blocks: wait for the
                             descriptor first
    #write(data : Bytes) : Nil
                             without blocking; what the line does not take now
                             waits for `#flush`
    #write_pending? : Bool   whether written data still waits for the line
    #flush : Bool            writes the waiting data as far as the line takes
                             it; whether all went
    #signal_for_key(byte : UInt8) : Bool
                             sends the signal *byte* stands for (the line's
                             interrupt, quit or suspend character) to the
                             foreground process group when the line has
                             signals on; whether it did. Pass it to
                             `Terminal#on_signal_key` for mode 19997
    #foreground_pid : Int32?
                             the line's foreground process group (the job
                             reading the keyboard); nil without a line or when
                             the kernel does not tell
    #foreground_argv : Array(String)?, #foreground_cwd : String?
                             the foreground process's command line and working
                             directory; nil when unknown or unreadable
    .process_argv(pid : Int32) : Array(String)?
                             nil when gone, unreadable (another user's) or a
                             kernel thread
    .process_cwd(pid : Int32) : String?
                             nil when gone or unreadable
    #resize(cols : Int32, rows : Int32, width : Int32 = 0, height : Int32 = 0)
        : Nil
                             tells the program its size in cells and pixels
    #wait(blocking : Bool = true) : Process::Status?
                             reaps the program; without *blocking*, nil while
                             it runs; nil also when there is none
    #close : Nil             closes the line; the kernel sends the program
                             SIGHUP

Internal (:nodoc:): the parser (`TermUtil::VT::Parser`, `VT::Params`) and the
handlers of `Terminal` it calls (#print, #print_ascii, #execute,
#esc_dispatch, #csi_dispatch, #osc_dispatch, #dcs_hook, #dcs_put, #dcs_unhook,
#apc_dispatch); `Terminal` #shown_screen, #status_screen, #view_top,
#each_view_row, #take_full_damage, #view_ref, #selection_span, #search_spans,
#resume_leader, #glyph_protocol?, #glyphs, #glyphs_generation,
#smooth_regions, #smooth_history_edge; `Modes` (MODES, FIXED_MODES); the pages
(`Width`, `Packed`, `RowFlags`, `Page`, `Ref`, `Pin`, `PageList`, `Style`,
`RefSet`, `StyleSet`, `LinkSet`, NO_LINK); the screens (`Screen` and its
smooth-scroll line helpers, `Cursor`, `Charset`, `Charsets`, `CharsetState`,
`SmoothEdits`, `SmoothRegion`); the images' store and decoders (`Graphics`,
#graphics, `GraphicsCommand`, `GraphicsError`, `SixelDecoder`, `LibShm`,
#placement_cell, #each_placeholder); `SHA256` (the OSC 7577 mac);
`FileTransfer` internals (`Command`, `Status`, `Action`, `Kind`, the
session and file classes, `.home`, `.resolve`, `.lstat`);
`Terminal#extra_cursors` (takes a `Ref`); `Tmux::Control` (turns
control-mode lines into notifications); `LibPTY`. Private and protected
constants, types and methods are not listed.
```

## Guides

- [The terminal](guides/terminal.rst): feeding output, the screen, history, scrolling, modes, selection, search and capture
- [Keys, text, paste and the mouse](guides/input.rst): keys, text, paste, focus and mouse sent to the program, keyboard protocols and signal keys
- [Events, shell integration and status](guides/events.rst): events, working directory, clipboard, shell integration, program status, colors, activation, drag and drop, tmux control mode
- [Running programs on a PTY](guides/pty.rst): spawning, reading and writing, resizing, the foreground program, waiting and closing
- [Resuming programs](guides/resume.rst): OSC 7577 records, verdicts, built-in and custom resume rules, detected programs
- [Cells, colors, keys and images](guides/base.rst): cells, colors and palettes, key events, pointer shapes, PNG and glyphs
- [Protocols](guides/protocols.rst): every control sequence and protocol the terminal understands, and what it ignores

## License

MIT

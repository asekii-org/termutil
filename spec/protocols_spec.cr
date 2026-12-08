require "./spec_helper"

private alias E = TermUtil::Terminal::Event
private alias Mode = TermUtil::Terminal::Mode

private def events(t) : Array(TermUtil::Terminal::AnyEvent)
  list = [] of TermUtil::Terminal::AnyEvent
  t.each_event { |e| list << e }
  list
end

private def b64(s : String) : String
  Base64.strict_encode(s)
end

describe TermUtil::Terminal do
  describe "reports" do
    it "reports the version (XTVERSION)" do
      reply(term, "\e[>q").should eq "\eP>|termutil-term(#{TermUtil::Terminal::VERSION})\e\\"
    end

    it "reports the embedding program's name and version (XTVERSION)" do
      TermUtil::Terminal.program_name = "app"
      TermUtil::Terminal.program_version = "2.1.0"
      reply(term, "\e[>q").should eq "\eP>|app-term(2.1.0)\e\\"
    ensure
      TermUtil::Terminal.program_name = "termutil"
      TermUtil::Terminal.program_version = TermUtil::Terminal::VERSION
    end

    it "answers capability queries (XTGETTCAP)" do
      t = term
      reply(t, "\eP+q#{"Co".to_slice.hexstring}\e\\").should eq "\eP1+r#{"Co".to_slice.hexstring}=#{"256".to_slice.hexstring}\e\\"
      reply(t, "\eP+q#{"zz".to_slice.hexstring}\e\\").should eq "\eP0+r#{"zz".to_slice.hexstring}\e\\"
    end

    it "reports the color scheme (DSR 996, mode 2031)" do
      t = term
      reply(t, "\e[?996n").should eq "\e[?997;1n"
      reply(t, "\e[?2031h").should eq ""
      t.colors.set_default(TermUtil::Palette::BACKGROUND, {255_u8, 255_u8, 255_u8})
      t.color_scheme_changed
      String.new(t.take_output).should eq "\e[?997;2n"
    end

    it "reports visibility (DSR 998, mode 2033)" do
      t = term
      reply(t, "\e[?998n").should eq "\e[?999;1n"
      t.feed("\e[?2033h")
      t.take_output
      t.visible(false)
      String.new(t.take_output).should eq "\e[?999;2n"
    end

    it "reports the size in band (mode 2048)" do
      t = term(10, 5)
      reply(t, "\e[?2048h").should start_with "\e[48;5;10;"
      t.take_output
      t.resize(12, 6)
      String.new(t.take_output).should start_with "\e[48;6;12;"
    end
  end

  describe "colors" do
    it "pushes, reports and pops colors (XTPUSHCOLORS)" do
      t = term
      t.feed("\e[#P\e]10;#102030\a")
      reply(t, "\e[#R").should eq "\e[?1;1#Q"
      t.feed("\e[#Q")
      reply(t, "\e]10;?\a").should_not contain "1010/2020/3030"
      t.feed("\e]30001\a\e]11;#010203\a\e]30101\a")
      reply(t, "\e]11;?\a").should_not contain "0101/0202/0303"
    end

    it "sets selection colors (OSC 17, 19, 117, 119)" do
      t = term
      t.feed("\e]17;#112233\a")
      t.colors[TermUtil::Palette::SELECTION_BACKGROUND].should eq({0x11_u8, 0x22_u8, 0x33_u8})
      t.feed("\e]117\a")
      t.colors[TermUtil::Palette::SELECTION_BACKGROUND].should_not eq({0x11_u8, 0x22_u8, 0x33_u8})
    end

    it "queries, sets and resets colors by name (OSC 21)" do
      t = term
      t.feed("\e]21;foreground=#abcdef\e\\")
      reply(t, "\e]21;foreground=?\e\\").should eq "\e]21;foreground=rgb:ab/cd/ef\e\\"
      reply(t, "\e]21;nope=?\e\\").should eq "\e]21;nope=#{b64("nope")}\e\\".sub("nope=", "unknown=")
    end
  end

  describe "OSC" do
    it "sets and stacks the pointer shape (OSC 22)" do
      t = term
      t.feed("\e]22;pointer\a")
      t.pointer_shape.should eq TermUtil::PointerShape::Pointer
      t.feed("\e]22;>wait\a")
      t.pointer_shape.should eq TermUtil::PointerShape::Wait
      t.feed("\e]22;<\a")
      t.pointer_shape.should eq TermUtil::PointerShape::Pointer
      events(t).should contain E::PointerChanged.new(TermUtil::PointerShape::Wait)
    end

    it "reports the working directory (OSC 9;9)" do
      t = term
      t.feed("\e]9;9;\"/tmp/x\"\a")
      events(t).should eq [E::WorkingDirectory.new("file://#{System.hostname}/tmp/x", System.hostname.presence, "/tmp/x")]
    end

    it "sets user variables (OSC 1337 SetUserVar)" do
      t = term
      t.feed("\e]1337;SetUserVar=a=#{b64("hi")}\a\e]1337;SetUserVar=a\a")
      events(t).should eq [E::UserVar.new("a", "hi"), E::UserVar.new("a", nil)]
      t.user_vars.should be_empty
    end

    it "ignores systemd context markers (OSC 3008)" do
      t = term
      t.feed("\e]3008;start=x;type=shell\aok")
      t.row_text(0).should start_with "ok"
      events(t).should be_empty
    end

    it "passes file transfer commands only when allowed (OSC 5113)" do
      t = term
      t.feed("\e]5113;ac=send\e\\")
      events(t).should be_empty
      t = term(file_transfer: true)
      t.feed("\e]5113;ac=send\e\\")
      events(t).should eq [E::FileTransfer.new("ac=send")]
      t.take_output
      t.file_transfer_reply("ac=status;st=T0s=")
      String.new(t.take_output).should eq "\e]5113;ac=status;st=T0s=\e\\"
    end
  end

  describe "clipboard (OSC 5522)" do
    it "reads text by MIME type" do
      t = term
      t.feed("\e]5522;type=read:id=r1;#{b64("text/plain .")}\e\\")
      ev = events(t).first.as(E::ClipboardRead)
      ev.request.mimes.should eq ["text/plain", "."]
      t.take_output
      t.clipboard_read_reply(ev.request, "hi")
      String.new(t.take_output).should eq [
        "\e]5522;type=read:status=OK:id=r1\e\\",
        "\e]5522;type=read:status=DATA:id=r1:mime=#{b64("text/plain")};#{b64("hi")}\e\\",
        "\e]5522;type=read:status=DATA:id=r1:mime=#{b64(".")};#{b64("text/plain\n")}\e\\",
        "\e]5522;type=read:status=DONE:id=r1\e\\",
      ].join
    end

    it "refuses a read" do
      t = term
      t.feed("\e]5522;type=read;#{b64("text/plain")}\e\\")
      ev = events(t).first.as(E::ClipboardRead)
      t.take_output
      t.clipboard_read_reply(ev.request, nil)
      String.new(t.take_output).should eq "\e]5522;type=read:status=EPERM\e\\"
    end

    it "writes text" do
      t = term
      out = reply(t, "\e]5522;type=write:loc=primary:id=w\e\\" \
                     "\e]5522;type=wdata:mime=#{b64("text/plain")};#{b64("he")}\e\\" \
                     "\e]5522;type=wdata:mime=#{b64("text/plain")};#{b64("y")}\e\\" \
                     "\e]5522;type=wdata\e\\")
      out.should eq "\e]5522;type=write:status=DONE:id=w\e\\"
      events(t).should eq [E::Clipboard.new("p", "hey")]
    end

    it "aborts a write with bad data" do
      t = term
      reply(t, "\e]5522;type=write\e\\\e]5522;type=wdata:mime=#{b64("text/plain")};!!\e\\")
        .should eq "\e]5522;type=write:status=EINVAL\e\\"
    end

    it "turns a paste into a paste event with a one-time password (mode 5522)" do
      t = term
      t.feed("\e[?5522h")
      t.take_output
      t.paste("secret")
      sent = String.new(t.take_output)
      sent.should_not contain "secret"
      pw = sent.match(/:pw=([^:;\e]+)/).not_nil![1]
      reply(t, "\e]5522;type=read:pw=#{pw};#{b64("text/plain")}\e\\").should contain b64("secret")
      t.feed("\e]5522;type=read:pw=#{pw};#{b64("text/plain")}\e\\")
      events(t).size.should eq 1
    end
  end

  describe "screen" do
    it "scrolls history back onto the screen (CSI + T)" do
      t = term(5, 2, history: 10)
      t.feed("a\r\nb\r\nc")
      t.history_size.should eq 1
      t.feed("\e[+T")
      t.history_size.should eq 0
      lines(t).should eq ["a", "b"]
    end

    it "adds, reports and removes extra cursors (CSI > SP q)" do
      t = term
      reply(t, "\e[> q").should eq "\e[>1;2;3;29;30;40;100;101 q"
      t.feed("\e[>1;2:2:3 q")
      reply(t, "\e[>100 q").should eq "\e[>100;1:2:2:3 q"
      found = [] of {Int32, Int32}
      t.each_view_row { |y, ref| found.concat(t.extra_cursors(ref)) if y == 1 }
      found.should eq [{2, 2}]
      t.feed("\e[>0;4 q")
      reply(t, "\e[>100 q").should eq "\e[>100 q"
    end

    it "switches synchronized output with DCS =1s and =2s" do
      t = term
      t.feed("\eP=1s\e\\")
      t.mode?(Mode::SynchronizedOutput).should be_true
      t.feed("\eP=2s\e\\")
      t.mode?(Mode::SynchronizedOutput).should be_false
    end
  end

  describe "kitty graphics unicode placeholders" do
    it "shows virtual placements in placeholder cells" do
      t = term(10, 4)
      t.cell_pixels = {10, 20}
      px = b64(String.new(Bytes.new(20 * 40 * 3, 0x80_u8)))
      reply(t, "\e_Ga=T,U=1,f=24,s=20,v=40,i=7,c=2,r=2,q=2;#{px}\e\\").should eq ""
      t.placements.should be_empty
      t.cursor.should eq({0, 0})
      t.feed("\e[38;5;7m\u{10EEEE}\u0305\u0305\u{10EEEE}\r\n\u{10EEEE}\u030D\u{10EEEE}\e[m x")
      runs = [] of {Int32, Int32, Int32, Int32, Int32}
      t.each_view_row do |y, ref|
        t.each_placeholder(ref) { |x, n, vp, row, col| runs << {y, x, n, row, col} if vp.image.id == 7 }
      end
      runs.should eq [{0, 0, 2, 0, 0}, {1, 0, 2, 1, 0}]
      t.graphics.virtual.first.cols.should eq 2
      t.feed("\e_Ga=d,d=I,i=7\e\\")
      t.graphics.virtual.should be_empty
    end
  end

  describe "input" do
    it "turns signal keys into signals (mode 19997)" do
      t = term
      got = [] of UInt8
      t.on_signal_key { |b| got << b; b == 3_u8 }
      t.key(TermUtil::KeyEvent.new(nil, 0x63_u32, TermUtil::Mods::Control, text: "c"))
      got.should be_empty
      t.take_output
      t.feed("\e[?19997h")
      t.key(TermUtil::KeyEvent.new(nil, 0x63_u32, TermUtil::Mods::Control, text: "c")).should be_true
      got.should eq [3_u8]
      t.take_output.should be_empty
    end
  end

  describe "smooth scrolling (OSC 2254)" do
    it "answers plain and feature queries" do
      t = term
      reply(t, "\e]2254;a=q\e\\").should eq "\e]2254;a=q:n=4\e\\"
      reply(t, "\e]2254;a=q:e=d:o=h:k=3:x=1\e\\").should eq "\e]2254;a=q:e=d:o=h:k=3\e\\"
      reply(t, "\e]2254;a=q:e=s:P=0\e\\").should eq "\e]2254;a=q:e=s:P=0\e\\"
      reply(t, "\e]2254;a=q:e=z\e\\").should eq "\e]2254;a=q\e\\"
      reply(t, "\e]2254;a=q:z=1\e\\").should eq ""
      reply(t, "\e]2254;a=q:i=7\e\\").should eq "\e]2254;a=q:i=7\e\\"
    end

    it "moves cells by whole rows and keeps the rows that left" do
      t = term(history: 0)
      t.feed("a\r\nb\r\nc\r\nd\r\ne")
      t.feed("\e]2254;a=d:i=1:y=2:h=3:k=2\e\\")
      t.feed("\e]2254;a=s:i=1:d=16\e\\")
      lines(t).map(&.strip).should eq ["a", "c", "d", "", "e"]
      reply(t, "\e]2254;a=q:i=1\e\\").should eq "\e]2254;a=q:i=1:P=16:r=0:b=1:f=0\e\\"
      t.feed("\e]2254;a=s:i=1:d=-16\e\\")
      lines(t).map(&.strip).should eq ["a", "b", "c", "d", "e"]
      reply(t, "\e]2254;a=q:i=1\e\\").should eq "\e]2254;a=q:i=1:P=0:r=0:b=0:f=1\e\\"
    end

    it "keeps a pixel offset below a row" do
      t = term(history: 0)
      t.feed("a\r\nb\r\nc")
      t.feed("\e]2254;a=d:i=1\e\\\e]2254;a=s:i=1:d=8\e\\")
      lines(t).first.strip.should eq "b"
      reply(t, "\e]2254;a=q:i=1\e\\").should eq "\e]2254;a=q:i=1:P=8:r=8:b=1:f=0\e\\"
      t.feed("\e]2254;a=s:i=1:P=0\e\\")
      lines(t).first.strip.should eq "a"
      reply(t, "\e]2254;a=q:i=1\e\\").should eq "\e]2254;a=q:i=1:P=0:r=0:b=0:f=1\e\\"
    end

    it "scrolls columns of horizontal regions" do
      t = term(history: 0)
      t.feed("abcdef")
      t.feed("\e]2254;a=d:i=1:o=h:w=6:h=1:k=2\e\\\e]2254;a=s:i=1:d=16\e\\")
      t.row_text(0).rstrip.should eq "cdef"
      t.feed("\e]2254;a=s:i=1:d=-16\e\\")
      t.row_text(0).rstrip.should eq "abcdef"
    end

    it "pushes rows of a top full-width region into the history" do
      t = term(history: 100)
      t.feed("a\r\nb\r\nc\r\nd\r\ne")
      t.feed("\e]2254;a=d:i=1:h=3\e\\\e]2254;a=s:i=1:d=16\e\\")
      t.history_size.should eq 1
      lines(t).map(&.strip).should eq ["b", "c", "", "d", "e"]
      t.feed("\e]2254;a=s:i=1:d=-16\e\\")
      t.history_size.should eq 0
      lines(t).map(&.strip).should eq ["a", "b", "c", "d", "e"]
    end

    it "discards kept rows when the screen scrolls under the region" do
      t = term(history: 0)
      t.feed("a\r\nb\r\nc\r\nd\r\ne")
      t.feed("\e]2254;a=d:i=1:y=2:h=3\e\\\e]2254;a=s:i=1:d=24\e\\")
      t.feed("\e[2;4r\e[4H\n\e[r")
      reply(t, "\e]2254;a=q:i=1\e\\").should eq "\e]2254;a=q:i=1:P=24:r=0:b=0:f=0\e\\"
    end

    it "removes regions on reset and resize" do
      t = term
      t.feed("\e]2254;a=d:i=1\e\\\e]2254;a=d:i=2:y=2\e\\")
      t.smooth_regions.size.should eq 2
      t.feed("\e]2254;a=r:i=1\e\\")
      t.smooth_regions.map(&.id).should eq [2]
      t.resize(12, 6)
      t.smooth_regions.should be_empty
      t.feed("\e]2254;a=d:i=1\e\\\ec")
      t.smooth_regions.should be_empty
    end
  end
end

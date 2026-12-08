require "./spec_helper"
require "file_utils"

private alias Action = TermUtil::Terminal::DragAction

private def dnd_events(t) : Array(TermUtil::Terminal::AnyEvent)
  list = [] of TermUtil::Terminal::AnyEvent
  t.each_event { |e| list << e }
  list
end

private def sent(t) : String
  String.new(t.take_output)
end

private def osc(text : String) : String
  "\e]72;#{text}\e\\"
end

describe "drag and drop (OSC 72)" do
  it "answers queries and echoes the id" do
    t = term
    reply(t, osc("t=q")).should eq osc("t=q;")
    reply(t, osc("t=q:i=5")).should eq osc("t=q:i=5;")
  end

  it "tells only programs that take drops about drags" do
    t = term
    t.drag_over(1, 2, 10, 20, ["text/plain"], Action::Copy)
    sent(t).should eq ""
    t.feed(osc("t=a"))
    t.accepts_drops?.should be_true
    t.drag_over(1, 2, 10, 20, ["text/plain", "text/uri-list"], Action::Copy | Action::Move)
    sent(t).should eq osc("t=m:x=1:y=2:X=10:Y=20:o=3;text/plain text/uri-list")
    t.drag_over(2, 2, 18, 20, ["text/plain", "text/uri-list"], Action::Copy | Action::Move)
    sent(t).should eq osc("t=m:x=2:y=2:X=18:Y=20:o=3")
    t.drag_leave
    sent(t).should eq osc("t=m:x=-1:y=-1")
    t.feed(osc("t=A"))
    t.accepts_drops?.should be_false
  end

  it "passes the program's choice on" do
    t = term
    t.feed(osc("t=a"))
    t.drag_over(0, 0, 0, 0, ["text/plain"], Action::Copy)
    dnd_events(t)
    t.feed(osc("t=m:o=1;text/plain"))
    ev = dnd_events(t).first.as(TermUtil::Terminal::Event::DropAccept)
    ev.mimes.should eq ["text/plain"]
    ev.action.should eq Action::Copy
  end

  it "reads the drop through the host in chunks and finishes it" do
    t = term
    t.feed(osc("t=a"))
    t.drop(3, 1, 30, 10, ["text/plain"], Action::Copy)
    sent(t).should eq osc("t=M:x=3:y=1:X=30:Y=10:o=1;text/plain")
    t.feed(osc("t=r:x=1"))
    dnd_events(t).first.as(TermUtil::Terminal::Event::DropRead).mime.should eq "text/plain"
    t.take_output
    t.drop_data("hello".to_slice)
    sent(t).should eq osc("t=r:x=1:m=1;#{Base64.strict_encode("hello")}") + osc("t=r:x=1:m=0;")
    t.feed(osc("t=r:x=2"))
    sent(t).should eq osc("t=R:x=2;ENOENT")
    t.feed(osc("t=r:o=1"))
    dnd_events(t).first.as(TermUtil::Terminal::Event::DropFinish).action.should eq Action::Copy
    t.feed(osc("t=r:x=1"))
    sent(t).should eq osc("t=R:x=1;EPERM")
  end

  it "reports a failed read" do
    t = term
    t.feed(osc("t=a"))
    t.drop(0, 0, 0, 0, ["image/png"], Action::Copy)
    t.feed(osc("t=r:x=1"))
    t.take_output
    t.drop_data(nil)
    sent(t).should eq osc("t=R:x=1;EIO")
  end

  it "reads dropped files and directories for remote programs" do
    dir = File.join(Dir.tempdir, "asekii-dnd-#{Random.rand(1_000_000)}")
    Dir.mkdir_p(File.join(dir, "sub"))
    File.write(File.join(dir, "a.txt"), "data")
    File.write(File.join(dir, "sub", "b"), "bee")
    begin
      t = term
      t.feed(osc("t=a:x=1;1:not-this-machine"))
      t.drop(0, 0, 0, 0, ["text/uri-list"], Action::Copy)
      t.feed(osc("t=r:x=1"))
      t.take_output
      list = "file://#{URI.encode_path(File.join(dir, "a.txt"))}\r\nfile://#{URI.encode_path(dir)}\r\n"
      t.drop_data(list.to_slice)
      sent(t).should contain "t=r:X=1:x=1:m=1;"
      t.feed(osc("t=r:x=1:y=1"))
      sent(t).should eq osc("t=r:x=1:y=1:m=1;#{Base64.strict_encode("data")}") + osc("t=r:x=1:y=1:m=0;")
      t.feed(osc("t=r:x=1:y=2"))
      sent(t).should eq osc("t=r:x=1:y=2:X=2:m=1;#{Base64.strict_encode("a.txt\0sub")}") + osc("t=r:x=1:y=2:X=2:m=0;")
      t.feed(osc("t=r:Y=2:x=2"))
      sent(t).should eq osc("t=r:Y=2:x=2:X=3:m=1;#{Base64.strict_encode("b")}") + osc("t=r:Y=2:x=2:X=3:m=0;")
      t.feed(osc("t=r:Y=3:x=1"))
      sent(t).should eq osc("t=r:Y=3:x=1:m=1;#{Base64.strict_encode("bee")}") + osc("t=r:Y=3:x=1:m=0;")
      t.feed(osc("t=r:x=1:y=9"))
      sent(t).should eq osc("t=R:x=1:y=9;ENOENT")
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "starts a drag the program offers on a gesture" do
    t = term
    t.drag_gesture(0, 0, 0, 0).should be_false
    t.feed(osc("t=o:x=1"))
    t.drag_gesture(2, 1, 20, 10).should be_true
    sent(t).should eq osc("t=o:x=2:y=1:X=20:Y=10")
    t.feed(osc("t=o:o=3;text/plain image/png"))
    t.feed(osc("t=p:x=0;#{Base64.strict_encode("hi")}"))
    t.feed(osc("t=P:x=-1"))
    ev = dnd_events(t).first.as(TermUtil::Terminal::Event::DragStart)
    ev.mimes.should eq ["text/plain", "image/png"]
    ev.actions.should eq Action::Copy | Action::Move
    t.drag_started(true)
    sent(t).should eq osc("t=E;OK")

    t.drag_target("image/png")
    t.drag_action(Action::Move)
    t.drag_dropped
    sent(t).should eq osc("t=e:x=1:y=1") + osc("t=e:x=2:o=2") + osc("t=e:x=3")

    got = [] of Bytes?
    t.drag_request("text/plain") { |b| got << b }
    String.new(got[0].not_nil!).should eq "hi"
    t.drag_request("image/png") { |b| got << b }
    sent(t).should eq osc("t=e:x=5:y=1")
    t.feed(osc("t=e:y=1:m=1;#{Base64.strict_encode("PN")}"))
    t.feed(osc("t=e:y=1;#{Base64.strict_encode("G")}"))
    String.new(got[1].not_nil!).should eq "PNG"

    t.drag_finished(false)
    sent(t).should eq osc("t=e:x=4:y=0")
  end

  it "refuses offers outside a gesture and data before the start" do
    t = term
    t.feed(osc("t=o:x=1"))
    reply(t, osc("t=o:o=1;text/plain")).should eq osc("t=E;EPERM")
    t.drag_gesture(0, 0, 0, 0)
    t.feed(osc("t=o:o=1;text/plain"))
    reply(t, osc("t=e:y=0;aGk=")).should eq osc("t=E;EINVAL")
    t.feed(osc("t=P:x=-1"))
    dnd_events(t).should be_empty
  end

  it "fails waiting requests when the program cancels" do
    t = term
    t.feed(osc("t=o:x=1"))
    t.drag_gesture(0, 0, 0, 0)
    t.feed(osc("t=o:o=1;text/plain"))
    t.feed(osc("t=P:x=-1"))
    t.drag_started(true)
    got = [] of Bytes?
    t.drag_request("text/plain") { |b| got << b }
    t.feed(osc("t=E:y=-1"))
    got.should eq [nil]
  end

  it "forgets drops and drags on reset" do
    t = term
    t.feed(osc("t=a"))
    t.feed(osc("t=o:x=1"))
    t.feed("\ec")
    t.accepts_drops?.should be_false
    t.offers_drags?.should be_false
  end
end

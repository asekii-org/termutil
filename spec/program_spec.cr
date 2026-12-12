require "./spec_helper"

private alias T = TermUtil::Terminal

private def events(t) : Array(T::AnyEvent)
  list = [] of T::AnyEvent
  t.each_event { |e| list << e }
  list
end

private def b64(s : String) : String
  Base64.strict_encode(s)
end

private def status(t, body : String) : Nil
  t.feed("\e]7501;#{body}\e\\")
end

# Feeds a resume report for *body* signed with *t*'s token.
private def resume(t, body : String, token = t.resume_token.not_nil!) : Nil
  mac = TermUtil::SHA256.digest("#{body}:#{token}".to_slice).hexstring
  t.feed("\e]7577;#{body}:mac=#{mac}\a")
end

private def now : Int64
  Time.utc.to_unix
end

describe "SHA256" do
  it "matches the OSC 7577 test vector" do
    sum = TermUtil::SHA256.digest("pid=74877:time=1795543200:clear=1:dummy-token-replace-me".to_slice).hexstring
    sum.should eq "c30603369f98fef581a4098be889175b0c74f0641e49f8b25f4326cb38f97c93"
  end

  it "hashes the empty string" do
    TermUtil::SHA256.digest(Bytes.empty).hexstring.should eq "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
  end
end

describe "OSC 7501 program status" do
  it "stores a root record and reports it" do
    t = term
    status(t, "state=working:progress=40:app=claude:title=#{b64("Build")}")
    s = t.program_status.not_nil!
    s.state.should eq T::ProgramStatus::State::Working
    s.progress.should eq 40
    s.app.should eq "claude"
    s.title.should eq "Build"
    events(t).should eq [T::Event::StatusChanged.new("", s)]
  end

  it "keeps kind only for blocked and progress only for working or blocked" do
    t = term
    status(t, "state=done:kind=question:progress=10")
    t.program_status.not_nil!.kind.should be_nil
    t.program_status.not_nil!.progress.should be_nil
    status(t, "state=blocked:kind=permission:progress=101")
    t.program_status.not_nil!.kind.should eq T::ProgramStatus::Kind::Permission
    t.program_status.not_nil!.progress.should be_nil
  end

  it "voids reports with a bad state, id or text" do
    t = term
    status(t, "state=busy")
    status(t, "state=Working")
    status(t, "state=done:id=a//b")
    status(t, "state=done:title=@@@")
    status(t, "state=done:title=#{b64("a\nb")}")
    status(t, "id=x")
    t.program_statuses.should be_empty
  end

  it "ignores unknown keys" do
    t = term
    status(t, "state=idle:color=red")
    t.program_status.not_nil!.state.idle?.should be_true
  end

  it "inherits the app from an ancestor" do
    t = term
    status(t, "state=working:app=make")
    status(t, "state=working:id=a/b")
    t.program_app("a/b").should eq "make"
    status(t, "state=working:id=a:app=cc")
    t.program_app("a/b").should eq "cc"
  end

  it "clears a record with its subtree, all for the root" do
    t = term
    status(t, "state=working:id=a")
    status(t, "state=working:id=a/b")
    status(t, "state=working:id=ab")
    status(t, "state=clear:id=a")
    t.program_statuses.map(&.id).should eq ["ab"]
    status(t, "state=clear")
    t.program_statuses.should be_empty
  end

  it "evicts the least recently updated record past 256" do
    t = term
    257.times { |i| status(t, "state=idle:id=n#{i}") }
    t.program_statuses.size.should eq 256
    t.program_status("n0").should be_nil
  end

  it "answers the query" do
    reply(term, "\e]7501;?\e\\").should eq "\e]7501;?:states=idle,working,done,blocked,error:kinds=permission,question,auth\e\\"
  end

  it "drops working and blocked records at a prompt and on exit" do
    t = term
    status(t, "state=working:id=a")
    status(t, "state=blocked:id=b")
    status(t, "state=done:id=c")
    t.feed("\e]133;A\a")
    t.program_statuses.map(&.id).should eq ["c"]
    status(t, "state=working:id=a")
    events(t)
    t.program_exited
    t.program_statuses.map(&.id).should eq ["c"]
    events(t).last.should eq T::Event::ChildExited.new(nil)
  end

  it "dismisses done and error records" do
    t = term
    status(t, "state=done:id=a")
    status(t, "state=error:id=b")
    status(t, "state=idle:id=c")
    t.dismiss_program_statuses
    t.program_statuses.map(&.id).should eq ["c"]
  end

  it "survives DECSTR and the alternate screen, not RIS" do
    t = term
    status(t, "state=working")
    t.feed("\e[!p\e[?1049h\e[?1049l")
    t.program_status.should_not be_nil
    t.feed("\ec")
    t.program_status.should be_nil
  end
end

describe "OSC 9;4 progress" do
  it "maps to the root record" do
    t = term
    t.feed("\e]9;4;1;30\a")
    t.program_status.not_nil!.progress.should eq 30
    t.feed("\e]9;4;2\a")
    t.program_status.not_nil!.state.error?.should be_true
    t.feed("\e]9;4;0\a")
    t.program_status.should be_nil
  end

  it "stops once the program reports OSC 7501" do
    t = term
    status(t, "state=idle")
    t.feed("\e]9;4;1;30\a")
    t.program_status.not_nil!.state.idle?.should be_true
  end
end

describe "notifications" do
  it "reads OSC 9, 777 and 99" do
    t = term
    t.feed("\e]9;hello\a")
    t.feed("\e]777;notify;Title;Body\a")
    t.feed("\e]99;i=1:d=0;Hi\a\e]99;i=1:p=body;there\a")
    t.feed("\e]99;e=1;#{b64("coded")}\a")
    events(t).should eq [
      T::Event::Notification.new("", "hello"),
      T::Event::Notification.new("Title", "Body"),
      T::Event::Notification.new("Hi", "there"),
      T::Event::Notification.new("coded", ""),
    ]
  end
end

describe "OSC 7577 program resume" do
  it "is off without the option" do
    t = term
    t.resume_token.should be_nil
    t.feed("\e]7577;pid=1:time=1:clear=1:mac=#{"0" * 64}\a")
    events(t).should be_empty
  end

  it "makes a 22 character token per terminal" do
    a = term(resume: true).resume_token.not_nil!
    a.size.should eq 22
    a.should_not eq term(resume: true).resume_token
  end

  it "stores a signed report" do
    t = term(resume: true)
    resume(t, "pid=#{Process.pid}:time=#{now}:argv=#{b64("nvim")},#{b64("-S")},:cwd=#{b64("/tmp")}")
    r = t.program_resumes.first
    r.argv.should eq ["nvim", "-S", ""]
    r.cwd.should eq "/tmp"
    r.directory.should eq "/tmp"
    r.owner_dir.should eq Dir.current
    r.resumable?.should be_true
    events(t).should eq [T::Event::ResumeChanged.new(Process.pid.to_i32, "/tmp", T::ResumeReason::Report)]
    resume(t, "pid=#{Process.pid}:time=#{now}:clear=1")
    events(t).should eq [T::Event::ResumeChanged.new(Process.pid.to_i32, "/tmp", T::ResumeReason::Clear)]
    resume(t, "pid=#{Process.pid}:time=#{now}:argv=#{b64("nvim")}:cwd=#{b64("/tmp")}")
    resume(t, "pid=#{Process.pid}:time=#{now}:argv=#{b64("-x")}")
    events(t).last.should eq T::Event::ResumeChanged.new(Process.pid.to_i32, "/tmp", T::ResumeReason::Rejected)
  end

  it "ignores a wrong mac, a stale time or an older time than the last" do
    t = term(resume: true)
    argv = "argv=#{b64("vi")}"
    resume(t, "pid=#{Process.pid}:time=#{now}:#{argv}", "x" * 22)
    resume(t, "pid=#{Process.pid}:time=#{now - 120}:#{argv}")
    t.program_resumes.should be_empty
    resume(t, "pid=#{Process.pid}:time=#{now}:#{argv}")
    resume(t, "pid=#{Process.pid}:time=#{now - 5}:clear=1")
    t.program_resumes.size.should eq 1
  end

  it "rejects malformed reports, removing the owner's record" do
    t = term(resume: true)
    good = "pid=#{Process.pid}:time=#{now}:argv=#{b64("vi")}"
    {
      "argv=#{b64("./run.sh")}", "argv=#{b64("-x")}", "argv=", "argv=#{b64("vi")}:clear=1",
      "argv=#{b64("vi")}:cwd=#{b64("rel")}", "argv=#{b64("vi")}:need=env", "argv=#{b64("vi")}:argv=#{b64("vi")}",
      "argv=#{b64("a\nb")}",
    }.each do |bad|
      resume(t, good)
      t.program_resumes.size.should eq 1
      resume(t, "pid=#{Process.pid}:time=#{now}:#{bad}")
      t.program_resumes.should be_empty
    end
  end

  it "clears a record" do
    t = term(resume: true)
    resume(t, "pid=#{Process.pid}:time=#{now}:argv=#{b64("vi")}")
    resume(t, "pid=#{Process.pid}:time=#{now}:clear=1")
    t.program_resumes.should be_empty
  end

  it "rejects processes outside the leader's tree" do
    t = term(resume: true)
    t.resume_leader = Process.pid.to_i32 + 1_000_000
    resume(t, "pid=#{Process.pid}:time=#{now}:argv=#{b64("vi")}")
    t.program_resumes.should be_empty
    t.resume_leader = Process.pid.to_i32
    resume(t, "pid=#{Process.pid}:time=#{now}:argv=#{b64("vi")}")
    t.program_resumes.first.first.should be_true
  end

  it "keeps the owner's PATH" do
    t = term(resume: true)
    resume(t, "pid=#{Process.pid}:time=#{now}:argv=#{b64("vi")}")
    t.program_resumes.first.path.should eq ENV["PATH"]?
  end

  it "picks the record of the owner that started the others, else the newest" do
    t = term(resume: true)
    t.program_resume.should be_nil
    child = Process.new("sleep", ["10"])
    resume(t, "pid=#{Process.pid}:time=#{now - 2}:argv=#{b64("outer")}")
    resume(t, "pid=#{child.pid}:time=#{now}:argv=#{b64("inner")}")
    t.program_resume.not_nil!.argv.should eq ["outer"]
    resume(t, "pid=#{Process.pid}:time=#{now}:clear=1")
    t.program_resume.not_nil!.argv.should eq ["inner"]
  ensure
    child.try &.terminate
    child.try &.wait
  end

  it "rejects owners on another controlling terminal than the leader's" do
    t = term(resume: true)
    t.resume_leader = Process.pid.to_i32
    child = Process.new("setsid", ["sleep", "10"])
    sleep 50.milliseconds
    resume(t, "pid=#{child.pid}:time=#{now}:argv=#{b64("sleep")}")
    own = File.read("/proc/self/stat").split(") ")[1].split(' ')[4]
    if own == "0"
      t.program_resumes.size.should eq 1
    else
      t.program_resumes.should be_empty
    end
  ensure
    child.try &.terminate
    child.try &.wait
  end

  it "keeps the record of an owner that exited within the grace" do
    t = term(resume: true)
    t.resume_grace = 1.hour
    process = Process.new("sleep", ["10"])
    resume(t, "pid=#{process.pid}:time=#{now}:argv=#{b64("sleep")}")
    process.terminate
    process.wait
    events(t)
    t.program_resumes.size.should eq 1
  end

  it "drops records of owners that are gone, not on RIS" do
    t = term(resume: true)
    t.resume_grace = 0.seconds
    process = Process.new("sleep", ["10"])
    resume(t, "pid=#{process.pid}:time=#{now}:argv=#{b64("sleep")}")
    t.feed("\ec")
    t.program_resumes.size.should eq 1
    process.terminate
    process.wait
    events(t)
    t.program_resumes.should be_empty
    events(t).should eq [T::Event::ResumeChanged.new(process.pid.to_i32, Dir.current, T::ResumeReason::OwnerExited)]
  end
end

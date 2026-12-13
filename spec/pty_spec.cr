require "./spec_helper"

describe TermUtil::PTY do
  it "runs a program at the given size and reaps it" do
    pty = TermUtil::PTY.new.spawn(["sh", "-c", "stty size; printf '\\033[1mok'; exit 3"], cols: 33, rows: 7)
    t = term(40, 5)
    buf = Bytes.new(1024)
    while (n = pty.read(buf)) > 0
      t.feed(buf[0, n])
    end
    pty.wait.try(&.exit_code).should eq 3
    t.row_text(0).should eq "7 33"
    t.row_text(1).should eq "ok"
    t.cell(0, 1).attr.bold?.should be_true
    pty.close
  end

  it "lets another PTY take over a line it keeps across exec" do
    pty = TermUtil::PTY.new.spawn(["sh", "-c", "read line; echo got:$line; exit 4"])
    fd = pty.keep_across_exec
    (LibC.fcntl(fd, LibC::F_GETFD) & LibC::FD_CLOEXEC).should eq 0
    pty.keep_across_exec(false)
    (LibC.fcntl(fd, LibC::F_GETFD) & LibC::FD_CLOEXEC).should_not eq 0
    pty.keep_across_exec
    other = TermUtil::PTY.adopt(fd, pty.pid)
    (LibC.fcntl(fd, LibC::F_GETFD) & LibC::FD_CLOEXEC).should_not eq 0
    other.fd.should eq fd
    other.write("abc\r".to_slice)
    t = term(40, 5)
    buf = Bytes.new(1024)
    while (n = other.read(buf)) > 0
      t.feed(buf[0, n])
    end
    other.wait.try(&.exit_code).should eq 4
    (0...5).map { |y| t.row_text(y) }.should contain("got:abc")
    other.close
  end

  it "takes over the resume token, records and statuses of an earlier terminal" do
    t = TermUtil::Terminal.new(20, 5, TermUtil::Terminal::Options.new(resume: true))
    record = TermUtil::Terminal::ProgramResume.new(Process.pid.to_i32, Time.utc.to_unix, ["vim", "a"])
    t.take_over_resumes("tok", [record])
    t.resume_token.should eq "tok"
    t.program_resumes.map(&.argv).should eq [["vim", "a"]]
    status = TermUtil::Terminal::ProgramStatus.new("", :working, progress: 40)
    t.take_over_statuses([status])
    t.program_status.try(&.progress).should eq 40
  end

  it "passes input to the program" do
    pty = TermUtil::PTY.new.spawn(["sh", "-c", "read line; echo got:$line"])
    pty.write("abc\r".to_slice)
    t = term(40, 5)
    buf = Bytes.new(1024)
    while (n = pty.read(buf)) > 0
      t.feed(buf[0, n])
    end
    pty.wait
    (0...5).map { |y| t.row_text(y) }.should contain("got:abc")
  end

  it "reports the foreground process, its command line and directory" do
    dir = File.realpath(Dir.tempdir)
    pty = TermUtil::PTY.new.spawn(["sleep", "5"], dir: dir)
    pid = nil
    50.times do
      break if (pid = pty.foreground_pid) && pty.foreground_argv == ["sleep", "5"]
      sleep 20.milliseconds
    end
    pid.should_not be_nil
    pty.foreground_argv.should eq ["sleep", "5"]
    pty.foreground_cwd.should eq dir
    TermUtil::PTY.process_argv(Int32::MAX).should be_nil
    TermUtil::PTY.process_cwd(Int32::MAX).should be_nil
    pty.close
    pty.foreground_pid.should be_nil
  end
end

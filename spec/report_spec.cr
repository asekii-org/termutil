require "./spec_helper"
require "../src/termutil/report"

private alias T = TermUtil::Terminal
private alias Report = TermUtil::Report

private UUID = "015d1c2a-1111-2222-3333-444455556666"

private def resumable : T
  t = T.new(80, 24, T::Options.new(resume: true))
  t.resume_rules = T::ResumeRules.builtin
  t
end

describe TermUtil::Report do
  it "builds status reports the terminal reads back" do
    t = T.new(80, 24)
    t.feed(Report.status(:working, progress: 40, app: "codex", title: "Fix bug", message: "running tests"))
    s = t.program_status.not_nil!
    {s.state, s.progress, s.app, s.title, s.message}.should eq({T::ProgramStatus::State::Working, 40, "codex", "Fix bug", "running tests"})
    t.feed(Report.status(:blocked, kind: :permission, id: "build/test"))
    t.program_status("build/test").not_nil!.kind.should eq T::ProgramStatus::Kind::Permission
    t.program_app("build/test").should eq "codex"
    t.feed(Report.clear_status("build"))
    t.program_status("build/test").should be_nil
    t.feed(Report.clear_status)
    t.program_statuses.should be_empty
  end

  it "refuses reports the terminal would drop" do
    expect_raises(ArgumentError) { Report.status(:working, app: "has space") }
    expect_raises(ArgumentError) { Report.status(:working, id: "a//b") }
    expect_raises(ArgumentError) { Report.status(:done, kind: :question) }
    expect_raises(ArgumentError) { Report.status(:done, progress: 10) }
    expect_raises(ArgumentError) { Report.status(:working, progress: 101) }
    expect_raises(ArgumentError) { Report.status(:working, title: "a\nb") }
    expect_raises(ArgumentError) { Report.status(:working, message: "x" * 2049) }
  end

  it "signs resume reports the terminal accepts" do
    t = resumable
    token = t.resume_token.not_nil!
    t.feed(Report.resume(["codex", "resume", UUID], token, cwd: "/tmp"))
    record = t.program_resumes.first
    {record.pid, record.argv, record.cwd}.should eq({Process.pid.to_i32, ["codex", "resume", UUID], "/tmp"})
    t.feed(Report.clear_resume(token))
    t.program_resumes.should be_empty
  end

  it "is ignored with the wrong token" do
    t = resumable
    t.feed(Report.resume(["codex", "resume", UUID], "wrong"))
    t.program_resumes.should be_empty
  end

  it "refuses resume commands the terminal would reject" do
    expect_raises(ArgumentError) { Report.resume([] of String, "t") }
    expect_raises(ArgumentError) { Report.resume(["-x"], "t") }
    expect_raises(ArgumentError) { Report.resume(["bin/codex"], "t") }
    expect_raises(ArgumentError) { Report.resume(["codex"], "t", cwd: "rel") }
  end

  it "reads the token from the environment" do
    old = ENV["OSC7577_TOKEN"]?
    begin
      ENV["OSC7577_TOKEN"] = "abc"
      Report.token.should eq "abc"
      ENV["OSC7577_TOKEN"] = ""
      Report.token.should be_nil
    ensure
      old ? (ENV["OSC7577_TOKEN"] = old) : ENV.delete("OSC7577_TOKEN")
    end
  end
end

describe "ResumeRules#command" do
  rules = T::ResumeRules.builtin

  it "fills the rule's matchers with the session id" do
    rules.command("claude", UUID).should eq ["claude", "--resume", UUID]
    rules.command("codex", UUID).should eq ["codex", "resume", UUID]
    rules.command("opencode", "ses_abc123").should eq ["opencode", "--session", "ses_abc123"]
  end

  it "is nil for an unknown rule or an id the matcher refuses" do
    rules.command("nope", UUID).should be_nil
    rules.command("claude", "not-a-uuid").should be_nil
  end

  it "builds commands the rules trust" do
    argv = rules.command("gemini", UUID).not_nil!
    rules.check(argv, ["gemini"], nil, "bash").argv.should eq argv
  end
end

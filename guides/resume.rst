Resuming programs
=================

A host that restores its windows after a restart can start the programs
that ran in them again: a coding agent in the conversation it had open,
a monitor on its own. termutil collects what is needed for that and
decides what is safe to run. Programs report how to resume them with
OSC 7577; ``Terminal::ResumeRules`` checks each report and rebuilds the
command from a rule, so a program can never make the host run a command
of its choosing.

.. code-block:: crystal

   require "termutil"
   alias RR = TermUtil::Terminal::ResumeRules

   id = "015d8f2e-6a7b-4c1d-9e0f-123456789abc"
   verdict = RR.builtin.check(["claude", "--resume", id], ["claude", "--model", "opus"], "/home/ana/src")
   verdict.trusted?  # => true
   verdict.argv  # => ["claude", "--resume", "015d8f2e-6a7b-4c1d-9e0f-123456789abc", "--model", "opus"]

Collecting records
------------------

Resume reports are accepted only by a terminal made with
``Options.new(resume: true)``. Such a terminal has a
``Terminal#resume_token``; put it in the environment of the first
process as ``OSC7577_TOKEN`` and nowhere else. A program signs its
report with the token, so other programs cannot report for it.

.. code-block:: crystal

   term = TermUtil::Terminal.new(80, 24, TermUtil::Terminal::Options.new(resume: true))
   term.resume_token.nil?  # => false
   TermUtil::Terminal.new(80, 24).resume_token  # => nil

Each accepted report becomes a ``Terminal::ProgramResume`` record and
sends ``Event::ResumeChanged(pid, cwd, reason)``; ``reason`` is a
``ResumeReason``: ``Report``, ``Clear`` (the program withdrew its
record), ``Rejected`` (a refused report removed it) or ``OwnerExited``.
``Terminal#program_resumes`` lists the records of programs still
running. Read it before closing the processes: a record outlives its
program only by ``Terminal#resume_grace`` (two seconds).

A record holds:

- ``argv``: the command line as reported. It is never run as is.
- ``cwd``, the directory reported, and ``owner_dir``, the program's own
  directory when it reported; ``#directory`` is the first of them that
  is set.
- ``launch``: the command line the program was started with, and
  ``parent``: the name of the process that started it. Both are nil
  when unknown.
- ``first``: whether the program was the terminal's first process.
- ``tried``: whether a resume was tried already.
- ``#resumable?``: false when the reported ``cwd`` no longer exists.

Checking a record
-----------------

``Terminal#resume_verdict(record)`` checks a record against
``Terminal#resume_rules`` and returns a ``ResumeVerdict``: ``trusted?``,
``argv`` (the command to run, nil when untrusted), ``rule`` (the rule's
name) and ``reason`` (an ``UntrustedReason`` when untrusted). Until
``resume_rules=`` is set, every verdict is ``ConfigIncomplete``; that
way a host whose configuration has not loaded yet runs nothing.

.. code-block:: crystal

   record = TermUtil::Terminal::ProgramResume.new(pid: 4242, time: 0_i64,
     argv: ["claude", "--resume", id], cwd: "/home/ana/src", first: true,
     launch: ["claude"], parent: "bash")
   term.resume_verdict(record).reason
   # => TermUtil::Terminal::UntrustedReason::ConfigIncomplete
   term.resume_rules = RR.builtin
   term.resume_verdict(record).argv  # => ["claude", "--resume", "015d8f2e-6a7b-4c1d-9e0f-123456789abc"]
   term.resume_verdict(record.copy_with(tried: true)).reason
   # => TermUtil::Terminal::UntrustedReason::AlreadyTried

Run ``verdict.argv`` in ``record.directory``, never the reported argv.
Mark the record as tried, so a program that fails at start is not
started again and again.

Untrusted reasons
-----------------

``UntrustedReason`` names what failed:

- ``NoRule``: no rule matches the reported command.
- ``ProgramDiffers``: the program started is not the one the rule names.
- ``Wrapped``: something other than the shell, the program itself or one
  of ``ResumeRules#wrappers`` started the program. A record's ``parent``
  is ``ResumeRules.process_name`` of the parent's command line (the
  script a ``node`` or ``python3`` runs), else its ``comm``.
  ``ResumeRules.new(rules, wrappers: ["bili"])`` trusts a wrapper that
  only sets up the environment; the resumed program starts from the
  shell without it.
- ``FlagNotListed``, ``FlagValue``: the program was started with a flag
  the rule does not list or refuses, or with a wrong flag value.
- ``WordExcepted``: the program was started for a subcommand the rule
  excepts.
- ``FlagsDiffer``: the report carries words past the rule's command.
- ``ExtraArgument``: the foreground command line has words past its
  rule.
- ``DirNotAllowed``: the directory is outside the rule's directories.
- ``LaunchUnreadable``: the start command line could not be read.
- ``ConfigIncomplete``, ``AlreadyTried``, ``Root`` (the terminal runs as
  root) and ``UnsupportedShell``.

.. code-block:: crystal

   rules = RR.builtin
   rules.check(["claude", "--resume", id], ["claude"], "/home/ana/src", parent: "python3").reason
   # => TermUtil::Terminal::UntrustedReason::Wrapped
   rules.check(["claude", "--resume", id], ["claude", "-p"], "/home/ana/src").reason
   # => TermUtil::Terminal::UntrustedReason::FlagNotListed
   rules.check(["claude", "--resume", id], nil, "/home/ana/src").reason
   # => TermUtil::Terminal::UntrustedReason::LaunchUnreadable
   rules.check(["vim", "notes.txt"], ["vim"], "/tmp").reason
   # => TermUtil::Terminal::UntrustedReason::NoRule

Built-in rules
--------------

``ResumeRules.builtin`` covers claude, codex, copilot, crush, gemini,
opencode and pi. ``ResumeRules.builtin_rules`` returns them as an array,
in name order, to start a set of your own from.

.. code-block:: crystal

   RR.builtin_rules.map(&.name)
   # => ["claude", "codex", "copilot", "crush", "gemini", "opencode", "pi"]

Writing rules
-------------

A ``ResumeRules::Rule`` has a name and a *command*: a list of words. Its
first word names the program (a bare name, an absolute path or a list
of them). The other words are literal strings, lists of allowed
strings, or a ``Match`` of a kind:

- ``Matcher::Uuid``: a UUID (8-4-4-4-12 hex digits).
- ``Matcher::Id``: 1 to 128 letters, digits and underscores.
- ``Matcher::Name``: 1 to 128 characters with no spaces, slashes or
  control characters, not starting with ``-``.
- ``Matcher::Under``: an absolute path inside the match's *dir*.
- ``Matcher::Any``: any word not starting with ``-``; detect rules only.

A ``Match`` may require a *prefix*. Build the command with
``of ResumeRules::Word``, since Crystal cannot infer the mixed array.

*flags* lists the flags the program may have been started with and
what happens to each: ``FlagAction::Keep`` carries it over to the new
command, ``Drop`` leaves it out, and ``Refuse`` rejects the record.
``FlagValues`` says what follows a flag: ``None``, ``One`` (the next
argument, even when it starts with ``-``), ``Optional`` (the next unless
it starts with ``-``) or ``Many``. Without *flags* the program must
have been started with none.

*dir* restricts the directories a program may resume in; *except* lists
subcommands never resumed.

.. code-block:: crystal

   rules = RR.new
   rules << RR::Rule.new("notes", ["notes", RR::Match.new(RR::Matcher::Id)] of RR::Word,
     flags: {
       "--dark" => RR::Flag.new(RR::FlagAction::Keep),
       "--log"  => RR::Flag.new(RR::FlagAction::Drop, RR::FlagValues::One),
     },
     dir: ["/home/ana"])
   rules.check(["notes", "day_1"], ["notes", "--log", "x.log", "--dark"], "/home/ana/notes").argv
   # => ["notes", "day_1", "--dark"]
   rules.check(["notes", "day_1"], ["notes"], "/etc").reason
   # => TermUtil::Terminal::UntrustedReason::DirNotAllowed

``ResumeRules#<<`` replaces a rule of the same name; ``#[]?(name)``
looks one up. ``#command(name, id)`` returns the command the rule *name*
rebuilds for session *id* (nil when the rule detects, is unknown or its
matcher rejects *id*):

.. code-block:: crystal

   RR.builtin.command("codex", "0199a2b3-4c5d-7e8f-9012-3456789abcde")
   # => ["codex", "resume", "0199a2b3-4c5d-7e8f-9012-3456789abcde"]

Reporting
---------

A program, or a hook running beneath it, reports with
``TermUtil::Report`` (``require "termutil/report"``, no other part of
termutil needed). Each method returns the sequence to write to the
program's terminal:

.. code-block:: crystal

   token = TermUtil::Report.token  # OSC7577_TOKEN, nil outside a terminal that accepts reports
   argv = ["codex", "resume", session]
   STDOUT << TermUtil::Report.resume(argv, token, pid: agent_pid, cwd: Dir.current) if token
   STDOUT << TermUtil::Report.clear_resume(token, pid: agent_pid) if token

``pid`` is the process the record names (the program, not the hook);
``time`` defaults to now. ``Report.status`` and ``Report.clear_status``
write OSC 7501 (see `Events <events.rst>`_).

Detected programs
-----------------

Programs that do not report themselves can still come back. A rule made
with ``detect: true`` matches the foreground command line, word for
word; ``ResumeRules#detect(argv, dir)`` and
``Terminal#detect_verdict(argv, dir)`` check it. *run* replaces the
command a detected program is started with.

.. code-block:: crystal

   rules << RR::Rule.new("top", ["top"] of RR::Word, detect: true)
   rules << RR::Rule.new("watch", ["watch", RR::Match.new(RR::Matcher::Any)] of RR::Word,
     detect: true, run: ["watch", "date"])
   rules.detect(["top"], nil).argv  # => ["top"]
   rules.detect(["watch", "uptime"], nil).argv  # => ["watch", "date"]

Take the foreground command line from ``PTY#foreground_argv`` and its
directory from ``PTY#foreground_cwd``.

Gotchas
-------

- Never run ``record.argv``: run the verdict's ``argv``, which the rule
  rebuilt.
- Records of programs that exited go after ``resume_grace``; read
  ``program_resumes`` before you close the PTYs.
- A terminal running as root trusts no record.

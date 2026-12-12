class TermUtil::Terminal
  # Why a program is not started again in a restored pane.
  enum UntrustedReason
    # No rule names the program, or its words don't match the rule's command.
    NoRule
    # The rule names a different program than the one that reported.
    ProgramDiffers
    # The program was started by something other than the shell, itself or
    # one of `ResumeRules#wrappers`.
    Wrapped
    # The program was started with a flag the rule doesn't list, or refuses.
    FlagNotListed
    # A flag was given a value it doesn't take, or lacks one it needs.
    FlagValue
    # The program was started for a subcommand the rule excepts.
    WordExcepted
    # The program was started with flags, or reports words past its rule.
    FlagsDiffer
    # The foreground command line has words past its rule.
    ExtraArgument
    # The working directory is outside the rule's directories.
    DirNotAllowed
    # The program's launch command line could not be read.
    LaunchUnreadable
    # No configuration load has completed yet.
    ConfigIncomplete
    # The record was already tried once.
    AlreadyTried
    # The terminal runs as root.
    Root
    # The user's shell is not one a resume can type its command at.
    UnsupportedShell
    # The directory the program reported is gone.
    DirMissing
    # No executable file runs the program: the reported path, or the name
    # looked up in the program's `PATH`.
    ProgramNotFound
    # The program's executable lies in the directory it ran in.
    ProgramInDir
  end

  # The outcome of checking a program against `ResumeRules`: the command
  # to run, rebuilt from the rule, or the reason there is none.
  record ResumeVerdict, argv : Array(String)?, rule : String? = nil, reason : UntrustedReason? = nil do
    # Returns `true` when the program may be started again.
    def trusted? : Bool
      !argv.nil?
    end
  end

  # Trust rules deciding which programs come back in a restored pane, and
  # with which command line.
  #
  # A program comes back when it reported itself with OSC 7577 and a rule
  # names it, or when a `detect` rule matches its foreground command line.
  # The command is always rebuilt from the rule: words come from the
  # rule's matchers, flags only from the rule's flag table.
  #
  # ```
  # rules = TermUtil::Terminal::ResumeRules.builtin
  # rules.check(record).argv # => ["claude", "--resume", "015d…", "--model", "opus"]
  # ```
  class ResumeRules
    # What a `Match` accepts.
    enum Matcher
      # A UUID: 8-4-4-4-12 hexadecimal digits.
      Uuid
      # 1 to 128 letters, digits or underscores.
      Id
      # 1 to 128 characters without spaces, slashes or control characters,
      # not starting with `-`.
      Name
      # An absolute path inside a directory.
      Under
      # Any word not starting with `-`; only in `detect` rules.
      Any
    end

    # A command word accepted by kind: *prefix* must come first, and
    # *dir* is the directory of `Matcher::Under`.
    record Match, kind : Matcher, prefix : String = "", dir : String? = nil

    # A word of a rule's command: a literal, one of several literals, or a
    # `Match`.
    alias Word = String | Array(String) | Match

    # What happens to a flag found on the launch command line.
    enum FlagAction
      # The flag and its values come back.
      Keep
      # The flag and its values are left out.
      Drop
      # The program is not started again.
      Refuse
    end

    # How many values a flag takes.
    enum FlagValues
      # None.
      None
      # The next argument, even one starting with `-`.
      One
      # The next argument unless it starts with `-`.
      Optional
      # Every following argument up to one starting with `-`.
      Many
    end

    # A flag's action and arity.
    record Flag, action : FlagAction, values : FlagValues = FlagValues::None

    # A trust rule named *name*.
    #
    # The first word of *command* names the program: a name, an absolute
    # path or a list of names. *flags* lists the flags the program may be
    # launched with; without it the program must be launched with none.
    # *dir* restricts the working directory, *except* lists subcommands
    # that are never resumed, *detect* matches the foreground command line
    # instead of a report, and *run* replaces the command of a detected
    # program.
    record Rule,
      name : String,
      command : Array(Word),
      flags : Hash(String, Flag)? = nil,
      dir : Array(String)? = nil,
      except : Array(String) = [] of String,
      detect : Bool = false,
      run : Array(String)? = nil

    # Programs that run a script named by their first argument.
    private INTERPRETERS = {"node", "nodejs", "bun", "deno", "python", "python3", "ruby", "perl"}
    # Programs that count as the shell a program was started from.
    private SHELLS = {"sh", "bash", "zsh", "dash", "ksh", "mksh", "fish", "nu", "elvish", "xonsh", "tcsh", "csh", "ion"}

    private UUID = /\A[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\z/
    private ID   = /\A[A-Za-z0-9_]{1,128}\z/
    private NAME = /\A[^\s\/\-\x00-\x1f\x7f][^\s\/\x00-\x1f\x7f]{0,127}\z/

    # The built-in rules, compact: a command, then flag specs by action.
    # A flag ending in `=` takes one value, `?` an optional one and `*`
    # many; `|` separates the subcommands of `except`.
    private BUILTIN = {
      {"claude", {"claude", "--resume", :uuid},
       "--model= --permission-mode= --dangerously-skip-permissions --allow-dangerously-skip-permissions " \
       "--add-dir* --agent= --agents= --allowedTools* --allowed-tools* --disallowedTools* --disallowed-tools* " \
       "--tools* --append-system-prompt= --system-prompt= --append-system-prompt-file= --system-prompt-file= " \
       "--settings= --setting-sources= --mcp-config* --strict-mcp-config --effort= --fallback-model= --ide " \
       "--chrome --no-chrome --verbose -d? --debug? --debug-file= --betas* --plugin-dir= --disable-slash-commands " \
       "--permission-prompt-tool= --file* --brief --bare --safe-mode --restricted --ax-screen-reader --tmux " \
       "--exclude-dynamic-system-prompt-sections --forward-subagent-text --include-hook-events -n= --name=",
       "-c --continue -r? --resume? --session-id= --fork-session --from-pr? --teleport? --remote-control? " \
       "-w? --worktree? --cloud? --desktop --bg --no-session-persistence",
       "-p --print --output-format= --input-format= --include-partial-messages --replay-user-messages " \
       "--json-schema= --max-turns= --max-budget-usd=",
       "mcp|ultrareview|attach|agents|config|doctor|update|install|setup-token|plugin|migrate-installer"},
      {"codex", {"codex", "resume", :uuid}, nil, nil, nil, nil},
      {"copilot", {"copilot", "--resume", :uuid},
       "--model= --allow-all-tools --allow-tool* --deny-tool* --add-dir* --allow-all-paths --banner --no-color " \
       "--log-level= --log-dir= --disable-mcp-server= --additional-mcp-config= --agent= --screen-reader " \
       "--no-custom-instructions --stream= --enable-all-github-mcp-tools --disable-builtin-mcps --no-auto-update",
       "--continue --resume?",
       "-p= --prompt= --silent -s --share? --share-gist",
       "init|workflow|help|version|update|login|logout"},
      {"crush", {"crush", "--session", :uuid},
       "-c= --cwd= -d --debug -y --yolo -D= --data-dir=",
       "-s= --session= -C --continue",
       "-h --help -v --version -q --quiet",
       "run|server|logs|schema|dirs|update-providers|projects|login"},
      {"gemini", {"gemini", "--resume", :uuid},
       "-m= --model= -y --yolo -s --sandbox --sandbox-image= -d --debug -a --all-files --approval-mode= " \
       "--include-directories* -e* --extensions* --show-memory-usage --telemetry --telemetry-target= " \
       "--telemetry-otlp-endpoint= --telemetry-log-prompts --checkpointing -c --screen-reader",
       "-r? --resume? -i= --prompt-interactive= -l --list-sessions --delete-session=",
       "-p= --prompt= -o= --output-format=",
       "mcp|extensions"},
      {"opencode", {"opencode", "--session", :id}, nil, nil, nil, nil},
      {"pi", {"pi", "--session", :uuid}, nil, nil, nil, nil},
    }

    # Returns the rules, keyed by name.
    getter rules : Hash(String, Rule)

    # Returns the names of programs trusted to start a rule's program, as
    # a shell is: a wrapper (`bili claude`) that sets up its environment.
    # The resumed program then starts from the shell, without the wrapper.
    getter wrappers : Set(String)

    # Creates a rule set of *rules*, trusting the parents named in
    # *wrappers* as shells.
    def initialize(rules : Enumerable(Rule) = [] of Rule, wrappers : Enumerable(String) = [] of String)
      @rules = {} of String => Rule
      rules.each { |r| @rules[r.name] = r }
      @wrappers = wrappers.to_set
    end

    # Returns the name a process with command line *argv* goes by: the
    # script an interpreter (`node`, `python3`, …) runs, else the program,
    # without its directory or a login shell's `-`; nil for an empty one.
    def self.process_name(argv : Array(String)) : String?
      program = argv.first?.try(&.lchop('-')) || return
      program = argv[1] if argv.size > 1 && INTERPRETERS.includes?(File.basename(program)) && !argv[1].starts_with?('-')
      File.basename(program).presence
    end

    # Returns the built-in rules for claude, codex, copilot, crush, gemini,
    # opencode and pi.
    def self.builtin : ResumeRules
      new(builtin_rules)
    end

    # Returns the built-in rules as a list, in name order.
    def self.builtin_rules : Array(Rule)
      BUILTIN.to_a.map do |(name, words, keep, drop, refuse, except)|
        command = words.map { |w| w.is_a?(Symbol) ? Match.new(w == :uuid ? Matcher::Uuid : Matcher::Id).as(Word) : w.as(Word) }.to_a
        flags = nil
        if keep || drop || refuse
          flags = {} of String => Flag
          {keep => FlagAction::Keep, drop => FlagAction::Drop, refuse => FlagAction::Refuse}.each do |spec, action|
            spec.try &.split.each { |f| add_flag(flags, f, action) }
          end
        end
        Rule.new(name, command, flags, except: except.try(&.split('|')) || [] of String)
      end
    end

    private def self.add_flag(flags : Hash(String, Flag), spec : String, action : FlagAction) : Nil
      values = case spec[-1]
               when '=' then FlagValues::One
               when '?' then FlagValues::Optional
               when '*' then FlagValues::Many
               else          FlagValues::None
               end
      flags[values.none? ? spec : spec[0...-1]] = Flag.new(action, values)
    end

    # Adds *rule*, replacing one of the same name.
    def <<(rule : Rule) : self
      @rules[rule.name] = rule
      self
    end

    # Returns the number of rules.
    def size : Int32
      @rules.size
    end

    # Returns the rule named *name*, or `nil`.
    def []?(name : String) : Rule?
      @rules[name]?
    end

    # Returns the command a program reports (OSC 7577, `Report.resume`) to
    # come back as session *id* under rule *name*: the rule's words, *id*
    # for each matcher. Nil when no such rule reports (`detect` rules
    # don't), or *id* doesn't fit a matcher.
    #
    # ```
    # rules = TermUtil::Terminal::ResumeRules.builtin
    # rules.command("codex", "015d1c2a-1111-2222-3333-444455556666")
    # # => ["codex", "resume", "015d1c2a-1111-2222-3333-444455556666"]
    # ```
    def command(name : String, id : String) : Array(String)?
      rule = @rules[name]? || return
      return if rule.detect
      rule.command.map do |word|
        case word
        in String        then word
        in Array(String) then word.first? || return
        in Match         then match?(word, id, nil, false) ? id : return
        end
      end
    end

    # Checks the program of *record*: its report must match a rule, it must
    # have been started from the shell (or be the terminal's first
    # process, `ProgramResume#first`), in an allowed directory, with flags
    # the rule lists.
    def check(record : ProgramResume) : ResumeVerdict
      # The first process's parent is the terminal itself, never a wrapper.
      check(record.argv, record.launch, record.directory, record.first ? nil : record.parent)
    end

    # Checks a program that reported *argv*, was launched as *launch* (its
    # original command line) by a process named *parent*, and ran in *dir*.
    # *launch* or *parent* of `nil` means unknown.
    def check(argv : Array(String), launch : Array(String)?, dir : String?, parent : String? = nil) : ResumeVerdict
      program, words = split_program(argv)
      return ResumeVerdict.new(nil, reason: UntrustedReason::NoRule) unless program
      @rules.each_value do |rule|
        next if rule.detect
        name = program_name(rule, program) || next
        matched = match_words(rule, words, dir, detect: false) || next
        if reason = refusal(rule, program, words, launch, dir, parent)
          return ResumeVerdict.new(nil, rule.name, reason)
        end
        kept = [] of String
        if launch && rule.flags
          flags(rule, split_program(launch)[1], kept, nil)
        end
        return ResumeVerdict.new([name] + matched + kept, rule.name)
      end
      ResumeVerdict.new(nil, reason: UntrustedReason::NoRule)
    end

    private def refusal(rule : Rule, program : String, words : Array(String), launch : Array(String)?,
                        dir : String?, parent : String?) : UntrustedReason?
      return UntrustedReason::FlagsDiffer if words.size > rule.command.size - 1
      if reason = wrapped(program, parent) || outside(rule, dir)
        return reason
      end
      return nil unless rule.flags
      launch || return UntrustedReason::LaunchUnreadable
      launched = split_program(launch)[0]
      return UntrustedReason::ProgramDiffers unless launched && File.basename(launched) == File.basename(program)
      flags(rule, split_program(launch)[1], [] of String, nil)
    end

    # Checks the foreground command line *argv*, run in *dir*, against the
    # `detect` rules: it must match a rule word for word, with only listed
    # flags.
    def detect(argv : Array(String), dir : String?) : ResumeVerdict
      program, words = split_program(argv)
      return ResumeVerdict.new(nil, reason: UntrustedReason::NoRule) unless program
      words = words.reject(&.empty?)
      reason = UntrustedReason::NoRule
      @rules.each_value do |rule|
        next unless rule.detect
        name = program_name(rule, program)
        next unless name
        plain = [] of String
        kept = [] of String
        if r = flags(rule, words, kept, plain)
          reason = r
          next
        end
        wanted = rule.command.size - 1
        if plain.size > wanted
          reason = UntrustedReason::ExtraArgument
          next
        end
        matched = plain.size == wanted ? match_words(rule, plain, dir, detect: true) : nil
        unless matched
          reason = UntrustedReason::NoRule
          next
        end
        if r = outside(rule, dir)
          return ResumeVerdict.new(nil, rule.name, r)
        end
        return ResumeVerdict.new(rule.run || [name] + matched + kept, rule.name)
      end
      ResumeVerdict.new(nil, reason: reason)
    end

    # Splits *argv* into its program, skipping an interpreter, and the rest.
    private def split_program(argv : Array(String)) : {String?, Array(String)}
      return {nil, [] of String} if argv.empty?
      if argv.size > 1 && INTERPRETERS.includes?(File.basename(argv[0]))
        return {argv[1], argv[2..]}
      end
      {argv[0], argv[1..]}
    end

    # Returns the name *rule* runs its program by when *program* is it.
    private def program_name(rule : Rule, program : String) : String?
      base = File.basename(program)
      case first = rule.command.first?
      when String
        if first.starts_with?('/')
          first if program == first
        else
          first if base == first || File.basename(base, File.extname(base)) == first
        end
      when Array(String)
        base if first.includes?(base)
      end
    end

    # Returns the words of *words* matching *rule*'s command after its
    # program, or `nil`.
    private def match_words(rule : Rule, words : Array(String), dir : String?, detect : Bool) : Array(String)?
      pattern = rule.command[1..]
      return nil if words.size < pattern.size
      matched = Array(String).new(pattern.size)
      pattern.each_with_index do |word, i|
        w = words[i]
        ok = case word
             in String        then w == word
             in Array(String) then word.includes?(w)
             in Match         then match?(word, w, dir, detect)
             end
        return nil unless ok
        matched << w
      end
      matched
    end

    private def match?(m : Match, word : String, dir : String?, detect : Bool) : Bool
      return false unless word.starts_with?(m.prefix)
      rest = word[m.prefix.size..]
      case m.kind
      in .uuid? then UUID.matches?(rest)
      in .id?   then ID.matches?(rest)
      in .name? then NAME.matches?(rest)
      in .any?  then detect && !word.starts_with?('-') && !word.empty?
      in .under?
        base = m.dir || return false
        path = rest
        path = File.join(dir, path) if detect && dir && !path.starts_with?('/')
        inside?(path, File.expand_path(base, home: true))
      end
    end

    # Returns `true` when *path* is absolute, has no `..` and lies inside
    # *dir*, before and after resolving links.
    private def inside?(path : String, dir : String) : Bool
      return false unless path.starts_with?('/') && !Path.new(path).parts.includes?("..")
      return false unless under?(path, dir)
      real = File.realpath(path) rescue return File.exists?(path) ? false : true
      under?(real, File.realpath(dir)) rescue false
    end

    private def under?(path : String, dir : String) : Bool
      dir = dir.rchop('/')
      path.starts_with?(dir + "/")
    end

    # Returns `Wrapped` when *parent* is neither a shell, *program* nor
    # one of `#wrappers`.
    private def wrapped(program : String, parent : String?) : UntrustedReason?
      return nil unless parent
      return nil if SHELLS.includes?(parent) || parent == File.basename(program) || @wrappers.includes?(parent)
      UntrustedReason::Wrapped
    end

    private def outside(rule : Rule, dir : String?) : UntrustedReason?
      dirs = rule.dir || return nil
      return UntrustedReason::DirNotAllowed unless dir
      ok = dirs.any? do |d|
        d = File.expand_path(d, home: true)
        dir == d.rchop('/') || under?(dir, d)
      end
      ok ? nil : UntrustedReason::DirNotAllowed
    end

    # Walks the flags of *words*: appends kept flags to *kept* and, when
    # *plain* is given, plain words to it. Returns why they fail, or `nil`.
    private def flags(rule : Rule, words : Array(String), kept : Array(String), plain : Array(String)?) : UntrustedReason?
      table = rule.flags
      i = 0
      first_plain = true
      while i < words.size
        word = words[i]
        i += 1
        break if word == "--"
        unless word.starts_with?('-') && word.size > 1
          if first_plain && rule.except.includes?(word)
            return UntrustedReason::WordExcepted
          end
          first_plain = false
          plain << word if plain
          next
        end
        return UntrustedReason::FlagsDiffer unless table
        name, eq, inline = word.partition('=')
        flag = table[name]? || return UntrustedReason::FlagNotListed
        return UntrustedReason::FlagNotListed if flag.action.refuse?
        values = [] of String
        unless eq.empty?
          return UntrustedReason::FlagValue if flag.values.none?
          values << inline
        else
          case flag.values
          in .none?
          in .one?
            return UntrustedReason::FlagValue if i >= words.size
            values << words[i]
            i += 1
          in .optional?
            if i < words.size && !words[i].starts_with?('-')
              values << words[i]
              i += 1
            end
          in .many?
            while i < words.size && !words[i].starts_with?('-')
              values << words[i]
              i += 1
            end
            return UntrustedReason::FlagValue if values.empty?
          end
        end
        if flag.action.keep?
          kept << name
          kept.concat(values)
        end
      end
      nil
    end
  end
end

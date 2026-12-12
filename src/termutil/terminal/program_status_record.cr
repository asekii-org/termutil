module TermUtil
  class Terminal
    # A program's report of what it is doing (OSC 7501 Program Status).
    #
    # *id* is `""` for the program's root record, else a `/`-separated path
    # such as `"build/test"`. *kind* is set only when *state* is `Blocked`,
    # *progress* (0-100) only when it is `Working` or `Blocked`. *app* is the
    # value the report carried; `Terminal#program_app` resolves the inherited one.
    record ProgramStatus, id : String, state : State, kind : Kind? = nil, progress : Int32? = nil,
      app : String? = nil, title : String? = nil, message : String? = nil do
      enum State
        Idle
        Working
        Done
        Blocked
        Error
      end

      enum Kind
        Permission
        Question
        Auth
      end

      # Returns true for `Working` and `Blocked`, the states a program's exit
      # or the next prompt removes.
      def active? : Bool
        state.working? || state.blocked?
      end
    end
  end
end

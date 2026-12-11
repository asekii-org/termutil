module TermUtil
  class Terminal
    # What the program asks of the terminal's embedder, read with
    # `Terminal#each_event`.
    module Event
      # BEL.
      record Bell

      # The window title changed (OSC 0, OSC 2).
      record Title, text : String

      # The icon title changed (OSC 0, OSC 1).
      record IconTitle, text : String

      # The program asked for a size (DECCOLM, DECSCPP, DECSLPP, DECSNLS,
      # XTWINOPS 4 and 8); nil keeps that dimension.
      record Resize, cols : Int32?, rows : Int32?

      # The program changed colors (OSC 4, 10-12, 104, 110-112); see
      # `Terminal#colors`.
      record ColorsChanged

      # The program set the clipboard (OSC 52): *targets* are the
      # selections it named (`c` clipboard, `p` primary, `s` selection),
      # *text* is empty to clear them.
      record Clipboard, targets : String, text : String

      # The program asked to read the clipboard (OSC 52 with `?`); answer
      # with `Terminal#clipboard_reply`, or not at all to deny it.
      record ClipboardRequest, targets : String

      # The program asked to read the clipboard by MIME type (OSC 5522);
      # answer with `Terminal#clipboard_read_reply`.
      record ClipboardRead, request : Terminal::ClipboardRead

      # The program told its working directory (OSC 7): *uri* as sent,
      # *host* and *path* decoded from it when it is a `file://` URI (nil
      # otherwise; *host* also when it names none).
      record WorkingDirectory, uri : String, host : String? = nil, path : String? = nil

      # tmux started control mode (`tmux -CC`); see `Terminal#tmux`.
      record TmuxStarted

      # tmux's windows, panes or pane screens changed.
      record TmuxChanged

      # tmux left control mode.
      record TmuxEnded

      # A program status record changed (OSC 7501, OSC 9;4); *status* is
      # nil when record *id* was removed. See `Terminal#program_statuses`.
      record StatusChanged, id : String, status : ProgramStatus?

      # The resume record of process *pid* changed (OSC 7577) for *reason*;
      # *cwd* is the directory the program would resume in. The record
      # itself, with its command, is read with `Terminal#program_resumes`.
      record ResumeChanged, pid : Int32, cwd : String?, reason : ResumeReason

      # The shell shows a prompt (OSC 133 A).
      record Prompt

      # A command finished (OSC 133 D) with *exit_code*, nil when the
      # shell sent none; *command_line* is the one the shell reported
      # (OSC 633 E, `Terminal#command_line`), nil when none.
      record CommandFinished, exit_code : Int32?, command_line : String? = nil

      # The terminal took a new size of *cols* x *rows* cells
      # (`Terminal#resize`).
      record SizeChanged, cols : Int32, rows : Int32

      # The program ended (`Terminal#program_exited`); *status* is nil when
      # it could not be read.
      record ChildExited, status : Process::Status?

      # Another process group took the foreground of the terminal's line:
      # *pid* is its id, *argv* its command line and *cwd* its working
      # directory, each nil when unknown. `Terminal` never sends it: a
      # host that polls `PTY#foreground_pid` sends it to its own listeners.
      record ForegroundChanged, pid : Int32?, argv : Array(String)?, cwd : String?

      # The program sent a desktop notification (OSC 9, 99, 777); *title*
      # may be empty.
      record Notification, title : String, body : String

      # The program asks for an XDG activation token to raise its own
      # window (OSC 5524); answer with `Terminal#activation_token` or
      # `Terminal#activation_failed` and the same *id*.
      record ActivationRequest, id : String

      # The program changed the pointer shape (OSC 22), or the screen in
      # view did; *shape* is nil for the terminal's own choice.
      record PointerChanged, shape : PointerShape?

      # The program set user variable *name* (OSC 1337 SetUserVar);
      # *value* is nil when it was unset. See `Terminal#user_vars`.
      record UserVar, name : String, value : String?

      # A drag the program takes drops from (OSC 72) is over the
      # terminal: the program would take *mimes* with *action*, `None`
      # for no drop. Tell the drag source.
      record DropAccept, mimes : Array(String), action : DragAction

      # The program reads the drop as *mime*: answer with
      # `Terminal#drop_data`.
      record DropRead, mime : String

      # The program is done with the drop: finish it with *action*,
      # `None` when it was cancelled.
      record DropFinish, action : DragAction

      # The program starts a drag of *mimes* allowing *actions* (OSC 72):
      # start it and answer with `Terminal#drag_started`.
      record DragStart, mimes : Array(String), actions : DragAction

      # The program sent a kitty file transfer command (OSC 5113), with
      # `Options#file_transfer` on: *command* is everything after `5113;`.
      # Answer with `Terminal#file_transfer_reply`.
      record FileTransfer, command : String

      # The program asked for *action* on the window (XTWINOPS, OSC 1337
      # StealFocus).
      record WindowOp, action : WindowAction

      # The program asked to move the window to *x*, *y* pixels on the
      # screen (XTWINOPS 3).
      record WindowMove, x : Int32, y : Int32

      # The program asks for the user's attention (OSC 1337
      # RequestAttention).
      record Attention, request : AttentionRequest

      # The program set the badge, text shown over the terminal (OSC 1337
      # SetBadgeFormat); *format* is empty to remove it and may hold
      # iTerm2 interpolations such as `\(user.name)`. See `Terminal#badge`.
      record Badge, format : String

      # The program lit or put out keyboard LEDs (DECLL); see
      # `Terminal#leds`.
      record LedsChanged, leds : Leds
    end

    # Any `Event`.
    alias AnyEvent = Event::Bell | Event::Title | Event::IconTitle | Event::Resize | Event::ColorsChanged |
                     Event::Clipboard | Event::ClipboardRequest | Event::ClipboardRead | Event::WorkingDirectory | Event::TmuxStarted |
                     Event::TmuxChanged | Event::TmuxEnded | Event::StatusChanged | Event::ResumeChanged |
                     Event::Prompt | Event::CommandFinished | Event::SizeChanged | Event::ChildExited | Event::ForegroundChanged |
                     Event::Notification | Event::ActivationRequest | Event::PointerChanged | Event::FileTransfer |
                     Event::UserVar | Event::DropAccept | Event::DropRead |
                     Event::DropFinish | Event::DragStart | Event::WindowOp | Event::WindowMove |
                     Event::Attention | Event::Badge | Event::LedsChanged
  end
end

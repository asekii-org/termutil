module TermUtil
  class Terminal
    # Settings fixed when a `Terminal` is made.
    #
    # *history* is the rows of history kept, *reflow* rewraps text when
    # the columns change, *ambiguous* is the width of East Asian Ambiguous
    # characters (1 or 2), *answerback* is what ENQ sends, *pages* is the
    # number of VT pages (1-6), *level* the power-on conformance level
    # (1: VT100 to 5: VT500) and *word_chars* the characters besides
    # letters and digits a word selection takes. *resume* accepts OSC 7577
    # Program Resume reports; see `Terminal#resume_token`. *file_transfer*
    # passes kitty file transfer commands (OSC 5113) on as
    # `Event::FileTransfer`; off, they are ignored. *report_titles* answers
    # XTWINOPS 20 and 21 with the icon title and the title; off (a program
    # could make a title the shell runs), they get no answer.
    record Options, history : Int32 = 10_000, reflow : Bool = true, ambiguous : Int32 = 1,
      answerback : String = "", pages : Int32 = 6, level : Int32 = 5, word_chars : String = "-_./~:@?&=%+#",
      resume : Bool = false, file_transfer : Bool = false, report_titles : Bool = false
  end
end

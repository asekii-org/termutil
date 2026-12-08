require "spec"
require "../src/termutil"

# A terminal of *cols* x *rows* with the given options.
def term(cols = 10, rows = 5, **opts) : TermUtil::Terminal
  TermUtil::Terminal.new(cols, rows, TermUtil::Terminal::Options.new(**opts))
end

# What *t* sends after being fed *data*.
def reply(t : TermUtil::Terminal, data : String) : String
  t.take_output
  t.feed(data)
  String.new(t.take_output)
end

# The rows of the main area.
def lines(t : TermUtil::Terminal) : Array(String)
  (0...t.rows).map { |y| t.row_text(y) }
end

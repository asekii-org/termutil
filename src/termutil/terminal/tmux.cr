require "../tmux/session"

class TermUtil::Terminal
  # Returns the tmux control mode session running in this terminal, nil
  # when there is none.
  getter tmux : Tmux::Session? = nil
  @tmux_data = IO::Memory.new
  @tmux_changed = false

  # Hands the bytes of a control mode session read so far to it.
  private def flush_tmux : Nil
    if @dcs.tmux? && @tmux.nil?
      @tmux = Tmux::Session.new(self, cols, height)
      @events << Event::TmuxStarted.new
    end
    if (session = @tmux) && @tmux_data.size > 0
      data = @tmux_data.to_slice.dup
      @tmux_data.clear
      session.feed(data)
    end
    if @tmux_changed
      @tmux_changed = false
      @events << Event::TmuxChanged.new
    end
  end

  private def tmux_ended : Nil
    return unless @tmux
    @tmux = nil
    @tmux_data.clear
    @events << Event::TmuxEnded.new
    damage
  end

  protected def tmux_write(text : String) : Nil
    @output << text
  end

  protected def tmux_changed : Nil
    @tmux_changed = true
  end
end

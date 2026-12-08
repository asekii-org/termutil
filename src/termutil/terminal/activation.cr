class TermUtil::Terminal
  # Why a program got no XDG activation token (OSC 5524).
  enum ActivationError
    # The host cannot give tokens.
    Unsupported
    # The terminal does not have the keyboard focus.
    NotFocused
    # The user pressed no key or button in the terminal recently.
    NoInput
    # The host got no token.
    Failed
    # The host did not answer in time.
    TimedOut

    # Returns the code the reply carries (`EUNSUPPORTED`, ...).
    def code : String
      case self
      in .unsupported? then "EUNSUPPORTED"
      in .not_focused? then "ENOTFOCUSED"
      in .no_input?    then "ENOINPUT"
      in .failed?      then "EFAILED"
      in .timed_out?   then "ETIMEDOUT"
      end
    end
  end

  # A key or button press counts as recent input this long.
  private INPUT_WINDOW = 10.seconds

  # At most this many token requests wait for the host.
  private ACTIVATIONS_MAX = 4

  # Whether the terminal has the keyboard focus, when the user last pressed
  # a key or button in it, and the token requests waiting for the host, by
  # id, with whether each ended in BEL.
  @focused = false
  @input_at : Time::Instant? = nil
  @activations = {} of String => Bool

  # Tells the terminal the user pressed a mouse button in it; key presses
  # through `#key` count on their own. Token requests (OSC 5524) need such
  # input within the last ten seconds.
  def pressed : Nil
    @input_at = Time.instant
  end

  # Answers the token request *id* (`Event::ActivationRequest`) with
  # *token*. When the terminal lost the focus or saw no recent input since
  # the request, the program gets that error instead. Answers to requests
  # already answered are ignored.
  def activation_token(id : String, token : String) : Nil
    return unless @activations.has_key?(id)
    if error = activation_refused
      activation_failed(id, error)
    else
      bell = @activations.delete(id) || false
      osc_reply(bell) { |io| io << "5524;i=" << id << ';' << Base64.strict_encode(token) }
    end
  end

  # Answers the token request *id* with *error*; answers to requests
  # already answered are ignored.
  def activation_failed(id : String, error : ActivationError) : Nil
    return unless @activations.has_key?(id)
    bell = @activations.delete(id) || false
    activation_error(id, error, bell)
  end

  # OSC 5524: `i=<id>[:key=value...]`, a request for an XDG activation
  # token, or with `p=?` a query for support.
  private def osc_activation(arg : String, bell : Bool) : Nil
    id = nil
    query = false
    arg.split(':') do |pair|
      key, eq, value = pair.partition('=')
      return if eq.empty?
      case key
      when "i" then id = value
      when "p"
        return unless value == "?"
        query = true
      end
    end
    return unless id && activation_id?(id)
    return osc_reply(bell) { |io| io << "5524;i=" << id << ":p=?;ok" } if query
    return activation_error(id, ActivationError::Failed, bell) if @activations.has_key?(id)
    if error = activation_refused
      return activation_error(id, error, bell)
    end
    return activation_error(id, ActivationError::Failed, bell) if @activations.size >= ACTIVATIONS_MAX
    @activations[id] = bell
    @events << Event::ActivationRequest.new(id)
  end

  private def activation_id?(id : String) : Bool
    1 <= id.bytesize <= 64 && id.each_byte.all? { |b| b.unsafe_chr.ascii_alphanumeric? || b.unsafe_chr.in?('_', '-', '+', '.') }
  end

  private def activation_refused : ActivationError?
    return ActivationError::NotFocused unless @focused
    at = @input_at
    ActivationError::NoInput unless at && Time.instant - at <= INPUT_WINDOW
  end

  private def activation_error(id : String, error : ActivationError, bell : Bool) : Nil
    osc_reply(bell) { |io| io << "5524;i=" << id << ":e=" << error.code }
  end
end

# Glyphs registered by applications (Rio's glyph protocol, `APC 25a1`):
# vector outlines or COLR color glyphs shown for Private Use Area code
# points.
module TermUtil::Glyphs
  # Payload formats.
  enum Format
    Glyf
    COLRV0
    COLRV1
    Vg

    # :nodoc:
    # Returns the member named *name* on the wire.
    def self.from_wire(name : String) : self?
      values.find { |v| v.wire == name }
    end

    # :nodoc:
    # Returns the member's name on the wire.
    def wire : String
      to_s.downcase
    end
  end

  # How the outline is scaled into its span.
  enum SizeMode
    Height
    Advance
    Contain
    Cover
    Stretch

    # :nodoc:
    # Returns the member named *name* on the wire.
    def self.from_wire(name : String) : self?
      values.find { |v| v.wire == name }
    end

    # :nodoc:
    # Returns the member's name on the wire.
    def wire : String
      to_s.downcase
    end
  end

  # Horizontal alignment of the outline in its span.
  enum HAlign
    Start
    Center
    End

    # :nodoc:
    # Returns the member named *name* on the wire.
    def self.from_wire(name : String) : self?
      values.find { |v| v.wire == name }
    end

    # :nodoc:
    # Returns the member's name on the wire.
    def wire : String
      to_s.downcase
    end
  end

  # Vertical alignment of the outline in its span.
  enum VAlign
    Start
    Center
    End
    Baseline

    # :nodoc:
    # Returns the member named *name* on the wire.
    def self.from_wire(name : String) : self?
      values.find { |v| v.wire == name }
    end

    # :nodoc:
    # Returns the member's name on the wire.
    def wire : String
      to_s.downcase
    end
  end

  # Why a registration failed (the reply's `reason`).
  enum Reason
    OutOfNamespace
    CompositeUnsupported
    HintingUnsupported
    MalformedPayload
    PayloadTooLarge
    OutlineTooLarge
    UnsupportedFormat
    NoSpace

    # :nodoc:
    # Returns the reason's name on the wire.
    def code : String
      to_s.underscore
    end
  end

  # Whether *cp* is in a Private Use Area (the code points glyphs can be
  # registered for).
  def self.pua?(cp : UInt32) : Bool
    (0xe000 <= cp <= 0xf8ff) || (0xf0000 <= cp <= 0xffffd) || (0x100000 <= cp <= 0x10fffd)
  end
end

require "./glyphs/vector"

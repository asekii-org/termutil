module TermUtil
  # A code point (`UInt32`, invalid values never raise).
  alias Rune = UInt32

  # Monotonic clock in milliseconds.
  def self.now_ms : Float64
    LibC.clock_gettime(LibC::CLOCK_MONOTONIC, out ts)
    ts.tv_sec.to_f64 * 1000.0 + ts.tv_nsec.to_f64 / 1.0e6
  end
end

# Vendored from toolbox/guides/code/sha256.cr (HMAC dropped).
module TermUtil
  # :nodoc:
  # SHA-256 digests, for the OSC 7577 mac.
  module SHA256
    private K = StaticArray[
      0x428a2f98_u32, 0x71374491_u32, 0xb5c0fbcf_u32, 0xe9b5dba5_u32, 0x3956c25b_u32, 0x59f111f1_u32, 0x923f82a4_u32, 0xab1c5ed5_u32,
      0xd807aa98_u32, 0x12835b01_u32, 0x243185be_u32, 0x550c7dc3_u32, 0x72be5d74_u32, 0x80deb1fe_u32, 0x9bdc06a7_u32, 0xc19bf174_u32,
      0xe49b69c1_u32, 0xefbe4786_u32, 0x0fc19dc6_u32, 0x240ca1cc_u32, 0x2de92c6f_u32, 0x4a7484aa_u32, 0x5cb0a9dc_u32, 0x76f988da_u32,
      0x983e5152_u32, 0xa831c66d_u32, 0xb00327c8_u32, 0xbf597fc7_u32, 0xc6e00bf3_u32, 0xd5a79147_u32, 0x06ca6351_u32, 0x14292967_u32,
      0x27b70a85_u32, 0x2e1b2138_u32, 0x4d2c6dfc_u32, 0x53380d13_u32, 0x650a7354_u32, 0x766a0abb_u32, 0x81c2c92e_u32, 0x92722c85_u32,
      0xa2bfe8a1_u32, 0xa81a664b_u32, 0xc24b8b70_u32, 0xc76c51a3_u32, 0xd192e819_u32, 0xd6990624_u32, 0xf40e3585_u32, 0x106aa070_u32,
      0x19a4c116_u32, 0x1e376c08_u32, 0x2748774c_u32, 0x34b0bcb5_u32, 0x391c0cb3_u32, 0x4ed8aa4a_u32, 0x5b9cca4f_u32, 0x682e6ff3_u32,
      0x748f82ee_u32, 0x78a5636f_u32, 0x84c87814_u32, 0x8cc70208_u32, 0x90befffa_u32, 0xa4506ceb_u32, 0xbef9a3f7_u32, 0xc67178f2_u32,
    ]

    private H0 = StaticArray[
      0x6a09e667_u32, 0xbb67ae85_u32, 0x3c6ef372_u32, 0xa54ff53a_u32,
      0x510e527f_u32, 0x9b05688c_u32, 0x1f83d9ab_u32, 0x5be0cd19_u32,
    ]

    private BLOCK = 64

    # Returns the 32-byte SHA-256 digest of *data*.
    def self.digest(data : Bytes) : Bytes
      h = H0
      msg = Bytes.new((data.size + 9 + BLOCK - 1) // BLOCK * BLOCK)
      msg.copy_from(data)
      msg[data.size] = 0x80_u8
      bits = data.size.to_u64 * 8
      8.times { |i| msg[msg.size - 1 - i] = (bits >> (8 * i)).to_u8! }

      w = StaticArray(UInt32, 64).new(0_u32)
      (msg.size // BLOCK).times do |blk|
        base = blk * BLOCK
        16.times do |i|
          j = base + 4 * i
          w[i] = (msg[j].to_u32 << 24) | (msg[j + 1].to_u32 << 16) | (msg[j + 2].to_u32 << 8) | msg[j + 3].to_u32
        end
        (16...64).each do |i|
          s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
          s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
          w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
        end
        a, b, c, d, e, f, g, hh = h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7]
        64.times do |i|
          t1 = hh &+ (rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)) &+ ((e & f) ^ (~e & g)) &+ K[i] &+ w[i]
          t2 = (rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)) &+ ((a & b) ^ (a & c) ^ (b & c))
          hh, g, f, e, d, c, b, a = g, f, e, d &+ t1, c, b, a, t1 &+ t2
        end
        h[0] &+= a; h[1] &+= b; h[2] &+= c; h[3] &+= d
        h[4] &+= e; h[5] &+= f; h[6] &+= g; h[7] &+= hh
      end

      res = Bytes.new(32)
      8.times do |i|
        4.times { |j| res[4 * i + j] = (h[i] >> (24 - 8 * j)).to_u8! }
      end
      res
    end


    @[AlwaysInline]
    private def self.rotr(x : UInt32, n : Int32) : UInt32
      (x >> n) | (x << (32 - n))
    end
  end
end

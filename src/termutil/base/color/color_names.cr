# :nodoc:
module TermUtil::ColorNames
  TABLE = begin
    table = {} of String => {UInt8, UInt8, UInt8}
    {{ read_file("#{__DIR__}/../../../../data/rgb.txt") }}.each_line do |line|
      next if line.starts_with?('!')
      parts = line.split(limit: 4)
      next if parts.size < 4
      r, g, b = parts[0].to_u8?, parts[1].to_u8?, parts[2].to_u8?
      next unless r && g && b
      table[normalize(parts[3])] = {r, g, b}
    end
    table
  end

  private def self.normalize(name : String) : String
    name.downcase.delete(' ')
  end

  def self.parse(name : String) : {UInt8, UInt8, UInt8}?
    TABLE[normalize(name)]?
  end
end

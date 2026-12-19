# crystal: strict
# Stores either a value or a reference in its own specialization.
class LadderBox(T)
  def initialize(@content : T)
  end

  # Returns the stored item with its concrete type.
  def content : T
    @content
  end
end

puts LadderBox(UInt8).new(255_u8).content
puts LadderBox(String).new("boxed").content

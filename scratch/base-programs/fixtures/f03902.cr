module Moo
  @[Primitive(:symbol_to_s)]
  def self.symbol_to_s(symbol : Symbol) : String
    untyped
  end
end

Moo.symbol_to_s(:hello)

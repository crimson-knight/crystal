module Moo::String
  def self.foo(a : String, b : Bool)
    puts a if b
  end
end

Moo::String.foo("Hello, World!", true)

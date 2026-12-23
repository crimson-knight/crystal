module Moo
  @@block : -> Nil = ->{ nil }

  def self.block=(@@block)
  end

  def self.block
    @@block
  end
end

Moo.block = ->{ 1 }
Moo.block

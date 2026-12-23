module Moo
  @@var = 1
end

class Bar
  include Moo

  def self.var
    @@var
  end
end

Bar.var

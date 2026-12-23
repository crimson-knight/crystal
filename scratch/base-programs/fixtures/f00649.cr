CONST = 2.5

class Bar
  CONST = 1

  def self.foo
    CONST
  end
end

Bar.foo

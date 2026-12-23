def foo(x)
end

class Bar
  def self.bar
    foo
  end
end

Bar.bar

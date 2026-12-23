def foo(x)
end

module Bar
  def self.bar
    foo
  end
end

Bar.bar

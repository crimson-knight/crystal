class Foo(T)
  def self.bar
    T::Bar
  end
end

Foo(Char | String).bar

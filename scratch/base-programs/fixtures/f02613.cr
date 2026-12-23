module Foo::Bar
  def self.baz; end
end

@[Deprecated("Use Foo::Bar.")]
alias Bar = Foo::Bar

Bar.baz

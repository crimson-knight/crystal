class Foo
end

@[Deprecated("Use Foo.")]
alias Bar = Foo

Bar.new

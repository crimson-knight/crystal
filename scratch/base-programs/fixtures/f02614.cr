class Foo
end

@[Deprecated("Use Foo.")]
alias Bar = Foo

Foo.new

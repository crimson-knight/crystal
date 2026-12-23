macro foo
  def bar(baz)
    {{yield}}
  end
end

foo do
  baz
end

bar("hi")

class Foo
  def bar
    {{@top_level.name.stringify}}
  end
end

Foo.new.bar

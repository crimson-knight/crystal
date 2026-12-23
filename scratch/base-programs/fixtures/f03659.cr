FOO = 1
class Foo
  def bar
    {{@top_level.has_constant?("FOO")}}
  end
end

Foo.new.bar

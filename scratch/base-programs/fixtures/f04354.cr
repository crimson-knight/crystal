module Foo
end

module Baz
  module Tar
    include Baz
  end
end

abstract class Parent
end

module Enumt(T)
  include Baz
end

class Bar < Parent
  include Foo
  include Baz
end

struct Str
  include Enumt(String)
  include Baz
end

struct Gen(T)
  include Baz
end

abstract struct AStr
  include Baz
end

abstract class ACla
  include Baz
end

class SubT(T)
  include Baz
end

class ChildT(T) < SubT(T)
  include Enumt(T)
end

class Witness < ChildT(String)
end

{
  {% if Baz.includers.map(&.stringify).sort == %w(ACla AStr Bar Baz::Tar Enumt(T) Gen(T) Str SubT(T)) %} 1 {% else %} 'a' {% end %},
  {% if Enumt.includers.map(&.stringify).sort == %w(ChildT(String) ChildT(T) Str) %} 1 {% else %} 'a' {% end %},
  {% if Enumt(String).includers.map(&.stringify).sort == %w(ChildT(String) Str) %} 1 {% else %} 'a' {% end %},
}

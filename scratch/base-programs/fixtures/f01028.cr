module Plugin
end

class PluginContainer(T)
end

class Foo
  include Plugin
end

class Bar
  @value : PluginContainer(Plugin)

  def initialize(@value)
  end
end

Bar.new(PluginContainer(Foo).new)

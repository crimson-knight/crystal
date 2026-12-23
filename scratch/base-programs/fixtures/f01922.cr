module Moo
end

class Base
end

class Foo < Base
  include Moo
end

class Bar < Base
  include Moo
end

base = (Foo.new || Bar.new)
base.as?(Moo)

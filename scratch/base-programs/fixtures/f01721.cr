class Foo
  macro method_missing(method)
    def {{method}}
      1
    end
  end
end

def run
  with Foo.new yield
end

run do
  foo.bar
end

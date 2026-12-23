class Parent
  macro foo
    def self.bar
      1
    end
  end
end

class Child < Parent
  def foo
  end
end

class GrandChild < Child
  foo
end

GrandChild.bar

class Foo
  def instance_foo
    Foo.class_foo
  end

  protected def self.class_foo
    1
  end
end

Foo.new.instance_foo

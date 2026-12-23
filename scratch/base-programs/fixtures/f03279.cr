enum Foo
  A

  @@class_var = 1

  def self.class_var
    @@class_var
  end
end

Foo.class_var

class Foo
  def initialize
    @bar = 1
    begin
      @bar = 1
    rescue
    end
  end

  def bar
    @bar
  end
end

foo = Foo.new
foo.bar

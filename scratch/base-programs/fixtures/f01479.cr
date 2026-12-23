class LibFoo
  def initialize
    @value = 1
  end

  def value
    @value
  end

  def value=(@value : Char)
  end
end

f = LibFoo.new
f.value + 1
f.value = 'a'

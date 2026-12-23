module Helper
  LIMIT = 7

  def self.value
    111
  end

  def self.each_step(&)
    yield 1
    yield 2
  end

  def self.compute(n : Int32) : Int32
    ARGV.size &+ n &* 3
  end
end

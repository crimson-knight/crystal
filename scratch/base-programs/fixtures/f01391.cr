class Args(*T)
  def initialize(*@args : *T)
  end

  def args
    @args
  end
end

Args.new(1, 'a').args

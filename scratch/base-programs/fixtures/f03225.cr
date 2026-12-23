require "prelude"

def raise(msg)
  nil
end

class Hash2
  def initialize
    @buckets = [[1]]
  end

  def []=(key, value)
    bucket.push value
  end

  def [](key)
    bucket[0]
  end

  def bucket
    @buckets[0]
  end
end

hash = Hash2.new
hash[1] = 2
hash[1]

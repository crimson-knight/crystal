struct Slice(T)
  # The result of <=> only has to support comparisons with zero.
  protected def self.cmp(v1, v2)
    v = v1 <=> v2
    raise ArgumentError.new("Comparison of #{v1} and #{v2} failed") if v.nil?
    v
  end
end

require "./sort/algorithms"

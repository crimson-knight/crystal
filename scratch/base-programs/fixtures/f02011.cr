class Reference
  @[Primitive(:pre_initialize)]
  def self.pre_initialize(address : Pointer)
    {% @type %}
  end
end

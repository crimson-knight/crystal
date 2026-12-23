struct Struct
  @[Primitive(:pre_initialize)]
  def self.pre_initialize(address : Pointer) : Nil
    {% @type %}
  end
end

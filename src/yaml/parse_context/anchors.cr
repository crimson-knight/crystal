# crystal: strict

class YAML::ParseContext
  def initialize
    # Recorded anchors: anchor => {boxed object, crystal_type_id}
    @anchors = {} of String => {Void*, Int32}
  end

  private def read_alias_impl(node : YAML::Nodes::Node, expected_crystal_type_id : Int32, raise_on_alias : Bool) : Void*?
    if node.is_a?(YAML::Nodes::Alias)
      value = @anchors[node.anchor]?

      if value
        box, crystal_type_id = value
        if crystal_type_id == expected_crystal_type_id
          return box
        end
      end

      raise("Error deserializing alias") if raise_on_alias
    end

    nil
  end
end

# crystal: strict

module YAML::Nodes
  abstract class Node
    # Returns a tuple of `start_line` and `start_column`.
    def location : {Int32, Int32}
      {start_line, start_column}
    end
  end

  class Document
    # Appends a node to this document. Raises if more
    # than one node is appended.
    def <<(node : Node) : Array(Node)
      if nodes.empty?
        nodes << node
      else
        raise ArgumentError.new("Attempted to append more than one node")
      end
    end

    def to_yaml(builder : YAML::Builder) : Nil
      nodes.each &.to_yaml(builder)
    end

    @[Override]
    def kind : String
      "document"
    end
  end

  class Scalar
    # Creates a scalar with the given *value*.
    def initialize(@value : String)
    end

    def to_yaml(builder : YAML::Builder) : Nil
      builder.scalar(value, anchor, tag, style)
    end

    @[Override]
    def kind : String
      "scalar"
    end
  end

  class Sequence
    # Appends a node into this sequence.
    def <<(node : Node) : Array(Node)
      @nodes << node
    end

    def to_yaml(builder : YAML::Builder) : Nil
      builder.sequence(anchor, tag, style) do
        each &.to_yaml(builder)
      end
    end

    @[Override]
    def kind : String
      "sequence"
    end
  end

  class Mapping
    # Appends a single node into this mapping.
    def <<(node : Node) : Array(Node)
      @nodes << node
    end

    def to_yaml(builder : YAML::Builder) : Nil
      builder.mapping(anchor, tag, style) do
        each do |key, value|
          key.to_yaml(builder)
          value.to_yaml(builder)
        end
      end
    end

    @[Override]
    def kind : String
      "mapping"
    end
  end

  class Alias
    # Creates an alias with the given *anchor*.
    def initialize(@anchor : String)
    end

    @[Override]
    def kind : String
      "alias"
    end
  end
end

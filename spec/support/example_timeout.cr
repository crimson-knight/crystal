# crystal: strict

# The std runner limits a whole example, including any nested compiler.
module Spec::ExampleTimeout
  # A compile tag takes priority over slow. Unrelated tags use the ordinary limit.
  def self.for_tags(tags : Set(String)) : Time::Span
    return 120_u8.seconds if tags.includes?("compile")
    return 60_u8.seconds if tags.includes?("slow")
    15_u8.seconds
  end
end

# crystal: strict

# A module in Crystal has its own metaclass. An empty declaration exposes
# its inherited methods without mixing in methods of any including class.
module WasmGCCatalogModule
end

# Run once with the native prelude alone. The compiler checks the sorted,
# unique rows, including inherited class methods such as unsafe_construct.
{% begin %}
  {% for row in [
                  {"object", ::Object}, {"reference", ::Reference},
                  {"value", ::Value}, {"struct", ::Struct}, {"class", ::Class},
                  {"exception", ::Exception}, {"module", ::WasmGCCatalogModule},
                ] %}
    {% family, root = row %}
    {% for name in root.all_methods.map(&.name.stringify).uniq %}
      puts {{family + "\t" + name}}
    {% end %}
    {% for name in root.class.all_methods.map(&.name.stringify).uniq %}
      puts {{family + ".class\t" + name}}
    {% end %}
  {% end %}

  # These runtime queries distinguish two members of a union or check
  # finalization. Bind each negative answer to its actual native receiver.
  {% for row in [
                  {::Int8, "bytesize"}, {::UInt8, "bytesize"},
                  {::Int16, "bytesize"}, {::UInt16, "bytesize"},
                  {::Int32, "bytesize"}, {::UInt32, "bytesize"},
                  {::Int64, "bytesize"}, {::UInt64, "bytesize"},
                  {::String, "call"}, {::Array, "finalize"}, {::Hash, "finalize"},
                  {::Array(Int32), "finalize"}, {::Hash(String, Int32), "finalize"},
                ] %}
    {% receiver, name = row %}
    {% if receiver.has_method?(name) %}
      {% raise "Missing negative control for #{receiver}##{name.id}" %}
    {% end %}
    puts {{"absent\t" + receiver.name(generic_args: false).stringify + "\t" + name}}
  {% end %}
{% end %}

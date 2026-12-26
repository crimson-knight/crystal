# crystal: strict
# A view is either a list with two child views or a labeled list item.
class PageView
  def initialize(@leaf_html : String, @left : PageView?, @right : PageView?)
  end

  # Allocates both subtrees afresh, even when their labels match.
  def self.tree(depth : UInt8, leaf_html : String) : PageView
    return new(leaf_html, nil, nil) if depth == 0_u8

    child_depth = depth - 1_u8
    new(leaf_html, tree(child_depth, leaf_html), tree(child_depth, leaf_html))
  end

  # Writes the tree in document order into one growing builder.
  def write_html(builder : String::Builder) : Nil
    if left = @left
      builder << "<ul>"
      left.write_html(builder)
      if right = @right
        right.write_html(builder)
      end
      builder << "</ul>"
    else
      builder << @leaf_html
    end
  end
end

# Weights every byte by its one-based position. At 4,855 bytes even a
# page of 255s sums to less than UInt32::MAX.
def render_page(leaf_html : String) : UInt32
  root = PageView.tree(8_u8, leaf_html)
  html = String.build { |builder| root.write_html(builder) }
  digest = 0_u32
  index = 0_u16
  while index < html.bytesize
    byte = html.byte_at(index.to_u32)
    index += 1_u16
    digest += index.to_u32 * byte.to_u32
  end
  digest
end

# The two-import GC host timestamps completion records. Native and WASI
# can sample a monotonic clock directly and defer all output until the end.
leaf_html = "<li>A</li>"
frame = 0_u16
{% if flag?(:wasm_gc_bench) %}
  while frame < 2_200_u16
    puts render_page(leaf_html)
    leaf_html = leaf_html == "<li>A</li>" ? "<li>B</li>" : "<li>A</li>"
    frame += 1_u16
  end
{% else %}
  list_of_times = Array(UInt64).new(2_200_u16)
  list_of_digests = Array(UInt32).new(2_200_u16)
  while frame < 2_200_u16
    started = Time.instant
    digest = render_page(leaf_html)
    elapsed = Time.instant - started
    list_of_times << elapsed.total_nanoseconds.to_u64
    list_of_digests << digest
    leaf_html = leaf_html == "<li>A</li>" ? "<li>B</li>" : "<li>A</li>"
    frame += 1_u16
  end

  frame = 0_u16
  while frame < 2_200_u16
    puts list_of_digests[frame]
    puts list_of_times[frame]
    frame += 1_u16
  end
{% end %}

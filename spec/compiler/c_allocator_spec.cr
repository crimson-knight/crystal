require "../spec_helper"

# A call the optimizer keeps: in a release build of the specs, a malloc whose
# block is only freed is removed, and the count never moves.
@[NoInline]
private def allocate_from_the_c_allocator(size : Int32) : Void*
  LibC.malloc(LibC::SizeT.new(size))
end

# A reading covers the whole process, so memory released elsewhere between two
# readings hides what the example did (issue #574): measure up to 8 times, each
# time from fresh readings, until one measurement is at least *minimum* bytes.
private def expect_a_measurement_of_at_least(minimum : Int64, file : String = __FILE__, line : Int32 = __LINE__, & : -> Int64) : Nil
  list_of_measurements = [] of Int64
  8.times do
    measurement = yield
    return if measurement >= minimum
    list_of_measurements << measurement
  end
  fail "expected one of 8 measurements to be at least #{minimum} bytes, got #{list_of_measurements.join(", ")}", file, line
end

describe Crystal::CAllocator do
  {% if flag?(:darwin) || (flag?(:linux) && flag?(:gnu)) %}
    it "counts the bytes handed out by malloc" do
      block_size = 64 * 1024 * 1024
      expect_a_measurement_of_at_least(block_size.to_i64) do
        before = Crystal::CAllocator.bytes_in_use
        block = allocate_from_the_c_allocator(block_size)
        gain = Crystal::CAllocator.bytes_in_use - before
        LibC.free(block)
        gain
      end

      # Only glibc's counts promise allocated >= in use. macOS, late in the whole suite,
      # stably reported size_allocated 58,990,896 bytes below size_in_use (issue #574):
      # there the example checks that size_allocated follows a held block.
      {% if flag?(:darwin) %}
        expect_a_measurement_of_at_least(block_size.to_i64) do
          before = Crystal::CAllocator.bytes_allocated
          block = allocate_from_the_c_allocator(block_size)
          gain = Crystal::CAllocator.bytes_allocated - before
          LibC.free(block)
          gain
        end
        Crystal::CAllocator.bytes_allocated.should be > 0
      {% else %}
        expect_a_measurement_of_at_least(0_i64) do
          Crystal::CAllocator.bytes_allocated - Crystal::CAllocator.bytes_in_use
        end
      {% end %}
    end
  {% end %}

  it "returns free memory to the OS without losing what is still in use" do
    block = LibC.malloc(1024).as(UInt8*)
    block.value = 42_u8
    Crystal::CAllocator.return_free_memory
    block.value.should eq(42_u8)
    LibC.free(block)
  end
end

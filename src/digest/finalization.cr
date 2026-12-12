# crystal: strict

abstract class Digest
  # Returns the final digest output.
  #
  # `final` or `hexfinal` can only be called once and raises `FinalizedError` on subsequent calls.
  #
  # NOTE: `.dup.final` call may be used to get an intermediate hash value.
  def final : Bytes
    dst = Bytes.new digest_size
    final dst
  end

  # Puts the final digest output into `dst`.
  #
  # Faster than the `Bytes` allocating version.
  # Use when hashing in loops.
  #
  # `final` or `hexfinal` can only be called once and raises `FinalizedError` on subsequent calls.
  #
  # NOTE: `.dup.final(dst)` call may be used to get an intermediate hash value.
  def final(dst : Bytes) : Bytes
    check_finished
    @finished = true
    final_impl dst
    dst
  end

  # Returns a hexadecimal-encoded digest in a new `String`.
  #
  # `final` or `hexfinal` can only be called once and raises `FinalizedError` on subsequent calls.
  #
  # NOTE: `.dup.hexfinal` call may be used to get an intermediate hash value.
  def hexfinal : String
    dsize = digest_size
    string_size = dsize * 2
    String.new(string_size) do |buffer|
      tmp = Slice.new(buffer + dsize, dsize)
      final tmp
      tmp.hexstring buffer
      {string_size, string_size}
    end
  end

  # Writes a hexadecimal-encoded digest to `dst`.
  #
  # Faster than the `String` allocating version.
  # Use when hashing in loops.
  #
  # `final` or `hexfinal` can only be called once and raises `FinalizedError` on subsequent calls.
  #
  # NOTE: `.dup.final` call may be used to get an intermediate hash value.
  def hexfinal(dst : Bytes) : Nil
    dsize = digest_size
    unless dst.bytesize == dsize * 2
      raise ArgumentError.new("Incorrect dst size: #{dst.bytesize}, expected: #{dsize * 2}")
    end

    tmp = dst[dsize, dsize]
    final tmp
    tmp.hexstring dst
  end

  private def check_finished : Nil
    raise FinalizedError.new("finish already called") if @finished
  end

  # Hashes data incrementally.
  abstract def update_impl(data : Bytes) : Nil

  # Stores the output digest of #digest_size bytes in dst.
  abstract def final_impl(dst : Bytes) : Nil

  # Resets the object to it's initial state.
  abstract def reset_impl : Nil

  # Returns the digest output size in bytes.
  abstract def digest_size : Int32
end

require "./version"
require "./core"

# DEFLATE decoding in pure Crystal (RFC 1951), the format inside zlib
# (`Mica::Zlib`, RFC 1950) and gzip (`Mica::Gzip`, RFC 1952) streams. No
# libz.
#
# Every decode takes required `limits:` (`DecodeLimits`: output, ratio,
# window, members, metadata and work) and a required `timeout:` (a
# `Time::Span`, or nil for none), and raises a typed error before the
# output a limit guards is produced, so a decompression bomb costs bounded
# memory and time.
#
# ```
# limits = Mica::Deflate::DecodeLimits::REQUEST_BODY
# Mica::Gzip.decode(body, limits: limits, timeout: 2.seconds)
# ```
module Crystal::Mica::Deflate
  # The most output a one-shot decode (`Mica::Deflate.decode`,
  # `Mica::Zlib.decode`, `Mica::Gzip.decode`) returns: the largest `Bytes`
  # the decoder can build, less one decoding run and one window. A stream
  # whose output would pass it raises `DecodeLimitError` (limit
  # `"one_shot_output_bytes"`) whatever `max_output_bytes` allows; decode
  # such a stream with a streaming reader.
  ONE_SHOT_MAX_OUTPUT_BYTES = Int32::MAX - Inflater::RUN_BYTES - Inflater::SLACK - Inflater::WINDOW

  # Decodes the raw DEFLATE stream *input* in one call. The stream must
  # end with its final block and nothing may follow it.
  def self.decode(input : Bytes, *, limits : DecodeLimits, timeout : Time::Span?) : Bytes
    Inflater.decode(input, Format::Raw, limits, timeout)
  end

  # Encodes *input* as a raw DEFLATE stream in one call. *level* runs from
  # 0 (stored, no compression) through 1 (fastest) to 9 (smallest); the
  # same input and level always give the same bytes.
  #
  # ```
  # Mica::Deflate.encode(body, level: 6)
  # ```
  def self.encode(input : Bytes, *, level : Int32 = 6) : Bytes
    Deflater.encode(input, Format::Raw, level)
  end
end

require "./deflate/errors"
require "./deflate/decode_limits"
require "./deflate/checksum"
require "./deflate/huffman_table"
require "./deflate/inflater"
require "./deflate/stream_reader"
require "./deflate/huffman_code_builder"
require "./deflate/block_writer"
require "./deflate/deflater"
require "./deflate/stream_writer"
require "./zlib"
require "./gzip"

module Crystal::Beryl::Crypto::V1
  # :nodoc:
  #
  # Keccak-f[1600] (FIPS 202 §3.3 and §3.4): the permutation of a 1,600-bit
  # state, held as 25 lanes of 64 bits, that SHA-3 and SHAKE run on. Lane
  # (x, y) is `lanes[x + 5 * y]`; its first byte is the state's byte
  # 8 * (x + 5 * y), so a little-endian load of the message bytes fills it.
  #
  # Each round is written out in full by a macro over 25 local variables, as
  # the Keccak team's "compact" C and Go's `crypto/internal/fips140/sha3`
  # write it: θ, then ρ and π together, then χ and ι. The only operations
  # are exclusive or, and, not and rotation by constants, so the running
  # time does not depend on the state.
  module KeccakPermutation
    LANE_COUNT  = 25
    ROUND_COUNT = 24

    # The round constants of ι (FIPS 202 §3.2.5), one per round.
    ROUND_CONSTANTS = StaticArray[
      0x0000000000000001_u64, 0x0000000000008082_u64, 0x800000000000808a_u64, 0x8000000080008000_u64,
      0x000000000000808b_u64, 0x0000000080000001_u64, 0x8000000080008081_u64, 0x8000000000008009_u64,
      0x000000000000008a_u64, 0x0000000000000088_u64, 0x0000000080008009_u64, 0x000000008000000a_u64,
      0x000000008000808b_u64, 0x800000000000008b_u64, 0x8000000000008089_u64, 0x8000000000008003_u64,
      0x8000000000008002_u64, 0x8000000000000080_u64, 0x000000000000800a_u64, 0x800000008000000a_u64,
      0x8000000080008081_u64, 0x8000000000008080_u64, 0x0000000080000001_u64, 0x8000000080008008_u64,
    ]

    # Applies the 24 rounds of Keccak-f[1600] to the 25 lanes at *lanes*.
    def self.permute(lanes : Pointer(UInt64)) : Nil
      {% begin %}
      {% for index in 0...25 %}
        a{{ index }} = lanes[{{ index }}]
      {% end %}

      ROUND_COUNT.times do |round|
        # θ: each lane takes the parity of the two neighboring columns.
        {% for x in 0...5 %}
          c{{ x }} = a{{ x }} ^ a{{ x + 5 }} ^ a{{ x + 10 }} ^ a{{ x + 15 }} ^ a{{ x + 20 }}
        {% end %}
        {% for x in 0...5 %}
          d{{ x }} = c{{ (x + 4) % 5 }} ^ c{{ (x + 1) % 5 }}.rotate_left(1)
        {% end %}

        # ρ and π: lane (x, y) is rotated by its offset and moves to
        # (y, 2x + 3y).
        {% rotation_offsets = [0, 1, 62, 28, 27, 36, 44, 6, 55, 20, 3, 10, 43, 25, 39, 41, 45, 15, 21, 8, 18, 2, 61, 56, 14] %}
        {% for y in 0...5 %}
          {% for x in 0...5 %}
            {% source = x + 5 * y %}
            {% destination = y + 5 * ((2 * x + 3 * y) % 5) %}
            {% if rotation_offsets[source] == 0 %}
              b{{ destination }} = a{{ source }} ^ d{{ x }}
            {% else %}
              b{{ destination }} = (a{{ source }} ^ d{{ x }}).rotate_left({{ rotation_offsets[source] }})
            {% end %}
          {% end %}
        {% end %}

        # χ: each lane mixes with the next two in its row.
        {% for y in 0...5 %}
          {% for x in 0...5 %}
            a{{ x + 5 * y }} = b{{ x + 5 * y }} ^ (~b{{ (x + 1) % 5 + 5 * y }} & b{{ (x + 2) % 5 + 5 * y }})
          {% end %}
        {% end %}

        # ι
        a0 ^= ROUND_CONSTANTS.unsafe_fetch(round)
      end

      {% for index in 0...25 %}
        lanes[{{ index }}] = a{{ index }}
      {% end %}
      {% end %}
    end
  end
end

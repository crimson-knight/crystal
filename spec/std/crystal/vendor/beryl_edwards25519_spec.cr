require "../../spec_helper"
require "../../../../src/crystal/vendor/beryl/crypto"

private alias Edwards25519Group = Crystal::Beryl::Crypto::V1::Edwards25519Group
private alias Ed25519 = Crystal::Beryl::Crypto::V1::Ed25519

# [j * 16^window_index]B, built by doubling the plain multiples of B, so the
# expectation does not go through the window tables under test.
private def expected_window_entry(window_index : UInt8, entry_index : UInt8) : Bytes
  point = Edwards25519Group.base_point_multiples[entry_index]
  (4_u16 * window_index).times { point = point.double }
  point.encode
end

describe Edwards25519Group do
  neutral_encoding = Edwards25519Group::Point.neutral.encode

  describe ".write_base_point_window_tables" do
    it "writes entry j of window i as [j * 16^i]B for all 64 windows of 16 points" do
      list_of_windows = Pointer(StaticArray(Edwards25519Group::Point, 16)).malloc(64)
      Edwards25519Group.write_base_point_window_tables(list_of_windows).should eq 64_u8
      64_u8.times do |window_index|
        16_u8.times do |entry_index|
          list_of_windows[window_index][entry_index].encode.should eq expected_window_entry(window_index, entry_index)
        end
      end
    end

    it "fills the constant with the same windows" do
      tables = Edwards25519Group.base_point_window_tables
      tables.size.should eq 64
      {0_u8, 1_u8, 62_u8, 63_u8}.each do |window_index|
        {0_u8, 1_u8, 15_u8}.each do |entry_index|
          tables[window_index][entry_index].encode.should eq expected_window_entry(window_index, entry_index)
        end
      end
    end

    context "at the edge of the 64 windows" do
      it "leaves a 65th window untouched" do
        sentinel = Edwards25519Group.base_point
        list_of_windows = Pointer(StaticArray(Edwards25519Group::Point, 16)).malloc(65)
        list_of_windows[64] = StaticArray(Edwards25519Group::Point, 16).new(sentinel)
        Edwards25519Group.write_base_point_window_tables(list_of_windows).should eq 64_u8
        list_of_windows[63][1].encode.should eq expected_window_entry(63_u8, 1_u8)
        16.times do |entry_index|
          list_of_windows[64][entry_index].encode.should eq Edwards25519Group::BASE_POINT_ENCODING
        end
      end
    end
  end

  describe ".multiply_base" do
    it "maps 1 to the base point" do
      one = Bytes.new(32)
      one[0] = 1_u8
      Edwards25519Group.multiply_base(one).encode.should eq Edwards25519Group::BASE_POINT_ENCODING
    end

    it "maps a scalar with one nonzero window to that window's entry" do
      scalar = Bytes.new(32)
      scalar[31] = 0xf0_u8
      Edwards25519Group.multiply_base(scalar).encode.should eq expected_window_entry(63_u8, 15_u8)
    end

    context "at the ends of the scalar range" do
      it "maps 0 to the neutral point" do
        Edwards25519Group.multiply_base(Bytes.new(32)).encode.should eq neutral_encoding
      end

      it "maps the group order minus 1 to the negated base point" do
        largest = Edwards25519Group::GROUP_ORDER.dup
        largest[0] &-= 1_u8
        Edwards25519Group.multiply_base(largest).encode.should eq Edwards25519Group.base_point.negate.encode
      end

      it "maps the group order, one past the largest reduced scalar, to the neutral point" do
        Edwards25519Group.multiply_base(Edwards25519Group::GROUP_ORDER).encode.should eq neutral_encoding
      end
    end
  end
end

describe Ed25519::SigningKey do
  # RFC 8032 section 7.1, TEST 1 (empty message).
  seed = "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60".hexbytes
  public_key = "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a".hexbytes
  signature = "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b".hexbytes

  it "derives the RFC 8032 TEST 1 public key through the window tables" do
    Ed25519::SigningKey.new(seed).verification_key.to_slice.should eq public_key
  end

  it "signs the empty message with the RFC 8032 TEST 1 signature" do
    key = Ed25519::SigningKey.new(seed)
    key.sign(Bytes.empty).should eq signature
    key.verification_key.verify(Bytes.empty, signature).should be_true
  end
end

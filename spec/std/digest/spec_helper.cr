def it_acts_as_digest_algorithm(type : T.class) forall T
  it "#hexdigest can update within a loop from explicit expr (#9483)" do
    i = 0
    type.hexdigest do |digest|
      while i < 3
        digest.update("")
        i += 1
      end
    end
  end

  it "#hexdigest can update within a loop by indirect expr (#9483)" do
    algorithm = {} of String => ::Digest::ClassMethods
    algorithm["me"] = type
    i = 0
    algorithm["me"].hexdigest do |digest|
      while i < 3
        digest.update("")
        i += 1
      end
    end
  end

  it "context are independent" do
    algorithm = type
    res = algorithm.hexdigest do |digest|
      digest.update("a")
      digest.update("b")
    end

    inner_res = nil

    outer_res = algorithm.hexdigest do |outer|
      outer.update("a")

      inner_res = algorithm.hexdigest do |inner|
        inner.update("a")
        inner.update("b")
      end

      outer.update("b")
    end

    outer_res.should eq(res)
    inner_res.should eq(res)
  end

  describe ".dup" do
    it "preserves type" do
      type.new.dup.class.should eq(type)
    end

    it "preserves value" do
      digest1 = type.new
      digest1.update("a")
      digest2 = digest1.dup

      digest1.final.should eq(digest2.final)
    end

    it "leads to not sharing state" do
      digest1 = type.new
      digest1.update("a")

      digest2 = digest1.dup

      digest1.update("b")

      digest1.final.should_not eq(digest2.final)
    end

    it "leads to deterministic updates" do
      digest1 = type.new
      digest1.update("a")

      digest2 = digest1.dup

      digest1.update("b")
      digest2.update("b")

      digest1.final.should eq(digest2.final)
    end
  end

  it "digest with file content" do
    path = datapath("test_file.txt")
    type.new.file(path).final.should eq(type.digest(File.read(path)))
  end
end

# The API `Digest::MD5`, `Digest::SHA1` and the SHA-2 classes kept from the
# time they subclassed `OpenSSL::Digest`, and the behavior a streaming hash
# owes across block boundaries.
def it_acts_as_block_hash_function(type : T.class, name : String, block_size : Int32) forall T
  it "#name is the algorithm's name" do
    type.new.name.should eq(name)
  end

  it "#block_size is the size of the compression function's block" do
    type.new.block_size.should eq(block_size)
  end

  it "#final raises ArgumentError for a buffer of the wrong size" do
    digest = type.new
    expect_raises(ArgumentError, "Incorrect data size: #{digest.digest_size + 1}, expected: #{digest.digest_size}") do
      digest.final(Bytes.new(digest.digest_size + 1))
    end
  end

  it "#reset after #final starts a new message" do
    digest = type.new
    digest.update("abc").final
    digest.reset.update("abc").final.should eq(type.digest("abc"))
  end

  it "streams across every split of messages around the block size" do
    message = Bytes.new(block_size * 3 + 1) { |index| (index &* 31 &+ 7).to_u8! }
    (0..message.size).each do |length|
      expected = type.digest(message[0, length])
      {1, block_size - 1, block_size, block_size + 1}.each do |split|
        digest = type.new
        offset = 0
        while offset < length
          piece = Math.min(split, length - offset)
          digest.update(message[offset, piece])
          offset += piece
        end
        digest.final.should eq(expected)
      end
    end
  end
end

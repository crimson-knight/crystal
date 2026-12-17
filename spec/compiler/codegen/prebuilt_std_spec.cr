require "../../spec_helper"

private alias StdBundle = Crystal::PrebuiltStd

private def std_key : StdBundle::Key
  StdBundle::Key.new("1" * 40, "2" * 64, "aarch64-apple-macosx27.2", "3" * 64, "21.1.8")
end

private def std_unit : StdBundle::Unit
  StdBundle::Unit.new("utf8", "4" * 64, Crystal::Digest::SHA256.hexdigest("object"), Base64.strict_encode("object"),
    [Base64.strict_encode("reference")], [Base64.strict_encode("export")])
end

private def std_manifest : StdBundle::Manifest
  StdBundle::Manifest.new(1_u8, std_key, [std_unit])
end

private def verify_std(raw : String, key : StdBundle::Key = std_key) : StdBundle::Manifest
  StdBundle::Manifest.verify(raw, Crystal::Digest::SHA256.hexdigest(raw), key)
end

private def std_walk(type : Crystal::Type, blocker : String? = nil) : Crystal::IrSkip::Walk
  digest = Crystal::IrSkip::Digest.new(0_u64, 0_u64)
  Crystal::IrSkip::Walk.new(digest, digest, digest, blocker, [type] of Crystal::Type,
    [] of {Crystal::Def, Crystal::Type}, [] of Crystal::Const, [] of Crystal::MetaTypeVar)
end

private def std_decision(scenario : Symbol) : Array(String)
  program = Crystal::Program.new
  analysis = StdBundle::Dependencies.new("/std/")
  analysis.declaration(program.string, Crystal::Location.new("/std/string.cr", 1, 1))
  analysis.declaration(program.int32, Crystal::Location.new("/app/one.cr", 1, 1)) if scenario == :unrelated
  analysis.declaration(program.string, nil) if scenario == :missing
  analysis.record_walk("utf8", std_walk(program.string, scenario == :incomplete ? "unresolved" : nil)) unless scenario == :absent
  plan = StdBundle::Plan.new(nil, std_key)
  analysis.select_units(plan, IO::Memory.new)
  plan.list_of_labels
end

describe Crystal::Compiler do
  describe "#release_module_bitcode?" do
    it "restores the ordinary whole-module policy when leaving the split layout" do
      compiler = Crystal::Compiler.new
      compiler.release_module_bitcode = true
      compiler.release_module_bitcode?.should be_true
      compiler.std_units = true
      compiler.release_module_bitcode?.should be_false
      compiler.std_units = false
      compiler.release_module_bitcode?.should be_true
    end

    context "at the boundary" do
      it "uses partition records when the optional setting is missing" do
        compiler = Crystal::Compiler.new
        compiler.std_units = true
        compiler.release_module_bitcode?.should be_false
      end
    end

    context "just past the boundary" do
      it "refuses a whole-module shortcut enabled after unit selection" do
        compiler = Crystal::Compiler.new
        compiler.std_units = true
        compiler.release_module_bitcode = true
        compiler.release_module_bitcode?.should be_false
      end
    end
  end
end

describe Crystal::PrebuiltStd::Key do
  describe "#verify" do
    it "accepts a full commit and rejects a shortened or missing one" do
      std_key.verify(std_key)
      {"1" * 39, ""}.each do |commit|
        short = std_key.copy_with(compiler_commit: commit)
        expect_raises(StdBundle::Refusal, "compiler commit mismatch") { short.verify(short) }
      end
    end

    it "requires every field even under a new trusted manifest digest" do
      {
        {std_key.copy_with(compiler_commit: "a" * 40), "compiler commit"},
        {std_key.copy_with(compiler_sha256: "b" * 64), "compiler SHA256"},
        {std_key.copy_with(target_triple: "aarch64-unknown-linux-gnu"), "target triple"},
        {std_key.copy_with(flags_sha256: "c" * 64), "flags"},
        {std_key.copy_with(llvm_version: "21.1.9"), "LLVM version"},
      }.each do |key, field|
        expect_raises(StdBundle::Refusal, "#{field} mismatch") { verify_std(std_manifest.copy_with(key: key).to_json) }
      end
    end
    context "at the boundary" do
      it "accepts an exactly pinned key after serialization" do
        StdBundle::Key.from_json(std_key.to_json).verify(std_key).should be_nil
      end
    end

    context "just past the boundary" do
      it "rejects a one-character binary digest change" do
        expect_raises(StdBundle::Refusal, "compiler SHA256") { std_key.copy_with(compiler_sha256: "1" + "2" * 63).verify(std_key) }
      end
    end
  end
end

describe Crystal::PrebuiltStd::Manifest do
  describe ".verify" do
    it "decodes exactly one unsigned version byte and admits only the supported version" do
      raw = std_manifest.to_json
      field = %("format_version":1)
      verify_std(raw).format_version.should be_a(UInt8)
      last = raw.sub(field, %("format_version":255))
      StdBundle::Manifest.from_json(last).format_version.should eq(UInt8::MAX)
      expect_raises(StdBundle::Refusal, "unsupported manifest format") { verify_std(last) }
      {"-1", "256"}.each do |version|
        expect_raises(StdBundle::Refusal, "malformed manifest") { verify_std(raw.sub(field, %("format_version":#{version}))) }
      end
      expect_raises(StdBundle::Refusal, "malformed manifest") { verify_std(raw.sub("#{field},", "")) }
    end

    it "requires a separate digest before decoding anything" do
      raw = std_manifest.to_json
      verify_std(raw).should eq(std_manifest)
      expect_raises(StdBundle::Refusal, "missing manifest") { StdBundle::Manifest.verify(raw, nil, std_key) }
      expect_raises(StdBundle::Refusal, "SHA256 mismatch") { StdBundle::Manifest.verify("{", "0" * 64, std_key) }
      expect_raises(StdBundle::Refusal, "malformed manifest") { verify_std(%({})) }
      expect_raises(StdBundle::Refusal, "format") { verify_std(std_manifest.copy_with(format_version: 2_u8).to_json) }
    end

    it "rejects duplicate, foreign, missing and damaged objects even with a valid outer pin" do
      {[] of StdBundle::Unit, [std_unit, std_unit], [std_unit.copy_with(label: "app")]}.each do |entries|
        expect_raises(StdBundle::Refusal, "roster") { verify_std(std_manifest.copy_with(list_of_units: entries).to_json) }
      end
      {"", Base64.strict_encode("objecT")}.each do |payload|
        unit = std_unit.copy_with(payload: payload)
        expect_raises(StdBundle::Refusal, "object SHA256") { verify_std(std_manifest.copy_with(list_of_units: [unit]).to_json) }
      end
    end
    context "at the boundary" do
      it "accepts the two different supported units in one manifest" do
        pair = [std_unit, std_unit.copy_with(label: "sha1")]
        verify_std(std_manifest.copy_with(list_of_units: pair).to_json).list_of_units.should eq(pair)
      end
    end

    context "just past the boundary" do
      it "refuses an otherwise pinned manifest with one additional byte" do
        raw = std_manifest.to_json
        expect_raises(StdBundle::Refusal, "manifest SHA256") { StdBundle::Manifest.verify(raw + " ", Crystal::Digest::SHA256.hexdigest(raw), std_key) }
      end
    end
  end
end

describe Crystal::PrebuiltStd do
  describe ".read_file" do
    it "accepts the last allowed byte and refuses one more, empty, missing and linked inputs" do
      with_tempfile("std-size", "std-link") do |path, link|
        expect_raises(File::Error) { StdBundle.read_file(path) }
        File.write(path, "")
        expect_raises(StdBundle::Refusal, "size") { StdBundle.read_file(path) }
        File.write(path, "a" * StdBundle::LIMIT.to_i32)
        StdBundle.read_file(path).bytesize.should eq(StdBundle::LIMIT)
        File.symlink(path, link)
        expect_raises(StdBundle::Refusal, "regular file") { StdBundle.read_file(link) }
        File.open(path, "a") { |file| file << "b" }
        expect_raises(StdBundle::Refusal, "size") { StdBundle.read_file(path) }
      end
    end
    context "at the boundary" do
      it "reads one byte" do
        with_tempfile("one-byte") do |path|
          File.write(path, "x")
          StdBundle.read_file(path).should eq("x")
        end
      end
    end

    context "just past the boundary" do
      it "refuses zero bytes" do
        with_tempfile("zero-bytes") do |path|
          File.write(path, "")
          expect_raises(StdBundle::Refusal, "size") { StdBundle.read_file(path) }
        end
      end
    end
  end
end

describe Crystal::PrebuiltStd::Plan do
  describe "#export" do
    it "omits an empty native slot and refuses the last unit when it loses its exports" do
      with_tempfile("std-mixed", "std-dead") do |mixed, dead|
        errors = IO::Memory.new
        empty = std_unit.copy_with(label: "sha1", exports: [] of String)
        StdBundle::Plan.new(mixed, std_key).export([std_unit, empty], errors)
        verify_std(File.read(File.join(mixed, "manifest.json"))).should eq(std_manifest)
        errors.to_s.should contain("prebuilt std: sha1 has no live exports, omitting")
        expect_raises(StdBundle::Refusal, "no eligible std units") do
          StdBundle::Plan.new(dead, std_key).export([empty], errors)
        end
        Dir.exists?(dead).should be_false
      end
    end

    it "round trips a unit through disk and the object stage and preserves the published directory" do
      with_tempfile("std-publish") do |directory|
        errors = IO::Memory.new
        publisher = StdBundle::Plan.new(directory, std_key)
        publisher.export([std_unit], errors)
        raw = File.read(File.join(directory, "manifest.json"))
        pin = Crystal::Digest::SHA256.hexdigest(raw)
        errors.to_s.should contain(pin)
        expect_raises(File::Error) { publisher.export([std_unit], errors) }
        recipient = StdBundle::Plan.new(nil, std_key)
        recipient.list_of_labels << "utf8"
        recipient.load(directory, pin, std_key, errors)
        StdBundle::Plan.from_json(recipient.to_json).list_of_units.should eq([std_unit])
      end
    end
    context "at the boundary" do
      it "publishes in a new directory" do
        with_tempfile("std-create") do |path|
          StdBundle::Plan.new(path, std_key).export([std_unit], IO::Memory.new)
          verify_std(File.read(File.join(path, "manifest.json"))).should eq(std_manifest)
        end
      end
    end

    context "just past the boundary" do
      it "refuses an empty set before creating a directory" do
        with_tempfile("std-empty") do |path|
          expect_raises(StdBundle::Refusal, "no eligible") { StdBundle::Plan.new(path, std_key).export([] of StdBundle::Unit, IO::Memory.new) }
          Dir.exists?(path).should be_false
        end
      end
    end
  end
end

describe Crystal::PrebuiltStd::Dependencies do
  describe "#label_for" do
    it "requires a std definition and an exact owner" do
      analysis = StdBundle::Dependencies.new("/std/")
      signature = "*Crystal::Mica::Core::UTF8::valid_from?<Pointer(UInt8), Int32, Int32>:Bool"
      location = Crystal::Location.new("/std/crystal/mica/core/utf8.cr", 1, 1)
      analysis.label_for(signature, location).should eq("utf8")
      analysis.label_for(signature, nil).should be_nil
      analysis.label_for(signature, Crystal::Location.new("/std2/crystal/mica/core/utf8.cr", 1, 1)).should be_nil
      analysis.label_for(signature.sub("UTF8", "UTF8Extra"), location).should be_nil
    end
    context "at the boundary" do
      it "permits a digest implementation in its original source" do
        name = "*Digest::SHA1@Crystal::Beryl::Crypto::Compatibility::SecureHashAlgorithm1#compress_with_portable_code<Slice(UInt8)>:Nil"
        location = Crystal::Location.new("/std/crystal/vendor/beryl/crypto/compatibility/secure_hash_algorithm_1.cr", 1, 1)
        analysis = StdBundle::Dependencies.new("/std/")
        analysis.label_for(name, location).should eq("sha1")
        analysis.label_for(name.sub("@", "~at~"), location).should eq("sha1")
        analysis.label_for(name.sub("@", "~at"), location).should be_nil
        analysis.label_for(name.sub("@", ""), location).should be_nil
      end
    end

    context "just past the boundary" do
      it "rejects the same receiver signature in project code" do
        name = "*Digest::SHA1@Crystal::Beryl::Crypto::Compatibility::SecureHashAlgorithm1#compress_with_portable_code<Slice(UInt8)>:Nil"
        StdBundle::Dependencies.new("/std/").label_for(name, Crystal::Location.new("/app/sha1.cr", 1, 1)).should be_nil
      end
    end
  end

  describe "#declaration" do
    it "resolves a reopening in either declaration order and rebuilds only the affected unit" do
      program = Crystal::Program.new
      std = Crystal::Location.new("/std/string.cr", 1, 1)
      local = Crystal::Location.new("/project/lib/ext.cr", 1, 1)
      { {std, local}, {local, std} }.each do |first, second|
        analysis = StdBundle::Dependencies.new("/std/")
        analysis.declaration(program.string, first)
        analysis.declaration(program.string.metaclass, second)
        analysis.record_walk("utf8", std_walk(program.string))
        analysis.record_walk("sha1", std_walk(program.int32))
        plan = StdBundle::Plan.new(nil, std_key)
        errors = IO::Memory.new
        analysis.select_units(plan, errors)
        plan.list_of_labels.should eq(["sha1"])
        errors.to_s.should contain("reopened or overridden String")
      end
    end
    context "at the boundary" do
      it "accepts a different external type" do
        std_decision(:unrelated).should eq(["utf8"])
      end
    end

    context "just past the boundary" do
      it "treats a missing source for a known type as external" do
        std_decision(:missing).should be_empty
      end
    end
  end

  describe "#record_walk" do
    it "refuses incomplete evidence for any function in a unit" do
      analysis = StdBundle::Dependencies.new("/std/")
      program = Crystal::Program.new
      analysis.record_walk("utf8", std_walk(program.string, "unknown node"))
      analysis.record_walk("utf8", std_walk(program.int32))
      plan = StdBundle::Plan.new(nil, std_key)
      errors = IO::Memory.new
      analysis.select_units(plan, errors)
      plan.list_of_labels.should be_empty
      errors.to_s.should contain("unknown node")
    end
    context "at the boundary" do
      it "accepts one complete walk" do
        std_decision(:one).should eq(["utf8"])
      end
    end

    context "just past the boundary" do
      it "rejects the first incomplete walk" do
        std_decision(:incomplete).should be_empty
      end
    end
  end

  describe "#select_units" do
    it "revokes the previous selection and loaded bytes at the first external declaration" do
      program = Crystal::Program.new
      analysis = StdBundle::Dependencies.new("/std/")
      analysis.declaration(program.string, Crystal::Location.new("/std/string.cr", 1, 1))
      plan = StdBundle::Plan.new(nil, std_key)
      labels = plan.list_of_labels
      errors = IO::Memory.new
      analysis.select_units(plan, errors)
      labels.should be_empty
      analysis.record_walk("utf8", std_walk(program.string))
      analysis.record_walk("sha1", std_walk(program.int32))
      analysis.select_units(plan, errors)
      labels.should eq(["utf8", "sha1"])
      plan.list_of_units << std_unit
      analysis.declaration(program.string, Crystal::Location.new("/app/ext.cr", 1, 1))
      analysis.select_units(plan, errors)
      labels.should eq(["sha1"])
      plan.list_of_units.should be_empty
      errors.to_s.should contain("utf8 reopened or overridden String")
    end

    it "keeps a complete unit with standard-only reopenings and declines absent units" do
      analysis = StdBundle::Dependencies.new("/std/")
      program = Crystal::Program.new
      analysis.declaration(program.string, Crystal::Location.new("/std/string.cr", 1, 1))
      analysis.declaration(program.string, Crystal::Location.new("/std/string/extensions.cr", 1, 1))
      analysis.record_walk("utf8", std_walk(program.string))
      plan = StdBundle::Plan.new(nil, std_key)
      analysis.select_units(plan, IO::Memory.new)
      plan.list_of_labels.should eq(["utf8"])
    end
    context "at the boundary" do
      it "selects only the observed complete label" do
        std_decision(:one).should eq(["utf8"])
      end
    end

    context "just past the boundary" do
      it "refuses a unit with no observations" do
        std_decision(:absent).should be_empty
      end
    end
  end
end

private def with_std_record(&) : Nil
  with_tempfile("unit.o") do |path|
    File.write(path, "unit")
    stamp = Crystal::CachedObjectRecord::FileStamp.of?(path) || fail "missing object stamp"
    record = Crystal::PartitionObjectRecord.new("4" * 64, ["ref\xff"], ["export"], stamp)
    yield path, record
  end
end

describe Crystal::PrebuiltStd::Unit do
  describe ".capture" do
    it "keeps the current input hash and live exports" do
      with_std_record do |path, record|
        unit = StdBundle::Unit.capture("utf8", path, record)
        unit.list_of_exports.should eq(["export"])
        unit.bitcode_hash.should eq(record.bitcode_hash)
      end
    end

    context "at the boundary" do
      it "round trips LLVM symbol bytes outside UTF-8" do
        with_std_record do |path, record|
          unit = StdBundle::Unit.capture("utf8", path, record)
          StdBundle::Unit.from_json(unit.to_json).list_of_references.should eq(["ref\xff"])
        end
      end
    end

    context "just past the boundary" do
      it "refuses a record when the current object grew by a byte" do
        with_std_record do |path, record|
          File.write(path, "unit!")
          expect_raises(StdBundle::Refusal, "stale") { StdBundle::Unit.capture("utf8", path, record) }
        end
      end
    end
  end

  describe "#object_bytes" do
    it "returns the exact verified payload" do
      String.new(std_unit.object_bytes).should eq("object")
    end

    context "at the boundary" do
      it "accepts a nonempty byte sequence with a matching hash" do
        single = std_unit.copy_with(payload: Base64.strict_encode("x"), sha256: Crystal::Digest::SHA256.hexdigest("x"))
        String.new(single.object_bytes).should eq("x")
      end
    end

    context "just past the boundary" do
      it "rejects empty bytes even under their own hash" do
        empty = std_unit.copy_with(payload: "", sha256: Crystal::Digest::SHA256.hexdigest(""))
        expect_raises(StdBundle::Refusal, "object SHA256") { empty.object_bytes }
      end
    end
  end
end

private def import_std(label : String, pin : String?) : Array(StdBundle::Unit)
  with_tempfile("std-import") do |path|
    Dir.mkdir(path)
    File.write(File.join(path, "manifest.json"), std_manifest.to_json)
    recipient = StdBundle::Plan.new(nil, std_key)
    recipient.list_of_labels << label
    recipient.load(path, pin, std_key, IO::Memory.new)
    return recipient.list_of_units
  end
end

describe Crystal::PrebuiltStd::Plan do
  describe "#load" do
    it "explains a partial bundle and revokes the omitted unit's warm record" do
      with_tempfile("std-partial", "partial.o", "partial.partition") do |directory, object, path|
        errors = IO::Memory.new
        StdBundle::Plan.new(directory, std_key).export([std_unit], errors)
        plan = StdBundle::Plan.new(nil, std_key)
        plan.list_of_labels << "utf8" << "sha1"
        plan.list_of_units << std_unit.copy_with(label: "sha1")
        plan.seed("sha1", std_unit.bitcode_hash, object, path, errors).should_not be_nil
        File.exists?(path).should be_true
        held = plan.list_of_units
        plan.load(directory, Crystal::Digest::SHA256.hexdigest(std_manifest.to_json), std_key, errors)
        held.should eq([std_unit])
        plan.seed("sha1", std_unit.bitcode_hash, object, path, errors).should be_nil
        File.exists?(path).should be_false
        plan.seed("utf8", std_unit.bitcode_hash, object, path, errors).should eq(std_unit)
        errors.to_s.should contain("prebuilt std: sha1 absent from package, rebuilding")
      end
    end

    it "rejects a legacy empty implementation and preserves the other unit" do
      with_tempfile("std-empty") do |directory|
        empty = std_unit.copy_with(label: "sha1", exports: [] of String)
        raw = std_manifest.copy_with(list_of_units: [std_unit, empty]).to_json
        Dir.mkdir(directory)
        File.write(File.join(directory, "manifest.json"), raw)
        plan = StdBundle::Plan.new(nil, std_key)
        plan.list_of_labels << "utf8" << "sha1"
        errors = IO::Memory.new
        plan.load(directory, Crystal::Digest::SHA256.hexdigest(raw), std_key, errors)
        plan.list_of_units.should eq([std_unit])
        errors.to_s.should contain("prebuilt std: sha1 has no live exports, rebuilding")
      end
    end

    it "drops prior entries on the first failed verification and recovers without duplicates" do
      with_tempfile("std-reload") do |directory|
        errors = IO::Memory.new
        StdBundle::Plan.new(directory, std_key).export([std_unit], errors)
        pin = Crystal::Digest::SHA256.hexdigest(std_manifest.to_json)
        plan = StdBundle::Plan.new(nil, std_key)
        plan.list_of_labels << "utf8"
        entries = plan.list_of_units
        entries.should be_empty
        plan.load(directory, pin, std_key, errors)
        entries.should eq([std_unit])
        plan.load(directory, nil, std_key, errors)
        errors.to_s.should contain("missing manifest SHA256")
        entries.should be_empty
        plan.load(directory, pin, std_key, errors)
        plan.load(directory, pin, std_key, errors)
        entries.should eq([std_unit])
      end
    end

    it "loads a matching recipient" do
      import_std("utf8", Crystal::Digest::SHA256.hexdigest(std_manifest.to_json)).should eq([std_unit])
    end

    context "at the boundary" do
      it "loads zero objects when the one requested is unavailable" do
        import_std("sha1", Crystal::Digest::SHA256.hexdigest(std_manifest.to_json)).should be_empty
      end
    end

    context "just past the boundary" do
      it "refuses an unpinned package" do
        import_std("utf8", nil).should be_empty
      end
    end
  end
end

# Run the real top-level pass so aliases and expanded locations use the
# resolved owner, even if the body never gets called.
private def std_top_level(source : String, filename : String = "/app/main.cr") : String
  program = Crystal::Program.new
  analysis = StdBundle::Dependencies.new("/std/")
  program.std_dependencies = analysis
  analysis.declaration(program.string, Crystal::Location.new("/std/string.cr", 1, 1))
  program.top_level_semantic(program.normalize(parse(source, filename: filename)))
  analysis.record_walk("utf8", std_walk(program.string))
  errors = IO::Memory.new
  analysis.select_units(StdBundle::Plan.new(nil, std_key), errors)
  errors.to_s
end

describe Crystal::TopLevelVisitor do
  describe "#visit" do
    it "tracks the resolved receiver of a class method" do
      std_top_level("def String.example; 1; end").should contain("overridden String")
    end

    context "at the boundary" do
      it "allows a class method on an unrelated type" do
        std_top_level("class Elsewhere; end; def Elsewhere.example; 1; end").should be_empty
      end
    end

    context "just past the boundary" do
      it "rejects an unresolved receiver before reuse" do
        expect_raises(Crystal::TypeException) { std_top_level("def UnknownReceiver.example; 1; end") }
      end
    end
  end

  describe "#attach_doc" do
    it "recognizes a project reopening with documentation disabled" do
      std_top_level("class String; end").should contain("overridden String")
    end

    context "at the boundary" do
      it "accepts a declaration inside the std source root" do
        std_top_level("class String; end", "/std/extra.cr").should be_empty
      end
    end

    context "just past the boundary" do
      it "refuses a sibling root with an overlapping prefix" do
        std_top_level("class String; end", "/std2/extra.cr").should_not be_empty
      end
    end
  end
end

private def seed_std(input : String?) : String?
  with_tempfile("std-receive.o", "std-receive.partition") do |object, record_path|
    plan = StdBundle::Plan.new(nil, std_key)
    plan.list_of_units << std_unit
    if entry = plan.seed("utf8", input, object, record_path, IO::Memory.new)
      record = Crystal::PartitionObjectRecord.read?(record_path) || fail "missing received record"
      record.describes?(input, object).should be_true
      record.list_of_exports.should eq(entry.list_of_exports)
      return File.read(object)
    end
    File.exists?(object).should be_false
    File.exists?(record_path).should be_false
    return nil
  end
end

describe Crystal::PrebuiltStd::Plan do
  describe "#seed" do
    it "withdraws a warm record as soon as the unit becomes ineligible, then accepts a new verified seed" do
      with_tempfile("warm.o", "warm.partition") do |object, path|
        plan = StdBundle::Plan.new(nil, std_key)
        plan.list_of_units << std_unit
        errors = IO::Memory.new
        input = std_unit.bitcode_hash
        Crystal::PartitionObjectRecord.read?(path).should be_nil
        plan.seed("utf8", input, object, path, errors).should eq(std_unit)
        prior = Crystal::PartitionObjectRecord.read?(path) || fail "missing warm record"
        prior.describes?(input, object).should be_true
        declined = StdBundle::Plan.new(nil, std_key)
        declined.seed("utf8", input, object, path, errors).should be_nil
        Crystal::PartitionObjectRecord.read?(path).should be_nil
        File.read(object).should eq("object")
        plan.seed("utf8", input, object, path, errors).should eq(std_unit)
        current = Crystal::PartitionObjectRecord.read?(path) || fail "missing replacement record"
        current.describes?(input, object).should be_true
        plan.seed("utf8", nil, object, path, errors).should be_nil
        Crystal::PartitionObjectRecord.read?(path).should be_nil
      end
    end

    it "publishes matching bytes and a local partition record" do
      seed_std(std_unit.bitcode_hash).should eq("object")
    end

    context "at the boundary" do
      it "matches all 64 digits of the input hash" do
        seed_std("4" * 64).should eq("object")
      end
    end

    context "just past the boundary" do
      it "keeps the local cache empty for a one-digit change or a missing hash" do
        seed_std("4" * 63 + "5").should be_nil
        seed_std(nil).should be_nil
      end
    end
  end
end

{% skip_file unless flag?(:darwin) || (flag?(:linux) && !flag?(:android)) %}

describe Crystal::Compiler do
  describe "#compile" do
    context "at the boundary" do
      it "starts the first split program without a prior selection" do
        with_tempfile("std-first.cr") do |filename|
          compiler = Crystal::Compiler.new
          compiler.std_units = true
          compiler.no_codegen = true
          compiler.compile_configure_program(Crystal::Compiler::Source.new(filename, "1"), filename) do |program|
            program.std_dependencies.should_not be_nil
            compiler.std_plan.should be_nil
          end
          compiler.std_plan.should be_nil
        end
      end
    end

    context "just past the boundary" do
      it "clears a prior import even if the next compilation stops after typing" do
        with_tempfile("std-typed.cr") do |filename|
          compiler = Crystal::Compiler.new
          imported = StdBundle::Plan.new(nil, std_key)
          imported.list_of_units << std_unit
          compiler.std_plan = imported
          compiler.no_codegen = true
          compiler.compile(Crystal::Compiler::Source.new(filename, "1"), filename)
          compiler.std_plan.should be_nil
          imported.list_of_units.should eq([std_unit])
        end
      end
    end

    it "withdraws a prior publisher before an ordinary program is analyzed" do
      with_tempfile("std-exit") do |directory|
        Dir.mkdir(directory)
        source = Crystal::Compiler::Source.new(File.join(directory, "app.cr"), "puts 1")
        File.write(source.filename, "puts 1")
        compiler = Crystal::Compiler.new
        compiler.release!
        compiler.release_units = 4
        compiler.release_partition_workers = 2
        compiler.n_threads = 2
        compiler.std_units = true
        compiler.compile(source, File.join(directory, "split"))
        # Embedded spec binaries may lack a full build commit. Use a pinned
        # publisher to reproduce the state left by a successful export.
        bundle = File.join(directory, "bundle")
        publisher = StdBundle::Plan.new(bundle, std_key)
        publisher.list_of_labels << "utf8"
        publisher.export([std_unit], IO::Memory.new)
        compiler.std_plan = publisher
        compiler.std_units = false
        compiler.std_plan.should eq(publisher)
        compiler.compile_configure_program(source, File.join(directory, "ordinary")) do |program|
          program.std_dependencies.should be_nil
          compiler.std_plan.should be_nil
        end
        compiler.std_plan.should be_nil
        File.read(File.join(bundle, "manifest.json")).should eq(std_manifest.to_json)
      end
    end
  end
end

private def std_generated_labels(label : String, source : String) : Array(String)
  with_tempfile(label) do |directory|
    Dir.mkdir_p(directory)
    filename = File.join(directory, "app.cr")
    File.write(filename, source)
    compiler = Crystal::Compiler.new
    compiler.release!
    compiler.std_units = true
    compiler.release_units = 4
    compiler.release_partition_workers = 2
    compiler.n_threads = 2
    result = compiler.compile(Crystal::Compiler::Source.new(filename, source), File.join(directory, "run"))
    analysis = result.program.std_dependencies || fail "missing dependency tracker"
    plan = StdBundle::Plan.new(nil, std_key)
    analysis.select_units(plan, IO::Memory.new)
    return plan.list_of_labels
  end
end

describe Crystal::CodeGenVisitor do
  describe "#codegen_fun" do
    it "collects dependencies for real standard library functions" do
      std_generated_labels("std-both", "require \"digest/sha1\"\nputs Crystal::Mica::Core::UTF8.first_invalid_offset(ARGV[0].to_slice)\nputs Digest::SHA1.hexdigest(ARGV[0])").should eq(["utf8", "sha1"])
    end

    context "at the boundary" do
      it "marks the validator on a program with a separate user module" do
        std_generated_labels("std-ordinary", "module UTF8; end\nputs Crystal::Mica::Core::UTF8.first_invalid_offset(ARGV[0].to_slice)").should contain("utf8")
      end
    end

    context "just past the boundary" do
      it "withdraws the validator when its actual owner is reopened" do
        std_generated_labels("std-changed", "module Crystal::Mica::Core::UTF8; end\nputs Crystal::Mica::Core::UTF8.first_invalid_offset(ARGV[0].to_slice)").should_not contain("utf8")
      end
    end
  end
end

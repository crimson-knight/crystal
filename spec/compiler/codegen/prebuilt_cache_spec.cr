require "../../spec_helper"

private def with_release_prebuilt_cache(with_stable_numbering : Bool = true, & : Crystal::PrebuiltCache ->) : Nil
  with_tempdir do
    Dir.mkdir("local")
    Dir.mkdir("recipient")
    File.write("local/bc_flags.o3", "settings")
    2.times do |index|
      stem = "local/_main.o3.p#{index}of2"
      File.write("#{stem}.o", "object#{index}")
      Crystal::PartitionObjectRecord.write("#{stem}.partition", "hash#{index}", ["used"], ["exported"], "#{stem}.o")
    end
    if with_stable_numbering
      numbering = Crystal::StableNumbering.new
      numbering.type_ids_by_stable_key["String"] = 1
      numbering.save("local")
    end
    key = Crystal::PrebuiltCache::Key.new("1.22.3", "a" * 64, "b" * 64, "aarch64-apple-macosx26.5", "c" * 64)
    cache = Crystal::PrebuiltCache.new(key, 2, "settings", Crystal::PrebuiltCache::MODE_RELEASE_PARTITIONS, "bc_flags.o3", ".o")
    cache.export("local", "bundle")
    yield cache
  end
end

private def with_multi_module_prebuilt_cache(& : Crystal::PrebuiltCache ->) : Nil
  with_tempdir do
    Dir.mkdir("local")
    Dir.mkdir("recipient")
    File.write("local/bc_flags.o3", "mm-settings")
    File.write("local/ignored_unit.bc", "bitcode-that-must-not-be-exported")
    File.write("local/incremental_cache.json", "{}")
    numbering = Crystal::StableNumbering.new
    numbering.type_ids_by_stable_key["String"] = 1
    numbering.save("local")

    manifest = Crystal::IrSkip::Manifest.new("salt-value")
    manifest.save("local")

    {"Framework.o3", "Stdlib.o3"}.each_with_index do |stem, index|
      object_path = "local/#{stem}.o"
      hash_path = "local/#{stem}.hash"
      File.write(object_path, "mm-object-#{index}")
      stamp = Crystal::CachedObjectRecord::FileStamp.of?(object_path)
      raise "missing stamp" unless stamp
      record = Crystal::CachedObjectRecord.new("modhash#{index}", [stamp])
      File.write(hash_path, record.to_json)
    end

    key = Crystal::PrebuiltCache::Key.new("1.22.3", "a" * 64, "b" * 64, "aarch64-apple-macosx26.5", "c" * 64)
    cache = Crystal::PrebuiltCache.new(key, 1, "mm-settings", Crystal::PrebuiltCache::MODE_MULTI_MODULE, "bc_flags.o3", ".o")
    cache.export("local", "bundle")
    yield cache
  end
end

private def refuse_prebuilt(cache : Crystal::PrebuiltCache, reason : String) : Nil
  expect_raises(Crystal::PrebuiltCache::Refusal, reason) { cache.seed("bundle", "recipient") }
  Dir.empty?("recipient").should be_true
  Dir.children(".").sort.should eq(%w(bundle local recipient))
end

describe Crystal::PrebuiltCache do
  describe "release_partitions mode" do
    it "seeds partition objects and stable_numbering.json and rebinds their stamps" do
      with_release_prebuilt_cache do |cache|
        seeded = cache.seed("bundle", "recipient")
        seeded.should eq(2)
        File.read("recipient/bc_flags.o3").should eq("settings")
        File.file?("recipient/#{Crystal::PrebuiltCache::PORTABLE_PATHS_MARKER}").should be_true
        loaded_numbering = Crystal::StableNumbering.load("recipient")
        loaded_numbering.type_ids_by_stable_key["String"]?.should eq(1)
        2.times do |index|
          stem = "recipient/_main.o3.p#{index}of2"
          record = Crystal::PartitionObjectRecord.from_json(File.read("#{stem}.partition"))
          record.describes?("hash#{index}", "#{stem}.o").should be_true
          record.describes?("different", "#{stem}.o").should be_false
          record.list_of_exports.should eq(["exported"])
          record.list_of_referenced_names.should eq(["used"])
          File.read("#{stem}.o").should eq("object#{index}")
        end
      end
    end

    it "also seeds non-incremental release partition bundles without stable_numbering.json" do
      with_release_prebuilt_cache(with_stable_numbering: false) do |cache|
        seeded = cache.seed("bundle", "recipient")
        seeded.should eq(2)
        File.exists?("recipient/#{Crystal::StableNumbering::FILENAME}").should be_false
        2.times do |index|
          stem = "recipient/_main.o3.p#{index}of2"
          record = Crystal::PartitionObjectRecord.from_json(File.read("#{stem}.partition"))
          record.describes?("hash#{index}", "#{stem}.o").should be_true
        end
      end
    end

    {
      {"compiler_version", "compiler version"},
      {"compiler_sha256", "compiler SHA256"},
      {"flags_sha256", "flags"},
      {"target_triple", "target triple"},
      {"shard_lock_sha256", "shard.lock"},
    }.each do |field, label|
      it "refuses a changed #{field}" do
        with_release_prebuilt_cache do |cache|
          path = "bundle/manifest.json"
          prefix = %("#{field}":")
          File.write(path, File.read(path).sub(prefix, "#{prefix}x"))
          refuse_prebuilt(cache, "#{label} mismatch")
        end
      end

      it "refuses a missing #{field}" do
        with_release_prebuilt_cache do |cache|
          path = "bundle/manifest.json"
          File.write(path, File.read(path).sub(/"#{field}":"[^"]*",?/, "").sub(",}", "}"))
          expect_raises(JSON::ParseException, field) { cache.seed("bundle", "recipient") }
          Dir.empty?("recipient").should be_true
        end
      end
    end

    it "rejects one changed object byte with identical file size" do
      with_release_prebuilt_cache do |cache|
        File.write("bundle/_main.o3.p1of2.o", "object0")
        refuse_prebuilt(cache, "SHA256 mismatch for _main.o3.p1of2.o")
      end
    end

    it "verifies every file hash before parsing any partition record" do
      with_release_prebuilt_cache do |cache|
        path = "bundle/_main.o3.p1of2.partition"
        File.write(path, File.read(path).sub("hash1", "hash2"))
        refuse_prebuilt(cache, "SHA256 mismatch for _main.o3.p1of2.partition")
      end
    end

    it "rejects one changed byte in stable_numbering.json" do
      with_release_prebuilt_cache do |cache|
        path = "bundle/#{Crystal::StableNumbering::FILENAME}"
        File.write(path, File.read(path).sub("String", "Strinh"))
        refuse_prebuilt(cache, "SHA256 mismatch for #{Crystal::StableNumbering::FILENAME}")
      end
    end

    it "refuses a missing manifest" do
      with_release_prebuilt_cache do |cache|
        File.delete("bundle/manifest.json")
        expect_raises(File::Error, "manifest.json") { cache.seed("bundle", "recipient") }
        Dir.empty?("recipient").should be_true
      end
    end

    it "refuses an oversized manifest one byte above MAX_MANIFEST_BYTES" do
      with_release_prebuilt_cache do |cache|
        File.write("bundle/manifest.json", "x" * (Crystal::PrebuiltCache::MAX_MANIFEST_BYTES + 1))
        refuse_prebuilt(cache, "oversized manifest")
      end
    end

    it "refuses a foreign file or a missing pair member" do
      with_release_prebuilt_cache do |cache|
        File.write("bundle/infer_program.bin", "snapshot")
        refuse_prebuilt(cache, "roster mismatch")
        File.delete("bundle/infer_program.bin")
        File.delete("bundle/_main.o3.p0of2.o")
        refuse_prebuilt(cache, "roster mismatch")
      end
    end

    it "refuses traversal paths, duplicate entries, wrong format_version, wrong mode, and duplicate JSON keys" do
      with_release_prebuilt_cache do |cache|
        path = "bundle/manifest.json"
        encoded = File.read(path)
        ["../outside", "_main.o3.p0of2.o"].each do |replacement|
          File.write(path, encoded.sub("_main.o3.p1of2.o", replacement))
          refuse_prebuilt(cache, "roster mismatch")
        end
        File.write(path, encoded.sub(%("format_version":1), %("format_version":2)))
        refuse_prebuilt(cache, "format version mismatch")
        File.write(path, encoded.sub(%("mode":"release_partitions"), %("mode":"multi_module")))
        refuse_prebuilt(cache, "cache mode mismatch")
        File.write(path, encoded.sub("{", %({"format_version":1,)))
        refuse_prebuilt(cache, "noncanonical manifest")
      end
    end

    it "keeps existing local files intact when local cache is already populated" do
      with_release_prebuilt_cache do |cache|
        File.write("recipient/bc_flags.o3", "local")
        expect_raises(Crystal::PrebuiltCache::Refusal, "populated") { cache.seed("bundle", "recipient") }
        File.read("recipient/bc_flags.o3").should eq("local")
      end
    end

    {% unless flag?(:win32) %}
      it "refuses a symbolic link inside the bundle even with matching contents" do
        with_release_prebuilt_cache do |cache|
          path = "bundle/_main.o3.p1of2.o"
          File.delete(path)
          File.symlink("../local/_main.o3.p1of2.o", path)
          refuse_prebuilt(cache, "regular file")
        end
      end
    {% end %}
  end

  describe "multi_module mode" do
    it "exports .o, .hash, stable_numbering.json, and ir_skip_manifest.bin while omitting .bc and local incremental_cache.json" do
      with_multi_module_prebuilt_cache do |cache|
        Dir.children("bundle").any?(&.ends_with?(".bc")).should be_false
        Dir.children("bundle").includes?("incremental_cache.json").should be_false
        seeded = cache.seed("bundle", "recipient")
        seeded.should eq(2)
        File.read("recipient/bc_flags.o3").should eq("mm-settings")
        File.file?("recipient/#{Crystal::PrebuiltCache::PORTABLE_PATHS_MARKER}").should be_true
        Crystal::IrSkip::Manifest.load?("recipient", "salt-value").should_not be_nil
        {"Framework.o3", "Stdlib.o3"}.each_with_index do |stem, index|
          record = Crystal::CachedObjectRecord.read?("recipient/#{stem}.hash")
          record.should_not be_nil
          if record
            record.describes_objects?(["recipient/#{stem}.o"]).should be_true
            record.module_hash.should eq("modhash#{index}")
          end
        end
      end
    end

    it "rejects a one-byte edit in a multi-module .o or ir_skip_manifest.bin" do
      with_multi_module_prebuilt_cache do |cache|
        File.write("bundle/Framework.o3.o", "mm-object-9")
        refuse_prebuilt(cache, "SHA256 mismatch for Framework.o3.o")
      end

      with_multi_module_prebuilt_cache do |cache|
        path = "bundle/#{Crystal::IrSkip::FILENAME}"
        bytes = File.read(path).to_slice.dup
        bytes[0] = bytes[0] ^ 1_u8
        File.open(path, "wb") { |file| file.write(bytes) }
        refuse_prebuilt(cache, "SHA256 mismatch for #{Crystal::IrSkip::FILENAME}")
      end
    end
  end

  describe "portable path normalization helpers" do
    it "normalizes toolchain roots in CRYSTAL_PATH while preserving user entries" do
      raw = ["lib", "/opt/toolchain/share/agent-crystal/src", "/custom/shards"].join(Process::PATH_DELIMITER)
      normalized = Crystal::PrebuiltCache.normalize_toolchain_env_value(raw, "/opt/toolchain")
      normalized.should eq(["lib", "$TOOLCHAIN/share/agent-crystal/src", "/custom/shards"].join(Process::PATH_DELIMITER))
    end

    it "normalizes project and stdlib paths in Program#portable_source_path with dirname/basename round-trip" do
      program = Crystal::Program.new
      program.portable_cache_paths = true
      program.portable_project_root = "/Users/dev/app_alpha"
      program.portable_stdlib_root = "/opt/crystal/share/src"

      nested = program.portable_source_path("/Users/dev/app_alpha/lib/amber/src/amber.cr")
      nested.should eq("lib/amber/src/amber.cr")
      "#{File.dirname(nested)}/#{File.basename(nested)}".should eq(nested)

      top_level = program.portable_source_path("/Users/dev/app_alpha/app.cr")
      top_level.should eq("./app.cr")
      "#{File.dirname(top_level)}/#{File.basename(top_level)}".should eq(top_level)

      stdlib_file = program.portable_source_path("/opt/crystal/share/src/string.cr")
      stdlib_file.should eq("$STDLIB/string.cr")
      "#{File.dirname(stdlib_file)}/#{File.basename(stdlib_file)}".should eq(stdlib_file)
    end

    it "removes registered staging directories through cleanup_staging_directories" do
      with_tempdir do
        staging = File.join(Dir.current, ".prebuilt-test-cleanup")
        Dir.mkdir(staging, 0o700)
        Crystal::PrebuiltCache.register_staging_directory(staging)
        Dir.exists?(staging).should be_true
        Crystal::PrebuiltCache.cleanup_staging_directories
        Dir.exists?(staging).should be_false
      end
    end
  end
end

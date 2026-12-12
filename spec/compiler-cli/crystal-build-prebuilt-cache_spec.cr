require "./spec_helper"

private def write_scaffold_fixture(directory : String, *, app_entry : String, greeting : String, shard_lock_content : String = "version: 2.0\nshards:\n  framework:\n    version: 1.0.0\n", extra_type : Bool = false) : Nil
  Dir.mkdir_p(File.join(directory, "lib", "framework", "src"))
  Dir.mkdir_p(File.join(directory, "src"))
  File.write(File.join(directory, "shard.lock"), shard_lock_content)

  File.write(File.join(directory, "lib", "framework", "src", "framework.cr"), <<-CRYSTAL)
    module Framework
      class Formatter
        @[NoInline]
        def render(label : String, count : Int32) : String
          String.build do |io|
            io << "[framework:" << label << ":" << count << "]"
          end
        end
      end

      class Router
        @[NoInline]
        def dispatch(path : String) : String
          formatter = Formatter.new
          formatter.render(path, path.bytesize)
        end
      end
    end
    CRYSTAL

  extra_code = extra_type ? <<-CRYSTAL : ""
    class ExtraResource
      def initialize(@title : String)
      end

      @[NoInline]
      def summary : String
        Framework::Formatter.new.render(@title, @title.size)
      end
    end
    CRYSTAL

  extra_call = extra_type ? %( + " " + ExtraResource.new("item").summary) : ""

  File.write(File.join(directory, "src", app_entry), <<-CRYSTAL)
    require "framework"

    #{extra_code}

    class HomeHandler
      @[NoInline]
      def call : String
        Framework::Router.new.dispatch(#{greeting.inspect})#{extra_call}
      end
    end

    puts HomeHandler.new.call
    CRYSTAL
end

describe "`crystal build --prebuilt-cache` and `--export-prebuilt-cache`" do
  it "exports a multi-module -O3 prebuilt cache without .bc files and reuses framework modules in a second app directory" do
    with_tempfile("prebuilt-cli-mm") do |work_dir|
      app_one = File.join(work_dir, "scaffold_seed_alpha")
      app_two = File.join(work_dir, "customer_app_beta")
      cache_one = File.join(work_dir, "cache_one")
      cache_two = File.join(work_dir, "cache_two")
      bundle = File.join(work_dir, "prebuilt_bundle")

      write_scaffold_fixture(app_one, app_entry: "seed_app.cr", greeting: "/seed")
      write_scaffold_fixture(app_two, app_entry: "customer_app.cr", greeting: "/articles", extra_type: true)

      export_result = capture_result_within(
        [crystal, "build", "src/seed_app.cr", "-o", "bin_seed", "-O3", "-Drelease", "--incremental", "--export-prebuilt-cache", bundle],
        env: {"CRYSTAL_CACHE_DIR" => cache_one},
        chdir: app_one
      )
      export_result.status.success?.should be_true
      File.file?(File.join(bundle, "manifest.json")).should be_true
      Dir.children(bundle).any?(&.ends_with?(".bc")).should be_false

      seeded_result = capture_result_within(
        [crystal, "build", "src/customer_app.cr", "-o", "bin_customer", "-O3", "-Drelease", "--incremental", "--stats", "--prebuilt-cache", bundle],
        env: {"CRYSTAL_CACHE_DIR" => cache_two},
        chdir: app_two
      )
      seeded_result.status.success?.should be_true
      seeded_result.error.should contain("Prebuilt cache: verified and seeded")
      seeded_result.output.should contain(".o files were reused")
      seeded_result.output.should_not contain("no previous .o files were reused")

      run_customer = capture_result_within([File.join(app_two, "bin_customer")], chdir: app_two)
      run_customer.status.success?.should be_true
      run_customer.output.strip.should eq("[framework:/articles:9] [framework:item:4]")

      # Follow-up incremental edit in app_two without passing --prebuilt-cache again
      edited_path = File.join(app_two, "src", "customer_app.cr")
      File.write(edited_path, File.read(edited_path).sub("/articles", "/updated"))
      rebuild_result = capture_result_within(
        [crystal, "build", "src/customer_app.cr", "-o", "bin_customer", "-O3", "-Drelease", "--incremental", "--stats"],
        env: {"CRYSTAL_CACHE_DIR" => cache_two},
        chdir: app_two
      )
      rebuild_result.status.success?.should be_true
      rebuild_result.output.should contain(".o files were reused")
      run_rebuilt = capture_result_within([File.join(app_two, "bin_customer")], chdir: app_two)
      run_rebuilt.output.strip.should eq("[framework:/updated:8] [framework:item:4]")
    end
  end

  it "fails closed and rebuilds cleanly from source on a 1-byte tampered cache object or a mismatched shard.lock or flag" do
    with_tempfile("prebuilt-cli-fail-closed") do |work_dir|
      app_one = File.join(work_dir, "seed_dir")
      cache_one = File.join(work_dir, "cache_one")
      bundle = File.join(work_dir, "bundle")

      write_scaffold_fixture(app_one, app_entry: "seed.cr", greeting: "/hello")
      export_result = capture_result_within(
        [crystal, "build", "src/seed.cr", "-o", "bin_seed", "--release", "--release-units", "2", "--incremental", "--export-prebuilt-cache", bundle],
        env: {"CRYSTAL_CACHE_DIR" => cache_one},
        chdir: app_one
      )
      export_result.status.success?.should be_true

      # 1. Matching key and hashes in another directory succeeds and seeds partitions
      app_ok = File.join(work_dir, "app_matching")
      write_scaffold_fixture(app_ok, app_entry: "ok.cr", greeting: "/hello")
      ok_result = capture_result_within(
        [crystal, "build", "src/ok.cr", "-o", "bin_ok", "--release", "--release-units", "2", "--incremental", "--prebuilt-cache", bundle],
        env: {"CRYSTAL_CACHE_DIR" => File.join(work_dir, "cache_ok")},
        chdir: app_ok
      )
      ok_result.status.success?.should be_true
      ok_result.error.should contain("Prebuilt cache: verified and seeded 2 partitions")
      capture_result_within([File.join(app_ok, "bin_ok")], chdir: app_ok).output.strip.should eq("[framework:/hello:6]")

      # 2. Mismatched shard.lock fails closed and rebuilds from source
      app_lock_mismatch = File.join(work_dir, "app_lock_mismatch")
      write_scaffold_fixture(app_lock_mismatch, app_entry: "mismatch.cr", greeting: "/lock-changed", shard_lock_content: "version: 2.0\nshards:\n  framework:\n    version: 1.0.1\n")
      lock_result = capture_result_within(
        [crystal, "build", "src/mismatch.cr", "-o", "bin_lock", "--release", "--release-units", "2", "--incremental", "--prebuilt-cache", bundle],
        env: {"CRYSTAL_CACHE_DIR" => File.join(work_dir, "cache_lock")},
        chdir: app_lock_mismatch
      )
      lock_result.status.success?.should be_true
      lock_result.error.should contain("Prebuilt cache: shard.lock mismatch. Continuing with normal compilation.")
      capture_result_within([File.join(app_lock_mismatch, "bin_lock")], chdir: app_lock_mismatch).output.strip.should eq("[framework:/lock-changed:13]")

      # 3. Mismatched compiler flags (-Dextra_flag) fails closed and rebuilds from source
      flag_result = capture_result_within(
        [crystal, "build", "src/ok.cr", "-o", "bin_flag", "--release", "--release-units", "2", "--incremental", "-Dextra_flag", "--prebuilt-cache", bundle],
        env: {"CRYSTAL_CACHE_DIR" => File.join(work_dir, "cache_flag")},
        chdir: app_ok
      )
      flag_result.status.success?.should be_true
      flag_result.error.should contain("Prebuilt cache: flags mismatch. Continuing with normal compilation.")
      capture_result_within([File.join(app_ok, "bin_flag")], chdir: app_ok).output.strip.should eq("[framework:/hello:6]")

      # 4. One-byte tampered cached .o file fails closed and rebuilds from source
      object_file = File.join(bundle, "_main.o3.p0of2.o")
      bytes = File.read(object_file).to_slice.dup
      bytes[0] = bytes[0] ^ 0xff_u8
      File.open(object_file, "wb") { |file| file.write(bytes) }

      tampered_cache_dir = File.join(work_dir, "cache_tampered")
      tampered_result = capture_result_within(
        [crystal, "build", "src/ok.cr", "-o", "bin_tampered", "--release", "--release-units", "2", "--incremental", "--stats", "--prebuilt-cache", bundle],
        env: {"CRYSTAL_CACHE_DIR" => tampered_cache_dir},
        chdir: app_ok
      )
      tampered_result.status.success?.should be_true
      tampered_result.error.should contain("Prebuilt cache: SHA256 mismatch for _main.o3.p0of2.o. Continuing with normal compilation.")
      tampered_result.output.should contain("0/2 release partitions")
      capture_result_within([File.join(app_ok, "bin_tampered")], chdir: app_ok).output.strip.should eq("[framework:/hello:6]")
    end
  end
end

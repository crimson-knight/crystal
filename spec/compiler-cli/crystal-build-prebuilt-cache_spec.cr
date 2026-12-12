require "./spec_helper"
require "crystal/digest/sha256"

private def scaffold_sha(path : String) : String
  File.open(path) { |file| Crystal::Digest::SHA256.hexdigest(file) }
end

private def scaffold_pin(bundle : String) : String
  scaffold_sha(File.join(bundle, "manifest.json"))
end

{% if flag?(:darwin) %}
  # A clean export selects the same portable debug paths as a seed. Build at
  # the same paths with a fresh cache so the only variable is object reuse.
  private def expect_identical_portable_link(app : String, cache : String, output : String, args : Array(String)) : Nil
    path = File.join(app, output)
    seeded = scaffold_sha(path)
    File.rename(path, "#{path}.seeded")
    File.rename(cache, "#{cache}-seeded")
    bundle = "#{cache}-export"
    clean = capture_result_within(args + ["--export-prebuilt-cache", bundle],
      env: {"CRYSTAL_CACHE_DIR" => cache, "CRYSTAL_PREBUILT_CACHE" => nil, "ZERO_AR_DATE" => nil}, chdir: app)
    clean.status.success?.should be_true
    clean.error.should contain("exported manifest SHA256 #{scaffold_pin(bundle)}")
    clean.error.should_not contain("verified and seeded")
    scaffold_sha(path).should eq(seeded)
  end
{% end %}

private def scaffold_snapshot(bundle : String)
  Dir.children(bundle).sort.map do |filename|
    path = File.join(bundle, filename)
    {filename, File.info(path).modification_time, scaffold_sha(path)}
  end
end

private def expect_framework_reuse(output : String, bundle : String, cache : String) : Nil
  output.should match(/ - (?:all previous|[1-9][0-9]*\/[1-9][0-9]*) \.o files were reused/)
  # A rebuilt module is listed in --stats and gets a .bc. The bundle has
  # only objects, so a matching linked object without that .bc was carried.
  object = "F-ramework5858R-outer.o3.o"
  path = Dir.glob("#{cache}/*/#{object}").first
  File.read(File.join(File.dirname(path), "executable.link")).should contain(object)
  scaffold_sha(path).should eq(scaffold_sha(File.join(bundle, object)))
  File.exists?(path.rchop(".o") + ".bc").should be_false
  output.should_not contain(" - Framework::Router (")
end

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
  describe "#run" do
    {% unless flag?(:win32) %}
      context "at the boundary of cache discovery" do
        it "uses the first usable root even when a later default points into the bundle" do
          with_tempfile("prebuilt-discovery-safe") do |root|
            write_scaffold_fixture(root, app_entry: "main.cr", greeting: "safe")
            bundle = File.join(root, "bundle")
            Dir.mkdir(bundle)
            cache = File.join(root, "cache")
            result = capture_result_within(
              [crystal, "build", "src/main.cr", "-o", "out", "--incremental", "--prebuilt-cache", bundle],
              env: {"CRYSTAL_CACHE_DIR" => cache, "XDG_CACHE_HOME" => bundle, "CRYSTAL_PREBUILT_CACHE_SHA256" => nil}, chdir: root)
            result.status.success?.should be_true
            result.error.should contain("expected a trusted manifest SHA256")
            Dir.empty?(bundle).should be_true
            Dir.empty?(cache).should be_false
            capture_result_within([File.join(root, "out")], chdir: root).output.strip.should eq("[framework:safe:4]")
          end
        end
      end

      context "just past the boundary of cache discovery" do
        it "protects a bundle targeted by the program directory even on missing-pin fallback" do
          with_tempfile("prebuilt-program-alias") do |root|
            write_scaffold_fixture(root, app_entry: "main.cr", greeting: "protected")
            cache = File.join(root, "cache")
            bundle = File.join(root, "bundle")
            Dir.mkdir(bundle)
            File.write(File.join(bundle, "manifest.json"), "unchanged")
            before = scaffold_snapshot(bundle)
            env = {"CRYSTAL_CACHE_DIR" => cache, "CRYSTAL_PREBUILT_CACHE_SHA256" => nil}
            args = [crystal, "build", "src/main.cr", "--incremental", "--no-debug"]
            capture_result_within(args + ["-o", "first"], env: env, chdir: root).status.success?.should be_true
            program = File.dirname(Dir.glob("#{cache}/*/ir_skip_manifest.bin").first)
            File.rename(program, File.join(root, "previous"))
            File.symlink(bundle, program)
            result = capture_result_within(args + ["-o", "second", "--prebuilt-cache", bundle], env: env, chdir: root)
            result.status.success?.should be_false
            result.error.should contain("unsafe prebuilt cache: prebuilt cache overlaps a writable build path")
            Dir.children(bundle).should eq(["manifest.json"])
            scaffold_snapshot(bundle).should eq(before)
            File.exists?(File.join(root, "second")).should be_false
          end
        end

        {"explicit", "xdg", "home", "fallback"}.each do |route|
          it "protects the bundle before creating the #{route} cache directory" do
            with_tempfile("prebuilt-discovery") do |root|
              write_scaffold_fixture(root, app_entry: "main.cr", greeting: "unsafe")
              bundle = File.join(root, "bundle")
              Dir.mkdir(bundle)
              File.write(File.join(bundle, "manifest.json"), "unchanged")
              before = scaffold_snapshot(bundle)
              local = route == "explicit" ? File.join(bundle, "cache") : nil
              local = File.join(root, "shard.lock") if route == "fallback"
              env = {"CRYSTAL_CACHE_DIR" => local, "XDG_CACHE_HOME" => route == "home" ? nil : bundle, "HOME" => bundle}
              result = capture_result_within(
                [crystal, "build", "src/main.cr", "-o", "out", "--incremental", "--prebuilt-cache", bundle],
                env: env, chdir: root)
              result.status.success?.should be_false
              result.error.should contain("unsafe prebuilt cache: prebuilt cache overlaps a writable build path")
              Dir.children(bundle).should eq(["manifest.json"])
              scaffold_snapshot(bundle).should eq(before)
              File.exists?(File.join(root, "out")).should be_false
            end
          end
        end
      end
    {% end %}

    it "exports only the current link after an ordinary build with unchanged inputs and output" do
      with_tempfile("prebuilt-transition") do |root|
        app = File.join(root, "app")
        cache = File.join(root, "cache")
        bundle = File.join(root, "bundle")
        write_scaffold_fixture(app, app_entry: "app.cr", greeting: "first", extra_type: true)
        args = [crystal, "build", "src/app.cr", "-o", "app", "--incremental"]
        env = {"CRYSTAL_CACHE_DIR" => cache}
        capture_result_within(args + ["-O1"], env: env, chdir: app).status.success?.should be_true
        Dir.glob("#{cache}/*/E-xtraR-esource.o1.o").should_not be_empty
        write_scaffold_fixture(app, app_entry: "app.cr", greeting: "last")
        capture_result_within(args, env: env, chdir: app).status.success?.should be_true
        Dir.glob("#{cache}/*/portable_paths").should be_empty
        failed = capture_result_within(args + ["--export-prebuilt-cache", app], env: env, chdir: app)
        failed.status.success?.should be_false
        failed.error.should contain("destination already exists")
        Dir.glob("#{cache}/*/portable_paths").should be_empty
        result = capture_result_within(args + ["--export-prebuilt-cache", bundle], env: env, chdir: app)
        result.status.success?.should be_true
        Dir.glob("#{bundle}/*o1.*").should be_empty
        Dir.glob("#{bundle}/*xtraR-esource*").should be_empty
        File.read(File.join(bundle, "ir_skip_manifest.bin")).should contain("|portable_paths=true")
        Dir.glob("#{cache}/*/portable_paths").size.should eq(1)
        capture_result_within([File.join(app, "app")], chdir: app).output.strip.should eq("[framework:last:4]")
      end
    end

    context "at the boundary for export inputs" do
      it "exports against a single-byte lockfile" do
        with_tempfile("prebuilt-minimum-lock") do |root|
          write_scaffold_fixture(root, app_entry: "main.cr", greeting: "lock", shard_lock_content: "x")
          bundle = File.join(root, "bundle")
          result = capture_result_within(
            [crystal, "build", "src/main.cr", "-o", "out", "--incremental", "--export-prebuilt-cache", bundle],
            env: {"CRYSTAL_CACHE_DIR" => File.join(root, "cache")}, chdir: root)
          result.status.success?.should be_true
          result.error.should contain("exported manifest SHA256 #{scaffold_pin(bundle)}")
          capture_result_within([File.join(root, "out")], chdir: root).output.strip.should eq("[framework:lock:4]")
        end
      end
    end

    context "just past the boundary for export inputs" do
      {% if flag?(:darwin) %}
        {"out.dwarf", "out.dwarf.tmp"}.each do |destination|
          it "reserves #{destination} before linking or publishing a bundle" do
            with_tempfile("prebuilt-companion") do |root|
              write_scaffold_fixture(root, app_entry: "main.cr", greeting: "early")
              result = capture_result_within(
                [crystal, "build", "src/main.cr", "-o", "out", "--incremental", "--export-prebuilt-cache", destination],
                env: {"CRYSTAL_CACHE_DIR" => File.join(root, "cache")}, chdir: root)
              result.status.success?.should be_false
              result.error.should contain("can't export prebuilt cache: destination is a DWARF companion")
              Dir.children(root).sort.should eq(%w(lib shard.lock src))
            end
          end
        end
      {% end %}

      {"--export-prebuilt-cache", "--prebuilt-cache"}.each do |option|
        it "rejects impossible release counts before parsing the source for #{option}" do
          with_tempfile("prebuilt-count") do |root|
            write_scaffold_fixture(root, app_entry: "main.cr", greeting: "early")
            # A regression stops at the parser, before a huge allocation.
            File.write(File.join(root, "src/main.cr"), "def (")
            {"32769", Int32::MAX.to_s}.each do |count|
              result = capture_result_within(
                [crystal, "build", "src/main.cr", "-o", "out", "--release", "--release-units", count, option, "bundle"],
                env: {"CRYSTAL_CACHE_DIR" => File.join(root, "cache")}, chdir: root)
              result.status.success?.should be_false
              result.error.should contain("oversized manifest")
              result.error.should_not contain("syntax error")
              Dir.children(root).sort.should eq(%w(lib shard.lock src))
            end
          end
        end
      end

      {false, true}.each do |warm|
        it "refuses multi-module export with IR skipping disabled and a #{warm ? "populated" : "fresh"} cache" do
          with_tempfile("prebuilt-no-skip") do |root|
            write_scaffold_fixture(root, app_entry: "main.cr", greeting: "early")
            cache = File.join(root, "cache")
            args = [crystal, "build", "src/main.cr", "-o", "out", "--incremental"]
            previous = if warm
                         first = capture_result_within(args, env: {"CRYSTAL_CACHE_DIR" => cache, "CRYSTAL_IR_SKIP" => "1"}, chdir: root)
                         first.status.success?.should be_true
                         File.rename(File.join(root, "out"), File.join(root, "previous"))
                         old = Dir.glob("#{cache}/*/ir_skip_manifest.bin").first
                         {old, scaffold_sha(old)}
                       end
            result = capture_result_within(args + ["--export-prebuilt-cache", "bundle"],
              env: {"CRYSTAL_CACHE_DIR" => cache, "CRYSTAL_IR_SKIP" => "0"}, chdir: root)
            result.status.success?.should be_false
            result.error.should contain("multi-module prebuilt cache requires IR skipping")
            File.exists?(File.join(root, "out")).should be_false
            File.exists?(File.join(root, "bundle")).should be_false
            Dir.glob("#{cache}/*/portable_paths").should be_empty
            if previous
              scaffold_sha(previous[0]).should eq(previous[1])
            else
              Dir.glob("#{cache}/*/ir_skip_manifest.bin").should be_empty
            end
          end
        end
      end

      it "keeps the export separate from the cache subject to cleanup" do
        with_tempfile("prebuilt-export-root") do |root|
          write_scaffold_fixture(root, app_entry: "main.cr", greeting: "early")
          result = capture_result_within(
            [crystal, "build", "src/main.cr", "-o", "out", "--incremental", "--export-prebuilt-cache", "cache"],
            env: {"CRYSTAL_CACHE_DIR" => File.join(root, "cache")}, chdir: root)
          result.status.success?.should be_false
          result.error.should contain("export destination overlaps the writable cache")
          Dir.children(root).sort.should eq(%w(lib shard.lock src))
        end
      end

      it "refuses an unusable export destination before compiling or writing the executable" do
        with_tempfile("prebuilt-export-destination") do |root|
          app = File.join(root, "app")
          write_scaffold_fixture(app, app_entry: "app.cr", greeting: "early")
          trials = {
            File.join(root, "missing", "bundle") => "destination parent is not a directory",
            ""                                   => "empty destination",
            "bin_app"                            => "destination is the build output",
          }
          trials.each do |destination, reason|
            result = capture_result_within(
              [crystal, "build", "src/app.cr", "-o", "bin_app", "--incremental", "--export-prebuilt-cache", destination],
              env: {"CRYSTAL_CACHE_DIR" => File.join(root, "cache")}, chdir: app)
            result.status.success?.should be_false
            result.error.should contain("can't export prebuilt cache: #{reason}")
            File.exists?(File.join(app, "bin_app")).should be_false
            Dir.children(app).sort.should eq(%w(lib shard.lock src))
            Dir.exists?(File.join(root, "missing")).should be_false
          end
        end
      end

      it "refuses a missing or empty lock before export" do
        with_tempfile("prebuilt-lock") do |root|
          write_scaffold_fixture(root, app_entry: "main.cr", greeting: "lock", shard_lock_content: "")
          lock = File.join(root, "shard.lock")
          {true, false}.each do |present|
            File.delete(lock) unless present
            result = capture_result_within(
              [crystal, "build", "src/main.cr", "-o", "out", "--incremental", "--export-prebuilt-cache", "bundle"],
              env: {"CRYSTAL_CACHE_DIR" => File.join(root, "cache")}, chdir: root)
            result.status.success?.should be_false
            result.error.should contain("missing or empty shard.lock")
            File.exists?(File.join(root, "out")).should be_false
            File.exists?(File.join(root, "bundle")).should be_false
            Dir.glob("#{root}/cache/*/portable_paths").should be_empty
          end
        end
      end
    end
  end

  describe "#seed_prebuilt_cache" do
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

        pin = scaffold_pin(bundle)
        export_result.error.should contain("exported manifest SHA256 #{pin}")
        before = scaffold_snapshot(bundle)
        Dir.each_child(bundle) { |file| File.chmod(File.join(bundle, file), 0o444) }
        File.chmod(bundle, 0o555)
        begin
          seeded_result = capture_result_within(
            [crystal, "build", "src/customer_app.cr", "-o", "bin_customer", "-O3", "-Drelease", "--incremental", "--stats"],
            env: {"CRYSTAL_CACHE_DIR" => cache_two, "CRYSTAL_PREBUILT_CACHE" => bundle, "CRYSTAL_PREBUILT_CACHE_SHA256" => pin},
            chdir: app_two
          )
          seeded_result.status.success?.should be_true
          seeded_result.error.should contain("Prebuilt cache: verified and seeded")
          expect_framework_reuse(seeded_result.output, bundle, cache_two)
          scaffold_snapshot(bundle).should eq(before)
        ensure
          File.chmod(bundle, 0o755)
          Dir.each_child(bundle) { |file| File.chmod(File.join(bundle, file), 0o644) }
        end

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
        expect_framework_reuse(rebuild_result.output, bundle, cache_two)
        rebuild_result.error.should_not contain("Prebuilt cache:")
        run_rebuilt = capture_result_within([File.join(app_two, "bin_customer")], chdir: app_two)
        run_rebuilt.output.strip.should eq("[framework:/updated:8] [framework:item:4]")
      end
    end

    context "at the boundary for matching builds" do
      {% if flag?(:darwin) %}
        it "links identical portable debug executables across multi-module object handoff" do
          with_tempfile("prebuilt-multi-debug") do |root|
            donor = File.join(root, "donor")
            recipient = File.join(root, "recipient")
            bundle = File.join(root, "bundle")
            cache = File.join(root, "import-cache")
            {donor, recipient}.each { |app| write_scaffold_fixture(app, app_entry: "app.cr", greeting: "stock") }
            args = [crystal, "build", "src/app.cr", "-o", "app", "-O3", "-Drelease", "--incremental", "--stats"]
            export = capture_result_within(args + ["--export-prebuilt-cache", bundle],
              env: {"CRYSTAL_CACHE_DIR" => File.join(root, "export-cache")}, chdir: donor)
            export.status.success?.should be_true
            seeded = capture_result_within(args + ["--prebuilt-cache", bundle, "--prebuilt-cache-sha256", scaffold_pin(bundle)],
              env: {"CRYSTAL_CACHE_DIR" => cache, "ZERO_AR_DATE" => nil}, chdir: recipient)
            seeded.status.success?.should be_true
            seeded.error.should contain("verified and seeded")
            expect_framework_reuse(seeded.output, bundle, cache)
            expect_identical_portable_link(recipient, cache, "app", args)
          end
        end
      {% end %}

      it "keeps both partitions on a matching plain release with debug lines across roots" do
        with_tempfile("prebuilt-plain-release") do |root|
          donor = File.join(root, "donor")
          recipient = File.join(root, "recipient")
          bundle = File.join(root, "release")
          {donor, recipient}.each { |app| write_scaffold_fixture(app, app_entry: "app.cr", greeting: "stock") }
          args = [crystal, "build", "src/app.cr", "-o", "app", "--release", "--release-units", "2", "--stats"]
          export = capture_result_within(args + ["--export-prebuilt-cache", bundle],
            env: {"CRYSTAL_CACHE_DIR" => File.join(root, "export-cache")}, chdir: donor)
          export.status.success?.should be_true
          seeded = capture_result_within(args + ["--prebuilt-cache", bundle, "--prebuilt-cache-sha256", scaffold_pin(bundle)],
            env: {"CRYSTAL_CACHE_DIR" => File.join(root, "import-cache")}, chdir: recipient)
          seeded.status.success?.should be_true
          seeded.error.should contain("verified and seeded 2 partitions")
          seeded.output.should contain("2/2 release partitions")
          capture_result_within([File.join(recipient, "app")], chdir: recipient).output.strip.should eq("[framework:stock:5]")
          {% if flag?(:darwin) %}
            expect_identical_portable_link(recipient, File.join(root, "import-cache"), "app", args)
          {% end %}
        end
      end
    end

    context "just past the boundary for matching builds" do
      it "fails closed and rebuilds cleanly from source on a 1-byte tampered cache object or a mismatched shard.lock or flag" do
        with_tempfile("prebuilt-cli-fail-closed") do |work_dir|
          app_one = File.join(work_dir, "seed_dir")
          cache_one = File.join(work_dir, "cache_one")
          bundle = File.join(work_dir, "bundle")

          write_scaffold_fixture(app_one, app_entry: "seed.cr", greeting: "/hello")
          export_result = capture_result_within(
            [crystal, "build", "src/seed.cr", "-o", "bin_seed", "--release", "--no-debug", "--release-units", "2", "--incremental", "--export-prebuilt-cache", bundle],
            env: {"CRYSTAL_CACHE_DIR" => cache_one},
            chdir: app_one
          )
          export_result.status.success?.should be_true

          pin = scaffold_pin(bundle)
          # 1. Matching key and hashes in another directory succeeds and seeds partitions
          app_ok = File.join(work_dir, "app_matching")
          write_scaffold_fixture(app_ok, app_entry: "seed.cr", greeting: "/hello")
          ok_result = capture_result_within(
            [crystal, "build", "src/seed.cr", "-o", "bin_ok", "--stats", "--release", "--no-debug", "--release-units", "2", "--incremental", "--prebuilt-cache", bundle, "--prebuilt-cache-sha256", pin],
            env: {"CRYSTAL_CACHE_DIR" => File.join(work_dir, "cache_ok"), "CRYSTAL_PREBUILT_CACHE" => "wrong", "CRYSTAL_PREBUILT_CACHE_SHA256" => "wrong"},
            chdir: app_ok
          )
          ok_result.status.success?.should be_true
          ok_result.error.should contain("Prebuilt cache: verified and seeded 2 partitions")
          capture_result_within([File.join(app_ok, "bin_ok")], chdir: app_ok).output.strip.should eq("[framework:/hello:6]")

          ok_result.output.should contain("2/2 release partitions")
          # Link the identical program at the same paths after moving its entire
          # cache aside. This avoids Mach-O path and code-signature differences.
          cached_exe = scaffold_sha(File.join(app_ok, "bin_ok"))
          cache_ok = File.join(work_dir, "cache_ok")
          saved = File.join(work_dir, "saved")
          File.rename(cache_ok, saved)
          clean_result = capture_result_within(
            [crystal, "build", "src/seed.cr", "-o", "bin_ok", "--stats", "--release", "--no-debug", "--release-units", "2", "--incremental"],
            env: {"CRYSTAL_CACHE_DIR" => cache_ok}, chdir: app_ok)
          clean_result.status.success?.should be_true
          clean_result.output.should contain("0/2 release partitions")
          clean_result.error.should_not contain("Prebuilt cache:")
          objects = Dir.glob("#{cache_ok}/*/_main.o3.p*of2.o")
          objects.size.should eq(2)
          objects.each { |path| scaffold_sha(path).should eq(scaffold_sha(path.sub(cache_ok, saved))) }
          scaffold_sha(File.join(app_ok, "bin_ok")).should eq(cached_exe)

          # 2. Mismatched shard.lock fails closed and rebuilds from source
          app_lock_mismatch = File.join(work_dir, "app_lock_mismatch")
          write_scaffold_fixture(app_lock_mismatch, app_entry: "mismatch.cr", greeting: "/lock-changed", shard_lock_content: "version: 2.0\nshards:\n  framework:\n    version: 1.0.1\n")
          lock_result = capture_result_within(
            [crystal, "build", "src/mismatch.cr", "-o", "bin_lock", "--release", "--no-debug", "--release-units", "2", "--incremental", "--prebuilt-cache", bundle, "--prebuilt-cache-sha256", pin],
            env: {"CRYSTAL_CACHE_DIR" => File.join(work_dir, "cache_lock")},
            chdir: app_lock_mismatch
          )
          lock_result.status.success?.should be_true
          lock_result.error.should contain("Prebuilt cache: shard.lock mismatch. Continuing with normal compilation.")
          capture_result_within([File.join(app_lock_mismatch, "bin_lock")], chdir: app_lock_mismatch).output.strip.should eq("[framework:/lock-changed:13]")

          # 3. Mismatched compiler flags (-Dextra_flag) fails closed and rebuilds from source
          flag_result = capture_result_within(
            [crystal, "build", "src/seed.cr", "-o", "bin_flag", "--release", "--no-debug", "--release-units", "2", "--incremental", "-Dextra_flag", "--prebuilt-cache", bundle, "--prebuilt-cache-sha256", pin],
            env: {"CRYSTAL_CACHE_DIR" => File.join(work_dir, "cache_flag")},
            chdir: app_ok
          )
          flag_result.status.success?.should be_true
          flag_result.error.should contain("Prebuilt cache: flags mismatch. Continuing with normal compilation.")
          capture_result_within([File.join(app_ok, "bin_flag")], chdir: app_ok).output.strip.should eq("[framework:/hello:6]")

          # Change one field at a time and pin the altered manifest to exercise
          # compatibility independently of the publisher check.
          manifest_path = File.join(bundle, "manifest.json")
          original = File.read(manifest_path)
          trials = [
            {"compiler_commit", "0" * 40, "compiler commit mismatch"},
            {"compiler_sha256", "0" * 64, "compiler SHA256 mismatch"},
            {"llvm_version", "0.0.0", "LLVM version mismatch"},
            {"pin", "", "expected a trusted manifest SHA256"},
            {"pin", "f" * 64, "manifest SHA256 mismatch"},
            {"missing", "", "cache roster mismatch"},
          ]
          {% unless flag?(:darwin) %}
            trials << {"target_triple", "aarch64-apple-macosx14.0.0", "target triple mismatch"}
          {% end %}
          {% unless flag?(:linux) && flag?(:aarch64) %}
            trials << {"target_triple", "aarch64-unknown-linux-gnu", "target triple mismatch"}
          {% end %}
          {% unless flag?(:linux) && flag?(:x86_64) %}
            trials << {"target_triple", "x86_64-unknown-linux-gnu", "target triple mismatch"}
          {% end %}
          trials.each_with_index do |(field, replacement, reason), index|
            path = File.join(bundle, "_main.o3.p0of2.o")
            missing = field == "missing"
            File.rename(path, "#{work_dir}/missing.o") if missing
            begin
              File.write(manifest_path, original.sub(/"#{field}":"[^"]*"/, %("#{field}":"#{replacement}")))
              expected = field == "pin" ? replacement : scaffold_pin(bundle)
              local_cache = File.join(work_dir, "refusal_#{index}")
              args = [crystal, "build", "src/seed.cr", "-o", "fallback", "--release", "--no-debug", "--release-units", "2", "--incremental", "--stats", "--prebuilt-cache", bundle]
              args.concat(["--prebuilt-cache-sha256", expected]) unless expected.empty?
              result = capture_result_within(args, env: {"CRYSTAL_CACHE_DIR" => local_cache, "CRYSTAL_PREBUILT_CACHE_SHA256" => nil}, chdir: app_ok)
              result.status.success?.should be_true
              result.error.should contain("Prebuilt cache: #{reason}. Continuing with normal compilation.")
              result.error.should_not contain("verified and seeded")
              result.output.should contain("0/2 release partitions")
              Dir.glob("#{local_cache}/*/portable_paths").should be_empty
              capture_result_within([File.join(app_ok, "fallback")], chdir: app_ok).output.strip.should eq("[framework:/hello:6]")
            ensure
              File.rename("#{work_dir}/missing.o", path) if missing
              File.write(manifest_path, original)
            end
          end

          # 4. One-byte tampered cached .o file fails closed and rebuilds from source
          object_file = File.join(bundle, "_main.o3.p0of2.o")
          bytes = File.read(object_file).to_slice.dup
          bytes[0] = bytes[0] ^ 0xff_u8
          File.open(object_file, "wb") { |file| file.write(bytes) }

          tampered_cache_dir = File.join(work_dir, "cache_tampered")
          tampered_result = capture_result_within(
            [crystal, "build", "src/seed.cr", "-o", "bin_tampered", "--release", "--no-debug", "--release-units", "2", "--incremental", "--stats", "--prebuilt-cache", bundle, "--prebuilt-cache-sha256", pin],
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
  end

  {% if flag?(:darwin) || flag?(:linux) %}
    it "reports a linker error with a non-text symbol instead of failing in diagnostic matching" do
      with_tempfile("prebuilt-symbol-diagnostic") do |root|
        Dir.mkdir_p(root)
        driver = File.join(root, "driver")
        File.write(driver, "#!/bin/sh\nprintf 'missing symbol: \\377\\n' >&2\nexit 1\n")
        File.chmod(driver, 0o755)
        File.write(File.join(root, "app.cr"), "puts 42")
        result = capture_result_within([crystal, "build", "app.cr", "--no-color"],
          env: {"CC" => driver, "CRYSTAL_CACHE_DIR" => File.join(root, "cache")}, chdir: root)
        result.status.success?.should be_false
        result.error.should contain("missing symbol: \uFFFD")
        result.error.should contain("execution of command failed")
        result.error.should_not contain("Regex match error")
      end
    end
  {% end %}
end

# crystal: strict
require "../spec_helper"
require "../../support/env"

describe "nested compiler cache" do
  it "uses the active worker's directory for a successful program", tags: %w[slow compile] do
    with_tempfile("worker-cache") do |path|
      cache = File.expand_path(path)
      with_env(CRYSTAL_CACHE_DIR: cache) do
        status, output, error = compile_and_run_source("print Crystal::CACHE_DIR")
        status.success?.should be_true
        output.should eq(cache)
        error.should be_empty
      end
    end
  end

  it "uses the active worker's directory for an expected compiler error", tags: %w[slow compile] do
    with_tempfile("refusal-cache") do |path|
      cache = File.expand_path(path)
      with_env(CRYSTAL_CACHE_DIR: cache) do
        assert_compile_error(%q({{ raise env("CRYSTAL_CACHE_DIR") }}), "Error: #{cache}")
      end
    end
  end

  context "at the boundary of a runtime override" do
    it "reads a one-character path again after another worker's setting is restored" do
      with_env(CRYSTAL_CACHE_DIR: "a") do
        spec_compiler_cache_dir.should eq("a")
        with_env(CRYSTAL_CACHE_DIR: "other cache") do
          spec_compiler_cache_dir.should eq("other cache")
        end
        spec_compiler_cache_dir.should eq("a")
      end
    end
  end

  context "just past the boundary of a runtime override" do
    it "falls back to the original cache for empty, blank and missing values" do
      {"", " \t", nil}.each do |value|
        with_env(CRYSTAL_CACHE_DIR: value) do
          spec_compiler_cache_dir.should eq(Crystal::CACHE_DIR)
        end
      end
    end
  end
end

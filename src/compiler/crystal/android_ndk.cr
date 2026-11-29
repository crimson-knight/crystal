require "semantic_version"
require "crystal/digest/sha256"
require "./error"

module Crystal
  # An installed Android NDK, whose clang links programs for an Android
  # target from a macOS or Linux host.
  #
  # `.find` chooses the NDK by version. `ANDROID_NDK_HOME` (or
  # `ANDROID_NDK_ROOT`, `NDK_HOME`) names one NDK; otherwise every NDK under
  # the Android SDK's `ndk/` folders counts, and `ANDROID_NDK_VERSION` picks
  # one by its `Pkg.Revision` (for example `28.2.13676358`) or release name
  # (`r28c`). With no version asked for, the newest NDK wins.
  struct AndroidNDK
    class Error < Crystal::Error
    end

    # The environment variables that name one NDK, in the order they are read.
    LIST_OF_HOME_VARIABLES = {"ANDROID_NDK_HOME", "ANDROID_NDK_ROOT", "NDK_HOME"}

    # The environment variable that asks for an NDK version.
    VERSION_VARIABLE = "ANDROID_NDK_VERSION"

    # The folders, besides those the environment names, that hold one folder
    # per installed NDK: the Homebrew `android-commandlinetools` SDK.
    LIST_OF_FIXED_SEARCH_ROOTS = ["/opt/homebrew/share/android-commandlinetools/ndk"]

    # The folders, besides those the environment names, that each hold one
    # NDK: Homebrew's `android-ndk` cask.
    LIST_OF_FIXED_NDK_FOLDERS = ["/opt/homebrew/share/android-ndk"]

    # The environment variable that pins the SHA-256 of the NDK's clang.
    CLANG_HASH_VARIABLE = "CRYSTAL_ANDROID_NDK_CLANG_SHA256"

    # The NDK's folder.
    getter path : String

    # The NDK's `Pkg.Revision`, for example `28.2.13676358`.
    getter revision : String

    # The NDK's `Pkg.ReleaseName`, for example `r28c`, or `nil` when its
    # `source.properties` has none.
    getter release_name : String?

    def initialize(@path : String, @revision : String, @release_name : String? = nil)
    end

    # Reads the NDK in *path* from its `source.properties`, or returns `nil`
    # when *path* holds no NDK.
    def self.read(path : String) : AndroidNDK?
      properties_path = File.join(path, "source.properties")
      return unless File.file?(properties_path)

      revision = nil
      release_name = nil
      File.each_line(properties_path) do |line|
        key, separator, value = line.partition('=')
        next if separator.empty?

        case key.strip
        when "Pkg.Revision"    then revision = value.strip
        when "Pkg.ReleaseName" then release_name = value.strip
        end
      end

      new(path, revision, release_name) if revision
    end

    # Whether this NDK is the one *requested_version* names, by revision or
    # release name.
    def version?(requested_version : String) : Bool
      requested_version == revision || requested_version == release_name
    end

    # The NDK's revision as a `SemanticVersion`, or `nil` when it is not one.
    def semantic_version : SemanticVersion?
      SemanticVersion.parse(revision)
    rescue ArgumentError
      nil
    end

    # The clang driver in the NDK's prebuilt toolchain for the host.
    def clang_path : String
      File.join(path, "toolchains", "llvm", "prebuilt", AndroidNDK.host_tag, "bin", {{ flag?(:win32) ? "clang.exe" : "clang" }})
    end

    # The name of the NDK's prebuilt toolchain folder for the host the
    # compiler runs on. The macOS NDK ships one universal toolchain under the
    # `darwin-x86_64` name.
    def self.host_tag : String
      {% if flag?(:darwin) %}
        "darwin-x86_64"
      {% elsif flag?(:win32) %}
        "windows-x86_64"
      {% else %}
        "linux-x86_64"
      {% end %}
    end

    # The folders that hold one folder per installed NDK, given the
    # environment *env*: the Android SDK's `ndk/` under `ANDROID_HOME` and
    # `ANDROID_SDK_ROOT` and Android Studio's default SDK, then
    # *list_of_fixed_roots*.
    def self.list_of_search_roots(env : Hash(String, String), list_of_fixed_roots : Array(String) = LIST_OF_FIXED_SEARCH_ROOTS) : Array(String)
      list_of_roots = [] of String
      {"ANDROID_HOME", "ANDROID_SDK_ROOT"}.each do |variable|
        if sdk_path = env[variable]?.presence
          list_of_roots << File.join(sdk_path, "ndk")
        end
      end

      if home = env["HOME"]?.presence
        {% if flag?(:darwin) %}
          list_of_roots << File.join(home, "Library", "Android", "sdk", "ndk")
        {% else %}
          list_of_roots << File.join(home, "Android", "Sdk", "ndk")
        {% end %}
      end

      list_of_roots.concat(list_of_fixed_roots)
      list_of_roots.uniq
    end

    # The folders that each hold one NDK, given the environment *env*: the
    # legacy `ndk-bundle` of the SDKs `ANDROID_HOME` and `ANDROID_SDK_ROOT`
    # name, then *list_of_fixed_folders*.
    def self.list_of_single_ndk_folders(env : Hash(String, String), list_of_fixed_folders : Array(String) = LIST_OF_FIXED_NDK_FOLDERS) : Array(String)
      list_of_folders = [] of String
      {"ANDROID_HOME", "ANDROID_SDK_ROOT"}.each do |variable|
        if sdk_path = env[variable]?.presence
          list_of_folders << File.join(sdk_path, "ndk-bundle")
        end
      end
      list_of_folders.concat(list_of_fixed_folders)
      list_of_folders.uniq
    end

    # Chooses the NDK from the environment *env* (see the type's description),
    # searching *list_of_fixed_roots* and *list_of_fixed_folders* too, and
    # checks its clang. Raises `AndroidNDK::Error` when no NDK matches.
    def self.find(env : Hash(String, String) = ENV.to_h,
                  list_of_fixed_roots : Array(String) = LIST_OF_FIXED_SEARCH_ROOTS,
                  list_of_fixed_folders : Array(String) = LIST_OF_FIXED_NDK_FOLDERS) : AndroidNDK
      requested_version = env[VERSION_VARIABLE]?.presence

      ndk = if home_variable = LIST_OF_HOME_VARIABLES.find { |variable| env[variable]?.presence }
              from_home(home_variable, env[home_variable], requested_version)
            else
              list_of_ndks = list_of_installed(list_of_search_roots(env, list_of_fixed_roots))
              list_of_single_ndk_folders(env, list_of_fixed_folders).each do |folder|
                if single_ndk = read(folder)
                  list_of_ndks << single_ndk
                end
              end
              choose(list_of_ndks, requested_version)
            end

      ndk.check_clang(env[CLANG_HASH_VARIABLE]?.presence)
      ndk
    end

    # Like `.find`, but returns `nil` instead of raising. A cross-compilation
    # uses it to print the NDK's clang in the link command when there is one.
    def self.find?(env : Hash(String, String) = ENV.to_h) : AndroidNDK?
      find(env)
    rescue Error
      nil
    end

    private def self.from_home(home_variable : String, home : String, requested_version : String?) : AndroidNDK
      ndk = read(home)
      unless ndk
        raise Error.new("#{home_variable} is #{home}, which holds no Android NDK (no source.properties with a Pkg.Revision)")
      end

      if requested_version && !ndk.version?(requested_version)
        raise Error.new("#{home_variable} is #{home}, NDK #{ndk.revision}, but #{VERSION_VARIABLE} asks for #{requested_version}")
      end

      ndk
    end

    # Every NDK installed in a folder of *list_of_roots*.
    def self.list_of_installed(list_of_roots : Array(String)) : Array(AndroidNDK)
      list_of_ndks = [] of AndroidNDK
      list_of_roots.each do |root|
        next unless Dir.exists?(root)

        # A folder the compiler may not read holds no NDK it could use.
        begin
          Dir.each_child(root) do |child|
            if ndk = read(File.join(root, child))
              list_of_ndks << ndk
            end
          end
        rescue File::Error
          next
        end
      end
      list_of_ndks
    end

    # Chooses from *list_of_ndks* the NDK *requested_version* names, or the
    # newest one when it is `nil` (a stable release before any prerelease).
    # Raises `AndroidNDK::Error` when none fits.
    def self.choose(list_of_ndks : Array(AndroidNDK), requested_version : String?) : AndroidNDK
      if requested_version
        if ndk = list_of_ndks.find(&.version?(requested_version))
          return ndk
        end

        installed = list_of_ndks.map(&.revision).sort!.join(", ").presence || "none"
        raise Error.new("#{VERSION_VARIABLE} asks for Android NDK #{requested_version}, but the installed NDKs are: #{installed}. Install it with `sdkmanager \"ndk;<revision>\"` (for example `ndk;28.2.13676358`) or set ANDROID_NDK_HOME")
      end

      list_of_versioned_ndks = list_of_ndks.compact_map do |ndk|
        if version = ndk.semantic_version
          {version, ndk}
        end
      end
      newest = list_of_versioned_ndks.max_by? do |(version, _)|
        {version.prerelease.identifiers.empty? ? 1 : 0, version}
      end
      return newest[1] if newest

      unless list_of_ndks.empty?
        list_of_revisions = list_of_ndks.map(&.revision).sort!.join(", ")
        raise Error.new("No installed Android NDK has a version this compiler can order (#{list_of_revisions}). Name one with #{VERSION_VARIABLE} or ANDROID_NDK_HOME")
      end

      raise Error.new("An Android target needs the Android NDK's clang to link, and no NDK was found. Set ANDROID_NDK_HOME to the NDK's folder, or ANDROID_HOME to an SDK with the NDK installed (`sdkmanager \"ndk;<version>\"`)")
    end

    # Raises `AndroidNDK::Error` when the NDK has no clang for this host, or
    # when *expected_hash* is given and the clang's SHA-256 differs from it.
    def check_clang(expected_hash : String?) : Nil
      unless File.file?(clang_path)
        raise Error.new("Android NDK #{revision} in #{path} has no clang for this host (#{clang_path})")
      end
      return unless expected_hash

      real_path = File.realpath(clang_path)
      actual_hash = File.open(real_path, "rb") { |file| Crystal::Digest::SHA256.new.update(file).final.hexstring }
      unless actual_hash == expected_hash.downcase
        raise Error.new("#{real_path} has SHA-256 #{actual_hash}, but #{CLANG_HASH_VARIABLE} expects #{expected_hash}")
      end
    end
  end
end

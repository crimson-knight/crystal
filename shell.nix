# This nix-shell script can be used to get a complete development environment
# for the Crystal compiler.
#
# You can choose which llvm version use and, on Linux, choose to use musl.
#
# $ nix-shell --pure
# $ nix-shell --pure --arg llvm 10
# $ nix-shell --pure --arg llvm 10 --arg musl true
# $ nix-shell --pure --arg llvm 9
# $ nix-shell --pure --arg llvm 9 --argstr system i686-linux
# ...
# $ nix-shell --pure --arg llvm 6
#
# If needed, you can use https://app.cachix.org/cache/crystal-ci to avoid building
# packages that are not available in Nix directly. This is mostly useful for musl.
#
# $ nix-env -iA cachix -f https://cachix.org/api/v1/install
# $ cachix use crystal-ci
# $ nix-shell --pure --arg musl true
#

{llvm ? 16, musl ? false, system ? builtins.currentSystem}:

let
  nixpkgs = import (builtins.fetchTarball {
    name = "nixpkgs-23.05";
    url = "https://github.com/NixOS/nixpkgs/archive/23.05.tar.gz";
    sha256 = "10wn0l08j9lgqcw8177nh2ljrnxdrpri7bp0g7nvrsn9rkawvlbf";
  }) {
    inherit system;
  };

  pkgs = if musl then nixpkgs.pkgsMusl else nixpkgs;
  llvmPackages = pkgs."llvmPackages_${toString llvm}";

  genericBinary = { url, sha256 }:
    pkgs.stdenv.mkDerivation rec {
      name = "crystal-binary";
      src = builtins.fetchTarball { inherit url sha256; };

      # Take the compiler and its standard library, without the bundled libraries
      installPhase = ''
        mkdir -p $out/bin

        if [ -f "${src}/embedded/bin/crystal" ]; then
          # Darwin packages use embedded/bin/crystal
          cp ${src}/embedded/bin/crystal $out/bin/
        elif [ -f "${src}/lib/crystal/bin/crystal" ]; then
          # Older Linux packages use lib/crystal/bin/crystal
          cp ${src}/lib/crystal/bin/crystal $out/bin/
        elif [ -f "${src}/bin/crystal" ]; then
          # Linux packages use bin/crystal
          cp ${src}/bin/crystal $out/bin/
        fi

        # A complete installation: the compiler finds its standard library in
        # ../share/crystal/src, and on macOS it finds the collector and iconv
        # without the environment of this shell, as the released package does
        # with its own copies.
        mkdir -p $out/share/crystal
        if [ -d "${src}/share/crystal/src" ]; then
          cp -R ${src}/share/crystal/src $out/share/crystal/src
        else
          cp -R ${src}/src $out/share/crystal/src
        fi
      '' + pkgs.lib.optionalString pkgs.stdenv.isDarwin ''
        mkdir -p $out/libexec
        mv $out/bin/crystal $out/libexec/crystal
        cat > $out/bin/crystal <<'WRAPPER'
        #!/bin/sh
        export CRYSTAL_LIBRARY_PATH="''${CRYSTAL_LIBRARY_PATH:-${pkgs.lib.makeLibraryPath [ boehmgc pkgs.libiconv pkgs.pcre2 ]}}"
        exec "$(dirname "$0")/../libexec/crystal" "$@"
        WRAPPER
        chmod +x $out/bin/crystal
      '';
    };

  # Hashes obtained using `nix-prefetch-url --unpack <url>`
  latestCrystalBinary = genericBinary ({
    x86_64-darwin = {
      url = "https://github.com/crystal-lang/crystal/releases/download/1.21.0/crystal-1.21.0-1-darwin-universal.tar.gz";
      sha256 = "sha256:1494m94c1z71xrcr3zp4zxkxgnfimjg29sbs5wphiqsywx3y5kw8";
    };

    aarch64-darwin = {
      url = "https://github.com/crystal-lang/crystal/releases/download/1.21.0/crystal-1.21.0-1-darwin-universal.tar.gz";
      sha256 = "sha256:1494m94c1z71xrcr3zp4zxkxgnfimjg29sbs5wphiqsywx3y5kw8";
    };

    x86_64-linux = {
      url = "https://github.com/crystal-lang/crystal/releases/download/1.21.0/crystal-1.21.0-1-linux-x86_64.tar.gz";
      sha256 = "sha256:16fycjl297ahxskmxksxi5mkj049ixc74algvhd7z746hd7kpsy4";
    };

    aarch64-linux = {
      url = "https://github.com/crystal-lang/crystal/releases/download/1.21.0/crystal-1.21.0-1-linux-aarch64.tar.gz";
      sha256 = "sha256:1dgql0ry4gd6g3q45wsfjhs87lrz9n1fnb3r4jxcyia3ikmzd0yz";
    };
  }.${pkgs.stdenv.system});

  boehmgc = pkgs.boehmgc.override {
    enableLargeConfig = true;
  };

  stdLibDeps = with pkgs; [
      boehmgc gmp libevent libiconv libxml2 libyaml openssl pcre2 zlib
    ] ++ lib.optionals stdenv.isDarwin [ libiconv ];

  tools = [ pkgs.hostname pkgs.git llvmPackages.bintools ] ++ pkgs.lib.optional (!llvmPackages.lldb.meta.broken) llvmPackages.lldb;

  # `nm` of the same LLVM. The one of the macOS toolchain in this nixpkgs does
  # not know --defined-only.
  llvmNm = pkgs.runCommand "llvm-nm" { } ''
    mkdir -p $out/bin
    ln -s ${llvmPackages.libllvm}/bin/llvm-nm $out/bin/nm
  '';
in

pkgs.stdenv.mkDerivation rec {
  name = "crystal-dev";

  # Tools that run here. As a build input pkg-config would read
  # PKG_CONFIG_PATH_FOR_TARGET and ignore PKG_CONFIG_PATH.
  nativeBuildInputs = [ pkgs.pkg-config ] ++ pkgs.lib.optional pkgs.stdenv.isDarwin llvmNm;

  buildInputs = tools ++ stdLibDeps ++ [
    latestCrystalBinary
    llvmPackages.libllvm
  ];

  LLVM_CONFIG = "${llvmPackages.libllvm.dev}/bin/llvm-config";

  # The compiler specs compare line tables with it. It is in the package's main
  # output, not beside llvm-config, and the pure shell has no other one.
  CRYSTAL_LLVM_DWARFDUMP = "${llvmPackages.libllvm}/bin/llvm-dwarfdump";

  MACOSX_DEPLOYMENT_TARGET = "10.11";
}

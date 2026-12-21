# The Lean toolchain of `lean-toolchain`, as the official release binaries, patched for Nix.
#
# The release is self-contained and kept whole: Lake compiles the C code that Lean emits with the
# bundled clang (`--sysroot <toolchain> -nostdinc`, so only the bundled `include/`) and links with the
# bundled lld against the bundled glibc stubs, OpenSSL, GMP and libuv. The clang matters: `lean.h`
# only does without `<math.h>`, which the release does not ship, when the compiler has the
# `__builtin_elementwise_minimumnum` family, so an older clang (such as the one lean4-nix substitutes)
# fails on every generated file. autoPatchelfHook gives the binaries Nix's dynamic linker; programs
# linked by `leanc` still name `/lib64/ld-linux-*.so`, which `nix/package.nix` patches in turn.
{
  lib,
  stdenv,
  fetchurl,
  zstd,
  autoPatchelfHook,
}: let
  tag = "v4.37.1";
  version = lib.removePrefix "v" tag;
  releases = {
    x86_64-linux = {
      suffix = "linux";
      hash = "sha256-3TVNjxJBTePKnFMpDHDDj0JyvW1sm2Wdok/TQ4hzvqE=";
    };
    aarch64-linux = {
      suffix = "linux_aarch64";
      hash = "sha256-WKki35Hz/7CEY58MrMLPNwcWxSCkHSbCpNp+IvwxB48=";
    };
  };
  release =
    releases.${stdenv.hostPlatform.system}
    or (throw "no Lean release for ${stdenv.hostPlatform.system}");
in
  stdenv.mkDerivation {
    pname = "lean";
    inherit version;
    src = fetchurl {
      url = "https://github.com/leanprover/lean4/releases/download/${tag}/lean-${version}-${release.suffix}.tar.zst";
      inherit (release) hash;
    };
    nativeBuildInputs = [zstd autoPatchelfHook];
    # libgcc_s and friends of the few binaries that are not linked statically against them
    buildInputs = [stdenv.cc.cc.lib];
    dontConfigure = true;
    dontBuild = true;
    # the static libraries, crt objects and glibc stubs are linker inputs; leave them as released
    dontStrip = true;
    installPhase = ''
      runHook preInstall
      mkdir -p $out
      cp -r ./* $out/
      runHook postInstall
    '';
    passthru = {inherit tag;};
    meta = {
      description = "The Lean 4 theorem prover and programming language (release binaries)";
      homepage = "https://lean-lang.org";
      license = lib.licenses.asl20;
      platforms = lib.attrNames releases;
      sourceProvenance = [lib.sourceTypes.binaryNativeCode];
    };
  }

# The Lean toolchain of `lean-toolchain`, as the official release binaries, patched for Nix.
#
# The release is self-contained and kept whole: Lake compiles the C code that Lean emits with the
# bundled clang (`--sysroot <toolchain> -nostdinc`, so only the bundled `include/`) and links with the
# bundled lld against the bundled glibc stubs, OpenSSL, GMP and libuv. The clang matters: `lean.h`
# only does without `<math.h>`, which the release does not ship, when the compiler has the
# `__builtin_elementwise_minimumnum` family, so an older clang (such as the one lean4-nix substitutes)
# fails on every generated file.
#
# The executables only get Nix's dynamic linker, which finds glibc in its own directory; everything
# else they load comes from the release's `lib/` through their `$ORIGIN` runpaths. The runpaths are
# left alone (no autoPatchelfHook): patchelf corrupts these lld-linked libraries when it has to make
# room for a longer runpath, and clang then crashes on start. Programs linked by `leanc` name
# `/lib64/ld-linux-*.so` as well; `nix/package.nix` patches the agora binary the same way.
{
  lib,
  stdenv,
  fetchurl,
  zstd,
  patchelf,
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
    nativeBuildInputs = [zstd patchelf];
    dontConfigure = true;
    dontBuild = true;
    # leave the binaries, static libraries, crt objects and glibc stubs as released
    dontStrip = true;
    dontPatchELF = true;
    installPhase = ''
      runHook preInstall
      mkdir -p $out
      cp -r ./* $out/
      for f in $out/bin/*; do
        if [ ! -L "$f" ] && patchelf --print-interpreter "$f" >/dev/null 2>&1; then
          chmod u+w "$f"
          patchelf --set-interpreter "$(cat $NIX_CC/nix-support/dynamic-linker)" "$f"
        fi
      done
      runHook postInstall
    '';
    doInstallCheck = true;
    installCheckPhase = ''
      $out/bin/lean --version
      $out/bin/lake --version
      $out/bin/clang --version
      echo 'int main(void) { return 0; }' > t.c
      $out/bin/clang -c -o t.o t.c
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

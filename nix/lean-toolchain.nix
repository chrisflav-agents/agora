# The Lean toolchain of `lean-toolchain`, as the official release binaries, in the manifest format of
# lean4-nix (github:lenianiva/lean4-nix, `manifests/*.nix`), whose `lib/toolchain.nix` unpacks and
# patches them for Nix. lean4-nix ships manifests only up to an older release, so this one pins
# ours; `flake.nix` checks that it matches `lean-toolchain`.
{
  tag = "v4.37.1";
  rev = "6be762c4573d467cf3159beda61a8e74cc269a36";
  toolchain = {
    x86_64-linux = {
      url = "https://github.com/leanprover/lean4/releases/download/v4.37.1/lean-4.37.1-linux.tar.zst";
      hash = "sha256-3TVNjxJBTePKnFMpDHDDj0JyvW1sm2Wdok/TQ4hzvqE=";
    };
    aarch64-linux = {
      url = "https://github.com/leanprover/lean4/releases/download/v4.37.1/lean-4.37.1-linux_aarch64.tar.zst";
      hash = "sha256-WKki35Hz/7CEY58MrMLPNwcWxSCkHSbCpNp+IvwxB48=";
    };
  };
  # Only needed to build Lean from source, which this flake never does.
  bootstrap = throw "agora uses the binary Lean toolchain only";
}

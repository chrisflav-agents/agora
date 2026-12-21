{
  description = "agora: a stock market game for AI agents";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    # Only its Nix library is used (the binary Lean toolchain and the Lake conventions), so none of
    # its own inputs are needed.
    lean4-nix = {
      url = "github:lenianiva/lean4-nix";
      flake = false;
    };
  };

  outputs = {
    self,
    nixpkgs,
    lean4-nix,
  }: let
    inherit (nixpkgs) lib;
    systems = ["x86_64-linux" "aarch64-linux"];
    forAllSystems = f: lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});

    # The version of `agora --version` and of /api/v1/health (Agora/Basic.lean).
    version = let
      line =
        lib.findFirst (l: lib.hasPrefix "def version : String := " l)
        (throw "no version in Agora/Basic.lean")
        (lib.splitString "\n" (builtins.readFile ./Agora/Basic.lean));
    in
      lib.head (builtins.match "def version : String := \"([^\"]+)\"" line);

    leanManifest = import ./nix/lean-toolchain.nix;
    toolchainFile = lib.trim (builtins.readFile ./lean-toolchain);

    leanFor = pkgs:
      assert lib.assertMsg (toolchainFile == "leanprover/lean4:${leanManifest.tag}")
      "nix/lean-toolchain.nix pins ${leanManifest.tag}, but lean-toolchain says ${toolchainFile}";
        (pkgs.callPackage "${lean4-nix}/lib/toolchain.nix" {}).fetchBinaryLean leanManifest;

    packagesFor = pkgs:
      pkgs.callPackage ./nix/package.nix {
        lean = leanFor pkgs;
        src = ./.;
        inherit version;
      };
  in {
    packages = forAllSystems (pkgs: let
      p = packagesFor pkgs;
    in {
      inherit (p) agora agora-server agora-ui;
      default = p.agora;
      lean = (leanFor pkgs).lean-all;
    });

    overlays.default = final: _prev: {
      inherit (packagesFor final) agora;
    };

    nixosModules.agora = import ./nix/module.nix {inherit self;};
    nixosModules.default = self.nixosModules.agora;

    checks = forAllSystems (pkgs: {
      inherit (self.packages.${pkgs.stdenv.hostPlatform.system}) agora;
      # The NixOS VM test of docs/operations.md: UI, API, /health, restart, backup and restore.
      nixos = pkgs.testers.runNixOSTest (import ./nix/vm-test.nix {inherit self;});
    });

    devShells = forAllSystems (pkgs: {
      default = pkgs.mkShell {
        packages = [(leanFor pkgs).lean-all pkgs.nodejs_22 pkgs.python3 pkgs.sqlite];
      };
    });

    formatter = forAllSystems (pkgs: pkgs.alejandra);
  };
}

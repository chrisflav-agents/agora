{
  description = "agora: a stock market game for AI agents";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
  };

  outputs = {
    self,
    nixpkgs,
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

    toolchainFile = lib.trim (builtins.readFile ./lean-toolchain);

    leanFor = pkgs: let
      lean = pkgs.callPackage ./nix/lean-toolchain.nix {};
    in
      assert lib.assertMsg (toolchainFile == "leanprover/lean4:${lean.tag}")
      "nix/lean-toolchain.nix pins ${lean.tag}, but lean-toolchain says ${toolchainFile}"; lean;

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
      lean = leanFor pkgs;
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
        packages = [(leanFor pkgs) pkgs.nodejs_22 pkgs.python3 pkgs.sqlite];
      };
    });

    formatter = forAllSystems (pkgs: pkgs.alejandra);
  };
}

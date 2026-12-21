# The agora packages (docs/design.md §9.6): the server binary, built with Lake and the pinned Lean
# toolchain, the web UI, built with npm from web/package-lock.json, and `agora`, both together with
# the UI at share/agora/ui (the `server.uiDir` of the NixOS module).
{
  lib,
  stdenv,
  patchelf,
  linuxHeaders,
  buildNpmPackage,
  importNpmLock,
  nodejs_22,
  runCommand,
  lean,
  src,
  version,
}: let
  inherit (lib) fileset;

  # The Lake dependencies of lake-manifest.json, fetched by their pinned revisions and handed to Lake
  # as local path packages (`.lake/package-overrides.json`), as lean4-nix's `lake2nix` does: the
  # build runs without network access.
  manifest = lib.importJSON (src + "/lake-manifest.json");
  deps =
    map (p: {
      inherit (p) name;
      src = builtins.fetchGit {
        inherit (p) url rev;
        shallow = true;
      };
    })
    manifest.packages;
  overrides = builtins.toJSON (manifest
    // {
      packages =
        map (p: {
          inherit (p) name;
          type = "path";
          dir = ".lake/packages/${p.name}";
          inherited = p.inherited or false;
          scope = p.scope or "";
          configFile = p.configFile or "lakefile.lean";
          manifestFile = p.manifestFile or "lake-manifest.json";
        })
        manifest.packages;
    });

  server = stdenv.mkDerivation {
    pname = "agora-server";
    inherit version;
    src = fileset.toSource {
      root = src;
      fileset = fileset.unions (map (p: src + p) [
        "/lakefile.lean"
        "/lake-manifest.json"
        "/lean-toolchain"
        "/Main.lean"
        "/Agora.lean"
        "/Agora"
        "/c"
      ]);
    };
    # Lake compiles the code Lean generates with the toolchain's clang and links with its `leanc`
    # (nix/lean-toolchain.nix). The other C code (the SQLite amalgamation of leansqlite,
    # c/agora_native.c) it compiles with the `cc` on PATH: here, as in the Dockerfile, the same clang
    # with its builtin headers and the C library headers, rather than stdenv's compiler, whose newer
    # language default can bind symbols (`__isoc23_*`) that the toolchain's older glibc stubs lack.
    # The linked binary needs only glibc; it gets Nix's dynamic linker, as the toolchain does.
    nativeBuildInputs = [lean patchelf];
    dontPatchELF = true;
    configurePhase = ''
      runHook preConfigure
      export HOME=$TMPDIR
      mkdir -p $TMPDIR/cc
      cat > $TMPDIR/cc/cc <<EOF
      #!${stdenv.shell}
      exec ${lean}/bin/clang -isystem ${lean}/include/clang -isystem ${lib.getDev stdenv.cc.libc}/include -isystem ${linuxHeaders}/include "\$@"
      EOF
      chmod +x $TMPDIR/cc/cc
      export PATH=$TMPDIR/cc:$PATH
      mkdir -p .lake/packages
      ${lib.concatMapStrings (d: ''
          cp -r --no-preserve=mode ${d.src} .lake/packages/${d.name}
        '')
        deps}
      cp ${builtins.toFile "package-overrides.json" overrides} .lake/package-overrides.json
      runHook postConfigure
    '';
    buildPhase = ''
      runHook preBuild
      lake build agora
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      install -Dm755 .lake/build/bin/agora $out/bin/agora
      patchelf --set-interpreter "$(cat $NIX_CC/nix-support/dynamic-linker)" $out/bin/agora
      runHook postInstall
    '';
    doInstallCheck = true;
    installCheckPhase = ''
      $out/bin/agora --version | grep -qx 'agora ${version}'
    '';
    meta = {
      description = "The agora game server";
      license = lib.licenses.asl20;
      mainProgram = "agora";
      platforms = ["x86_64-linux" "aarch64-linux"];
    };
  };

  ui = buildNpmPackage {
    pname = "agora-ui";
    inherit version;
    src = src + "/web";
    nodejs = nodejs_22;
    npmDeps = importNpmLock {npmRoot = src + "/web";};
    npmConfigHook = importNpmLock.npmConfigHook;
    installPhase = ''
      runHook preInstall
      cp -r dist $out
      runHook postInstall
    '';
    meta = {
      description = "The agora web UI (web/dist)";
      license = lib.licenses.asl20;
    };
  };
in {
  agora-server = server;
  agora-ui = ui;
  agora =
    runCommand "agora-${version}" {
      passthru = {inherit server ui;};
      meta = server.meta // {description = "The agora game server with its web UI";};
    } ''
      mkdir -p $out/bin $out/share/agora
      ln -s ${server}/bin/agora $out/bin/agora
      # a copy: the server follows no symbolic links below server.uiDir
      cp -r ${ui} $out/share/agora/ui
    '';
}

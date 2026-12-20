import Lake

open System Lake DSL

package agora where
  version := v!"0.1.0"
  testDriver := "tests"

-- SQLite (docs/design.md §5.9): the binding maintained under leanprover/, which bundles the
-- SQLite amalgamation. Pinned to the release for our toolchain.
require leansqlite from git "https://github.com/leanprover/leansqlite" @ "v4.37.0"

/-- The C shim over the OpenSSL that the Lean toolchain ships statically (`libcrypto`, `libssl`):
Argon2id, signature verification of ID tokens and the HTTPS client of the OIDC login
(docs/design.md §6.2.2, §6.11). -/
target agoranative.o pkg : FilePath := do
  let oFile := pkg.buildDir / "c" / "agora_native.o"
  let srcJob ← inputTextFile <| pkg.dir / "c" / "agora_native.c"
  let weakArgs := #["-I", (← getLeanIncludeDir).toString]
  buildO oFile srcJob weakArgs (traceArgs := #["-fPIC", "-O2", "-Wall"]) (extraDepTrace := getLeanTrace)

extern_lib agoranative pkg := do
  let o ← agoranative.o.fetch
  buildStaticLib (pkg.staticLibDir / nameToStaticLib "agoranative") #[o]

-- The game core (pure Lean, no IO) and the server (docs/design.md §5).
@[default_target]
lean_lib Agora where
  needs := #[agoranative]

lean_lib AgoraTests

-- The server and its administration commands.
@[default_target]
lean_exe agora where
  root := `Main

-- The test suite, run by `lake test`.
lean_exe tests where
  root := `AgoraTests.Main

import Agora

/-- Entry point. The server is not implemented yet; see docs/design.md §11. -/
def main (args : List String) : IO UInt32 := do
  match args with
  | ["--version"] =>
    IO.println s!"agora {Agora.version}"
    return 0
  | _ =>
    IO.eprintln s!"agora {Agora.version}: the server is not implemented yet (see docs/design.md)"
    IO.eprintln "usage: agora --version"
    return 2

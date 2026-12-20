import Agora.Server.Main

/-- Entry point: the server and its administration commands (docs/design.md §9.1). -/
def main (args : List String) : IO UInt32 := do
  try Agora.Server.runCli args
  catch e =>
    IO.eprintln s!"agora: {e}"
    return 1

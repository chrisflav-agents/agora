import Lean.Data.Json
import Agora.Server.Config

/-!
# The built UI (docs/design.md §8.1, §9.1, §6.11)

`agora serve` serves the built single-page app (`web/dist`) from `server.uiDir` under `/`, next to
the API under `/api/v1`:

- only `GET` and `HEAD`, and only for paths outside `/api/` (the router in `Agora.Server.Http`
  answers other methods on UI paths and every unknown `/api/…` path with a `404` problem);
- a path names a file under `uiDir` only if every decoded segment is *safe* (`safeSegment`: not
  empty, not starting with `.`, no `/`, `\`, NUL or other control characters) and every step of it
  is a real directory or, at the end, a regular file — checked without following symbolic links, so
  nothing outside `uiDir` is ever read;
- such a file is served with a content type by its extension; Vite's hashed output under `assets/`
  is cached for a year (`immutable`), everything else is `no-cache`;
- any other path is a route of the app: `uiDir/index.html` with `200` and `no-cache` (SPA
  fallback, §8.1), except below `assets/`, where a missing file is a `404` problem (a stale asset
  URL should fail, not load HTML);
- without `uiDir/index.html` (e.g. no UI installed) every UI path is a `404` problem: the server
  then serves the API only.

*Clarification:* `index.html` carries the placeholder `__AGORA_CONFIG__` in
`<meta name="agora-config" content="__AGORA_CONFIG__" />`. Whenever the server sends
`index.html` (by name or as the fallback), it replaces every occurrence with the HTML-attribute
escaped compact JSON `{"oidc":null|{"displayName":…},"ownerTrading":true|false,
"registration":"open"|"approval"|"closed"}` (`clientConfig`; keys in `Lean.Json`'s sorted order),
so the UI knows the server's options before its first request.

UI responses carry `X-Content-Type-Options: nosniff`, `Referrer-Policy: same-origin`,
`X-Frame-Options: DENY`, HSTS when the public URL is https, and the UI's Content-Security-Policy
(`uiCsp`: `'self'` only, no inline scripts or styles, §6.11).
-/

open Lean

namespace Agora.Server.Ui

/-- Whether one decoded path segment may name a file or directory under `uiDir`. -/
def safeSegment (s : String) : Bool :=
  !s.isEmpty && !s.startsWith "." &&
    !s.any (fun c => c == '/' || c == '\\' || c.toNat < 0x20 || c.toNat == 0x7f)

/-- The content type of a file, by its extension. -/
def contentType (name : String) : String :=
  let ext := match (name.splitOn ".") with
    | [_] => ""
    | parts => parts.getLast!.toLower
  match ext with
  | "html" => "text/html; charset=utf-8"
  | "js" | "mjs" => "text/javascript; charset=utf-8"
  | "css" => "text/css; charset=utf-8"
  | "json" | "map" => "application/json"
  | "svg" => "image/svg+xml"
  | "png" => "image/png"
  | "ico" => "image/x-icon"
  | "woff2" => "font/woff2"
  | "txt" => "text/plain; charset=utf-8"
  | "webmanifest" => "application/manifest+json"
  | _ => "application/octet-stream"

/-- Escape a string for an HTML attribute value (`&`, `<`, `>`, `"`, `'`). -/
def escapeAttr (s : String) : String :=
  s.foldl (fun acc c => acc ++ match c with
    | '&' => "&amp;"
    | '<' => "&lt;"
    | '>' => "&gt;"
    | '"' => "&quot;"
    | '\'' => "&#39;"
    | c => c.toString) ""

/-- The placeholder in `index.html` that the server replaces with the client configuration. -/
def placeholder : String := "__AGORA_CONFIG__"

/-- The server options the UI needs before its first request. -/
def clientConfig (c : Config) : Json :=
  Json.mkObj [("registration", Json.str c.registration),
    ("oidc", match c.oidc with
      | some o => Json.mkObj [("displayName", Json.str o.displayName)]
      | none => Json.null),
    ("ownerTrading", Json.bool c.ownerTrading)]

/-- `index.html` with the placeholder replaced by the escaped client configuration. -/
def injectConfig (c : Config) (html : String) : String :=
  html.replace placeholder (escapeAttr (clientConfig c).compress)

/-- The Content-Security-Policy of the UI (§6.11). -/
def uiCsp : String :=
  "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; " ++
  "font-src 'self'; object-src 'none'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'"

/-- The headers of a UI response: security headers (§6.11) and the cache policy (§9.1). -/
def headers (c : Config) (immutable : Bool) : Array (String × String) :=
  let base := #[("X-Content-Type-Options", "nosniff"), ("Referrer-Policy", "same-origin"),
    ("X-Frame-Options", "DENY"), ("Content-Security-Policy", uiCsp),
    ("Cache-Control", if immutable then "public, max-age=31536000, immutable" else "no-cache")]
  if c.publicUrl.startsWith "https://" then base.push ("Strict-Transport-Security", "max-age=31536000")
  else base

/-- The regular file that `segs` names under `root`, if every segment is safe, every step a real
directory and the last a regular file (symbolic links are not followed). -/
def lookup (root : System.FilePath) (segs : List String) : IO (Option System.FilePath) := do
  if segs.isEmpty || !segs.all safeSegment then return none
  let mut p := root
  let mut i := 0
  for s in segs do
    p := p / s
    i := i + 1
    let ty ← try pure (some (← p.symlinkMetadata).type) catch _ => pure none
    let want := if i == segs.length then IO.FS.FileType.file else .dir
    if ty != some want then return none
  return some p

/-- A UI response: status, content type, headers and body. -/
structure Reply where
  contentType : String
  headers : Array (String × String)
  body : ByteArray

/-- The reply to `GET`/`HEAD` of the UI path `segs` (decoded, as in the request), or `none` for a
`404`. -/
def serve (c : Config) (segs : List String) : IO (Option Reply) := do
  let root : System.FilePath := c.uiDir
  let index : IO (Option Reply) := do
    let some p ← lookup root ["index.html"] | return none
    let html ← try pure (some (← IO.FS.readFile p)) catch _ => pure none
    return html.map fun h =>
      { contentType := contentType "index.html", headers := headers c false
        body := (injectConfig c h).toUTF8 }
  match ← lookup root segs with
  | some p =>
    if segs == ["index.html"] then return ← index
    match ← (try pure (some (← IO.FS.readBinFile p)) catch _ => pure none) with
    | some bytes =>
      return some { contentType := contentType segs.getLast!,
                    headers := headers c (segs.head? == some "assets"), body := bytes }
    | none => return none
  | none =>
    if segs.head? == some "assets" then return none
    index

end Agora.Server.Ui

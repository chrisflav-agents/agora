import Lean.Data.Json
import Agora.Server.Config
import Agora.Server.Crypto
import Agora.Server.Native

/-!
# OpenID Connect login (docs/design.md §2.1, §6.2.2)

The relying party of the authorization code flow with PKCE (RFC 7636, `S256`) against the
configured provider (pyle, or any OpenID Connect provider):

- **discovery**: `<issuer>/.well-known/openid-configuration`, whose `issuer` must equal the
  configured one exactly; cached for an hour;
- **authorization request**: `response_type=code`, `scope=openid profile email`, a random `state`
  (single use, bound to the browser by a cookie), `nonce` and PKCE challenge;
- **token request**: the code with the PKCE verifier, the client authenticated with
  `client_secret_basic` (or `client_secret_post` if the provider supports only that);
- **ID token**: a JWS signed with a key of the provider's JWKS (RS256/384/512, PS256/384/512,
  ES256/384/512, EdDSA; never `none` or HMAC), `iss` equal to the issuer, `aud` containing the
  client id (and `azp` equal to it when there are several audiences), `exp` in the future and `iat`
  not in the future (60 s leeway each), and `nonce` equal to the one of this login.

The back channel (discovery, JWKS, token endpoint) is HTTP/1.1 over TLS with certificate and host
name verification (`Native.httpExchange`); `http://` only on the loopback interface. The JWKS is
cached for an hour and fetched again (at most once a minute) when an ID token names an unknown key,
so that key rotation works.
-/

namespace Agora.Server.Oidc

open Lean

/-! ## URLs and HTTP -/

structure Url where
  tls : Bool
  host : String
  port : UInt16
  /-- Path and query, starting with `/`. -/
  target : String
  deriving Repr, Inhabited

def parseUrl (u : String) : Option Url := do
  let (tls, rest) ← if u.startsWith "https://" then some (true, (u.drop 8).toString)
    else if u.startsWith "http://" then some (false, (u.drop 7).toString) else none
  let authority := (rest.splitOn "/").headD ""
  let target := (rest.drop authority.length).toString
  let target := if target.isEmpty then "/" else target
  guard (!authority.isEmpty && !authority.contains '@')
  let (host, port) ← if authority.startsWith "[" then do
      let close ← (authority.splitOn "]").head?
      let host := (close.drop 1).toString
      let after := (authority.drop (close.length + 1)).toString
      if after.isEmpty then pure (host, if tls then 443 else 80)
      else pure (host, ← (after.drop 1).toString.toNat?)
    else match authority.splitOn ":" with
      | [h] => pure (h, if tls then 443 else 80)
      | [h, p] => pure (h, ← p.toNat?)
      | _ => none
  guard (!host.isEmpty && 0 < port && port < 65536)
  return { tls, host, port := port.toUInt16, target }

/-- Whether an URL may be used for the back channel: `https://`, or `http://` on loopback. -/
def allowedUrl (u : String) : Bool := u.startsWith "https://" || Config.isLoopbackUrl u

/-- `application/x-www-form-urlencoded` / query component encoding (RFC 3986 unreserved kept). -/
def urlEncode (s : String) : String := Id.run do
  let hex := "0123456789ABCDEF".toList.toArray
  let mut out := ""
  for b in s.toUTF8 do
    let ch := Char.ofNat b.toNat
    if ch.isAlphanum || ch == '-' || ch == '.' || ch == '_' || ch == '~' then out := out.push ch
    else out := (out.push '%').push hex[b.toNat / 16]! |>.push hex[b.toNat % 16]!
  return out

def formEncode (kvs : List (String × String)) : String :=
  "&".intercalate (kvs.map fun (k, v) => urlEncode k ++ "=" ++ urlEncode v)

structure Response where
  status : Nat
  headers : List (String × String)
  body : String

private def findCrlf2 (b : ByteArray) : Option Nat := Id.run do
  for i in [0:b.size - min b.size 3] do
    if b[i]! == 13 && b[i+1]! == 10 && b[i+2]! == 13 && b[i+3]! == 10 then return some i
  return none

private def hexVal? (s : String) : Option Nat :=
  s.foldl (fun acc ch => acc.bind fun n =>
    if ch.isDigit then some (n * 16 + (ch.toNat - '0'.toNat))
    else if 'a' ≤ ch.toLower && ch.toLower ≤ 'f' then some (n * 16 + (ch.toLower.toNat - 'a'.toNat + 10))
    else none) (some 0)

/-- Decode a chunked body (RFC 9112 §7.1); `none` if it is incomplete or malformed. -/
private partial def dechunk (b : ByteArray) (pos : Nat) (acc : ByteArray) : Option ByteArray := do
  -- the size line
  let mut i := pos
  while i + 1 < b.size && !(b[i]! == 13 && b[i+1]! == 10) do i := i + 1
  guard (i + 1 < b.size)
  let line ← String.fromUTF8? (b.extract pos i)
  let sizeStr := ((line.splitOn ";").headD "").trimAscii.toString
  let size ← hexVal? sizeStr
  guard (!sizeStr.isEmpty)
  if size == 0 then return acc
  let start := i + 2
  guard (start + size + 2 ≤ b.size)
  dechunk b (start + size + 2) (acc ++ b.extract start (start + size))

/-- Parse a complete HTTP/1.1 response; fails on a truncated one. -/
def parseResponse (raw : ByteArray) : Except String Response := do
  let some hdrEnd := findCrlf2 raw | throw "malformed HTTP response"
  let some head := String.fromUTF8? (raw.extract 0 hdrEnd) | throw "malformed HTTP response"
  let lines := head.splitOn "\r\n"
  let statusLine := lines.headD ""
  let some status := ((statusLine.splitOn " ")[1]?).bind (·.toNat?) | throw "malformed HTTP status line"
  let headers := lines.tail.filterMap fun l => match l.splitOn ":" with
    | k :: v => some (k.trimAscii.toString.toLower, (":".intercalate v).trimAscii.toString)
    | [] => none
  let bodyBytes := raw.extract (hdrEnd + 4) raw.size
  let get (k : String) := (headers.find? (·.1 == k)).map (·.2)
  let body ← if (get "transfer-encoding").any (fun v => (v.toLower.splitOn "chunked").length > 1) then
      match dechunk bodyBytes 0 .empty with
      | some b => pure b
      | none => throw "truncated HTTP response (chunked)"
    else match (get "content-length").bind (·.toNat?) with
      | some n => if bodyBytes.size ≥ n then pure (bodyBytes.extract 0 n) else throw "truncated HTTP response"
      | none => pure bodyBytes
  let some text := String.fromUTF8? body | throw "the response body is not UTF-8"
  return { status, headers, body := text }

/-- Send one request (`Connection: close`) and read the response; 10 s for the whole exchange, 1 MiB at most. -/
def request (caFile method url : String) (headers : List (String × String) := []) (body : String := "") :
    IO Response := do
  unless allowedUrl url do throw (IO.userError s!"refusing a non-https URL: {url}")
  let some u := parseUrl url | throw (IO.userError s!"invalid URL: {url}")
  let hostHeader := if u.host.contains ':' then s!"[{u.host}]" else u.host
  let hostHeader := if (u.tls && u.port == 443) || (!u.tls && u.port == 80) then hostHeader else s!"{hostHeader}:{u.port}"
  let lines := [s!"{method} {u.target} HTTP/1.1", s!"Host: {hostHeader}", "User-Agent: agora",
    "Accept: application/json", "Connection: close"] ++ headers.map (fun (k, v) => s!"{k}: {v}") ++
    (if method == "POST" then [s!"Content-Length: {body.utf8ByteSize}"] else [])
  let req := "\r\n".intercalate lines ++ "\r\n\r\n" ++ body
  let raw ← Native.httpExchange u.host u.port (if u.tls then 1 else 0) req.toUTF8 caFile 10000 1048576
  match parseResponse raw with
  | .ok r => return r
  | .error e => throw (IO.userError s!"{url}: {e}")

def getJson (caFile url : String) : IO Json := do
  let r ← request caFile "GET" url
  unless r.status == 200 do throw (IO.userError s!"{url}: HTTP {r.status}")
  match Json.parse r.body with
  | .ok j => return j
  | .error e => throw (IO.userError s!"{url}: invalid JSON: {e}")

/-! ## Discovery and keys -/

structure Provider where
  authorizationEndpoint : String
  tokenEndpoint : String
  jwksUri : String
  tokenAuthMethods : List String
  deriving Inhabited

/-- A public key of the provider's JWKS (RFC 7517). -/
structure Jwk where
  kid : Option String
  kty : String
  alg : Option String
  use : Option String
  crv : String
  /-- RSA: `n`; EC, OKP: `x`. -/
  a : ByteArray
  /-- RSA: `e`; EC: `y`. -/
  b : ByteArray

structure Cache where
  provider : Option (Provider × Nat) := none
  jwks : Option (Array Jwk × Nat) := none
  /-- When the JWKS was last fetched because of an unknown key. -/
  lastRefetch : Nat := 0

def str? (j : Json) (k : String) : Option String := (j.getObjValAs? String k).toOption

def discover (cfg : OidcConfig) : IO Provider := do
  let base := if cfg.issuer.endsWith "/" then (cfg.issuer.dropEnd 1).toString else cfg.issuer
  let doc ← getJson cfg.caFile (base ++ "/.well-known/openid-configuration")
  unless str? doc "issuer" == some cfg.issuer do
    throw (IO.userError s!"the provider's discovery document names issuer {(str? doc "issuer").getD "?"}, not {cfg.issuer}")
  let some ae := str? doc "authorization_endpoint" | throw (IO.userError "discovery: no authorization_endpoint")
  let some te := str? doc "token_endpoint" | throw (IO.userError "discovery: no token_endpoint")
  let some ju := str? doc "jwks_uri" | throw (IO.userError "discovery: no jwks_uri")
  -- the browser goes to the authorization endpoint; the server talks to the others
  for u in [te, ju] do
    unless allowedUrl u do throw (IO.userError s!"discovery: refusing endpoint {u}")
  unless ae.startsWith "https://" || ae.startsWith "http://" do throw (IO.userError "discovery: bad authorization_endpoint")
  let methods := ((doc.getObjValAs? (List String) "token_endpoint_auth_methods_supported").toOption).getD ["client_secret_basic"]
  return { authorizationEndpoint := ae, tokenEndpoint := te, jwksUri := ju, tokenAuthMethods := methods }

def parseJwks (j : Json) : Array Jwk :=
  match j.getObjValAs? (Array Json) "keys" with
  | .ok keys => keys.filterMap fun k => do
    let kty ← str? k "kty"
    let b64 (f : String) : Option ByteArray := (str? k f).bind Crypto.unbase64url
    let (a, b) ← match kty with
      | "RSA" => do pure (← b64 "n", ← b64 "e")
      | "EC" => do pure (← b64 "x", ← b64 "y")
      | "OKP" => do pure (← b64 "x", ByteArray.empty)
      | _ => none
    return { kid := str? k "kid", kty, alg := str? k "alg", use := str? k "use", crv := (str? k "crv").getD "", a, b }
  | .error _ => #[]

def cacheTtlMs : Nat := 3600000

def provider (cfg : OidcConfig) (cache : IO.Ref Cache) (now : Nat) : IO Provider := do
  if let some (p, at_) := (← cache.get).provider then
    if now < at_ + cacheTtlMs then return p
  let p ← discover cfg
  cache.modify fun c => { c with provider := some (p, now) }
  return p

def jwks (cfg : OidcConfig) (cache : IO.Ref Cache) (p : Provider) (now : Nat) (force : Bool := false) :
    IO (Array Jwk) := do
  if !force then
    if let some (ks, at_) := (← cache.get).jwks then
      if now < at_ + cacheTtlMs then return ks
  let ks := parseJwks (← getJson cfg.caFile p.jwksUri)
  cache.modify fun c => { c with jwks := some (ks, now) }
  return ks

/-! ## The authorization request -/

def redirectUri (publicUrl : String) : String :=
  (if publicUrl.endsWith "/" then (publicUrl.dropEnd 1).toString else publicUrl) ++ "/api/v1/auth/oidc/callback"

/-- 32 random bytes, URL-safe base64 (43 characters): `state`, `nonce`, PKCE verifier. -/
def randomToken : IO String := do return Crypto.base64url (← IO.getRandomBytes 32)

/-- The PKCE challenge of a verifier (`S256`). -/
def challenge (verifier : String) : String := Crypto.base64url (Crypto.sha256 verifier.toUTF8)

def authorizationUrl (cfg : OidcConfig) (p : Provider) (publicUrl state nonce verifier : String) : String :=
  let sep := if p.authorizationEndpoint.contains '?' then "&" else "?"
  p.authorizationEndpoint ++ sep ++ formEncode [("response_type", "code"), ("client_id", cfg.clientId),
    ("redirect_uri", redirectUri publicUrl), ("scope", "openid profile email"), ("state", state), ("nonce", nonce),
    ("code_challenge", challenge verifier), ("code_challenge_method", "S256")]

/-- Exchange the code for the ID token (the raw JWS). -/
def exchangeCode (cfg : OidcConfig) (secret : String) (p : Provider) (publicUrl code verifier : String) : IO String := do
  let base := [("grant_type", "authorization_code"), ("code", code), ("redirect_uri", redirectUri publicUrl),
    ("code_verifier", verifier)]
  let usePost := !p.tokenAuthMethods.contains "client_secret_basic" && p.tokenAuthMethods.contains "client_secret_post"
  let (form, auth) := if usePost then
      (base ++ [("client_id", cfg.clientId), ("client_secret", secret)], [])
    else
      (base, [("Authorization", "Basic " ++ Crypto.base64Padded (urlEncode cfg.clientId ++ ":" ++ urlEncode secret).toUTF8)])
  let r ← request cfg.caFile "POST" p.tokenEndpoint (auth ++ [("Content-Type", "application/x-www-form-urlencoded")])
    (formEncode form)
  let j := (Json.parse r.body).toOption.getD Json.null
  unless r.status == 200 do
    throw (IO.userError s!"token endpoint: HTTP {r.status} {(str? j "error").getD ""}")
  let some idt := str? j "id_token" | throw (IO.userError "token endpoint: no id_token")
  return idt

/-! ## ID tokens -/

/-- The claims of a verified ID token that the server uses. -/
structure Claims where
  sub : String
  preferredUsername : Option String := none
  name : Option String := none
  email : Option String := none
  emailVerified : Bool := false
  deriving Repr, Inhabited

inductive TokenError where
  /-- No key of the JWKS fits the token's header (fetch the JWKS again). -/
  | unknownKey
  | invalid (why : String)
  deriving Repr, Inhabited

def TokenError.message : TokenError → String
  | .unknownKey => "the ID token is signed with an unknown key"
  | .invalid why => why

def supportedAlgs : List String :=
  ["RS256", "RS384", "RS512", "PS256", "PS384", "PS512", "ES256", "ES384", "ES512", "EdDSA"]

def ktyOf (alg : String) : String :=
  if alg.startsWith "ES" then "EC" else if alg == "EdDSA" then "OKP" else "RSA"

/-- Clock leeway for `exp` and `iat` (ms). -/
def leewayMs : Int := 60000

/-- Verify an ID token (signature, `iss`, `aud`/`azp`, `exp`, `iat`, `nonce`), `now` in ms. -/
def verifyIdToken (cfg : OidcConfig) (keys : Array Jwk) (token nonce : String) (now : Nat) : Except TokenError Claims := do
  let bad {α} (why : String) : Except TokenError α := throw (.invalid why)
  let parts := token.splitOn "."
  unless parts.length == 3 do bad "the ID token is not a compact JWS"
  let decodeJson (s : String) : Option Json := do
    let bytes ← Crypto.unbase64url s
    let text ← String.fromUTF8? bytes
    (Json.parse text).toOption
  let some header := decodeJson parts[0]! | bad "the ID token's header is malformed"
  let some payload := decodeJson parts[1]! | bad "the ID token's payload is malformed"
  let some sig := Crypto.unbase64url parts[2]! | bad "the ID token's signature is malformed"
  let some alg := str? header "alg" | bad "the ID token names no algorithm"
  unless supportedAlgs.contains alg do bad s!"the ID token's algorithm {alg} is not accepted"
  if (header.getObjVal? "crit").isOk then bad "the ID token has critical header parameters"
  let kid := str? header "kid"
  let candidates := keys.filter fun k =>
    k.kty == ktyOf alg && (k.alg.all (· == alg)) && (k.use.all (· == "sig")) &&
    (match kid with | some i => k.kid == some i | none => true)
  if candidates.isEmpty then throw .unknownKey
  let msg := (parts[0]! ++ "." ++ parts[1]!).toUTF8
  unless candidates.any (fun k => Native.jwsVerify alg k.kty k.crv k.a k.b msg sig) do
    bad "the ID token's signature does not verify"
  unless str? payload "iss" == some cfg.issuer do bad "the ID token's issuer is wrong"
  let auds : List String := match payload.getObjVal? "aud" with
    | .ok (.str a) => [a]
    | .ok (.arr xs) => xs.toList.filterMap (·.getStr?.toOption)
    | _ => []
  unless auds.contains cfg.clientId do bad "the ID token is not meant for this client"
  if auds.length > 1 || (payload.getObjVal? "azp").isOk then
    unless str? payload "azp" == some cfg.clientId do bad "the ID token's authorized party is wrong"
  let some exp := (payload.getObjValAs? Int "exp").toOption | bad "the ID token has no expiry"
  unless exp * 1000 + leewayMs > now do bad "the ID token has expired"
  let some iat := (payload.getObjValAs? Int "iat").toOption | bad "the ID token has no issue time"
  unless iat * 1000 ≤ now + leewayMs do bad "the ID token is issued in the future"
  unless str? payload "nonce" == some nonce do bad "the ID token's nonce is wrong"
  let some sub := str? payload "sub" | bad "the ID token has no subject"
  if sub.isEmpty || sub.length > 255 then bad "the ID token's subject is invalid"
  return { sub, preferredUsername := str? payload "preferred_username", name := str? payload "name",
           email := str? payload "email",
           emailVerified := (payload.getObjValAs? Bool "email_verified").toOption.getD false }

/-- Verify with the cached keys; on an unknown key fetch the JWKS again (at most once a minute). -/
def verifyWithRefresh (cfg : OidcConfig) (cache : IO.Ref Cache) (p : Provider) (token nonce : String) (now : Nat) :
    IO (Except String Claims) := do
  match verifyIdToken cfg (← jwks cfg cache p now) token nonce now with
  | .ok c => return .ok c
  | .error .unknownKey =>
    if now < (← cache.get).lastRefetch + 60000 then return .error TokenError.unknownKey.message
    cache.modify fun c => { c with lastRefetch := now }
    match verifyIdToken cfg (← jwks cfg cache p now (force := true)) token nonce now with
    | .ok c => return .ok c
    | .error e => return .error e.message
  | .error e => return .error e.message

end Agora.Server.Oidc

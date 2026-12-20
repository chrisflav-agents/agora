import AgoraTests.Harness
import Agora.Server

/-!
# Authentication tests (docs/design.md §6.2.2, §6.11)

Argon2id against the test vector of RFC 9106, the stored password format, base64, the session
cookie and `returnTo` rules, JWS signature verification for every key type (vectors made with the
OpenSSL command line), ID-token validation, and the HTTP response parser of the OIDC back channel.
-/

namespace AgoraTests.AuthTests

open Agora.Server Lean

def bytes (n : Nat) (b : UInt8) : ByteArray := ByteArray.mk (Array.replicate n b)

def argon2Vector : IO Unit := do
  -- RFC 9106 §5.3: Argon2id, t = 3, m = 32 KiB, p = 4, with secret and associated data
  let out ← Native.argon2id (bytes 32 1) (bytes 16 2) (bytes 8 3) (bytes 12 4) 3 32 4 32
  expectEq (Crypto.toHex out) "0d640df58d78766c08c037a34a8b53c9d01ef0452d75b65eb52520e96b01e659" "RFC 9106 tag"

def passwordFormat : IO Unit := do
  let h ← Password.hash "correct horse battery staple"
  expect (h.startsWith "$argon2id$v=19$m=65536,t=3,p=1$") s!"PHC string {h}"
  expect (← Password.verify "correct horse battery staple" h) "the right password verifies"
  expect (!(← Password.verify "correct horse battery stapl" h)) "a wrong password does not"
  expect (!(Password.needsRehash h)) "current parameters"
  -- weaker parameters are still verified, and flagged for rehashing
  let salt := bytes 16 7
  let weak := Password.encode { m := 64, t := 1, p := 1 } salt (← Native.argon2id "pw".toUTF8 salt .empty .empty 1 64 1 32)
  expect (← Password.verify "pw" weak) "weak hash verifies"
  expect (Password.needsRehash weak) "weak hash needs a rehash"
  expect (!(← Password.verify "pw" "$argon2id$v=19$m=999999999,t=1,p=1$AAAAAAAAAAA$AAAAAAAAAAAAAAAAAAAAAA")) "absurd parameters refused"
  expect (!(← Password.verify "pw" "plain")) "garbage refused"
  expect (Password.acceptable "123456789012" && !Password.acceptable "12345678901") "length 12–256"

def base64Codec : IO Unit := do
  for n in [0, 1, 2, 3, 4, 31, 32, 33] do
    let b ← IO.getRandomBytes n.toUSize
    expectEq ((Crypto.unbase64 (Crypto.base64 b)).map (·.toList)) (some b.toList) s!"base64 roundtrip {n}"
    expectEq ((Crypto.unbase64url (Crypto.base64url b)).map (·.toList)) (some b.toList) s!"base64url roundtrip {n}"
  expectEq (Crypto.base64Padded "agora:s".toUTF8) "YWdvcmE6cw==" "padded"
  expectEq (Crypto.base64url "??>".toUTF8) "Pz8-" "url alphabet"
  expect (Crypto.unbase64url "Pz8+" |>.isNone) "no standard alphabet in base64url"
  expect (Crypto.unbase64 "QR" |>.isNone) "non-canonical trailing bits refused"

def sessionRules : IO Unit := do
  expectEq (Auth.cookie? (some "a=1; __Host-agora_session=abc; b=2") Auth.sessionCookie) (some "abc") "cookie"
  expectEq (Auth.cookie? (some "x__Host-agora_session=abc") Auth.sessionCookie) none "cookie name prefix"
  for ok_ in ["/", "/agents", "/a/b?c=d#e", "/%2F%2Fx"] do
    expect (Auth.validReturnTo ok_) s!"returnTo {ok_}"
  for bad in ["", "//evil.example", "/\\evil.example", "https://evil.example", "agents", "/a\nb", "/a\x7fb"] do
    expect (!(Auth.validReturnTo bad)) s!"returnTo {bad} refused"
  expectEq (Auth.originOf "https://agora.example.org/base/") "https://agora.example.org" "origin"
  expectEq (Auth.originOf "http://127.0.0.1:8080") "http://127.0.0.1:8080" "origin with port"
  let ck := Auth.sessionSetCookie "v" 14
  expect ((["HttpOnly", "Secure", "SameSite=Lax", "Path=/", "Max-Age=1209600"].all fun a => (ck.splitOn a).length > 1) &&
    ck.startsWith "__Host-agora_session=v;") s!"cookie attributes {ck}"
  expect (Auth.validEmail "a@b.example" && !Auth.validEmail "a@b" && !Auth.validEmail "a b@c.d") "e-mail"

def b64! (s : String) : ByteArray := (Crypto.unbase64url s).get!

def jwsMsg : ByteArray := "eyJhbGciOiAiWCJ9.eyJzdWIiOiJ4In0".toUTF8
def rsaN : ByteArray := b64! "uXzDtays4Z9bRvGhZCaZiqfuZHN4YLFn2zqlBd3ac_gXY_sFpSUZrJ5y5fjsKH84k18VV8Ci0K4MJaFj-eIyiM6Y_ZUrurT6sccC7rp76KUF_wjW1UpWo1NxnOqBnQnOit1nJ0h4WNer5gaNhBXzl3ZP049jTsFy2VhOCVPL475fAAaOl0-ni3Z_T3ZjfWSZIQfTFARHD5cm6dfyZFfvX5BFoY8YoymVDN2AKaMeShACQziyq-oicvTQ8abZeX6COwenrRbVflLGGPvxwW1w0I052kGTmRtzM4eDlz9jCpYFzly3vwl3SvhI4nWigEnp0NW-bgYFuAZtB4eYVwQAJQ"
def rsaE : ByteArray := b64! "AQAB"

def jwsAlgorithms : IO Unit := do
  let rs := b64! "OpPKBihb5kHM6__4nVb27UF9-l0Op0f1uDwVYqNN7I3LxpPFb-4cMmRZiJP4W7GkCi1YallcY0LRQzxCmdsFhqa85Ld0GTNNeoUOI11pWtiHFfG_kUk8rP-uGr1yRqGHLTetEfH8QAI3LL723DPjkLWVKBhOa3qnA9p_iynmqCjAU2q0ozelCF2yEpbNrhzc3-hu4oY98mViziCdBiY-EEYcPbIRM_66GK6sBMOkIEvl5jntJJMAawnDpQmHa_eD13Gh29IfJfwfywAfNSKzLdFpkDwh2AmS3eTp6ZELITVTzpUzYt8d6R0hxbRIiLZeR-h0YQQsmD_nWhKDRYu9Dw"
  let ps := b64! "O7D_xKNkY4wlRObYoSMVB-kRsUgdSIuvEB5scL8PRnGTiklzacK1qI7VMow97yScs72HSHD2-b6xocY_uqtTxHQnZq8OTNBysscCjxXR1NwNGaGGxDRUdzfru2OBMpbIPt6q0e7puRyjUvYzWH6hNT_hoLtQxNSywQcNR-ifh6D2nP_2NDH1_Yf0BRt4DoGWpkfDzicIjF6Cz5sr3XNs1kTamzjqXytpjhAKJTxzEXXwGBeS0Ux6qLPdv8z6g9cdoIqHVvWw0W3DIJ5myskCkJtKEHjmnKJdirzGIqnHU8wmu2UzhCRCbs5Otnuk_OiaISU_sQL6E0fN81HR9k0ong"
  expect (Native.jwsVerify "RS256" "RSA" "" rsaN rsaE jwsMsg rs) "RS256"
  expect (Native.jwsVerify "PS256" "RSA" "" rsaN rsaE jwsMsg ps) "PS256"
  expect (!(Native.jwsVerify "RS256" "RSA" "" rsaN rsaE jwsMsg ps)) "a PS256 signature is no RS256 signature"
  expect (!(Native.jwsVerify "RS384" "RSA" "" rsaN rsaE jwsMsg rs)) "wrong hash"
  expect (!(Native.jwsVerify "RS256" "RSA" "" rsaN rsaE ("x".toUTF8 ++ jwsMsg) rs)) "other message"
  expect (!(Native.jwsVerify "HS256" "RSA" "" rsaN rsaE jwsMsg rs)) "HMAC refused"
  expect (!(Native.jwsVerify "RS256" "RSA" "" (rsaN.extract 0 128) rsaE jwsMsg rs)) "short RSA keys refused"
  let ex := b64! "9UD3N9JxdQkzk62jZT4KJRVJQ-0pcLTUjPX_SnsRV6k"
  let ey := b64! "_GlMj-XfeJZfIERVRO-MSxdNQVXodyCxamZFJGX-45E"
  let es := b64! "dDJVDKGYpwLXQ4hPYBnb46nD4EJ-DF4JJpkIGPr9r6tpXK7tM8QlUu-N7gZM96-NhvNLlCuVLN2w1pYMczl8Cg"
  expect (Native.jwsVerify "ES256" "EC" "P-256" ex ey jwsMsg es) "ES256"
  expect (!(Native.jwsVerify "ES256" "EC" "P-384" ex ey jwsMsg es)) "wrong curve"
  expect (!(Native.jwsVerify "ES256" "EC" "P-256" ey ex jwsMsg es)) "wrong key"
  let edx := b64! "q-n3QWGl98MyHw7lVq1p__TrrMuo5q7EpUztbldVrNc"
  let eds := b64! "2zeEYD1kgciiHaKw5ZiV5mcy0F87NfMNFJNFJZZEbR93UFA4wP4CNlZ_S0pueSI22f77DoX3B0EWdyD-ty6_AQ"
  expect (Native.jwsVerify "EdDSA" "OKP" "Ed25519" edx .empty jwsMsg eds) "EdDSA"
  expect (!(Native.jwsVerify "EdDSA" "OKP" "Ed25519" edx .empty ("y".toUTF8 ++ jwsMsg) eds)) "EdDSA, other message"
  expect (!(Native.jwsVerify "none" "RSA" "" rsaN rsaE jwsMsg .empty)) "alg none"

/-- An RS256 ID token of `https://pyle.example.org` for client `agora`, nonce `n-1`, issued at
1 800 000 000 s, expiring in 2100. -/
def idToken : String := "eyJhbGciOiAiUlMyNTYiLCAia2lkIjogImsxIiwgInR5cCI6ICJKV1QifQ.eyJpc3MiOiAiaHR0cHM6Ly9weWxlLmV4YW1wbGUub3JnIiwgImF1ZCI6ICJhZ29yYSIsICJzdWIiOiAidXNlci00MiIsICJub25jZSI6ICJuLTEiLCAiaWF0IjogMTgwMDAwMDAwMCwgImV4cCI6IDQxMDI0NDQ4MDAsICJwcmVmZXJyZWRfdXNlcm5hbWUiOiAiUGF0IiwgImVtYWlsIjogInBhdEBleGFtcGxlLm9yZyIsICJlbWFpbF92ZXJpZmllZCI6IHRydWV9.deNq5ul_dWITp9T7YkVq_G6xq1lwHghdsW8Gz_2_zd6DDVOqdUEXCkrU0QK3ItqYzirkJixYJLclSEuuoH3VxnT6xZy7VtAw9roEjqvJJPEe6bnImlfh_tow8s4wPqGXKiRIRiAOAc0b9zOSUSLjP3TTKYp7U6dmxR-GnXldbtXyf8YM7JD0-Bj9JT2c2dUG1Trf5e8UCH1ql2PnU8LsiVwuzdjDVqflByAMrey25XviikPX9ORdcPdlqfuwPMYW_q3C4Pw3J6FRF0zC4FAkNAbu7faKuYk4Ykl4U7vrTnCY5c7rRftT8-UWzMoo1jQAChY_keOC53gUxYlIE5FW_A"

def idTokens : IO Unit := do
  let cfg : OidcConfig := { issuer := "https://pyle.example.org", clientId := "agora", clientSecretFile := "" }
  let key : Oidc.Jwk := { kid := some "k1", kty := "RSA", alg := some "RS256", use := some "sig", crv := "", a := rsaN, b := rsaE }
  let now := 1800000000000
  match Oidc.verifyIdToken cfg #[key] idToken "n-1" now with
  | .ok c =>
    expectEq c.sub "user-42" "sub"
    expectEq c.preferredUsername (some "Pat") "preferred_username"
    expect c.emailVerified "email_verified"
  | .error e => throw (IO.userError s!"valid ID token refused: {e.message}")
  let refused (what : String) (r : Except Oidc.TokenError Oidc.Claims) : IO Unit :=
    match r with
    | .ok _ => throw (IO.userError s!"accepted: {what}")
    | .error _ => pure ()
  refused "wrong nonce" (Oidc.verifyIdToken cfg #[key] idToken "n-2" now)
  refused "other client" (Oidc.verifyIdToken { cfg with clientId := "other" } #[key] idToken "n-1" now)
  refused "other issuer" (Oidc.verifyIdToken { cfg with issuer := "https://pyle.example.org/" } #[key] idToken "n-1" now)
  refused "expired" (Oidc.verifyIdToken cfg #[key] idToken "n-1" (4102444800000 + 61000))
  refused "issued in the future" (Oidc.verifyIdToken cfg #[key] idToken "n-1" (1800000000000 - 61000))
  let parts := idToken.splitOn "."
  let otherPayload := Crypto.base64url "{\"iss\":\"https://pyle.example.org\",\"aud\":\"agora\",\"sub\":\"admin\",\"nonce\":\"n-1\",\"iat\":1800000000,\"exp\":4102444800}".toUTF8
  refused "tampered payload" (Oidc.verifyIdToken cfg #[key] (parts[0]! ++ "." ++ otherPayload ++ "." ++ parts[2]!) "n-1" now)
  refused "RSA key for an EdDSA header"
    (Oidc.verifyIdToken cfg #[{ key with alg := none }] (Crypto.base64url "{\"alg\":\"EdDSA\"}".toUTF8 ++ "." ++ parts[1]! ++ "." ++ parts[2]!) "n-1" now)
  match Oidc.verifyIdToken cfg #[{ key with kid := some "k2" }] idToken "n-1" now with
  | .error .unknownKey => pure ()
  | _ => throw (IO.userError "an unknown kid must ask for the JWKS again")
  -- JWKS parsing keeps RSA, EC and OKP keys and drops the others
  let jwks := (Json.parse "{\"keys\":[{\"kty\":\"RSA\",\"kid\":\"k1\",\"n\":\"AQAB\",\"e\":\"AQAB\"},{\"kty\":\"oct\",\"k\":\"AAAA\"}]}").toOption.get!
  expectEq (Oidc.parseJwks jwks).size 1 "JWKS keys"

def httpParsing : IO Unit := do
  let raw := "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\n\r\n4\r\n{\"a\"\r\n4;x=1\r\n:1}\n\r\n0\r\n\r\n"
  match Oidc.parseResponse raw.toUTF8 with
  | .ok resp =>
    expectEq resp.status 200 "status"
    expectEq resp.body "{\"a\":1}\n" "chunked body"
  | .error e => throw (IO.userError e)
  expect (Oidc.parseResponse "HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nshort".toUTF8 |>.toOption |>.isNone) "truncated"
  expect (Oidc.parseResponse "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4\r\nab".toUTF8 |>.toOption |>.isNone) "truncated chunks"
  let u := (Oidc.parseUrl "https://pyle.example.org/realms/x/token?y=1").get!
  expect (u.tls && u.host == "pyle.example.org" && u.port == 443 && u.target == "/realms/x/token?y=1") "URL"
  let u := (Oidc.parseUrl "http://127.0.0.1:9000").get!
  expect (!u.tls && u.port == 9000 && u.target == "/") "URL with port"
  expect (Oidc.parseUrl "https://user@evil.example/" |>.isNone) "userinfo refused"
  expect (!Oidc.allowedUrl "http://pyle.example.org/" && Oidc.allowedUrl "http://localhost:8080/x") "https only, but loopback"
  expectEq (Oidc.urlEncode "a b&c=d/é") "a%20b%26c%3Dd%2F%C3%A9" "form encoding"
  -- RFC 7636, appendix B
  expectEq (Oidc.challenge "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM" "PKCE S256"

def hashGate : IO Unit := do
  -- one permit, at most two waiting or running: of four at once, two are refused at once, and
  -- the two admitted never overlap
  let g ← Password.Gate.new 1 2
  let running ← IO.mkRef 0
  let peak ← IO.mkRef 0
  let started ← IO.Promise.new
  let work : IO Unit := do
    let n ← running.modifyGet fun n => (n + 1, n + 1)
    peak.modify (max · n)
    started.resolve ()
    IO.sleep 300
    running.modify (· - 1)
  let first ← IO.asTask (prio := .dedicated) (g.run work)
  let _ ← IO.wait started.result?
  let second ← IO.asTask (prio := .dedicated) (g.run work)
  IO.sleep 150
  let third ← (g.run work).toBaseIO
  let fourth ← (g.run work).toBaseIO
  let busy (r : Except IO.Error Unit) := match r with | .error e => Password.isBusy e | .ok _ => false
  expect (busy third && busy fourth) "beyond the cap, hashing is refused at once"
  expect ((← IO.wait first) matches .ok _) "the first runs"
  expect ((← IO.wait second) matches .ok _) "the second waits, then runs"
  expectEq (← peak.get) 1 "one at a time"
  -- the permits come back: the gate admits again
  expect ((← (g.run (pure ())).toBaseIO) matches .ok _) "admitted again"
  -- an error in the work releases the permit too
  let _ ← (g.run (throw (IO.userError "boom") : IO Unit)).toBaseIO
  expect ((← (g.run (pure ())).toBaseIO) matches .ok _) "released after an error"
  Password.selfCheck

def tests : List Test := [
  test "auth: Argon2id gate (bounded, refuses beyond its cap)" hashGate,
  test "auth: Argon2id matches RFC 9106" argon2Vector,
  test "auth: stored password hashes" passwordFormat,
  test "auth: base64 codecs" base64Codec,
  test "auth: cookies, returnTo, origin" sessionRules,
  test "auth: JWS signatures (RS256, PS256, ES256, EdDSA)" jwsAlgorithms,
  test "auth: ID-token validation" idTokens,
  test "auth: HTTP responses and URLs of the OIDC back channel" httpParsing ]

end AgoraTests.AuthTests

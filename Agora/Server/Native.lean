/-!
# The native part of the server (docs/design.md §6.2.2, §6.11)

Bindings to `c/agora_native.c`, a small shim over the OpenSSL (`libcrypto`, `libssl`) that the Lean
toolchain ships and links statically into every executable: Argon2id, constant-time comparison,
signature verification of JWS (ID tokens) and an HTTP/1.1 exchange over TCP or TLS.
-/

namespace Agora.Server.Native

/-- Argon2id (RFC 9106): `t` passes over `m` KiB in `p` lanes, `outLen` bytes. `secret` and `ad`
may be empty. -/
@[extern "agora_argon2id"]
opaque argon2id (pass salt secret ad : @& ByteArray) (t m p outLen : UInt32) : IO ByteArray

/-- Constant-time equality of two byte arrays (false if their lengths differ). -/
@[extern "agora_ct_equal"]
opaque ctEqual (a b : @& ByteArray) : Bool

/-- Verify a JWS signature (RFC 7515/7518/8037): `alg` with the public key of a JWK of type `kty`
(`RSA`: `a = n`, `b = e`; `EC`: `a = x`, `b = y`; `OKP`: `a = x`) on curve `crv`. -/
@[extern "agora_jws_verify"]
opaque jwsVerify (alg kty crv : @& String) (a b msg sig : @& ByteArray) : Bool

/-- Send a raw HTTP request to `host:port` (TLS with certificate and host verification if `tls`)
and read the raw response until the connection closes (at most `maxBytes`). -/
@[extern "agora_http_exchange"]
opaque httpExchange (host : @& String) (port : UInt16) (tls : UInt8) (request : @& ByteArray)
  (caFile : @& String) (timeoutMs maxBytes : UInt32) : IO ByteArray

end Agora.Server.Native

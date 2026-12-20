/*
 * The native part of the agora server (docs/design.md §6.2.2, §6.11): Argon2id password hashing,
 * signature verification of OpenID Connect ID tokens, and a small HTTP/1.1 client with TLS for the
 * back channel of the OIDC login (discovery, token endpoint, JWKS).
 *
 * Everything cryptographic is OpenSSL's: the `libcrypto.a` and `libssl.a` that the Lean toolchain
 * ships and links into every executable. The toolchain does not ship OpenSSL's headers, so the
 * few functions used here are declared below with the prototypes of the OpenSSL 3 API (stable
 * across 3.x and 4.x); Argon2id needs OpenSSL >= 3.2.
 */
#include <lean/lean.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <signal.h>
#include <unistd.h>
#include <netdb.h>
#include <sys/types.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <time.h>

/* ------------------------------------------------------------------ OpenSSL declarations */

typedef struct ossl_param_st {
  const char *key;
  unsigned int data_type;
  void *data;
  size_t data_size;
  size_t return_size;
} OSSL_PARAM;

typedef struct evp_kdf_st EVP_KDF;
typedef struct evp_kdf_ctx_st EVP_KDF_CTX;
typedef struct evp_pkey_st EVP_PKEY;
typedef struct evp_pkey_ctx_st EVP_PKEY_CTX;
typedef struct evp_md_ctx_st EVP_MD_CTX;
typedef struct bignum_st BIGNUM;
typedef struct ossl_param_bld_st OSSL_PARAM_BLD;
typedef struct ECDSA_SIG_st ECDSA_SIG;
typedef struct ssl_method_st SSL_METHOD;
typedef struct ssl_ctx_st SSL_CTX;
typedef struct ssl_st SSL;

extern EVP_KDF *EVP_KDF_fetch(void *libctx, const char *algorithm, const char *properties);
extern void EVP_KDF_free(EVP_KDF *kdf);
extern EVP_KDF_CTX *EVP_KDF_CTX_new(EVP_KDF *kdf);
extern void EVP_KDF_CTX_free(EVP_KDF_CTX *ctx);
extern int EVP_KDF_derive(EVP_KDF_CTX *ctx, unsigned char *key, size_t keylen, const OSSL_PARAM params[]);
extern OSSL_PARAM OSSL_PARAM_construct_octet_string(const char *key, void *buf, size_t bsize);
extern OSSL_PARAM OSSL_PARAM_construct_uint32(const char *key, uint32_t *buf);
extern OSSL_PARAM OSSL_PARAM_construct_end(void);

extern OSSL_PARAM_BLD *OSSL_PARAM_BLD_new(void);
extern void OSSL_PARAM_BLD_free(OSSL_PARAM_BLD *bld);
extern int OSSL_PARAM_BLD_push_BN(OSSL_PARAM_BLD *bld, const char *key, const BIGNUM *bn);
extern int OSSL_PARAM_BLD_push_utf8_string(OSSL_PARAM_BLD *bld, const char *key, const char *buf, size_t bsize);
extern int OSSL_PARAM_BLD_push_octet_string(OSSL_PARAM_BLD *bld, const char *key, const void *buf, size_t bsize);
extern OSSL_PARAM *OSSL_PARAM_BLD_to_param(OSSL_PARAM_BLD *bld);
extern void OSSL_PARAM_free(OSSL_PARAM *p);
extern BIGNUM *BN_bin2bn(const unsigned char *s, int len, BIGNUM *ret);
extern void BN_free(BIGNUM *a);

extern EVP_PKEY_CTX *EVP_PKEY_CTX_new_from_name(void *libctx, const char *name, const char *propquery);
extern void EVP_PKEY_CTX_free(EVP_PKEY_CTX *ctx);
extern int EVP_PKEY_fromdata_init(EVP_PKEY_CTX *ctx);
extern int EVP_PKEY_fromdata(EVP_PKEY_CTX *ctx, EVP_PKEY **ppkey, int selection, OSSL_PARAM params[]);
extern EVP_PKEY *EVP_PKEY_new_raw_public_key_ex(void *libctx, const char *keytype, const char *propq,
                                                const unsigned char *pub, size_t len);
extern void EVP_PKEY_free(EVP_PKEY *pkey);
extern int EVP_PKEY_get_bits(const EVP_PKEY *pkey);
extern int EVP_PKEY_CTX_set_rsa_padding(EVP_PKEY_CTX *ctx, int pad_mode);
extern int EVP_PKEY_CTX_set_rsa_pss_saltlen(EVP_PKEY_CTX *ctx, int saltlen);
extern EVP_MD_CTX *EVP_MD_CTX_new(void);
extern void EVP_MD_CTX_free(EVP_MD_CTX *ctx);
extern int EVP_DigestVerifyInit_ex(EVP_MD_CTX *ctx, EVP_PKEY_CTX **pctx, const char *mdname, void *libctx,
                                   const char *props, EVP_PKEY *pkey, const OSSL_PARAM params[]);
extern int EVP_DigestVerify(EVP_MD_CTX *ctx, const unsigned char *sig, size_t siglen, const unsigned char *tbs,
                            size_t tbslen);
extern ECDSA_SIG *ECDSA_SIG_new(void);
extern void ECDSA_SIG_free(ECDSA_SIG *sig);
extern int ECDSA_SIG_set0(ECDSA_SIG *sig, BIGNUM *r, BIGNUM *s);
extern int i2d_ECDSA_SIG(const ECDSA_SIG *sig, unsigned char **pp);
extern int CRYPTO_memcmp(const void *a, const void *b, size_t len);
extern void CRYPTO_free(void *ptr, const char *file, int line);

extern const SSL_METHOD *TLS_client_method(void);
extern SSL_CTX *SSL_CTX_new(const SSL_METHOD *meth);
extern void SSL_CTX_free(SSL_CTX *ctx);
extern long SSL_CTX_ctrl(SSL_CTX *ctx, int cmd, long larg, void *parg);
extern void SSL_CTX_set_verify(SSL_CTX *ctx, int mode, void *callback);
extern int SSL_CTX_set_default_verify_paths(SSL_CTX *ctx);
extern int SSL_CTX_load_verify_locations(SSL_CTX *ctx, const char *CAfile, const char *CApath);
extern SSL *SSL_new(SSL_CTX *ctx);
extern void SSL_free(SSL *ssl);
extern int SSL_set_fd(SSL *s, int fd);
extern long SSL_ctrl(SSL *ssl, int cmd, long larg, void *parg);
extern int SSL_set1_host(SSL *s, const char *hostname);
extern int SSL_connect(SSL *ssl);
extern int SSL_read(SSL *ssl, void *buf, int num);
extern int SSL_write(SSL *ssl, const void *buf, int num);
extern int SSL_shutdown(SSL *s);
extern long SSL_get_verify_result(const SSL *ssl);
extern unsigned long ERR_get_error(void);
extern void ERR_error_string_n(unsigned long e, char *buf, size_t len);

#define AGORA_EVP_PKEY_PUBLIC_KEY 0x86
#define AGORA_RSA_PKCS1_PSS_PADDING 6
#define AGORA_RSA_PSS_SALTLEN_DIGEST (-1)
#define AGORA_SSL_VERIFY_PEER 1
#define AGORA_SSL_CTRL_SET_TLSEXT_HOSTNAME 55
#define AGORA_SSL_CTRL_SET_MIN_PROTO_VERSION 123
#define AGORA_TLS1_2_VERSION 0x0303

/* ------------------------------------------------------------------ helpers */

static lean_obj_res io_error(const char *msg) {
  return lean_io_result_mk_error(lean_mk_io_user_error(lean_mk_string(msg)));
}

static lean_obj_res io_openssl_error(const char *what) {
  char buf[512];
  char err[256] = "";
  unsigned long e = ERR_get_error();
  if (e != 0) ERR_error_string_n(e, err, sizeof err);
  snprintf(buf, sizeof buf, "%s%s%s", what, e ? ": " : "", err);
  while (ERR_get_error() != 0) {}
  return io_error(buf);
}

static lean_obj_res mk_byte_array(const unsigned char *data, size_t len) {
  lean_object *arr = lean_alloc_sarray(1, len, len);
  if (len > 0) memcpy(lean_sarray_cptr(arr), data, len);
  return arr;
}

/* ------------------------------------------------------------------ Argon2id */

/* Argon2id (RFC 9106) of `pass` with `salt` (and the optional `secret` and associated data `ad`),
 * `t` passes over `m` KiB in `p` lanes, `outLen` bytes of output. */
LEAN_EXPORT lean_obj_res agora_argon2id(b_lean_obj_arg pass, b_lean_obj_arg salt, b_lean_obj_arg secret,
                                        b_lean_obj_arg ad, uint32_t t, uint32_t m, uint32_t p, uint32_t outLen,
                                        lean_obj_arg w) {
  (void)w;
  if (outLen < 4 || outLen > 1024) return io_error("argon2id: output length out of range");
  EVP_KDF *kdf = EVP_KDF_fetch(NULL, "ARGON2ID", NULL);
  if (kdf == NULL) return io_openssl_error("argon2id: not available in this OpenSSL");
  EVP_KDF_CTX *ctx = EVP_KDF_CTX_new(kdf);
  EVP_KDF_free(kdf);
  if (ctx == NULL) return io_openssl_error("argon2id: no context");
  uint32_t threads = 1, iter = t, lanes = p, memcost = m;
  OSSL_PARAM params[9];
  int n = 0;
  params[n++] = OSSL_PARAM_construct_octet_string("pass", lean_sarray_cptr(pass), lean_sarray_size(pass));
  params[n++] = OSSL_PARAM_construct_octet_string("salt", lean_sarray_cptr(salt), lean_sarray_size(salt));
  if (lean_sarray_size(secret) > 0)
    params[n++] = OSSL_PARAM_construct_octet_string("secret", lean_sarray_cptr(secret), lean_sarray_size(secret));
  if (lean_sarray_size(ad) > 0)
    params[n++] = OSSL_PARAM_construct_octet_string("ad", lean_sarray_cptr(ad), lean_sarray_size(ad));
  params[n++] = OSSL_PARAM_construct_uint32("iter", &iter);
  params[n++] = OSSL_PARAM_construct_uint32("lanes", &lanes);
  params[n++] = OSSL_PARAM_construct_uint32("memcost", &memcost);
  params[n++] = OSSL_PARAM_construct_uint32("threads", &threads);
  params[n++] = OSSL_PARAM_construct_end();
  unsigned char *out = malloc(outLen);
  if (out == NULL) {
    EVP_KDF_CTX_free(ctx);
    return io_error("argon2id: out of memory");
  }
  int ok = EVP_KDF_derive(ctx, out, outLen, params);
  EVP_KDF_CTX_free(ctx);
  if (ok != 1) {
    free(out);
    return io_openssl_error("argon2id: derivation failed");
  }
  lean_object *res = mk_byte_array(out, outLen);
  free(out);
  return lean_io_result_mk_ok(res);
}

/* Constant-time comparison of two byte arrays (false if the lengths differ). */
LEAN_EXPORT uint8_t agora_ct_equal(b_lean_obj_arg a, b_lean_obj_arg b) {
  size_t n = lean_sarray_size(a);
  if (n != lean_sarray_size(b)) return 0;
  if (n == 0) return 1;
  return CRYPTO_memcmp(lean_sarray_cptr(a), lean_sarray_cptr(b), n) == 0;
}

/* ------------------------------------------------------------------ JWS signatures */

static EVP_PKEY *key_from_params(const char *name, OSSL_PARAM_BLD *bld) {
  EVP_PKEY *pkey = NULL;
  OSSL_PARAM *params = OSSL_PARAM_BLD_to_param(bld);
  EVP_PKEY_CTX *ctx = EVP_PKEY_CTX_new_from_name(NULL, name, NULL);
  if (params != NULL && ctx != NULL && EVP_PKEY_fromdata_init(ctx) == 1)
    if (EVP_PKEY_fromdata(ctx, &pkey, AGORA_EVP_PKEY_PUBLIC_KEY, params) != 1) pkey = NULL;
  EVP_PKEY_CTX_free(ctx);
  OSSL_PARAM_free(params);
  return pkey;
}

static EVP_PKEY *rsa_key(const unsigned char *n, size_t nlen, const unsigned char *e, size_t elen) {
  BIGNUM *bn = BN_bin2bn(n, (int)nlen, NULL), *be = BN_bin2bn(e, (int)elen, NULL);
  OSSL_PARAM_BLD *bld = OSSL_PARAM_BLD_new();
  EVP_PKEY *pkey = NULL;
  if (bn != NULL && be != NULL && bld != NULL && OSSL_PARAM_BLD_push_BN(bld, "n", bn) == 1 &&
      OSSL_PARAM_BLD_push_BN(bld, "e", be) == 1)
    pkey = key_from_params("RSA", bld);
  OSSL_PARAM_BLD_free(bld);
  BN_free(bn);
  BN_free(be);
  return pkey;
}

static EVP_PKEY *ec_key(const char *group, size_t coord, const unsigned char *x, size_t xlen, const unsigned char *y,
                        size_t ylen) {
  if (xlen != coord || ylen != coord) return NULL;
  unsigned char pub[1 + 2 * 66];
  pub[0] = 0x04;
  memcpy(pub + 1, x, coord);
  memcpy(pub + 1 + coord, y, coord);
  OSSL_PARAM_BLD *bld = OSSL_PARAM_BLD_new();
  EVP_PKEY *pkey = NULL;
  if (bld != NULL && OSSL_PARAM_BLD_push_utf8_string(bld, "group", group, 0) == 1 &&
      OSSL_PARAM_BLD_push_octet_string(bld, "pub", pub, 1 + 2 * coord) == 1)
    pkey = key_from_params("EC", bld);
  OSSL_PARAM_BLD_free(bld);
  return pkey;
}

/* Raw `r || s` (JWS, RFC 7518 §3.4) to the DER encoding OpenSSL verifies. Returns the length. */
static int ecdsa_der(const unsigned char *sig, size_t len, size_t coord, unsigned char **der) {
  if (len != 2 * coord) return -1;
  ECDSA_SIG *s = ECDSA_SIG_new();
  BIGNUM *r = BN_bin2bn(sig, (int)coord, NULL), *ss = BN_bin2bn(sig + coord, (int)coord, NULL);
  if (s == NULL || r == NULL || ss == NULL || ECDSA_SIG_set0(s, r, ss) != 1) {
    BN_free(r);
    BN_free(ss);
    ECDSA_SIG_free(s);
    return -1;
  }
  *der = NULL;
  int n = i2d_ECDSA_SIG(s, der);
  ECDSA_SIG_free(s);
  return n;
}

/* Verify the JWS signature `sig` over `msg` (the ASCII `header.payload`) with algorithm `alg` and
 * the public key of a JWK: `kty` RSA (a = n, b = e), EC (a = x, b = y, `crv`) or OKP (a = x,
 * `crv` Ed25519). RSA keys need at least 2048 bits. Anything unknown or malformed is false. */
LEAN_EXPORT uint8_t agora_jws_verify(b_lean_obj_arg alg_o, b_lean_obj_arg kty_o, b_lean_obj_arg crv_o, b_lean_obj_arg a,
                                     b_lean_obj_arg b, b_lean_obj_arg msg, b_lean_obj_arg sig) {
  const char *alg = lean_string_cstr(alg_o), *kty = lean_string_cstr(kty_o), *crv = lean_string_cstr(crv_o);
  const unsigned char *ap = lean_sarray_cptr(a), *bp = lean_sarray_cptr(b);
  size_t alen = lean_sarray_size(a), blen = lean_sarray_size(b);
  const unsigned char *sp = lean_sarray_cptr(sig);
  size_t slen = lean_sarray_size(sig);
  const char *md = NULL;
  EVP_PKEY *pkey = NULL;
  int pss = 0;
  size_t coord = 0;
  unsigned char *der = NULL;
  if (strcmp(kty, "RSA") == 0 && alg[0] != 0 && (alg[0] == 'R' || alg[0] == 'P') && alg[1] == 'S') {
    if (strcmp(alg + 2, "256") == 0) md = "SHA256";
    else if (strcmp(alg + 2, "384") == 0) md = "SHA384";
    else if (strcmp(alg + 2, "512") == 0) md = "SHA512";
    else return 0;
    pss = alg[0] == 'P';
    pkey = rsa_key(ap, alen, bp, blen);
    if (pkey != NULL && EVP_PKEY_get_bits(pkey) < 2048) {
      EVP_PKEY_free(pkey);
      return 0;
    }
  } else if (strcmp(kty, "EC") == 0) {
    const char *group;
    if (strcmp(alg, "ES256") == 0 && strcmp(crv, "P-256") == 0) { md = "SHA256"; group = "P-256"; coord = 32; }
    else if (strcmp(alg, "ES384") == 0 && strcmp(crv, "P-384") == 0) { md = "SHA384"; group = "P-384"; coord = 48; }
    else if (strcmp(alg, "ES512") == 0 && strcmp(crv, "P-521") == 0) { md = "SHA512"; group = "P-521"; coord = 66; }
    else return 0;
    pkey = ec_key(group, coord, ap, alen, bp, blen);
  } else if (strcmp(kty, "OKP") == 0 && strcmp(alg, "EdDSA") == 0 && strcmp(crv, "Ed25519") == 0) {
    if (alen != 32) return 0;
    pkey = EVP_PKEY_new_raw_public_key_ex(NULL, "ED25519", NULL, ap, alen);
  } else {
    return 0;
  }
  if (pkey == NULL) {
    while (ERR_get_error() != 0) {}
    return 0;
  }
  if (coord > 0) {
    int n = ecdsa_der(sp, slen, coord, &der);
    if (n <= 0) {
      EVP_PKEY_free(pkey);
      return 0;
    }
    sp = der;
    slen = (size_t)n;
  }
  int ok = 0;
  EVP_MD_CTX *mctx = EVP_MD_CTX_new();
  EVP_PKEY_CTX *pctx = NULL;
  if (mctx != NULL && EVP_DigestVerifyInit_ex(mctx, &pctx, md, NULL, NULL, pkey, NULL) == 1) {
    int padOk = 1;
    if (pss)
      padOk = EVP_PKEY_CTX_set_rsa_padding(pctx, AGORA_RSA_PKCS1_PSS_PADDING) == 1 &&
              EVP_PKEY_CTX_set_rsa_pss_saltlen(pctx, AGORA_RSA_PSS_SALTLEN_DIGEST) == 1;
    if (padOk)
      ok = EVP_DigestVerify(mctx, sp, slen, lean_sarray_cptr(msg), lean_sarray_size(msg)) == 1;
  }
  EVP_MD_CTX_free(mctx);
  EVP_PKEY_free(pkey);
  if (der != NULL) CRYPTO_free(der, __FILE__, __LINE__);
  while (ERR_get_error() != 0) {}
  return ok;
}

/* ------------------------------------------------------------------ HTTP client */

static const char *default_ca_files[] = {
  "/etc/ssl/certs/ca-certificates.crt", /* Debian, Ubuntu, Arch, Alpine */
  "/etc/ssl/certs/ca-bundle.crt",       /* NixOS */
  "/etc/pki/tls/certs/ca-bundle.crt",   /* Fedora, RHEL */
  "/etc/ssl/ca-bundle.pem",             /* openSUSE */
  "/etc/ssl/cert.pem",                  /* macOS, BSDs */
  NULL
};

static int connect_to(const char *host, uint16_t port, uint32_t timeoutMs, char *err, size_t errlen) {
  char portStr[8];
  snprintf(portStr, sizeof portStr, "%u", (unsigned)port);
  struct addrinfo hints, *res = NULL;
  memset(&hints, 0, sizeof hints);
  hints.ai_family = AF_UNSPEC;
  hints.ai_socktype = SOCK_STREAM;
  int rc = getaddrinfo(host, portStr, &hints, &res);
  if (rc != 0) {
    snprintf(err, errlen, "cannot resolve %s: %s", host, gai_strerror(rc));
    return -1;
  }
  int fd = -1;
  struct timeval tv = { .tv_sec = timeoutMs / 1000, .tv_usec = (timeoutMs % 1000) * 1000 };
  for (struct addrinfo *ai = res; ai != NULL; ai = ai->ai_next) {
    fd = socket(ai->ai_family, ai->ai_socktype, ai->ai_protocol);
    if (fd < 0) continue;
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof tv);
    if (connect(fd, ai->ai_addr, ai->ai_addrlen) == 0) break;
    close(fd);
    fd = -1;
  }
  freeaddrinfo(res);
  if (fd < 0) snprintf(err, errlen, "cannot connect to %s:%u: %s", host, (unsigned)port, strerror(errno));
  return fd;
}

static uint64_t mono_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (uint64_t)ts.tv_sec * 1000 + (uint64_t)ts.tv_nsec / 1000000;
}

/* Set the socket timeouts to what is left until `deadline`; 0 if nothing is left. */
static int arm_until(int fd, uint64_t deadline) {
  uint64_t now = mono_ms();
  if (now >= deadline) return 0;
  uint64_t left = deadline - now;
  struct timeval tv = { .tv_sec = (time_t)(left / 1000), .tv_usec = (suseconds_t)((left % 1000) * 1000) };
  setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
  setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof tv);
  return 1;
}

/* Send the raw HTTP request `req` to `host:port` (over TLS with certificate and host name
 * verification if `tls`) and read the raw response until the server closes the connection, at
 * most `maxBytes`, all within `timeoutMs` (a deadline for the whole exchange, not per read, so
that a peer sending slowly cannot hold the caller). `caFile` names the trusted certificates; empty: `SSL_CERT_FILE` or the usual
 * system locations. */
LEAN_EXPORT lean_obj_res agora_http_exchange(b_lean_obj_arg host_o, uint16_t port, uint8_t tls, b_lean_obj_arg req,
                                             b_lean_obj_arg ca_o, uint32_t timeoutMs, uint32_t maxBytes,
                                             lean_obj_arg w) {
  (void)w;
  const char *host = lean_string_cstr(host_o), *caFile = lean_string_cstr(ca_o);
  char err[512];
  /* a peer that resets the connection must not kill the server (SSL_write has no MSG_NOSIGNAL) */
  signal(SIGPIPE, SIG_IGN);
  uint64_t deadline = mono_ms() + timeoutMs;
  int fd = connect_to(host, port, timeoutMs, err, sizeof err);
  if (fd < 0) return io_error(err);
  SSL_CTX *ctx = NULL;
  SSL *ssl = NULL;
  if (tls) {
    ctx = SSL_CTX_new(TLS_client_method());
    if (ctx == NULL) {
      close(fd);
      return io_openssl_error("tls: no context");
    }
    SSL_CTX_ctrl(ctx, AGORA_SSL_CTRL_SET_MIN_PROTO_VERSION, AGORA_TLS1_2_VERSION, NULL);
    SSL_CTX_set_verify(ctx, AGORA_SSL_VERIFY_PEER, NULL);
    int loaded = 0;
    if (caFile[0] != 0) {
      loaded = SSL_CTX_load_verify_locations(ctx, caFile, NULL) == 1;
    } else {
      const char *env = getenv("SSL_CERT_FILE");
      if (env != NULL && env[0] != 0) loaded = SSL_CTX_load_verify_locations(ctx, env, NULL) == 1;
      for (int i = 0; !loaded && default_ca_files[i] != NULL; i++)
        if (access(default_ca_files[i], R_OK) == 0)
          loaded = SSL_CTX_load_verify_locations(ctx, default_ca_files[i], NULL) == 1;
      if (!loaded) loaded = SSL_CTX_set_default_verify_paths(ctx) == 1;
    }
    if (!loaded) {
      SSL_CTX_free(ctx);
      close(fd);
      return io_openssl_error("tls: no trusted certificates found (set auth.oidc.caFile or SSL_CERT_FILE)");
    }
    ssl = SSL_new(ctx);
    if (ssl == NULL || SSL_set_fd(ssl, fd) != 1 ||
        SSL_ctrl(ssl, AGORA_SSL_CTRL_SET_TLSEXT_HOSTNAME, 0, (void *)host) != 1 || SSL_set1_host(ssl, host) != 1) {
      SSL_free(ssl);
      SSL_CTX_free(ctx);
      close(fd);
      return io_openssl_error("tls: setup failed");
    }
    if (!arm_until(fd, deadline) || SSL_connect(ssl) != 1) {
      long vr = SSL_get_verify_result(ssl);
      snprintf(err, sizeof err, "tls: handshake with %s failed (verify result %ld)", host, vr);
      SSL_free(ssl);
      SSL_CTX_free(ctx);
      close(fd);
      while (ERR_get_error() != 0) {}
      return io_error(err);
    }
  }
  const unsigned char *rp = lean_sarray_cptr(req);
  size_t rlen = lean_sarray_size(req), sent = 0;
  int failed = 0;
  while (sent < rlen) {
    if (!arm_until(fd, deadline)) {
      failed = 3;
      break;
    }
    int n = tls ? SSL_write(ssl, rp + sent, (int)(rlen - sent)) : (int)send(fd, rp + sent, rlen - sent, MSG_NOSIGNAL);
    if (n <= 0) {
      failed = 1;
      break;
    }
    sent += (size_t)n;
  }
  size_t cap = 16384, len = 0;
  unsigned char *buf = failed ? NULL : malloc(cap);
  while (buf != NULL) {
    if (len == cap) {
      if (cap >= maxBytes) {
        failed = 2;
        break;
      }
      cap *= 2;
      unsigned char *nb = realloc(buf, cap);
      if (nb == NULL) {
        failed = 1;
        break;
      }
      buf = nb;
    }
    /* the end of the stream: EOF, a TLS close (or a missing close_notify, which many servers omit;
       the caller checks that the response is complete) */
    if (!arm_until(fd, deadline)) {
      failed = 3;
      break;
    }
    int n = tls ? SSL_read(ssl, buf + len, (int)(cap - len)) : (int)recv(fd, buf + len, cap - len, 0);
    if (n <= 0) {
      if (mono_ms() >= deadline) failed = 3;
      break;
    }
    len += (size_t)n;
  }
  if (tls) {
    SSL_shutdown(ssl);
    SSL_free(ssl);
    SSL_CTX_free(ctx);
    while (ERR_get_error() != 0) {}
  }
  close(fd);
  if (failed || buf == NULL) {
    free(buf);
    snprintf(err, sizeof err,
             failed == 2 ? "http: response from %s too large"
             : failed == 3 ? "http: exchange with %s timed out" : "http: exchange with %s failed", host);
    return io_error(err);
  }
  lean_object *res = mk_byte_array(buf, len);
  free(buf);
  return lean_io_result_mk_ok(res);
}

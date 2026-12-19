// The system's OpenSSL 3, on Linux only (macOS has CryptoKit, CommonCrypto and Secure Transport).
// Swift can't call C macros, so those that are needed are functions here.
#ifndef LYN_OPENSSL_SHIM_H
#define LYN_OPENSSL_SHIM_H

#include <openssl/opensslv.h>
#if OPENSSL_VERSION_MAJOR < 3
#error "Lyn Swift needs OpenSSL 3 (on Ubuntu 22.04 or newer: apt install libssl-dev)"
#endif
#include <openssl/bio.h>
#include <openssl/crypto.h>
#include <openssl/err.h>
#include <openssl/evp.h>
#include <openssl/hmac.h>
#include <openssl/rand.h>
#include <openssl/ssl.h>
#include <openssl/x509v3.h>

static inline int lyn_tls_at_least_1_2(SSL_CTX *ctx) { return (int)SSL_CTX_set_min_proto_version(ctx, TLS1_2_VERSION); }
static inline int lyn_tls_server_name(SSL *ssl, const char *name) { return (int)SSL_set_tlsext_host_name(ssl, name); }

#endif

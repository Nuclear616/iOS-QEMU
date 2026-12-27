/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "modern-tls.h"

#include <errno.h>
#include <mbedtls/ctr_drbg.h>
#include <mbedtls/entropy.h>
#include <mbedtls/ssl.h>
#include <mbedtls/x509_crt.h>
#include <poll.h>
#include <psa/crypto.h>
#include <stdlib.h>
#include <sys/socket.h>

struct ModernTLS {
    mbedtls_entropy_context entropy;
    mbedtls_ctr_drbg_context random;
    mbedtls_x509_crt roots;
    mbedtls_ssl_config config;
};

struct ModernTLSConnection {
    mbedtls_ssl_context ssl;
    int fd;
    uint32_t timeout; /* 0 once it is secure */
    uint32_t problems;
};

static int send_bytes(void *opaque, const unsigned char *data, size_t size) {
    ModernTLSConnection *connection = opaque;
    ssize_t n = send(connection->fd, data, size, 0);

    return n >= 0 ? (int)n : errno == EINTR ? MBEDTLS_ERR_SSL_WANT_WRITE : -1;
}

static int receive_bytes(void *opaque, unsigned char *data, size_t size) {
    ModernTLSConnection *connection = opaque;
    struct pollfd wait = {.fd = connection->fd, .events = POLLIN};
    int ready = poll(&wait, 1, (int)connection->timeout);
    ssize_t n;

    if (ready < 0) {
        return errno == EINTR ? MBEDTLS_ERR_SSL_WANT_READ : -1;
    }
    if (ready == 0) {
        /* A server can send something that is only for the connection itself, such as a ticket for the next one. */
        return connection->timeout ? MBEDTLS_ERR_SSL_TIMEOUT : MBEDTLS_ERR_SSL_WANT_READ;
    }
    n = recv(connection->fd, data, size, 0);
    return n >= 0 ? (int)n : errno == EINTR ? MBEDTLS_ERR_SSL_WANT_READ : -1;
}

/* Notes what is wrong with the certificates, and accepts them. */
static int verify(void *opaque, mbedtls_x509_crt *certificate, int depth, uint32_t *flags) {
    ModernTLSConnection *connection = opaque;

    (void)certificate;
    (void)depth;
    connection->problems |= *flags;
    *flags = 0;
    return 0;
}

ModernTLS *modern_tls_new(const char *roots) {
    ModernTLS *tls = calloc(1, sizeof(*tls));

    if (!tls) {
        return NULL;
    }
    mbedtls_entropy_init(&tls->entropy);
    mbedtls_ctr_drbg_init(&tls->random);
    mbedtls_x509_crt_init(&tls->roots);
    mbedtls_ssl_config_init(&tls->config);
    /* A positive result is the number of certificates that are of an unknown kind. */
    if (psa_crypto_init() != PSA_SUCCESS ||
        mbedtls_ctr_drbg_seed(&tls->random, mbedtls_entropy_func, &tls->entropy, NULL, 0) != 0 ||
        mbedtls_ssl_config_defaults(&tls->config, MBEDTLS_SSL_IS_CLIENT, MBEDTLS_SSL_TRANSPORT_STREAM,
                                    MBEDTLS_SSL_PRESET_DEFAULT) != 0 ||
        mbedtls_x509_crt_parse_file(&tls->roots, roots) < 0 || tls->roots.version == 0) {
        mbedtls_ssl_config_free(&tls->config);
        mbedtls_x509_crt_free(&tls->roots);
        mbedtls_ctr_drbg_free(&tls->random);
        mbedtls_entropy_free(&tls->entropy);
        free(tls);
        return NULL;
    }
    mbedtls_ssl_conf_rng(&tls->config, mbedtls_ctr_drbg_random, &tls->random);
    mbedtls_ssl_conf_ca_chain(&tls->config, &tls->roots, NULL);
    mbedtls_ssl_conf_min_tls_version(&tls->config, MBEDTLS_SSL_VERSION_TLS1_2);
    return tls;
}

ModernTLSConnection *modern_tls_connect(ModernTLS *tls, int fd, const char *name, uint32_t timeout) {
    ModernTLSConnection *connection = calloc(1, sizeof(*connection));
    int result;

    if (!connection) {
        return NULL;
    }
    connection->fd = fd;
    connection->timeout = timeout;
    mbedtls_ssl_init(&connection->ssl);
    result = mbedtls_ssl_setup(&connection->ssl, &tls->config);
    if (result == 0) {
        result = mbedtls_ssl_set_hostname(&connection->ssl, name);
    }
    if (result == 0) {
        mbedtls_ssl_set_verify(&connection->ssl, verify, connection);
        mbedtls_ssl_set_bio(&connection->ssl, connection, send_bytes, receive_bytes, NULL);
        do {
            result = mbedtls_ssl_handshake(&connection->ssl);
        } while (result == MBEDTLS_ERR_SSL_WANT_READ || result == MBEDTLS_ERR_SSL_WANT_WRITE);
    }
    if (result != 0) {
        mbedtls_ssl_free(&connection->ssl);
        free(connection);
        return NULL;
    }
    connection->timeout = 0;
    return connection;
}

bool modern_tls_is_trusted(const ModernTLSConnection *connection) {
    return connection->problems == 0 && mbedtls_ssl_get_verify_result(&connection->ssl) == 0;
}

const char *modern_tls_version(const ModernTLSConnection *connection) {
    return mbedtls_ssl_get_version(&connection->ssl);
}

bool modern_tls_has_pending(const ModernTLSConnection *connection) {
    return mbedtls_ssl_check_pending(&connection->ssl) != 0;
}

int modern_tls_read(ModernTLSConnection *connection, void *data, size_t size) {
    int result = mbedtls_ssl_read(&connection->ssl, data, size);

    if (result > 0) {
        return result;
    }
    return result == MBEDTLS_ERR_SSL_WANT_READ || result == MBEDTLS_ERR_SSL_WANT_WRITE ||
           result == MBEDTLS_ERR_SSL_RECEIVED_NEW_SESSION_TICKET ? 0 : -1;
}

bool modern_tls_write(ModernTLSConnection *connection, const void *data, size_t size) {
    const unsigned char *bytes = data;

    while (size > 0) {
        int result = mbedtls_ssl_write(&connection->ssl, bytes, size);

        if (result > 0) {
            bytes += result;
            size -= (size_t)result;
        } else if (result != MBEDTLS_ERR_SSL_WANT_READ && result != MBEDTLS_ERR_SSL_WANT_WRITE) {
            return false;
        }
    }
    return true;
}

void modern_tls_free(ModernTLSConnection *connection) {
    if (connection) {
        mbedtls_ssl_close_notify(&connection->ssl);
        mbedtls_ssl_free(&connection->ssl);
        free(connection);
    }
}

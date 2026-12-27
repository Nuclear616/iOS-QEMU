/*
 * Secure connections to the servers of today, up to TLS 1.3
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 *
 * Old guests know TLS 1.0 at best, and no Mbed TLS speaks both that and TLS 1.3. So the emulators use version 2.28 of
 * it for the guest, and version 3.6 through these functions for the server. See build.sh for how both fit into one
 * program.
 */
#ifndef MODERN_TLS_H
#define MODERN_TLS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct ModernTLS ModernTLS;
typedef struct ModernTLSConnection ModernTLSConnection;

/* What all connections share. roots is a PEM file with the certificates to trust. NULL if it cannot be read. */
ModernTLS *modern_tls_new(const char *roots);

/*
 * Makes the connected socket secure, which the caller still has to close. name is the server's, and timeout is for each
 * answer of it, in milliseconds. NULL if that fails. Connections can be used in different threads.
 */
ModernTLSConnection *modern_tls_connect(ModernTLS *tls, int fd, const char *name, uint32_t timeout);
/* Whether the server has a valid certificate for its name. The connection works in any case. */
bool modern_tls_is_trusted(const ModernTLSConnection *connection);
/* Such as "TLSv1.3" */
const char *modern_tls_version(const ModernTLSConnection *connection);
/* Whether there is something to read that has left the socket already */
bool modern_tls_has_pending(const ModernTLSConnection *connection);
/* Does not wait. Returns the size, 0 if there is nothing at the moment, or -1 at the end. */
int modern_tls_read(ModernTLSConnection *connection, void *data, size_t size);
/* Writes all of it, or fails. */
bool modern_tls_write(ModernTLSConnection *connection, const void *data, size_t size);
void modern_tls_free(ModernTLSConnection *connection);

#endif

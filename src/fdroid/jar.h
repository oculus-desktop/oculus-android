/* SPDX-License-Identifier: GPL-3.0-or-later */
#pragma once
#include <glib.h>

/* The named file of a signed JAR, only if the JAR is signed by the certificate with this SHA-256 (hex) and the file
 * is what was signed. Returns NULL with @error set otherwise. */
GBytes *oa_jar_read_signed (GBytes *jar, const char *name, const char *fingerprint, GError **error);

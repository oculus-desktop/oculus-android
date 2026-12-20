/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * JAR signature check of F-Droid's entry.jar: the signature block signs the .SF file, which holds the digest of
 * MANIFEST.MF, which holds the digest of the file. Only SHA-256 is accepted.
 */
#include "jar.h"

#include <archive.h>
#include <archive_entry.h>
#include <gio/gio.h>
#include <openssl/cms.h>
#include <openssl/x509.h>
#include <string.h>

#define MAX_MEMBER (1024 * 1024)

static gboolean
fail (GError **error, const char *why)
{
  g_set_error (error, G_IO_ERROR, G_IO_ERROR_INVALID_DATA, "The repository's signature is not valid: %s", why);
  return FALSE;
}

/* All members by name. A name that appears twice is refused: two readers could each pick a different one. */
static GHashTable *
unzip (GBytes *jar, GError **error)
{
  g_autoptr (GHashTable) members = g_hash_table_new_full (g_str_hash, g_str_equal, g_free,
                                                          (GDestroyNotify) g_bytes_unref);
  struct archive *zip = archive_read_new ();
  struct archive_entry *entry;
  const char *why = NULL;
  gsize size;
  const void *data = g_bytes_get_data (jar, &size);
  int result = ARCHIVE_FATAL;

  archive_read_support_format_zip (zip);
  if (archive_read_open_memory (zip, data, size) == ARCHIVE_OK)
    while (!why && (result = archive_read_next_header (zip, &entry)) == ARCHIVE_OK)
      {
        const char *name = archive_entry_pathname (entry);
        g_autoptr (GByteArray) body = g_byte_array_new ();
        guint8 chunk[4096];
        la_ssize_t n;

        while ((n = archive_read_data (zip, chunk, sizeof chunk)) > 0 && body->len <= MAX_MEMBER)
          g_byte_array_append (body, chunk, n);
        if (!name || n < 0 || body->len > MAX_MEMBER || g_hash_table_contains (members, name))
          why = "a damaged or repeated file";
        else
          g_hash_table_insert (members, g_strdup (name), g_byte_array_free_to_bytes (g_steal_pointer (&body)));
      }
  archive_read_free (zip);

  if (why || result != ARCHIVE_EOF)
    {
      fail (error, why ? why : "not a JAR file");
      return NULL;
    }
  return g_steal_pointer (&members);
}

/* Does @block sign @content, with exactly the pinned certificate? */
static gboolean
signed_by (GBytes *block, GBytes *content, const char *fingerprint)
{
  gsize block_size, content_size;
  const unsigned char *der = g_bytes_get_data (block, &block_size);
  const void *text = g_bytes_get_data (content, &content_size);
  CMS_ContentInfo *cms = d2i_CMS_ContentInfo (NULL, &der, block_size);
  BIO *in = BIO_new_mem_buf (text, content_size);
  STACK_OF (X509) *signers = NULL;
  gboolean ok = FALSE;

  /* The certificate is self-signed and pinned, so there is no chain to check */
  if (cms && in && CMS_verify (cms, NULL, NULL, in, NULL, CMS_BINARY | CMS_NO_SIGNER_CERT_VERIFY) == 1
      && (signers = CMS_get0_signers (cms)) && sk_X509_num (signers) > 0)
    {
      ok = TRUE;
      for (int i = 0; i < sk_X509_num (signers); i++)
        {
          unsigned char digest[EVP_MAX_MD_SIZE];
          unsigned int length = 0;
          g_autoptr (GString) hex = g_string_new (NULL);

          if (!X509_digest (sk_X509_value (signers, i), EVP_sha256 (), digest, &length))
            ok = FALSE;
          for (unsigned int j = 0; j < length; j++)
            g_string_append_printf (hex, "%02x", digest[j]);
          if (g_ascii_strcasecmp (hex->str, fingerprint) != 0)
            ok = FALSE;
        }
    }
  sk_X509_free (signers);
  BIO_free (in);
  CMS_ContentInfo_free (cms);
  return ok;
}

/* The value of @key in the section named @section of a manifest (NULL: the first, unnamed one). Long lines continue
 * on the next one, after a space. */
static char *
attribute (GBytes *file, const char *section, const char *key)
{
  gsize size;
  const char *data = g_bytes_get_data (file, &size);
  g_autofree char *text = g_strndup (data, size);
  g_auto (GStrv) crlf = g_strsplit (text, "\r\n", -1);
  g_autofree char *unix_text = g_strjoinv ("\n", crlf);
  g_auto (GStrv) joined = g_strsplit (unix_text, "\n ", -1);
  g_autofree char *whole = g_strjoinv ("", joined);
  g_auto (GStrv) sections = g_strsplit (whole, "\n\n", -1);
  g_autofree char *named = section ? g_strdup_printf ("Name: %s", section) : NULL;
  g_autofree char *prefix = g_strdup_printf ("%s: ", key);
  char *found = NULL;

  for (int i = 0; sections[i]; i++)
    {
      g_auto (GStrv) lines = g_strsplit (sections[i], "\n", -1);

      if (section ? g_strcmp0 (lines[0], named) != 0 : i != 0)
        continue;
      for (int j = 0; lines[j]; j++)
        if (g_str_has_prefix (lines[j], prefix))
          {
            /* Twice is as good as not at all */
            if (found)
              {
                g_free (found);
                return NULL;
              }
            found = g_strdup (lines[j] + strlen (prefix));
          }
    }
  return found;
}

static gboolean
digest_is (GBytes *bytes, const char *base64)
{
  guint8 digest[32];
  gsize length = sizeof digest;
  g_autoptr (GChecksum) sum = g_checksum_new (G_CHECKSUM_SHA256);
  g_autofree char *encoded = NULL;

  g_checksum_update (sum, g_bytes_get_data (bytes, NULL), g_bytes_get_size (bytes));
  g_checksum_get_digest (sum, digest, &length);
  encoded = g_base64_encode (digest, length);
  return g_strcmp0 (encoded, base64) == 0;
}

GBytes *
oa_jar_read_signed (GBytes *jar, const char *name, const char *fingerprint, GError **error)
{
  g_autoptr (GHashTable) members = unzip (jar, error);
  GHashTableIter iter;
  gpointer key, value;
  GBytes *manifest, *file, *sf = NULL, *block = NULL;

  if (!members)
    return NULL;
  g_hash_table_iter_init (&iter, members);
  while (g_hash_table_iter_next (&iter, &key, &value))
    {
      const char *path = key;

      if (g_str_has_prefix (path, "META-INF/") && g_str_has_suffix (path, ".SF"))
        {
          g_autofree char *stem = g_strndup (path, strlen (path) - 3);
          const char *kinds[] = { ".RSA", ".EC", ".DSA" };

          for (guint i = 0; i < G_N_ELEMENTS (kinds); i++)
            {
              g_autofree char *other = g_strconcat (stem, kinds[i], NULL);
              GBytes *candidate = g_hash_table_lookup (members, other);

              if (candidate && signed_by (candidate, value, fingerprint))
                {
                  sf = value;
                  block = candidate;
                }
            }
        }
    }
  manifest = g_hash_table_lookup (members, "META-INF/MANIFEST.MF");
  file = g_hash_table_lookup (members, name);
  if (!sf || !block)
    {
      fail (error, "not signed with the expected key");
      return NULL;
    }
  if (!manifest || !file)
    {
      fail (error, "a file is missing");
      return NULL;
    }
  g_autofree char *of_manifest = attribute (sf, NULL, "SHA-256-Digest-Manifest");
  if (!of_manifest || !digest_is (manifest, of_manifest))
    {
      fail (error, "the manifest was changed");
      return NULL;
    }
  g_autofree char *of_file = attribute (manifest, name, "SHA-256-Digest");
  if (!of_file || !digest_is (file, of_file))
    {
      fail (error, "the contents were changed");
      return NULL;
    }
  return g_bytes_ref (file);
}

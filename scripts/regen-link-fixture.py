#!/usr/bin/env python3
# Regenerates the device link fixture (LinkBundleTests).
#
# The fixture is a bundle the web client made: the same scrypt, the same
# XChaCha20-Poly1305, the same gzip and the same JSON. The web raised the
# link's scrypt to N = 2^17 (its commit a56a896); this script opens the old
# fixture (N = 2^15), takes its plain text and writes it back, encrypted with
# today's parameters, so the fixture is still the web client's own.
#
# The scrypt is hashlib's, the cipher is pycryptodome's and the HChaCha20 is
# written here: they are implementations that are not the app's own, so the
# script is a second opinion and not a copy of what it checks.
#
# Usage: python3 scripts/regen-link-fixture.py <id> <secret> <code> <old bundle>
import base64
import gzip
import hashlib
import json
import os
import struct
import sys

from Crypto.Cipher import ChaCha20_Poly1305

MASK = 0xffffffff


def rotl(v, n):
    return ((v << n) | (v >> (32 - n))) & MASK


def qr(x, a, b, c, d):
    x[a] = (x[a] + x[b]) & MASK; x[d] = rotl(x[d] ^ x[a], 16)
    x[c] = (x[c] + x[d]) & MASK; x[b] = rotl(x[b] ^ x[c], 12)
    x[a] = (x[a] + x[b]) & MASK; x[d] = rotl(x[d] ^ x[a], 8)
    x[c] = (x[c] + x[d]) & MASK; x[b] = rotl(x[b] ^ x[c], 7)


def hchacha20(key, data):
    # La clave de XChaCha20 (draft-irtf-cfrg-xchacha).
    st = [0x61707865, 0x3320646e, 0x79622d32, 0x6b206574]
    st += list(struct.unpack('<8I', key))
    st += list(struct.unpack('<4I', data))
    x = list(st)
    for _ in range(10):
        qr(x, 0, 4, 8, 12); qr(x, 1, 5, 9, 13); qr(x, 2, 6, 10, 14); qr(x, 3, 7, 11, 15)
        qr(x, 0, 5, 10, 15); qr(x, 1, 6, 11, 12); qr(x, 2, 7, 8, 13); qr(x, 3, 4, 9, 14)
    return struct.pack('<4I', *x[0:4]) + struct.pack('<4I', *x[12:16])


def canonical(context, fields):
    parts = []
    for f in [context] + list(fields):
        b = f.encode('utf-8')
        parts.append(struct.pack('>I', len(b)))
        parts.append(b)
    return b''.join(parts)


def key(secret, code, link_id, n):
    return hashlib.scrypt((secret + ':' + code).encode('utf-8'),
                           salt=('cha7-link:' + link_id).encode('utf-8'),
                           n=n, r=8, p=1, dklen=32, maxmem=2 ** 31 - 1)


def open_bundle(link_id, secret, code, download):
    k = key(secret, code, link_id, 2 ** 15)
    nonce = download[:24]
    sub = hchacha20(k, nonce[:16])
    n12 = b'\x00' * 4 + nonce[16:24]
    aad = canonical('cha7-link-v1', [link_id])
    cipher = ChaCha20_Poly1305.new(key=sub, nonce=n12)
    cipher.update(aad)
    plain = cipher.decrypt(download[24:-16])
    cipher.verify(download[-16:])
    if plain[:2] == b'\x1f\x8b':
        plain = gzip.decompress(plain)
    return plain


def seal_bundle(link_id, k, plaintext):
    nonce = os.urandom(24)
    sub = hchacha20(k, nonce[:16])
    n12 = b'\x00' * 4 + nonce[16:24]
    aad = canonical('cha7-link-v1', [link_id])
    cipher = ChaCha20_Poly1305.new(key=sub, nonce=n12)
    cipher.update(aad)
    ct, tag = cipher.encrypt_and_digest(gzip.compress(plaintext))
    return nonce + ct + tag


def b64u(b):
    return base64.urlsafe_b64encode(b).decode('ascii').rstrip('=')


def main():
    if len(sys.argv) < 5:
        print(__doc__)
        sys.exit(2)
    link_id, secret, code, old = sys.argv[1:5]
    raw = base64.urlsafe_b64decode(old + '=' * (-len(old) % 4))
    plain = open_bundle(link_id, secret, code, raw)
    parsed = json.loads(plain)
    print('el bundle viejo se abre:', parsed.get('v'), parsed.get('identity', {}).get('name'),
          len(parsed.get('messages', [])), 'mensajes')
    k17 = key(secret, code, link_id, 2 ** 17)
    data = seal_bundle(link_id, k17, plain)
    print('NEW_KEY_B64URL', b64u(k17))
    print('NEW_DOWNLOAD_B64URL', b64u(data))


if __name__ == '__main__':
    main()
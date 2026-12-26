/*
 * Siliconium: Minimal Win32 tar.exe shim for Wine 12 CrossArchitecture prefixes.
 *
 * Implements bsdtar-compatible `-xf <zip>` (and `-C <dir>`) extraction for
 * ZIP archives (Store + RFC 1951 Deflate, ZIP32 & ZIP64, CRC-32 verification,
 * UTF-8 paths, strict Zip-Slip protection). Built as a zero-external-dependency
 * x86_64 Win32 console PE (`kit/payload/bo6/tar.exe`) and staged into
 * `C:\windows\system32\tar.exe` so launchers invoking `%SystemRoot%\System32\tar.exe`
 * to unpack `.zip` bundles work cleanly under Wine.
 */

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define MAX_ENTRY_BYTES (512ULL * 1024ULL * 1024ULL)
#define MAX_HBITS 15
#define MAX_HSYMS 288

/* --- Little-endian readers --- */
static uint16_t rd16(const uint8_t *p) {
    return (uint16_t)((uint16_t)p[0] | ((uint16_t)p[1] << 8));
}

static uint32_t rd32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static uint64_t rd64(const uint8_t *p) {
    return (uint64_t)rd32(p) | ((uint64_t)rd32(p + 4) << 32);
}

/* --- IEEE 802.3 CRC-32 --- */
static uint32_t g_crc_table[256];
static int g_crc_ready = 0;

static void crc32_init(void) {
    if (g_crc_ready) return;
    for (uint32_t i = 0; i < 256; i++) {
        uint32_t c = i;
        for (int k = 0; k < 8; k++) {
            c = (c & 1U) ? (0xEDB88320U ^ (c >> 1)) : (c >> 1);
        }
        g_crc_table[i] = c;
    }
    g_crc_ready = 1;
}

static uint32_t crc32_compute(const uint8_t *data, size_t len) {
    crc32_init();
    uint32_t c = 0xFFFFFFFFU;
    for (size_t i = 0; i < len; i++) {
        c = g_crc_table[(c ^ data[i]) & 0xFFU] ^ (c >> 8);
    }
    return c ^ 0xFFFFFFFFU;
}

/* --- RFC 1951 Inflate --- */
typedef struct {
    const uint8_t *src;
    size_t len;
    size_t pos;
    uint64_t bitbuf;
    int bitcnt;
} BitReader;

static int br_get(BitReader *br, int n, uint32_t *out) {
    if (n == 0) {
        *out = 0;
        return 1;
    }
    while (br->bitcnt < n) {
        if (br->pos >= br->len) return 0;
        br->bitbuf |= (uint64_t)br->src[br->pos++] << br->bitcnt;
        br->bitcnt += 8;
    }
    *out = (uint32_t)(br->bitbuf & ((1ULL << n) - 1ULL));
    br->bitbuf >>= n;
    br->bitcnt -= n;
    return 1;
}

static void br_align_bytes(BitReader *br) {
    int drop = br->bitcnt & 7;
    br->bitbuf >>= drop;
    br->bitcnt -= drop;
    size_t back = (size_t)(br->bitcnt >> 3);
    if (back <= br->pos) {
        br->pos -= back;
    }
    br->bitbuf = 0;
    br->bitcnt = 0;
}

typedef struct {
    uint16_t count[MAX_HBITS + 1];
    uint16_t sym[MAX_HSYMS];
} Huff;

static int huff_build(Huff *h, const uint8_t *lens, int nsyms) {
    uint16_t offs[MAX_HBITS + 1];
    memset(h->count, 0, sizeof(h->count));
    for (int i = 0; i < nsyms; i++) {
        if (lens[i] > MAX_HBITS) return 0;
        if (lens[i] > 0) h->count[lens[i]]++;
    }
    int left = 1;
    for (int len = 1; len <= MAX_HBITS; len++) {
        left <<= 1;
        left -= h->count[len];
        if (left < 0) return 0;
    }
    offs[0] = 0;
    offs[1] = 0;
    for (int len = 1; len < MAX_HBITS; len++) {
        offs[len + 1] = (uint16_t)(offs[len] + h->count[len]);
    }
    for (int i = 0; i < nsyms; i++) {
        if (lens[i] > 0) {
            h->sym[offs[lens[i]]++] = (uint16_t)i;
        }
    }
    return 1;
}

static int huff_decode(BitReader *br, const Huff *h, int *out) {
    int code = 0, first = 0, index = 0;
    for (int len = 1; len <= MAX_HBITS; len++) {
        uint32_t bit = 0;
        if (!br_get(br, 1, &bit)) return 0;
        code |= (int)bit;
        int cnt = h->count[len];
        if (code - cnt < first) {
            *out = h->sym[index + (code - first)];
            return 1;
        }
        index += cnt;
        first += cnt;
        first <<= 1;
        code <<= 1;
    }
    return 0;
}

static int inflate_raw(const uint8_t *src, size_t src_len,
                       uint8_t *dst, size_t dst_cap, size_t *out_len) {
    static const uint16_t len_base[29] = {
        3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
        35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258
    };
    static const uint8_t len_extra[29] = {
        0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
        3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0
    };
    static const uint16_t dist_base[30] = {
        1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
        257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193,
        12289, 16385, 24577
    };
    static const uint8_t dist_extra[30] = {
        0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
        7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13
    };
    static const uint8_t clen_order[19] = {
        16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15
    };

    BitReader br;
    br.src = src;
    br.len = src_len;
    br.pos = 0;
    br.bitbuf = 0;
    br.bitcnt = 0;

    size_t out_pos = 0;
    uint32_t bfinal = 0;

    do {
        uint32_t btype = 0;
        if (!br_get(&br, 1, &bfinal) || !br_get(&br, 2, &btype)) return 0;

        if (btype == 0) {
            br_align_bytes(&br);
            if (br.pos + 4 > br.len) return 0;
            uint16_t blen = rd16(br.src + br.pos);
            uint16_t bnlen = rd16(br.src + br.pos + 2);
            br.pos += 4;
            if ((uint16_t)(blen ^ 0xFFFFU) != bnlen) return 0;
            if (br.pos + blen > br.len || out_pos + blen > dst_cap) return 0;
            if (blen > 0) {
                memcpy(dst + out_pos, br.src + br.pos, blen);
                br.pos += blen;
                out_pos += blen;
            }
        } else if (btype == 1 || btype == 2) {
            Huff lit_h, dist_h;
            uint8_t lens[288 + 32];
            if (btype == 1) {
                int i = 0;
                for (; i < 144; i++) lens[i] = 8;
                for (; i < 256; i++) lens[i] = 9;
                for (; i < 280; i++) lens[i] = 7;
                for (; i < 288; i++) lens[i] = 8;
                if (!huff_build(&lit_h, lens, 288)) return 0;
                for (i = 0; i < 32; i++) lens[i] = 5;
                if (!huff_build(&dist_h, lens, 32)) return 0;
            } else {
                uint32_t hlit_r = 0, hdist_r = 0, hclen_r = 0;
                if (!br_get(&br, 5, &hlit_r) || !br_get(&br, 5, &hdist_r) ||
                    !br_get(&br, 4, &hclen_r)) {
                    return 0;
                }
                int hlit = (int)hlit_r + 257;
                int hdist = (int)hdist_r + 1;
                int hclen = (int)hclen_r + 4;
                if (hlit > 286 || hdist > 30) return 0;

                uint8_t clens[19];
                memset(clens, 0, sizeof(clens));
                for (int i = 0; i < hclen; i++) {
                    uint32_t v = 0;
                    if (!br_get(&br, 3, &v)) return 0;
                    clens[clen_order[i]] = (uint8_t)v;
                }
                Huff cl_h;
                if (!huff_build(&cl_h, clens, 19)) return 0;

                int total = hlit + hdist;
                int idx = 0;
                while (idx < total) {
                    int sym = 0;
                    if (!huff_decode(&br, &cl_h, &sym)) return 0;
                    if (sym < 16) {
                        lens[idx++] = (uint8_t)sym;
                    } else {
                        uint32_t extra = 0;
                        int rep = 0;
                        uint8_t val = 0;
                        if (sym == 16) {
                            if (idx == 0 || !br_get(&br, 2, &extra)) return 0;
                            val = lens[idx - 1];
                            rep = 3 + (int)extra;
                        } else if (sym == 17) {
                            if (!br_get(&br, 3, &extra)) return 0;
                            val = 0;
                            rep = 3 + (int)extra;
                        } else if (sym == 18) {
                            if (!br_get(&br, 7, &extra)) return 0;
                            val = 0;
                            rep = 11 + (int)extra;
                        } else {
                            return 0;
                        }
                        if (idx + rep > total) return 0;
                        while (rep-- > 0) lens[idx++] = val;
                    }
                }
                if (lens[256] == 0) return 0;
                if (!huff_build(&lit_h, lens, hlit)) return 0;
                if (!huff_build(&dist_h, lens + hlit, hdist)) return 0;
            }

            for (;;) {
                int sym = 0;
                if (!huff_decode(&br, &lit_h, &sym)) return 0;
                if (sym < 256) {
                    if (out_pos >= dst_cap) return 0;
                    dst[out_pos++] = (uint8_t)sym;
                } else if (sym == 256) {
                    break;
                } else if (sym <= 285) {
                    int li = sym - 257;
                    uint32_t lex = 0;
                    if (!br_get(&br, len_extra[li], &lex)) return 0;
                    size_t length = (size_t)len_base[li] + lex;

                    int dsym = 0;
                    if (!huff_decode(&br, &dist_h, &dsym) || dsym >= 30) return 0;
                    uint32_t dex = 0;
                    if (!br_get(&br, dist_extra[dsym], &dex)) return 0;
                    size_t dist = (size_t)dist_base[dsym] + dex;

                    if (dist == 0 || dist > out_pos || out_pos + length > dst_cap) return 0;
                    for (size_t k = 0; k < length; k++) {
                        dst[out_pos + k] = dst[out_pos - dist + k];
                    }
                    out_pos += length;
                } else {
                    return 0;
                }
            }
        } else {
            return 0;
        }
    } while (!bfinal);

    *out_len = out_pos;
    return 1;
}

/* --- File & path helpers --- */
static int read_entire_file(const wchar_t *path, uint8_t **out_buf, size_t *out_len) {
    HANDLE hf = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ, NULL,
                            OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (hf == INVALID_HANDLE_VALUE) return 0;

    LARGE_INTEGER sz;
    if (!GetFileSizeEx(hf, &sz) || sz.QuadPart < 0 || (uint64_t)sz.QuadPart > MAX_ENTRY_BYTES) {
        CloseHandle(hf);
        return 0;
    }
    size_t len = (size_t)sz.QuadPart;
    uint8_t *buf = (uint8_t *)malloc(len > 0 ? len : 1);
    if (!buf) {
        CloseHandle(hf);
        return 0;
    }

    size_t got = 0;
    while (got < len) {
        DWORD chunk = (len - got > 0x1000000U) ? 0x1000000U : (DWORD)(len - got);
        DWORD rd = 0;
        if (!ReadFile(hf, buf + got, chunk, &rd, NULL) || rd == 0) {
            free(buf);
            CloseHandle(hf);
            return 0;
        }
        got += rd;
    }
    CloseHandle(hf);
    *out_buf = buf;
    *out_len = len;
    return 1;
}

static int ensure_dir_no_reparse(const wchar_t *path) {
    DWORD attr = GetFileAttributesW(path);
    if (attr != INVALID_FILE_ATTRIBUTES) {
        if ((attr & FILE_ATTRIBUTE_REPARSE_POINT) != 0) return 0;
        return (attr & FILE_ATTRIBUTE_DIRECTORY) != 0;
    }
    if (CreateDirectoryW(path, NULL)) return 1;
    DWORD err = GetLastError();
    if (err == ERROR_ALREADY_EXISTS) {
        attr = GetFileAttributesW(path);
        return attr != INVALID_FILE_ATTRIBUTES &&
               (attr & FILE_ATTRIBUTE_DIRECTORY) != 0 &&
               (attr & FILE_ATTRIBUTE_REPARSE_POINT) == 0;
    }
    return 0;
}

static int ensure_parent_dirs(const wchar_t *base, const wchar_t *rel, int include_leaf) {
    size_t blen = wcslen(base);
    size_t rlen = wcslen(rel);
    wchar_t *cur = (wchar_t *)malloc((blen + rlen + 4) * sizeof(wchar_t));
    if (!cur) return 0;

    memcpy(cur, base, blen * sizeof(wchar_t));
    size_t pos = blen;
    while (pos > 0 && (cur[pos - 1] == L'\\' || cur[pos - 1] == L'/')) {
        if (pos == 3 && cur[1] == L':') break;
        pos--;
    }
    cur[pos] = L'\0';

    const wchar_t *p = rel;
    while (*p) {
        const wchar_t *seg = p;
        while (*p && *p != L'\\') p++;
        size_t slen = (size_t)(p - seg);
        int is_last = (*p == L'\0');
        if (slen > 0 && (!is_last || include_leaf)) {
            if (pos > 0 && cur[pos - 1] != L'\\') cur[pos++] = L'\\';
            memcpy(cur + pos, seg, slen * sizeof(wchar_t));
            pos += slen;
            cur[pos] = L'\0';
            if (!ensure_dir_no_reparse(cur)) {
                free(cur);
                return 0;
            }
        }
        if (*p == L'\\') p++;
    }
    free(cur);
    return 1;
}

/* Sanitize a ZIP entry path (UTF-8 or CP437 fallback) into a safe relative
 * backslash-delimited UTF-16 path. Rejects Zip-Slip traversal, drive prefixes,
 * absolute paths, and NUL bytes. */
static int sanitize_zip_name(const char *raw, size_t raw_len, uint16_t flags,
                             wchar_t **out_rel, int *out_is_dir) {
    *out_rel = NULL;
    *out_is_dir = 0;
    if (raw_len == 0) return 0;
    for (size_t i = 0; i < raw_len; i++) {
        if (raw[i] == '\0') return 0;
    }

    UINT cp = (flags & 0x0800U) ? CP_UTF8 : CP_OEMCP;
    DWORD conv_flags = (cp == CP_UTF8) ? MB_ERR_INVALID_CHARS : 0;
    int wlen = MultiByteToWideChar(cp, conv_flags, raw, (int)raw_len, NULL, 0);
    if (wlen <= 0 && cp == CP_UTF8) {
        cp = CP_ACP;
        wlen = MultiByteToWideChar(cp, 0, raw, (int)raw_len, NULL, 0);
    }
    if (wlen <= 0) return 0;

    wchar_t *wbuf = (wchar_t *)malloc(((size_t)wlen + 1) * sizeof(wchar_t));
    if (!wbuf) return 0;
    if (MultiByteToWideChar(cp, (cp == CP_UTF8) ? MB_ERR_INVALID_CHARS : 0,
                            raw, (int)raw_len, wbuf, wlen) != wlen) {
        free(wbuf);
        return 0;
    }
    wbuf[wlen] = L'\0';

    if (wbuf[0] == L'/' || wbuf[0] == L'\\') {
        free(wbuf);
        return 0;
    }
    if (wlen >= 2 && wbuf[1] == L':') {
        free(wbuf);
        return 0;
    }

    if (wbuf[wlen - 1] == L'/' || wbuf[wlen - 1] == L'\\') {
        *out_is_dir = 1;
    }

    wchar_t *clean = (wchar_t *)malloc(((size_t)wlen + 2) * sizeof(wchar_t));
    if (!clean) {
        free(wbuf);
        return 0;
    }

    size_t cpos = 0;
    int i = 0;
    while (i < wlen) {
        while (i < wlen && (wbuf[i] == L'/' || wbuf[i] == L'\\')) i++;
        if (i >= wlen) break;
        int start = i;
        while (i < wlen && wbuf[i] != L'/' && wbuf[i] != L'\\') i++;
        int seg_len = i - start;
        if (seg_len == 1 && wbuf[start] == L'.') continue;
        if (seg_len == 2 && wbuf[start] == L'.' && wbuf[start + 1] == L'.') {
            free(wbuf);
            free(clean);
            return 0;
        }
        for (int k = 0; k < seg_len; k++) {
            wchar_t ch = wbuf[start + k];
            if (ch == L':' || ch == L'*' || ch == L'?' || ch == L'"' ||
                ch == L'<' || ch == L'>' || ch == L'|') {
                free(wbuf);
                free(clean);
                return 0;
            }
        }
        if (cpos > 0) clean[cpos++] = L'\\';
        memcpy(clean + cpos, wbuf + start, (size_t)seg_len * sizeof(wchar_t));
        cpos += (size_t)seg_len;
    }
    clean[cpos] = L'\0';
    free(wbuf);

    if (cpos == 0) {
        free(clean);
        return 0;
    }
    *out_rel = clean;
    return 1;
}

static int write_output_file(const wchar_t *base, const wchar_t *rel,
                             const uint8_t *data, size_t len) {
    size_t blen = wcslen(base);
    size_t rlen = wcslen(rel);
    wchar_t *full = (wchar_t *)malloc((blen + rlen + 4) * sizeof(wchar_t));
    if (!full) return 0;

    memcpy(full, base, blen * sizeof(wchar_t));
    size_t pos = blen;
    while (pos > 0 && (full[pos - 1] == L'\\' || full[pos - 1] == L'/')) {
        if (pos == 3 && full[1] == L':') break;
        pos--;
    }
    if (pos > 0 && full[pos - 1] != L'\\') full[pos++] = L'\\';
    memcpy(full + pos, rel, (rlen + 1) * sizeof(wchar_t));

    DWORD attr = GetFileAttributesW(full);
    if (attr != INVALID_FILE_ATTRIBUTES && (attr & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
        free(full);
        return 0;
    }

    HANDLE hf = CreateFileW(full, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS,
                            FILE_ATTRIBUTE_NORMAL, NULL);
    free(full);
    if (hf == INVALID_HANDLE_VALUE) return 0;

    size_t written = 0;
    while (written < len) {
        DWORD chunk = (len - written > 0x1000000U) ? 0x1000000U : (DWORD)(len - written);
        DWORD wr = 0;
        if (!WriteFile(hf, data + written, chunk, &wr, NULL) || wr != chunk) {
            CloseHandle(hf);
            return 0;
        }
        written += wr;
    }
    CloseHandle(hf);
    return 1;
}

/* --- ZIP extractor --- */
static int extract_zip(const wchar_t *zip_path, const wchar_t *dest_dir) {
    uint8_t *zip = NULL;
    size_t zlen = 0;
    if (!read_entire_file(zip_path, &zip, &zlen)) {
        fprintf(stderr, "tar: failed to read archive\n");
        return 0;
    }
    if (zlen < 22) {
        fprintf(stderr, "tar: archive too small\n");
        free(zip);
        return 0;
    }

    size_t max_back = zlen < (65535 + 22) ? zlen : (65535 + 22);
    size_t eocd_pos = SIZE_MAX;
    for (size_t back = 22; back <= max_back; back++) {
        size_t p = zlen - back;
        if (rd32(zip + p) == 0x06054B50U) {
            uint16_t clen = rd16(zip + p + 20);
            if (p + 22 + clen == zlen) {
                eocd_pos = p;
                break;
            }
        }
    }
    if (eocd_pos == SIZE_MAX) {
        fprintf(stderr, "tar: not a valid ZIP archive\n");
        free(zip);
        return 0;
    }

    uint64_t total_entries = rd16(zip + eocd_pos + 10);
    uint64_t cd_size = rd32(zip + eocd_pos + 12);
    uint64_t cd_off = rd32(zip + eocd_pos + 16);

    /* Optional ZIP64 EOCD locator immediately preceding EOCD */
    if (eocd_pos >= 20 && rd32(zip + eocd_pos - 20) == 0x07064B50U) {
        uint64_t z64_off = rd64(zip + eocd_pos - 12);
        if (z64_off > zlen || zlen - z64_off < 56 || rd32(zip + z64_off) != 0x06064B50U) {
            fprintf(stderr, "tar: corrupt ZIP64 locator\n");
            free(zip);
            return 0;
        }
        if (total_entries == 0xFFFFU) total_entries = rd64(zip + z64_off + 32);
        if (cd_size == 0xFFFFFFFFU) cd_size = rd64(zip + z64_off + 40);
        if (cd_off == 0xFFFFFFFFU) cd_off = rd64(zip + z64_off + 48);
    }

    if (total_entries > 16384ULL || cd_off > zlen || cd_size > zlen - cd_off) {
        fprintf(stderr, "tar: corrupt ZIP central directory\n");
        free(zip);
        return 0;
    }

    uint64_t total_expanded = 0;
    const uint64_t MAX_TOTAL_BYTES = 1024ULL * 1024ULL * 1024ULL;

    size_t cur = (size_t)cd_off;
    size_t cd_end = (size_t)(cd_off + cd_size);
    for (uint64_t ei = 0; ei < total_entries; ei++) {
        if (cur + 46 > cd_end || rd32(zip + cur) != 0x02014B50U) {
            fprintf(stderr, "tar: corrupt ZIP central directory entry\n");
            free(zip);
            return 0;
        }
        uint16_t ver_made = rd16(zip + cur + 4);
        uint16_t flags = rd16(zip + cur + 8);
        uint16_t method = rd16(zip + cur + 10);
        uint32_t expected_crc = rd32(zip + cur + 16);
        uint64_t comp_size = rd32(zip + cur + 20);
        uint64_t uncomp_size = rd32(zip + cur + 24);
        uint16_t name_len = rd16(zip + cur + 28);
        uint16_t extra_len = rd16(zip + cur + 30);
        uint16_t comment_len = rd16(zip + cur + 32);
        uint32_t ext_attr = rd32(zip + cur + 38);
        uint64_t local_off = rd32(zip + cur + 42);

        if (cur + 46 + name_len + extra_len + comment_len > cd_end) {
            fprintf(stderr, "tar: truncated ZIP entry metadata\n");
            free(zip);
            return 0;
        }

        const char *name_ptr = (const char *)(zip + cur + 46);
        const uint8_t *extra_ptr = zip + cur + 46 + name_len;
        cur += 46 + name_len + extra_len + comment_len;

        /* ZIP64 extra field (header ID 0x0001) */
        if (uncomp_size == 0xFFFFFFFFU || comp_size == 0xFFFFFFFFU || local_off == 0xFFFFFFFFU) {
            size_t ep = 0;
            while (ep + 4 <= extra_len) {
                uint16_t hid = rd16(extra_ptr + ep);
                uint16_t hsz = rd16(extra_ptr + ep + 2);
                ep += 4;
                if (ep + hsz > extra_len) break;
                if (hid == 0x0001U) {
                    size_t fp = ep;
                    if (uncomp_size == 0xFFFFFFFFU && fp + 8 <= ep + hsz) {
                        uncomp_size = rd64(extra_ptr + fp);
                        fp += 8;
                    }
                    if (comp_size == 0xFFFFFFFFU && fp + 8 <= ep + hsz) {
                        comp_size = rd64(extra_ptr + fp);
                        fp += 8;
                    }
                    if (local_off == 0xFFFFFFFFU && fp + 8 <= ep + hsz) {
                        local_off = rd64(extra_ptr + fp);
                    }
                    break;
                }
                ep += hsz;
            }
        }

        if ((flags & 0x0001U) != 0) {
            fprintf(stderr, "tar: encrypted ZIP entries are unsupported\n");
            free(zip);
            return 0;
        }
        /* Reject Unix symlink entries */
        if ((ver_made >> 8) == 3 && ((ext_attr >> 16) & 0170000U) == 0120000U) {
            fprintf(stderr, "tar: symlink entries are rejected\n");
            free(zip);
            return 0;
        }

        wchar_t *rel = NULL;
        int is_dir = 0;
        if (!sanitize_zip_name(name_ptr, name_len, flags, &rel, &is_dir)) {
            fprintf(stderr, "tar: unsafe or invalid archive path\n");
            free(zip);
            return 0;
        }
        if ((ext_attr & 0x10U) != 0 && uncomp_size == 0) {
            is_dir = 1;
        }

        if (is_dir) {
            int ok = ensure_parent_dirs(dest_dir, rel, 1);
            free(rel);
            if (!ok) {
                fprintf(stderr, "tar: failed to create directory\n");
                free(zip);
                return 0;
            }
            continue;
        }

        if (uncomp_size > MAX_ENTRY_BYTES || uncomp_size > MAX_TOTAL_BYTES - total_expanded ||
            local_off > zlen || zlen - local_off < 30 ||
            rd32(zip + local_off) != 0x04034B50U) {
            fprintf(stderr, "tar: invalid local ZIP header\n");
            free(rel);
            free(zip);
            return 0;
        }
        total_expanded += uncomp_size;
        uint16_t lh_nlen = rd16(zip + local_off + 26);
        uint16_t lh_elen = rd16(zip + local_off + 28);
        uint64_t lh_meta = 30ULL + (uint64_t)lh_nlen + (uint64_t)lh_elen;
        if (lh_meta > zlen - local_off) {
            fprintf(stderr, "tar: truncated ZIP entry metadata\n");
            free(rel);
            free(zip);
            return 0;
        }
        uint64_t data_off = local_off + lh_meta;
        if (comp_size > zlen - data_off) {
            fprintf(stderr, "tar: truncated ZIP entry data\n");
            free(rel);
            free(zip);
            return 0;
        }

        if (!ensure_parent_dirs(dest_dir, rel, 0)) {
            fprintf(stderr, "tar: failed to create parent directory\n");
            free(rel);
            free(zip);
            return 0;
        }

        const uint8_t *cdata = zip + data_off;
        uint8_t *out_buf = NULL;
        const uint8_t *write_ptr = NULL;

        if (method == 0) {
            if (comp_size != uncomp_size) {
                fprintf(stderr, "tar: stored entry size mismatch\n");
                free(rel);
                free(zip);
                return 0;
            }
            write_ptr = cdata;
        } else if (method == 8) {
            out_buf = (uint8_t *)malloc(uncomp_size > 0 ? (size_t)uncomp_size : 1);
            if (!out_buf) {
                free(rel);
                free(zip);
                return 0;
            }
            size_t got = 0;
            if (!inflate_raw(cdata, (size_t)comp_size, out_buf, (size_t)uncomp_size, &got) ||
                got != (size_t)uncomp_size) {
                fprintf(stderr, "tar: deflate decompression failed\n");
                free(out_buf);
                free(rel);
                free(zip);
                return 0;
            }
            write_ptr = out_buf;
        } else {
            fprintf(stderr, "tar: unsupported ZIP compression method %u\n", (unsigned)method);
            free(rel);
            free(zip);
            return 0;
        }

        uint32_t actual_crc = crc32_compute(write_ptr, (size_t)uncomp_size);
        if (actual_crc != expected_crc) {
            fprintf(stderr, "tar: CRC-32 mismatch\n");
            free(out_buf);
            free(rel);
            free(zip);
            return 0;
        }

        int wok = write_output_file(dest_dir, rel, write_ptr, (size_t)uncomp_size);
        free(out_buf);
        free(rel);
        if (!wok) {
            fprintf(stderr, "tar: failed to write extracted file\n");
            free(zip);
            return 0;
        }
    }

    free(zip);
    return 1;
}

int wmain(int argc, wchar_t **argv) {
    int extract_mode = 0;
    const wchar_t *archive_path = NULL;
    const wchar_t *chdir_path = NULL;

    for (int i = 1; i < argc; i++) {
        const wchar_t *a = argv[i];
        if (wcscmp(a, L"--extract") == 0) {
            extract_mode = 1;
        } else if (wcscmp(a, L"--file") == 0 && i + 1 < argc) {
            archive_path = argv[++i];
        } else if (wcsncmp(a, L"--file=", 7) == 0) {
            archive_path = a + 7;
        } else if (wcscmp(a, L"--directory") == 0 && i + 1 < argc) {
            chdir_path = argv[++i];
        } else if (wcsncmp(a, L"--directory=", 12) == 0) {
            chdir_path = a + 12;
        } else if (a[0] == L'-' && a[1] != L'-' && a[1] != L'\0') {
            for (const wchar_t *p = a + 1; *p; p++) {
                if (*p == L'x') {
                    extract_mode = 1;
                } else if (*p == L'f') {
                    if (p[1] != L'\0') {
                        archive_path = p + 1;
                    } else if (i + 1 < argc) {
                        archive_path = argv[++i];
                    }
                    break;
                } else if (*p == L'C') {
                    if (p[1] != L'\0') {
                        chdir_path = p + 1;
                    } else if (i + 1 < argc) {
                        chdir_path = argv[++i];
                    }
                    break;
                } else if (*p == L'v' || *p == L'z' || *p == L'm' || *p == L'p' || *p == L'o') {
                    /* accepted no-op extract flags */
                }
            }
        }
    }

    if (!extract_mode || !archive_path || !archive_path[0]) {
        fprintf(stderr, "usage: tar -xf <archive.zip> [-C <dir>]\n");
        return 2;
    }

    wchar_t cwd[32768];
    const wchar_t *dest = chdir_path;
    if (!dest || !dest[0]) {
        DWORD n = GetCurrentDirectoryW((DWORD)(sizeof(cwd) / sizeof(cwd[0])), cwd);
        if (n == 0 || n >= sizeof(cwd) / sizeof(cwd[0])) {
            fprintf(stderr, "tar: failed to resolve current directory\n");
            return 1;
        }
        dest = cwd;
    }

    return extract_zip(archive_path, dest) ? 0 : 1;
}

/*
 * Dialogo nativo de abertura de arquivo da camada `mudae_crop.os` (issue #43).
 *
 * No Windows usa o IFileOpenDialog do shell (O1), o mesmo dialogo que o
 * `ui.desktop` do Blood encapsula. Fica aqui, no pacote os, porque o `ui.desktop`
 * vindouro de `.Blood` v0.0.19 nao compila no alvo MSVC com o compilador preso
 * (0154c82c): o `win/desktop_win.c` inclui `<wchar.h>`, que no Windows SDK puxa
 * `<intrin.h>` com `__asm__`, e o scanner de pacote externo do Blood recusa.
 * A ABI devolve o caminho em UTF-8 no buffer do chamador:
 *   >= 0  quantidade de bytes do caminho (sem NUL)
 *   -1    cancelado pela pessoa
 *   -2    plataforma sem dialogo nativo
 *   -3    falha do host ou caminho maior que o buffer
 */
#include <limits.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif
#ifndef COBJMACROS
#define COBJMACROS
#endif
#ifndef MB_ERR_INVALID_CHARS
#define MB_ERR_INVALID_CHARS 0x00000008u
#endif
#ifndef WC_ERR_INVALID_CHARS
#define WC_ERR_INVALID_CHARS 0x00000080u
#endif

#include <windows.h>
#include <objbase.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <shtypes.h>

#define BRJ_DLG_OK 0
#define BRJ_DLG_CANCELLED 1
#define BRJ_DLG_UNSUPPORTED 2
#define BRJ_DLG_FAILED 3

typedef struct {
    WCHAR *data;
    size_t len;
    size_t cap;
} brj_wbuf_t;

static void brj_wbuf_free(brj_wbuf_t *b) {
    free(b->data);
    b->data = NULL;
    b->len = 0u;
    b->cap = 0u;
}

static bool brj_wbuf_reserve(brj_wbuf_t *b, size_t need) {
    if (need <= b->cap) return true;
    size_t cap = b->cap < 32u ? 32u : b->cap;
    while (cap < need) {
        if (cap > SIZE_MAX / 2u) return false;
        cap *= 2u;
    }
    if (cap > SIZE_MAX / sizeof(WCHAR)) return false;
    WCHAR *next = (WCHAR *)realloc(b->data, cap * sizeof(WCHAR));
    if (next == NULL) return false;
    b->data = next;
    b->cap = cap;
    return true;
}

static bool brj_wbuf_append(brj_wbuf_t *b, const WCHAR *src, size_t n) {
    if (n > SIZE_MAX - b->len) return false;
    if (!brj_wbuf_reserve(b, b->len + n)) return false;
    if (n > 0u) memcpy(b->data + b->len, src, n * sizeof(WCHAR));
    b->len += n;
    return true;
}

static bool brj_wbuf_append_ascii(brj_wbuf_t *b, const char *s) {
    size_t n = strlen(s);
    if (!brj_wbuf_reserve(b, b->len + n)) return false;
    for (size_t i = 0u; i < n; i++) {
        b->data[b->len + i] = (WCHAR)(unsigned char)s[i];
    }
    b->len += n;
    return true;
}

static bool brj_utf8_to_wide(const uint8_t *src, uint64_t len, WCHAR **out, size_t *out_len) {
    *out = NULL;
    if (out_len != NULL) *out_len = 0u;
    if (len == 0u) return true;
    if (src == NULL || len > (uint64_t)INT_MAX) return false;
    int n = MultiByteToWideChar(
        CP_UTF8, MB_ERR_INVALID_CHARS, (const char *)src, (int)len, NULL, 0
    );
    if (n <= 0) return false;
    WCHAR *buf = (WCHAR *)malloc(((size_t)n + 1u) * sizeof(WCHAR));
    if (buf == NULL) return false;
    int wrote = MultiByteToWideChar(
        CP_UTF8, MB_ERR_INVALID_CHARS, (const char *)src, (int)len, buf, n
    );
    if (wrote != n) {
        free(buf);
        return false;
    }
    buf[n] = L'\0';
    *out = buf;
    if (out_len != NULL) *out_len = (size_t)n;
    return true;
}

/* Aceita apenas extensoes simples (letras, digitos, '_', '-', '+'); recusa o resto. */
static bool brj_extension_ok(const uint8_t *ext, size_t len) {
    if (len == 0u) return false;
    for (size_t i = 0u; i < len; i++) {
        uint8_t c = ext[i];
        bool ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
            || (c >= '0' && c <= '9') || c == '_' || c == '-' || c == '+';
        if (!ok) return false;
    }
    return true;
}

static bool brj_build_filter_pattern(const uint8_t *exts, uint64_t exts_len, WCHAR **out) {
    *out = NULL;
    if (exts == NULL || exts_len == 0u) return true;
    if (exts_len > (uint64_t)INT_MAX) return false;
    brj_wbuf_t pattern = { NULL, 0u, 0u };
    bool first = true;
    uint64_t start = 0u;
    while (start <= exts_len) {
        uint64_t end = start;
        while (end < exts_len && exts[end] != (uint8_t)'\n') end++;
        const uint8_t *ext = exts + start;
        size_t ext_len = (size_t)(end - start);
        if (ext_len > 0u) {
            if (!brj_extension_ok(ext, ext_len)) {
                brj_wbuf_free(&pattern);
                return false;
            }
            if (!first && !brj_wbuf_append_ascii(&pattern, ";")) {
                brj_wbuf_free(&pattern);
                return false;
            }
            if (!brj_wbuf_append_ascii(&pattern, "*.")) {
                brj_wbuf_free(&pattern);
                return false;
            }
            WCHAR *wext = NULL;
            size_t wext_len = 0u;
            if (!brj_utf8_to_wide(ext, (uint64_t)ext_len, &wext, &wext_len)) {
                brj_wbuf_free(&pattern);
                return false;
            }
            bool ok = brj_wbuf_append(&pattern, wext, wext_len);
            free(wext);
            if (!ok) {
                brj_wbuf_free(&pattern);
                return false;
            }
            first = false;
        }
        if (end == exts_len) break;
        start = end + 1u;
    }
    if (!brj_wbuf_reserve(&pattern, pattern.len + 1u)) {
        brj_wbuf_free(&pattern);
        return false;
    }
    pattern.data[pattern.len] = L'\0';
    *out = pattern.data;
    return true;
}

static int32_t brj_dialog_open_impl(
    const uint8_t *title, uint64_t title_len,
    const uint8_t *filter_label, uint64_t filter_label_len,
    const uint8_t *exts, uint64_t exts_len,
    uint8_t *out, uint64_t out_cap,
    int multiple, int folder
) {
    if (out == NULL || out_cap == 0u || out_cap > (uint64_t)INT32_MAX) return -3;
    if (title == NULL && title_len > 0u) return -3;
    if (filter_label == NULL && filter_label_len > 0u) return -3;
    if (exts == NULL && exts_len > 0u) return -3;

    int32_t result = -3;
    WCHAR *wtitle = NULL;
    WCHAR *wlabel = NULL;
    WCHAR *wpattern = NULL;
    COMDLG_FILTERSPEC filter = { NULL, NULL };
    IFileOpenDialog *dlg = NULL;
    IShellItem *item = NULL;
    IShellItemArray *items = NULL;
    PWSTR wpath = NULL;
    bool com_inited = false;
    bool com_ok = false;

    if (!brj_utf8_to_wide(title, title_len, &wtitle, NULL)) goto cleanup;
    if (!brj_utf8_to_wide(filter_label, filter_label_len, &wlabel, NULL)) goto cleanup;
    if (!brj_build_filter_pattern(exts, exts_len, &wpattern)) goto cleanup;

    HRESULT hr = CoInitializeEx(NULL, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
    if (SUCCEEDED(hr)) {
        com_inited = true;
        com_ok = true;
    } else if (hr == RPC_E_CHANGED_MODE) {
        com_ok = true;
    }
    if (!com_ok) goto cleanup;

    hr = CoCreateInstance(
        &CLSID_FileOpenDialog, NULL, CLSCTX_INPROC_SERVER, &IID_IFileOpenDialog, (void **)&dlg
    );
    if (FAILED(hr) || dlg == NULL) goto cleanup;

    DWORD options = 0u;
    if (FAILED(IFileOpenDialog_GetOptions(dlg, &options))) goto cleanup;
    options |= FOS_FORCEFILESYSTEM | FOS_NOCHANGEDIR | FOS_PATHMUSTEXIST;
    options |= folder ? FOS_PICKFOLDERS : FOS_FILEMUSTEXIST;
    if (multiple) options |= FOS_ALLOWMULTISELECT;
    if (FAILED(IFileOpenDialog_SetOptions(dlg, options))) goto cleanup;
    if (wtitle != NULL && wtitle[0] != L'\0'
        && FAILED(IFileOpenDialog_SetTitle(dlg, wtitle))) goto cleanup;
    if (wpattern != NULL && wpattern[0] != L'\0') {
        if (wlabel == NULL || wlabel[0] == L'\0') {
            if (!brj_utf8_to_wide((const uint8_t *)"Files", 5u, &wlabel, NULL)) goto cleanup;
        }
        filter.pszName = wlabel;
        filter.pszSpec = wpattern;
        if (FAILED(IFileOpenDialog_SetFileTypes(dlg, 1u, &filter))) goto cleanup;
    }

    hr = IFileOpenDialog_Show(dlg, NULL);
    if (hr == HRESULT_FROM_WIN32(ERROR_CANCELLED)) {
        result = -1;
        goto cleanup;
    }
    if (FAILED(hr)) goto cleanup;

    if (multiple) {
        /* Seleção múltipla (issue #56): GetResults devolve todos os itens;
           cada caminho entra em UTF-8 no buffer, unidos por '\n'. */
        hr = IFileOpenDialog_GetResults(dlg, &items);
        if (FAILED(hr) || items == NULL) goto cleanup;
        DWORD count = 0u;
        hr = IShellItemArray_GetCount(items, &count);
        if (FAILED(hr) || count == 0u) goto cleanup;
        uint64_t used = 0u;
        for (DWORD i = 0u; i < count; i++) {
            IShellItem *one = NULL;
            hr = IShellItemArray_GetItemAt(items, i, &one);
            if (FAILED(hr) || one == NULL) goto cleanup;
            PWSTR one_path = NULL;
            hr = IShellItem_GetDisplayName(one, SIGDN_FILESYSPATH, &one_path);
            IShellItem_Release(one);
            if (FAILED(hr) || one_path == NULL) goto cleanup;
            size_t wlen = 0u;
            while (one_path[wlen] != L'\0') wlen++;
            int n = wlen > 0u ? WideCharToMultiByte(
                CP_UTF8, WC_ERR_INVALID_CHARS, one_path, (int)wlen, NULL, 0, NULL, NULL
            ) : 0;
            if (n <= 0) {
                CoTaskMemFree(one_path);
                goto cleanup;
            }
            uint64_t sep = used > 0u ? 1u : 0u;
            if (sep + (uint64_t)n + used >= out_cap) {
                CoTaskMemFree(one_path);
                goto cleanup;
            }
            if (sep) out[used++] = (uint8_t)'\n';
            int wrote = WideCharToMultiByte(
                CP_UTF8, WC_ERR_INVALID_CHARS, one_path, (int)wlen,
                (char *)out + used, n, NULL, NULL
            );
            CoTaskMemFree(one_path);
            if (wrote != n) goto cleanup;
            used += (uint64_t)n;
        }
        if (used == 0u) goto cleanup;
        result = (int32_t)used;
        goto cleanup;
    }

    hr = IFileOpenDialog_GetResult(dlg, &item);
    if (FAILED(hr) || item == NULL) goto cleanup;
    hr = IShellItem_GetDisplayName(item, SIGDN_FILESYSPATH, &wpath);
    if (FAILED(hr) || wpath == NULL) goto cleanup;

    size_t wlen = 0u;
    while (wpath[wlen] != L'\0') wlen++;
    if (wlen == 0u) goto cleanup;
    int n = WideCharToMultiByte(
        CP_UTF8, WC_ERR_INVALID_CHARS, wpath, (int)wlen, NULL, 0, NULL, NULL
    );
    if (n <= 0) goto cleanup;
    if ((uint64_t)n >= out_cap) goto cleanup;
    int wrote = WideCharToMultiByte(
        CP_UTF8, WC_ERR_INVALID_CHARS, wpath, (int)wlen, (char *)out, n, NULL, NULL
    );
    if (wrote != n) goto cleanup;
    result = (int32_t)n;

cleanup:
    if (wpath != NULL) CoTaskMemFree(wpath);
    if (item != NULL) IShellItem_Release(item);
    if (items != NULL) IShellItemArray_Release(items);
    if (dlg != NULL) IFileOpenDialog_Release(dlg);
    if (com_inited) CoUninitialize();
    free(wtitle);
    free(wlabel);
    free(wpattern);
    return result;
}

#endif

int32_t mudae_crop_os_dialog_open_file(
    const uint8_t *title, uint64_t title_len,
    const uint8_t *filter_label, uint64_t filter_label_len,
    const uint8_t *exts, uint64_t exts_len,
    uint8_t *out, uint64_t out_cap
) {
#if defined(_WIN32)
    return brj_dialog_open_impl(
        title, title_len, filter_label, filter_label_len, exts, exts_len, out, out_cap, 0, 0
    );
#else
    (void)title;
    (void)title_len;
    (void)filter_label;
    (void)filter_label_len;
    (void)exts;
    (void)exts_len;
    (void)out;
    (void)out_cap;
    return -2;
#endif
}

/* Seleção múltipla (issue #56): como o de cima, com todos os caminhos
   escolhidos unidos por '\n' no buffer. */
int32_t mudae_crop_os_dialog_open_files(
    const uint8_t *title, uint64_t title_len,
    const uint8_t *filter_label, uint64_t filter_label_len,
    const uint8_t *exts, uint64_t exts_len,
    uint8_t *out, uint64_t out_cap
) {
#if defined(_WIN32)
    return brj_dialog_open_impl(
        title, title_len, filter_label, filter_label_len, exts, exts_len, out, out_cap, 1, 0
    );
#else
    (void)title;
    (void)title_len;
    (void)filter_label;
    (void)filter_label_len;
    (void)exts;
    (void)exts_len;
    (void)out;
    (void)out_cap;
    return -2;
#endif
}

/* Escolher pasta: o mesmo dialogo, em modo de pastas. */
int32_t mudae_crop_os_dialog_choose_folder(
    const uint8_t *title, uint64_t title_len,
    uint8_t *out, uint64_t out_cap
) {
#if defined(_WIN32)
    return brj_dialog_open_impl(
        title, title_len, NULL, 0u, NULL, 0u, out, out_cap, 0, 1
    );
#else
    (void)title;
    (void)title_len;
    (void)out;
    (void)out_cap;
    return -2;
#endif
}

int32_t mudae_crop_os_locale_tag(uint8_t *out, uint64_t out_cap) {
#if defined(_WIN32)
    if (out == NULL || out_cap == 0u || out_cap > (uint64_t)INT32_MAX) return -1;
    WCHAR locale[LOCALE_NAME_MAX_LENGTH];
    int wlen = GetUserDefaultLocaleName(locale, LOCALE_NAME_MAX_LENGTH);
    if (wlen <= 1) return -1;
    int n = WideCharToMultiByte(
        CP_UTF8, WC_ERR_INVALID_CHARS, locale, wlen - 1, NULL, 0, NULL, NULL
    );
    if (n <= 0 || (uint64_t)n >= out_cap) return -1;
    int wrote = WideCharToMultiByte(
        CP_UTF8, WC_ERR_INVALID_CHARS, locale, wlen - 1, (char *)out, n, NULL, NULL
    );
    if (wrote != n) return -1;
    return (int32_t)n;
#else
    (void)out;
    (void)out_cap;
    return -1;
#endif
}

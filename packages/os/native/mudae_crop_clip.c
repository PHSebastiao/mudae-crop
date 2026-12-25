/*
 * Área de transferência e Explorador do Windows (`Clip.System` e
 * `Shelf.System`). No Linux quem faz isso são os programas do sistema
 * (camadas `Live`), e aqui tudo responde -2.
 *
 * Convenção: UTF-8 nas bordas; >= 0 é o tamanho em bytes, -2 não existe
 * neste sistema, -3 falhou, -4 não há esse tipo de conteúdo agora. Se o
 * tamanho não couber em `cap`, nada é escrito: aloque e chame de novo.
 */
#include <stdint.h>

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <shellapi.h>
#include <shlobj.h>
#include <stdlib.h>
#include <string.h>

/* Outro programa pode estar com o clipboard aberto por um instante. */
static int mclip_open(HWND owner) {
    int i;
    for (i = 0; i < 10; i++) {
        if (OpenClipboard(owner)) return 1;
        Sleep(10);
    }
    return 0;
}

static WCHAR *mclip_wide(const uint8_t *text, uint64_t len) {
    int n;
    WCHAR *w;
    if (len > 0x3fffffffu) return NULL;
    n = len == 0 ? 0 : MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, (const char *)text, (int)len, NULL, 0);
    if (len > 0 && n <= 0) return NULL;
    w = (WCHAR *)malloc(((size_t)n + 1u) * sizeof(WCHAR));
    if (w == NULL) return NULL;
    if (n > 0) (void)MultiByteToWideChar(CP_UTF8, 0, (const char *)text, (int)len, w, n);
    w[n] = 0;
    return w;
}

int64_t mudae_crop_os_clip_write_text(const uint8_t *text, uint64_t len) {
    int64_t rc = -3;
    WCHAR *w = mclip_wide(text, len);
    HWND owner;
    HGLOBAL mem;
    size_t bytes;
    void *dst;
    if (w == NULL) return -3;
    bytes = (wcslen(w) + 1u) * sizeof(WCHAR);
    mem = GlobalAlloc(GMEM_MOVEABLE, bytes);
    if (mem == NULL) { free(w); return -3; }
    dst = GlobalLock(mem);
    if (dst == NULL) { GlobalFree(mem); free(w); return -3; }
    memcpy(dst, w, bytes);
    GlobalUnlock(mem);
    free(w);
    /* Sem janela dona o EmptyClipboard deixaria o SetClipboardData falhar. */
    owner = CreateWindowExW(0, L"STATIC", NULL, 0, 0, 0, 0, 0, HWND_MESSAGE, NULL, NULL, NULL);
    if (owner != NULL && mclip_open(owner)) {
        if (EmptyClipboard() && SetClipboardData(CF_UNICODETEXT, mem) != NULL) {
            mem = NULL; /* agora é do sistema */
            rc = 0;
        }
        CloseClipboard();
    }
    if (owner != NULL) DestroyWindow(owner);
    if (mem != NULL) GlobalFree(mem);
    return rc;
}

static int64_t mclip_put_wide(const WCHAR *w, int count, uint8_t *out, uint64_t cap) {
    int n = count == 0 ? 0 : WideCharToMultiByte(CP_UTF8, 0, w, count, NULL, 0, NULL, NULL);
    if (count > 0 && n <= 0) return -3;
    if ((uint64_t)n <= cap && n > 0) (void)WideCharToMultiByte(CP_UTF8, 0, w, count, (char *)out, n, NULL, NULL);
    return n;
}

static int64_t mclip_text(uint8_t *out, uint64_t cap) {
    int64_t rc;
    size_t max, n = 0;
    HANDLE h = GetClipboardData(CF_UNICODETEXT);
    const WCHAR *w = h == NULL ? NULL : (const WCHAR *)GlobalLock(h);
    if (w == NULL) return -4;
    max = GlobalSize(h) / sizeof(WCHAR);
    while (n < max && w[n] != 0) n++;
    rc = n > 0x3fffffffu ? -3 : mclip_put_wide(w, (int)n, out, cap);
    GlobalUnlock(h);
    return rc;
}

/* Um caminho por linha. */
static int64_t mclip_files(uint8_t *out, uint64_t cap) {
    HDROP drop = (HDROP)GetClipboardData(CF_HDROP);
    UINT count, i;
    uint64_t total = 0;
    if (drop == NULL) return -4;
    count = DragQueryFileW(drop, 0xFFFFFFFFu, NULL, 0);
    for (i = 0; i < count; i++) {
        UINT n = DragQueryFileW(drop, i, NULL, 0);
        WCHAR *w = (WCHAR *)malloc(((size_t)n + 2u) * sizeof(WCHAR));
        int64_t put;
        if (w == NULL) return -3;
        (void)DragQueryFileW(drop, i, w, n + 1u);
        w[n] = L'\n';
        put = mclip_put_wide(w, (int)n + 1, total < cap ? out + total : out, total < cap ? cap - total : 0);
        free(w);
        if (put < 0) return put;
        total += (uint64_t)put;
    }
    return (int64_t)total;
}

/* PNG quando a origem oferece (guarda a transparência). */
static int64_t mclip_png(uint8_t *out, uint64_t cap) {
    HANDLE h = GetClipboardData(RegisterClipboardFormatW(L"PNG"));
    const void *src = h == NULL ? NULL : GlobalLock(h);
    size_t n;
    if (src == NULL) return -4;
    n = GlobalSize(h);
    if (n > 0 && n <= cap) memcpy(out, src, n);
    GlobalUnlock(h);
    return n == 0 ? -4 : (int64_t)n;
}

/* O bitmap do clipboard como arquivo BMP de 24 bits. */
static int64_t mclip_bmp(uint8_t *out, uint64_t cap) {
    HBITMAP bmp = (HBITMAP)GetClipboardData(CF_BITMAP);
    BITMAP info;
    BITMAPFILEHEADER fh;
    BITMAPINFOHEADER ih;
    BITMAPINFO bi;
    HDC dc;
    uint64_t body, total;
    int lines;
    if (bmp == NULL || GetObjectW(bmp, sizeof(info), &info) == 0) return -4;
    if (info.bmWidth <= 0 || info.bmHeight <= 0) return -4;
    body = (((uint64_t)info.bmWidth * 3u + 3u) & ~(uint64_t)3u) * (uint64_t)info.bmHeight;
    total = sizeof(fh) + sizeof(ih) + body;
    if (total > 0x7fffffffu) return -3;
    if (total > cap) return (int64_t)total;
    memset(&ih, 0, sizeof(ih));
    ih.biSize = sizeof(ih);
    ih.biWidth = info.bmWidth;
    ih.biHeight = info.bmHeight;
    ih.biPlanes = 1;
    ih.biBitCount = 24;
    ih.biCompression = BI_RGB;
    ih.biSizeImage = (DWORD)body;
    memset(&fh, 0, sizeof(fh));
    fh.bfType = 0x4D42;
    fh.bfSize = (DWORD)total;
    fh.bfOffBits = sizeof(fh) + sizeof(ih);
    memset(&bi, 0, sizeof(bi));
    bi.bmiHeader = ih;
    dc = GetDC(NULL);
    if (dc == NULL) return -3;
    lines = GetDIBits(dc, bmp, 0, (UINT)info.bmHeight, out + fh.bfOffBits, &bi, DIB_RGB_COLORS);
    ReleaseDC(NULL, dc);
    if (lines != info.bmHeight) return -3;
    memcpy(out, &fh, sizeof(fh));
    memcpy(out + sizeof(fh), &ih, sizeof(ih));
    return (int64_t)total;
}

/* kind: 1 texto, 2 arquivos, 3 PNG, 4 bitmap. */
int64_t mudae_crop_os_clip_read(int32_t kind, uint8_t *out, uint64_t cap) {
    int64_t rc = -4;
    UINT format = kind == 1 ? CF_UNICODETEXT : kind == 2 ? CF_HDROP : kind == 3 ? RegisterClipboardFormatW(L"PNG") : CF_BITMAP;
    if (!IsClipboardFormatAvailable(format)) return -4;
    if (!mclip_open(NULL)) return -3;
    if (kind == 1) rc = mclip_text(out, cap);
    if (kind == 2) rc = mclip_files(out, cap);
    if (kind == 3) rc = mclip_png(out, cap);
    if (kind == 4) rc = mclip_bmp(out, cap);
    CloseClipboard();
    return rc;
}

/* Só link da web: o alvo vem do histórico, e abrir outra coisa executaria. */
int32_t mudae_crop_os_shell_open_link(const uint8_t *uri, uint64_t len) {
    WCHAR *w = mclip_wide(uri, len);
    INT_PTR rc;
    if (w == NULL) return -3;
    if (_wcsnicmp(w, L"https://", 8) != 0 && _wcsnicmp(w, L"http://", 7) != 0) { free(w); return -3; }
    rc = (INT_PTR)ShellExecuteW(NULL, L"open", w, NULL, NULL, SW_SHOWNORMAL);
    free(w);
    return rc > 32 ? 0 : -3;
}

/* Abre a pasta com o arquivo selecionado. */
int32_t mudae_crop_os_shell_reveal(const uint8_t *path, uint64_t len) {
    WCHAR *w = mclip_wide(path, len);
    PIDLIST_ABSOLUTE item = NULL;
    WCHAR *c;
    HRESULT init, hr;
    if (w == NULL) return -3;
    for (c = w; *c != 0; c++) if (*c == L'/') *c = L'\\';
    init = CoInitializeEx(NULL, COINIT_APARTMENTTHREADED);
    hr = SHParseDisplayName(w, NULL, &item, 0, NULL);
    if (SUCCEEDED(hr)) {
        hr = SHOpenFolderAndSelectItems(item, 0, NULL, 0);
        CoTaskMemFree(item);
    }
    if (SUCCEEDED(init)) CoUninitialize();
    free(w);
    return SUCCEEDED(hr) ? 0 : -3;
}

#else

int64_t mudae_crop_os_clip_write_text(const uint8_t *text, uint64_t len) { (void)text; (void)len; return -2; }
int64_t mudae_crop_os_clip_read(int32_t kind, uint8_t *out, uint64_t cap) { (void)kind; (void)out; (void)cap; return -2; }
int32_t mudae_crop_os_shell_open_link(const uint8_t *uri, uint64_t len) { (void)uri; (void)len; return -2; }
int32_t mudae_crop_os_shell_reveal(const uint8_t *path, uint64_t len) { (void)path; (void)len; return -2; }

#endif

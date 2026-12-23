/*
 * Portao G4 (issue #32): prova que o Windows entrega arquivos arrastados a
 * um C pequeno nosso, varios de uma vez, com espacos e acentos no caminho.
 *
 * Escolha desta prova: o C cria uma janela Win32 propria como alvo de drop
 * (`DragAcceptFiles` + `WM_DROPFILES`). A janela do Blood (`pkg/ui`) nao
 * trata `WM_DROPFILES`, e `DragAcceptFiles`/`WM_DROPFILES` entrega a mensagem
 * ao WndProc da janela alvo, entao um C de outro processo nao a receberia.
 * O que o C faz em relacao a janela do Blood: acha o HWND pelo titulo/classe
 * (`BloodUiWindowClass`), loga o handle e, a cada drop, acorda a janela com
 * `WM_APP + 1` (o wake do shell do Blood) e registra o aviso no log.
 *
 * No app final o C fica ligado ao proprio executavel Blood (`mudae_crop.os`,
 * FFI) e roda na thread da UI: ai pode registrar o alvo na propria janela do
 * Blood (`RegisterDragDrop`/OLE ou subclassing de `WM_DROPFILES`) e avisar o
 * app pela fila + `blood_ui_post_event`. Descartavel de proposito.
 */
#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#define _CRT_SECURE_NO_WARNINGS

#include <windows.h>
#include <shellapi.h>
#include <fcntl.h>
#include <io.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>

#define G4_TIMER_POLL 1u
#define G4_POLL_MS 200u

static FILE *g_log = NULL;
static HWND g_blood = NULL;
static bool g_blood_searched = false;
static LPCWSTR g_blood_class = L"BloodUiWindowClass";
static LPCWSTR g_blood_title = L"Blood G2 Windows Harness";
static LPCWSTR g_title = L"Blood G4 Drop Target";
static uint64_t g_drop_seq = 0u;
static ULONGLONG g_deadline_ms = 0u;

static void emit(const char *s, size_t n) {
    if (n == 0u) return;
    (void)fwrite(s, 1u, n, stdout);
    (void)fflush(stdout);
    if (g_log) {
        (void)fwrite(s, 1u, n, g_log);
        (void)fflush(g_log);
    }
}

static void log_line(const char *fmt, ...) {
    char buf[1024];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    if (n < 0) return;
    size_t len = (size_t)n < sizeof(buf) ? (size_t)n : sizeof(buf) - 1u;
    emit(buf, len);
    emit("\n", 1u);
}

static char *wide_to_utf8(const wchar_t *w) {
    if (!w) return NULL;
    int n = WideCharToMultiByte(CP_UTF8, 0u, w, -1, NULL, 0, NULL, NULL);
    if (n <= 0) return NULL;
    char *out = (char *)malloc((size_t)n);
    if (!out) return NULL;
    (void)WideCharToMultiByte(CP_UTF8, 0u, w, -1, out, n, NULL, NULL);
    return out;
}

static void log_wide(const char *prefix, const wchar_t *w) {
    emit(prefix, strlen(prefix));
    char *u = wide_to_utf8(w);
    if (u) {
        emit(u, strlen(u));
        free(u);
    } else {
        emit("<utf8-error>", 12u);
    }
    emit("\n", 1u);
}

static void poll_blood(void) {
    HWND h = FindWindowW(g_blood_class, g_blood_title);
    if (h == g_blood) {
        if (!h && !g_blood_searched) {
            g_blood_searched = true;
            log_line("g4: blood_wait class_search=true (janela do Blood ainda nao apareceu)");
        }
        return;
    }
    g_blood = h;
    g_blood_searched = true;
    if (!h) {
        log_line("g4: blood_lost");
        return;
    }
    DWORD pid = 0u;
    (void)GetWindowThreadProcessId(h, &pid);
    RECT wr = { 0, 0, 0, 0 };
    RECT cr = { 0, 0, 0, 0 };
    (void)GetWindowRect(h, &wr);
    (void)GetClientRect(h, &cr);
    log_line("g4: blood_found hwnd=0x%llX pid=%lu rect=%ld,%ld,%ld,%ld client=%ldx%ld",
         (unsigned long long)(uintptr_t)h, (unsigned long)pid,
         (long)wr.left, (long)wr.top, (long)wr.right, (long)wr.bottom,
         (long)cr.right, (long)cr.bottom);
}

static void handle_drop(HDROP drop) {
    UINT count = DragQueryFileW(drop, 0xFFFFFFFFu, NULL, 0u);
    uint64_t seq = ++g_drop_seq;
    log_line("g4: drop seq=%llu count=%u", (unsigned long long)seq, count);
    for (UINT i = 0u; i < count; i++) {
        UINT len = DragQueryFileW(drop, i, NULL, 0u);
        if (len == 0u) {
            log_line("g4: path seq=%llu idx=%u value=<empty>",
                 (unsigned long long)seq, i);
            continue;
        }
        wchar_t *path = (wchar_t *)malloc(((size_t)len + 1u) * sizeof(wchar_t));
        if (!path) {
            log_line("g4: path seq=%llu idx=%u value=<oom>",
                 (unsigned long long)seq, i);
            continue;
        }
        UINT got = DragQueryFileW(drop, i, path, len + 1u);
        if (got == 0u) {
            log_line("g4: path seq=%llu idx=%u value=<read-error>",
                 (unsigned long long)seq, i);
        } else {
            char prefix[128];
            (void)snprintf(prefix, sizeof(prefix),
                           "g4: path seq=%llu idx=%u value=",
                           (unsigned long long)seq, i);
            log_wide(prefix, path);
        }
        free(path);
    }
    DragFinish(drop);

    poll_blood();
    BOOL posted = FALSE;
    if (g_blood && IsWindow(g_blood)) {
        posted = PostMessageW(g_blood, WM_APP + 1u, 0u, 0u);
    }
    log_line("g4: notify seq=%llu count=%u blood_hwnd=0x%llX wake=%s",
         (unsigned long long)seq, count,
         (unsigned long long)(uintptr_t)g_blood,
         posted ? "true" : "false");
}

static void paint_hint(HWND hwnd) {
    PAINTSTRUCT ps;
    HDC dc = BeginPaint(hwnd, &ps);
    RECT rc;
    if (dc && GetClientRect(hwnd, &rc)) {
        wchar_t text[160];
        (void)swprintf(text, 160u,
                       L"Solte arquivos (PNG/GIF/MP4) nesta janela\nDrops recebidos: %llu",
                       (unsigned long long)g_drop_seq);
        (void)SetBkMode(dc, TRANSPARENT);
        (void)SetTextColor(dc, GetSysColor(COLOR_WINDOWTEXT));
        (void)DrawTextW(dc, text, -1, &rc, DT_CENTER | DT_VCENTER | DT_WORDBREAK);
    }
    EndPaint(hwnd, &ps);
}

static LRESULT CALLBACK g4_wndproc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    switch (msg) {
        case WM_DROPFILES:
            handle_drop((HDROP)wp);
            InvalidateRect(hwnd, NULL, TRUE);
            return 0;
        case WM_TIMER:
            if (wp == G4_TIMER_POLL) {
                poll_blood();
                if (g_deadline_ms != 0u && GetTickCount64() >= g_deadline_ms) {
                    (void)PostMessageW(hwnd, WM_CLOSE, 0u, 0);
                }
            }
            return 0;
        case WM_PAINT:
            paint_hint(hwnd);
            return 0;
        case WM_CLOSE:
            (void)DestroyWindow(hwnd);
            return 0;
        case WM_DESTROY:
            PostQuitMessage(0);
            return 0;
        default:
            return DefWindowProcW(hwnd, msg, wp, lp);
    }
}

static bool arg_is(const wchar_t *arg, const wchar_t *name) {
    return wcscmp(arg, name) == 0;
}

static bool open_log(const wchar_t *path) {
    g_log = _wfopen(path, L"wb");
    if (!g_log) return false;
    (void)_setmode(_fileno(g_log), _O_BINARY);
    return true;
}

static void usage(const wchar_t *argv0) {
    fwprintf(stderr,
             L"uso: %ls [--log arquivo] [--title titulo] "
             L"[--blood-title titulo] [--blood-class classe] [--seconds n]\n",
             argv0);
}

int wmain(int argc, wchar_t **argv) {
    const wchar_t *log_path = L"g4-drop.log";
    LPCWSTR blood_title_arg = g_blood_title;
    LPCWSTR blood_class_arg = g_blood_class;
    ULONGLONG seconds = 0u;

    for (int i = 1; i < argc; i++) {
        if (arg_is(argv[i], L"--log") && i + 1 < argc) {
            log_path = argv[++i];
        } else if (arg_is(argv[i], L"--title") && i + 1 < argc) {
            g_title = argv[++i];
        } else if (arg_is(argv[i], L"--blood-title") && i + 1 < argc) {
            blood_title_arg = argv[++i];
        } else if (arg_is(argv[i], L"--blood-class") && i + 1 < argc) {
            blood_class_arg = argv[++i];
        } else if (arg_is(argv[i], L"--seconds") && i + 1 < argc) {
            seconds = wcstoull(argv[++i], NULL, 10);
        } else {
            usage(argv[0]);
            return 2;
        }
    }
    g_blood_class = blood_class_arg;
    g_blood_title = (blood_title_arg && blood_title_arg[0] != L'\0') ? blood_title_arg : NULL;

    (void)_setmode(_fileno(stdout), _O_BINARY);
    if (!open_log(log_path)) {
        fwprintf(stderr, L"g4: nao foi possivel abrir o log %ls\n", log_path);
        return 3;
    }

    log_line("g4: start pid=%lu", (unsigned long)GetCurrentProcessId());
    log_wide("g4: param log=", log_path);
    log_wide("g4: param title=", g_title);
    log_wide("g4: param blood_class=", g_blood_class);
    if (g_blood_title) log_wide("g4: param blood_title=", g_blood_title);
    else log_line("g4: param blood_title=<any>");

    HINSTANCE inst = GetModuleHandleW(NULL);
    WNDCLASSEXW wc;
    memset(&wc, 0, sizeof(wc));
    wc.cbSize = sizeof(wc);
    wc.style = CS_HREDRAW | CS_VREDRAW;
    wc.lpfnWndProc = g4_wndproc;
    wc.hInstance = inst;
    wc.hCursor = LoadCursorW(NULL, IDC_ARROW);
    wc.hbrBackground = (HBRUSH)(COLOR_WINDOW + 1);
    wc.lpszClassName = L"BloodG4DropTargetClass";
    if (!RegisterClassExW(&wc) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) {
        log_line("g4: register_class failed err=%lu", (unsigned long)GetLastError());
        if (g_log) fclose(g_log);
        return 4;
    }

    HWND hwnd = CreateWindowExW(
        0u,
        wc.lpszClassName,
        g_title,
        WS_OVERLAPPEDWINDOW | WS_VISIBLE,
        CW_USEDEFAULT, CW_USEDEFAULT, 800, 600,
        NULL, NULL, inst, NULL
    );
    if (!hwnd) {
        log_line("g4: create_window failed err=%lu", (unsigned long)GetLastError());
        if (g_log) fclose(g_log);
        return 5;
    }

    DragAcceptFiles(hwnd, TRUE);
    LONG_PTR exstyle = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
    bool accept_ok = (exstyle & WS_EX_ACCEPTFILES) != 0;
    log_line("g4: ready hwnd=0x%llX accept_files=%s",
         (unsigned long long)(uintptr_t)hwnd, accept_ok ? "true" : "false");
    if (!accept_ok) {
        log_line("g4: drag_accept_files failed err=%lu", (unsigned long)GetLastError());
        (void)DestroyWindow(hwnd);
        if (g_log) fclose(g_log);
        return 6;
    }

    if (seconds > 0u) {
        g_deadline_ms = GetTickCount64() + seconds * 1000u;
    }
    (void)SetTimer(hwnd, G4_TIMER_POLL, G4_POLL_MS, NULL);
    poll_blood();
    ShowWindow(hwnd, SW_SHOW);
    UpdateWindow(hwnd);

    MSG msg;
    while (GetMessageW(&msg, NULL, 0u, 0u) > 0) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }
    log_line("g4: exit drops=%llu", (unsigned long long)g_drop_seq);
    if (g_log) {
        fflush(g_log);
        fclose(g_log);
        g_log = NULL;
    }
    return 0;
}

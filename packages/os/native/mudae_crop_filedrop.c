/*
 * Arquivos arrastados sobre a janela no Windows (issue #59, O2).
 *
 * Molde do portao G4 (issue #32, tools/g4): la no harness o C achava a
 * janela do Blood e a acordava com WM_APP + 1 a cada drop. Aqui o C roda
 * dentro do proprio app (pacote mudae_crop.os), na thread da UI, e faz a
 * parte que o G4 so podia simular: registra um alvo OLE IDropTarget na
 * propria janela do Blood (classe BloodUiWindowClass, achada entre as
 * janelas da thread atual). DragEnter entrega a contagem antes de soltar
 * (destaque + contagem de O2), DragLeave limpa, Drop extrai os caminhos
 * com DragQueryFileW (buffers pelo tamanho devolvido, sem MAX_PATH) e
 * converte para UTF-8.
 *
 * Eventos vao para uma fila protegida por SRWLOCK; a cada evento o C
 * acorda a janela com PostMessageW(hwnd, WM_APP + 1) — o mesmo sinal de
 * wake que blood_ui_post_event usa por dentro (signal_wake_post_hwnd no
 * shell do Blood), sem este pacote depender do simbolo da ui. O wake so
 * interrompe a espera do poll_window; o laco do Blood drena a fila com
 * mudae_crop_os_filedrop_poll a cada volta.
 *
 * Contrato FFI (o mesmo nos dois sistemas; fora do Windows tudo -2):
 *   register   0 registrado, -2 plataforma sem o servico, -3 falha do host
 *   unregister 0 (idempotente)
 *   pending    tipo do evento do topo da fila (1 enter, 2 leave, 3 drop) ou 0
 *   poll       bytes escritos; 0 fila vazia; -2 sem servico;
 *              -3 evento maior que o buffer (descartado inteiro)
 * Um evento codificado: "enter <n>\n", "leave\n" ou
 * "drop <n>\n<caminho>\n..." (caminho valido nunca tem quebra de linha).
 *
 * UIPI: app elevado nao recebe arraste do Explorer comum (e vice-versa) —
 * o OLE entre niveis de integridade e restrito pelo Windows, e nenhum
 * filtro de mensagem resolve. O app roda nao elevado, como o original.
 *
 * Tetos hostis: no maximo MDROP_MAX_PATHS caminhos por drop, fila de
 * MDROP_QUEUE_CAP eventos; DragOver nao re-consulta o IDataObject (a
 * contagem e fixa durante o arraste) e Enter repetido funde no topo.
 */
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>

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

#include <windows.h>
#include <objbase.h>
#include <objidl.h>
#include <shellapi.h>

#define MDROP_MAX_PATHS 256u
#define MDROP_QUEUE_CAP 64u
#define MDROP_EV_ENTER 1
#define MDROP_EV_LEAVE 2
#define MDROP_EV_DROP 3
#define MDROP_WAKE_MSG (WM_APP + 1u)

typedef struct {
    int32_t kind;
    uint32_t count;
    char **paths;
    uint32_t npaths;
} mdrop_event_t;

static SRWLOCK g_mu = SRWLOCK_INIT;
static mdrop_event_t g_queue[MDROP_QUEUE_CAP];
static size_t g_qhead = 0u;
static size_t g_qlen = 0u;
static HWND g_hwnd = NULL;
static bool g_registered = false;
static bool g_ole_inited_by_us = false;
static volatile LONG g_refcount = 1;
static uint32_t g_drag_count = 0u;

static const GUID MDROP_IID_IUnknown =
    { 0x00000000u, 0x0000u, 0x0000u, { 0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46 } };
static const GUID MDROP_IID_IDropTarget =
    { 0x00000122u, 0x0000u, 0x0000u, { 0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46 } };

static void mdrop_free_event(mdrop_event_t *ev) {
    if (ev->paths != NULL) {
        for (uint32_t i = 0u; i < ev->npaths; i++) free(ev->paths[i]);
        free(ev->paths);
    }
    ev->paths = NULL;
    ev->npaths = 0u;
    ev->count = 0u;
}

static void mdrop_wake(void) {
    if (g_hwnd != NULL && IsWindow(g_hwnd)) {
        (void)PostMessageW(g_hwnd, MDROP_WAKE_MSG, 0u, 0);
    }
}

/* Enfileira assumindo a posse de `paths` (libera em caso de recusa). */
static void mdrop_enqueue(int32_t kind, uint32_t count, char **paths, uint32_t npaths) {
    bool queued = false;
    AcquireSRWLockExclusive(&g_mu);
    if (kind == MDROP_EV_ENTER && g_qlen > 0u) {
        size_t tail = (g_qhead + g_qlen - 1u) % MDROP_QUEUE_CAP;
        if (g_queue[tail].kind == MDROP_EV_ENTER) {
            g_queue[tail].count = count;
            queued = true;
        }
    }
    if (!queued && g_qlen >= MDROP_QUEUE_CAP) {
        if (kind == MDROP_EV_DROP) {
            /* Drop nao se perde em silencio: sai o evento mais antigo. */
            mdrop_free_event(&g_queue[g_qhead]);
            g_qhead = (g_qhead + 1u) % MDROP_QUEUE_CAP;
            g_qlen -= 1u;
        } else {
            mdrop_free_event(&(mdrop_event_t){ .kind = kind, .count = count, .paths = paths, .npaths = npaths });
            paths = NULL;
            ReleaseSRWLockExclusive(&g_mu);
            return;
        }
    }
    if (!queued) {
        size_t at = (g_qhead + g_qlen) % MDROP_QUEUE_CAP;
        g_queue[at].kind = kind;
        g_queue[at].count = count;
        g_queue[at].paths = paths;
        g_queue[at].npaths = npaths;
        g_qlen += 1u;
    }
    ReleaseSRWLockExclusive(&g_mu);
    mdrop_wake();
}

static bool mdrop_count_hdrop(IDataObject *data, uint32_t *out_count) {
    FORMATETC fe;
    STGMEDIUM med;
    if (data == NULL || out_count == NULL) return false;
    fe.cfFormat = CF_HDROP;
    fe.ptd = NULL;
    fe.dwAspect = DVASPECT_CONTENT;
    fe.lindex = -1;
    fe.tymed = TYMED_HGLOBAL;
    memset(&med, 0, sizeof(med));
    if (FAILED(data->lpVtbl->QueryGetData(data, &fe))) return false;
    if (FAILED(data->lpVtbl->GetData(data, &fe, &med))) return false;
    if (med.tymed != TYMED_HGLOBAL || med.hGlobal == NULL) {
        ReleaseStgMedium(&med);
        return false;
    }
    UINT n = DragQueryFileW((HDROP)med.hGlobal, 0xFFFFFFFFu, NULL, 0u);
    ReleaseStgMedium(&med);
    *out_count = n;
    return true;
}

static HRESULT STDMETHODCALLTYPE mdrop_query_interface(
    IDropTarget *self, REFIID riid, void **ppv
) {
    if (ppv == NULL) return E_POINTER;
    *ppv = NULL;
    if (IsEqualGUID(riid, &MDROP_IID_IUnknown) || IsEqualGUID(riid, &MDROP_IID_IDropTarget)) {
        *ppv = (void *)self;
        (void)InterlockedIncrement(&g_refcount);
        return S_OK;
    }
    return E_NOINTERFACE;
}

static ULONG STDMETHODCALLTYPE mdrop_add_ref(IDropTarget *self) {
    (void)self;
    return (ULONG)InterlockedIncrement(&g_refcount);
}

static ULONG STDMETHODCALLTYPE mdrop_release(IDropTarget *self) {
    (void)self;
    return (ULONG)InterlockedDecrement(&g_refcount);
}

static HRESULT STDMETHODCALLTYPE mdrop_drag_enter(
    IDropTarget *self, IDataObject *data, DWORD keys, POINTL pt, DWORD *effect
) {
    uint32_t count = 0u;
    (void)self;
    (void)keys;
    (void)pt;
    if (effect == NULL) return E_POINTER;
    *effect = DROPEFFECT_NONE;
    if (mdrop_count_hdrop(data, &count) && count > 0u) {
        g_drag_count = count;
        mdrop_enqueue(MDROP_EV_ENTER, count, NULL, 0u);
        *effect = DROPEFFECT_COPY;
    }
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE mdrop_drag_over(
    IDropTarget *self, DWORD keys, POINTL pt, DWORD *effect
) {
    (void)self;
    (void)keys;
    (void)pt;
    if (effect == NULL) return E_POINTER;
    *effect = g_drag_count > 0u ? DROPEFFECT_COPY : DROPEFFECT_NONE;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE mdrop_drag_leave(IDropTarget *self) {
    (void)self;
    g_drag_count = 0u;
    mdrop_enqueue(MDROP_EV_LEAVE, 0u, NULL, 0u);
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE mdrop_drop(
    IDropTarget *self, IDataObject *data, DWORD keys, POINTL pt, DWORD *effect
) {
    FORMATETC fe;
    STGMEDIUM med;
    char **paths = NULL;
    uint32_t kept = 0u;
    (void)self;
    (void)keys;
    (void)pt;
    if (effect == NULL) return E_POINTER;
    *effect = DROPEFFECT_NONE;
    g_drag_count = 0u;
    if (data == NULL) return S_OK;
    fe.cfFormat = CF_HDROP;
    fe.ptd = NULL;
    fe.dwAspect = DVASPECT_CONTENT;
    fe.lindex = -1;
    fe.tymed = TYMED_HGLOBAL;
    memset(&med, 0, sizeof(med));
    if (FAILED(data->lpVtbl->QueryGetData(data, &fe))) return S_OK;
    if (FAILED(data->lpVtbl->GetData(data, &fe, &med))) return S_OK;
    if (med.tymed != TYMED_HGLOBAL || med.hGlobal == NULL) {
        ReleaseStgMedium(&med);
        return S_OK;
    }
    {
        HDROP hdrop = (HDROP)med.hGlobal;
        UINT total = DragQueryFileW(hdrop, 0xFFFFFFFFu, NULL, 0u);
        if (total > MDROP_MAX_PATHS) total = MDROP_MAX_PATHS;
        if (total > 0u) {
            paths = (char **)calloc((size_t)total, sizeof(char *));
        }
        for (UINT i = 0u; paths != NULL && i < total; i++) {
            UINT len = DragQueryFileW(hdrop, i, NULL, 0u);
            if (len == 0u) continue;
            wchar_t *wide = (wchar_t *)malloc(((size_t)len + 1u) * sizeof(wchar_t));
            int need = 0;
            char *utf8 = NULL;
            if (wide == NULL) continue;
            if (DragQueryFileW(hdrop, i, wide, len + 1u) == 0u) {
                free(wide);
                continue;
            }
            need = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, wide, (int)len, NULL, 0, NULL, NULL);
            if (need <= 0) {
                free(wide);
                continue;
            }
            utf8 = (char *)malloc((size_t)need);
            if (utf8 == NULL) {
                free(wide);
                continue;
            }
            if (WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, wide, (int)len, utf8, need, NULL, NULL) != need) {
                free(wide);
                free(utf8);
                continue;
            }
            free(wide);
            paths[kept] = utf8;
            kept += 1u;
        }
    }
    ReleaseStgMedium(&med);
    if (kept > 0u) {
        mdrop_enqueue(MDROP_EV_DROP, kept, paths, kept);
        *effect = DROPEFFECT_COPY;
    } else {
        free(paths);
    }
    return S_OK;
}

static const IDropTargetVtbl MDROP_VTBL = {
    mdrop_query_interface,
    mdrop_add_ref,
    mdrop_release,
    mdrop_drag_enter,
    mdrop_drag_over,
    mdrop_drag_leave,
    mdrop_drop,
};

typedef struct {
    const IDropTargetVtbl *lpVtbl;
} mdrop_target_t;

static mdrop_target_t g_target = { &MDROP_VTBL };

static BOOL CALLBACK mdrop_find_window(HWND hwnd, LPARAM lp) {
    wchar_t cls[64];
    HWND *found = (HWND *)lp;
    if (GetClassNameW(hwnd, cls, 64) > 0 && wcscmp(cls, L"BloodUiWindowClass") == 0) {
        *found = hwnd;
        return FALSE;
    }
    return TRUE;
}

int32_t mudae_crop_os_filedrop_register(void) {
    HWND found = NULL;
    HRESULT hr;
    bool ole_ours = false;
    if (g_registered) return 0;
    (void)EnumThreadWindows(GetCurrentThreadId(), mdrop_find_window, (LPARAM)&found);
    if (found == NULL) found = FindWindowW(L"BloodUiWindowClass", NULL);
    if (found == NULL || !IsWindow(found)) return -3;
    hr = OleInitialize(NULL);
    if (hr == S_OK) {
        ole_ours = true;
    } else if (hr != (HRESULT)0x80010106L) {
        return -3;
    }
    hr = RegisterDragDrop(found, (IDropTarget *)&g_target);
    if (FAILED(hr)) {
        if (ole_ours) (void)OleUninitialize();
        return -3;
    }
    g_hwnd = found;
    g_registered = true;
    g_ole_inited_by_us = ole_ours;
    return 0;
}

int32_t mudae_crop_os_filedrop_unregister(void) {
    if (!g_registered) return 0;
    (void)RevokeDragDrop(g_hwnd);
    (void)IDropTarget_Release((IDropTarget *)&g_target);
    AcquireSRWLockExclusive(&g_mu);
    while (g_qlen > 0u) {
        mdrop_free_event(&g_queue[g_qhead]);
        g_qhead = (g_qhead + 1u) % MDROP_QUEUE_CAP;
        g_qlen -= 1u;
    }
    ReleaseSRWLockExclusive(&g_mu);
    if (g_ole_inited_by_us) (void)OleUninitialize();
    g_ole_inited_by_us = false;
    g_registered = false;
    g_hwnd = NULL;
    g_drag_count = 0u;
    return 0;
}

int32_t mudae_crop_os_filedrop_pending(void) {
    int32_t kind = 0;
    AcquireSRWLockExclusive(&g_mu);
    if (g_qlen > 0u) kind = g_queue[g_qhead].kind;
    ReleaseSRWLockExclusive(&g_mu);
    return kind;
}

int32_t mudae_crop_os_filedrop_poll(uint8_t *out, uint64_t out_cap) {
    mdrop_event_t ev;
    char header[64];
    int header_len;
    uint64_t total = 0u;
    uint64_t at = 0u;
    if (out == NULL || out_cap == 0u || out_cap > (uint64_t)INT32_MAX) return -3;
    AcquireSRWLockExclusive(&g_mu);
    if (g_qlen == 0u) {
        ReleaseSRWLockExclusive(&g_mu);
        return 0;
    }
    ev = g_queue[g_qhead];
    if (ev.kind == MDROP_EV_ENTER) {
        header_len = _snprintf_s(header, sizeof(header), _TRUNCATE, "enter %u\n", (unsigned)ev.count);
    } else if (ev.kind == MDROP_EV_LEAVE) {
        header_len = _snprintf_s(header, sizeof(header), _TRUNCATE, "leave\n");
    } else {
        header_len = _snprintf_s(header, sizeof(header), _TRUNCATE, "drop %u\n", (unsigned)ev.npaths);
    }
    if (header_len < 0) header_len = 0;
    total = (uint64_t)header_len;
    for (uint32_t i = 0u; i < ev.npaths; i++) {
        total += (uint64_t)strlen(ev.paths[i]) + 1u;
    }
    /* O evento sai da fila de qualquer jeito: ou cabe inteiro ou some. */
    g_queue[g_qhead].paths = NULL;
    g_queue[g_qhead].npaths = 0u;
    g_queue[g_qhead].count = 0u;
    g_qhead = (g_qhead + 1u) % MDROP_QUEUE_CAP;
    g_qlen -= 1u;
    ReleaseSRWLockExclusive(&g_mu);
    if (total > out_cap) {
        mdrop_free_event(&ev);
        return -3;
    }
    memcpy(out + at, header, (size_t)header_len);
    at += (uint64_t)header_len;
    for (uint32_t i = 0u; i < ev.npaths; i++) {
        size_t n = strlen(ev.paths[i]);
        memcpy(out + at, ev.paths[i], n);
        at += (uint64_t)n;
        out[at] = (uint8_t)'\n';
        at += 1u;
    }
    mdrop_free_event(&ev);
    return (int32_t)at;
}

#else

int32_t mudae_crop_os_filedrop_register(void) {
    return -2;
}

int32_t mudae_crop_os_filedrop_unregister(void) {
    return -2;
}

int32_t mudae_crop_os_filedrop_pending(void) {
    return -2;
}

int32_t mudae_crop_os_filedrop_poll(uint8_t *out, uint64_t out_cap) {
    (void)out;
    (void)out_cap;
    return -2;
}

#endif

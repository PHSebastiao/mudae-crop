/*
 * Stub C da camada nativa de mudae_crop.os (issue #29).
 *
 * Ele existe para provar que o bloco `ffi` do pacote e o compilador C
 * funcionam no Linux e no Windows. O código real (Http, Dialogs, Clip,
 * Shelf, Secrets, FileDrop, VideoTool e Upscaler) entra nas etapas
 * seguintes, sempre aqui em mudae_crop.os, em arquivos pequenos e revisados.
 */
#if !defined(_WIN32)
#define _DEFAULT_SOURCE
#endif
#include <stdint.h>
#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#else
#include <unistd.h>
#endif

uint32_t mudae_crop_os_abi_version(void) {
    return 1u;
}

/*
 * Pasta do executavel em UTF-8, com '/' e sem a barra final. Devolve o
 * tamanho, ou -1 quando o sistema nao responde ou o caminho nao cabe.
 */
int32_t mudae_crop_os_exe_dir(uint8_t *out, uint64_t out_cap) {
    if (out == NULL || out_cap < 2u || out_cap > (uint64_t)INT32_MAX) return -1;
    int32_t n = -1;
#if defined(_WIN32)
    static WCHAR wide[32768];
    DWORD len = GetModuleFileNameW(NULL, wide, 32768u);
    if (len == 0u || len >= 32768u) return -1;
    n = (int32_t)WideCharToMultiByte(
        CP_UTF8, WC_ERR_INVALID_CHARS, wide, (int)len, (char *)out, (int)out_cap, NULL, NULL
    );
    if (n <= 0) return -1;
    for (int32_t i = 0; i < n; i++) {
        if (out[i] == (uint8_t)'\\') out[i] = (uint8_t)'/';
    }
#else
    ssize_t got = readlink("/proc/self/exe", (char *)out, (size_t)out_cap);
    if (got <= 0 || (uint64_t)got >= out_cap) return -1;
    n = (int32_t)got;
#endif
    while (n > 0 && out[n - 1] != (uint8_t)'/') n--;
    if (n > 1) n--;
    return n > 0 ? n : -1;
}

/*
 * Stubs do portal XDG no Windows (issue #44): a implementação real fica em
 * mudae_crop_portal.c, ligada só no Linux (`linux: Link` em package.blood).
 * Aqui, só no Windows, os mesmos símbolos respondem -2 ("não suportado")
 * para a camada em Blood cair no diálogo nativo e nunca no portal.
 */
#if defined(_WIN32)

int32_t mudae_crop_os_dialog_open_file_portal(
    const uint8_t *title, uint64_t title_len,
    const uint8_t *filter_label, uint64_t filter_label_len,
    const uint8_t *exts, uint64_t exts_len,
    uint8_t *out, uint64_t out_cap
) {
    (void)title;
    (void)title_len;
    (void)filter_label;
    (void)filter_label_len;
    (void)exts;
    (void)exts_len;
    (void)out;
    (void)out_cap;
    return -2;
}

int32_t mudae_crop_os_dialog_open_files_portal(
    const uint8_t *title, uint64_t title_len,
    const uint8_t *filter_label, uint64_t filter_label_len,
    const uint8_t *exts, uint64_t exts_len,
    uint8_t *out, uint64_t out_cap
) {
    (void)title;
    (void)title_len;
    (void)filter_label;
    (void)filter_label_len;
    (void)exts;
    (void)exts_len;
    (void)out;
    (void)out_cap;
    return -2;
}

int32_t mudae_crop_os_dialog_choose_folder_portal(
    const uint8_t *title, uint64_t title_len,
    uint8_t *out, uint64_t out_cap
) {
    (void)title;
    (void)title_len;
    (void)out;
    (void)out_cap;
    return -2;
}

int32_t mudae_crop_os_portal_open_uri(
    const uint8_t *uri, uint64_t uri_len,
    uint8_t *out, uint64_t out_cap
) {
    (void)uri;
    (void)uri_len;
    (void)out;
    (void)out_cap;
    return -2;
}

#endif

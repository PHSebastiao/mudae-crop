/*
 * Stub C da camada nativa de mudae_crop.os (issue #29).
 *
 * Ele existe para provar que o bloco `ffi` do pacote e o compilador C
 * funcionam no Linux e no Windows. O código real (Http, Dialogs, Clip,
 * Shelf, Secrets, FileDrop, VideoTool e Upscaler) entra nas etapas
 * seguintes, sempre aqui em mudae_crop.os, em arquivos pequenos e revisados.
 */
#include <stdint.h>

uint32_t mudae_crop_os_abi_version(void) {
    return 1u;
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

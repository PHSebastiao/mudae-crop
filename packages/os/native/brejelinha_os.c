/*
 * Stub C da camada nativa de brejelinha.os (issue #29).
 *
 * Ele existe para provar que o bloco `ffi` do pacote e o compilador C
 * funcionam no Linux e no Windows. O código real (Http, Dialogs, Clip,
 * Shelf, Secrets, FileDrop, VideoTool e Upscaler) entra nas etapas
 * seguintes, sempre aqui em brejelinha.os, em arquivos pequenos e revisados.
 */
#include <stdint.h>

uint32_t brejelinha_os_abi_version(void) {
    return 1u;
}

/*
 * Cofre do token do Image Chest no Windows via DPAPI (issue #61, spec §13/§14).
 *
 * `CryptProtectData`/`CryptUnprotectData` sem UI (`CRYPTPROTECT_UI_FORBIDDEN`):
 * o blob resultante só é decodificado pelo mesmo usuário na mesma máquina e é
 * gravado em arquivo pela camada Blood (`mudae_crop.os.Secrets`). Sem
 * entropia extra: a proteção é a do usuário do Windows, como na spec.
 *
 * Contrato (o mesmo nos dois sistemas; no Linux responde -2):
 *   >= 0  bytes escritos em `out` (sem NUL)
 *   -1    falha (entrada inválida, buffer pequeno, DPAPI recusou)
 *   -2    plataforma sem DPAPI (a camada Blood usa `secret-tool` no Linux)
 *
 * O blob do DPAPI nunca é logado nem entra em mensagem de erro: em falha
 * esta camada devolve só o código, e a camada Blood traduz para `SecretError`
 * sem carregar dado nenhum.
 */
#include <stdint.h>
#include <string.h>

#if defined(_WIN32)

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif

#include <windows.h>
#include <wincrypt.h>

static int32_t mc_secret_crypt(
    const uint8_t *input, uint64_t input_len,
    uint8_t *out, uint64_t out_cap,
    int protect
) {
    if (out == NULL || out_cap == 0u || out_cap > (uint64_t)INT32_MAX) return -1;
    if (input == NULL && input_len > 0u) return -1;
    if (input_len > (uint64_t)INT32_MAX) return -1;

    DATA_BLOB in_blob;
    DATA_BLOB out_blob;
    in_blob.pbData = (BYTE *)input;
    in_blob.cbData = (DWORD)input_len;
    out_blob.pbData = NULL;
    out_blob.cbData = 0u;

    BOOL ok;
    if (protect) {
        ok = CryptProtectData(
            &in_blob, NULL, NULL, NULL, NULL, CRYPTPROTECT_UI_FORBIDDEN, &out_blob
        );
    } else {
        ok = CryptUnprotectData(
            &in_blob, NULL, NULL, NULL, NULL, CRYPTPROTECT_UI_FORBIDDEN, &out_blob
        );
    }
    if (!ok || out_blob.pbData == NULL) return -1;
    if ((uint64_t)out_blob.cbData > out_cap) {
        LocalFree(out_blob.pbData);
        return -1;
    }
    memcpy(out, out_blob.pbData, out_blob.cbData);
    int32_t written = (int32_t)out_blob.cbData;
    LocalFree(out_blob.pbData);
    return written;
}

#else

static int32_t mc_secret_crypt(
    const uint8_t *input, uint64_t input_len,
    uint8_t *out, uint64_t out_cap,
    int protect
) {
    (void)input;
    (void)input_len;
    (void)out;
    (void)out_cap;
    (void)protect;
    return -2;
}

#endif

int32_t mudae_crop_os_secret_protect(
    const uint8_t *input, uint64_t input_len,
    uint8_t *out, uint64_t out_cap
) {
    return mc_secret_crypt(input, input_len, out, out_cap, 1);
}

int32_t mudae_crop_os_secret_unprotect(
    const uint8_t *input, uint64_t input_len,
    uint8_t *out, uint64_t out_cap
) {
    return mc_secret_crypt(input, input_len, out, out_cap, 0);
}

/*
 * Portal XDG de arquivo/pasta e abertura de URI para a camada
 * `mudae_crop.os` no Linux (issue #44, spec §13).
 *
 * Usa o org.freedesktop.portal.FileChooser e o org.freedesktop.portal.OpenURI
 * via GIO/D-Bus na sessão: chama OpenFile do FileChooser (com a opção
 * `directory` para pasta — esta versão do portal não tem OpenDirectory),
 * assina o sinal Response do pedido e espera a resposta com os URIs. O
 * filtro por extensão não é passado ao portal (a spec do portal aceita, mas
 * o backend varia); ele vale no diálogo nativo do Windows e nos reservas
 * zenity/kdialog, montados em Blood. Backend antigo que ignore a opção
 * `directory` devolve um arquivo — a camada em Blood documenta e aceita
 * o caminho devolvido.
 *
 * Sem headers do GIO em tempo de compilação o arquivo vira um stub que
 * responde "não suportado" (-2) e a cadeia em Blood cai para zenity/
 * kdialog. A env MUDAE_CROP_NO_PORTAL=1 força o mesmo caminho (útil para
 * exercitar os reservas).
 *
 * O loop aninhado da resposta roda na thread do chamador: o app chama
 * estas funções do seu trabalhador de diálogos, nunca da thread da
 * janela, para o compositor não marcar o app como não responsivo
 * enquanto o seletor está aberto (issue #72).
 *
 * Contrato (o mesmo do diálogo nativo de mudae_crop_dialogs.c):
 *   >= 0  bytes escritos do caminho/URI em `out` (sem NUL)
 *   -1    cancelado pela pessoa
 *   -2    portal indisponível nesta sessão
 *   -3    falha do host ou saída maior que o buffer
 */
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#if defined(__has_include)
#if __has_include(<gio/gio.h>)
#define MUDAE_CROP_HAVE_GIO 1
#include <gio/gio.h>
#endif
#endif

#if defined(MUDAE_CROP_HAVE_GIO) && !defined(_WIN32)

#define MC_PORTAL_DEST "org.freedesktop.portal.Desktop"
#define MC_PORTAL_PATH "/org/freedesktop/portal/desktop"
#define MC_REQUEST_IFACE "org.freedesktop.portal.Request"
#define MC_CHOOSER_IFACE "org.freedesktop.portal.FileChooser"
#define MC_OPENURI_IFACE "org.freedesktop.portal.OpenURI"
#define MC_TIMEOUT_SEC 600u

typedef struct {
    GMainLoop *loop;
    const gchar *handle;
    gchar *uri;
    guint response;
    gboolean got;
    gboolean timed_out;
} mc_response_t;

static void mc_on_response(
    GDBusConnection *connection,
    const gchar *sender_name,
    const gchar *object_path,
    const gchar *interface_name,
    const gchar *signal_name,
    GVariant *parameters,
    gpointer user_data
) {
    mc_response_t *resp = (mc_response_t *)user_data;
    (void)connection;
    (void)sender_name;
    (void)interface_name;
    if (resp->got || resp->handle == NULL) return;
    if (object_path == NULL || strcmp(object_path, resp->handle) != 0) return;
    if (signal_name == NULL || strcmp(signal_name, "Response") != 0) return;

    GVariant *results = NULL;
    guint code = 2u;
    g_variant_get(parameters, "(u@a{sv})", &code, &results);
    resp->response = code;
    if (code == 0u && results != NULL) {
        const gchar *const *uris = NULL;
        if (g_variant_lookup(results, "uris", "^a&s", &uris) && uris != NULL && uris[0] != NULL) {
            /* Todos os URIs escolhidos (issue #56): cada um vira caminho e
               entra na resposta unido por '\n' — com um só, é o caminho
               puro, como antes. */
            GString *joined = g_string_new(NULL);
            for (gsize i = 0u; uris[i] != NULL; i++) {
                GFile *file = g_file_new_for_uri(uris[i]);
                gchar *path = g_file_get_path(file);
                if (path != NULL) {
                    if (joined->len > 0u) g_string_append_c(joined, '\n');
                    g_string_append(joined, path);
                    g_free(path);
                }
                g_object_unref(file);
            }
            resp->uri = g_string_free(joined, FALSE);
        }
    }
    if (results != NULL) g_variant_unref(results);
    resp->got = TRUE;
    g_main_loop_quit(resp->loop);
}

static gboolean mc_on_timeout(gpointer user_data) {
    mc_response_t *resp = (mc_response_t *)user_data;
    resp->timed_out = TRUE;
    g_main_loop_quit(resp->loop);
    return G_SOURCE_REMOVE;
}

static int32_t mc_copy_path(const gchar *path, uint8_t *out, uint64_t out_cap) {
    if (path == NULL || out == NULL || out_cap == 0u) return -3;
    size_t len = strlen(path);
    if (len == 0u || (uint64_t)len >= out_cap) return -3;
    memcpy(out, path, len);
    return (int32_t)len;
}

/* Roda um método do FileChooser que devolve handle e espera a Response. */
static int32_t mc_run_chooser(
    const gchar *title,
    gboolean directory,
    gboolean multiple,
    uint8_t *out,
    uint64_t out_cap
) {
    if (out == NULL || out_cap == 0u || out_cap > (uint64_t)INT32_MAX) return -3;
    const gchar *no_portal = getenv("MUDAE_CROP_NO_PORTAL");
    if (no_portal != NULL && no_portal[0] != '\0' && strcmp(no_portal, "0") != 0) return -2;

    GError *error = NULL;
    GDBusConnection *conn = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, &error);
    if (conn == NULL) {
        g_clear_error(&error);
        return -2;
    }

    static unsigned int counter = 0u;
    counter += 1u;
    gchar *token = g_strdup_printf("mudae_crop_%d_%u", (int)getpid(), counter);

    GVariantBuilder options;
    g_variant_builder_init(&options, G_VARIANT_TYPE("a{sv}"));
    g_variant_builder_add(&options, "{sv}", "handle_token", g_variant_new_string(token));
    g_variant_builder_add(&options, "{sv}", "multiple", g_variant_new_boolean(multiple));
    if (directory) {
        g_variant_builder_add(&options, "{sv}", "directory", g_variant_new_boolean(TRUE));
    }
    GVariant *options_v = g_variant_builder_end(&options);

    mc_response_t resp;
    memset(&resp, 0, sizeof(resp));
    resp.loop = g_main_loop_new(NULL, FALSE);
    resp.response = 2u;

    /* Sem filtro de object path: a Response sai de
       /org/freedesktop/portal/desktop/request/<sender>/<token>; o
       callback confere o handle recebido da chamada. */
    guint sub = g_dbus_connection_signal_subscribe(
        conn,
        NULL,
        MC_REQUEST_IFACE,
        "Response",
        NULL,
        NULL,
        G_DBUS_SIGNAL_FLAGS_NONE,
        mc_on_response,
        &resp,
        NULL
    );

    GVariant *call = g_dbus_connection_call_sync(
        conn,
        MC_PORTAL_DEST,
        MC_PORTAL_PATH,
        MC_CHOOSER_IFACE,
        "OpenFile",
        g_variant_new("(ss@a{sv})", "", title != NULL ? title : "", options_v),
        G_VARIANT_TYPE("(o)"),
        G_DBUS_CALL_FLAGS_NONE,
        30000,
        NULL,
        &error
    );
    /* options_v foi absorvido pelo "@" do formato da chamada. */

    int32_t result = -3;
    gchar *handle = NULL;
    if (call == NULL) {
        /* Método/serviço ausente devolve erro aqui: sem portal nesta sessão. */
        g_clear_error(&error);
        result = -2;
        goto cleanup;
    }
    {
        const gchar *path = NULL;
        g_variant_get(call, "(o)", &path);
        if (path == NULL) goto cleanup;
        handle = g_strdup(path);
        resp.handle = handle;
    }
    g_variant_unref(call);
    call = NULL;

    guint timeout_id = g_timeout_add_seconds(MC_TIMEOUT_SEC, mc_on_timeout, &resp);
    g_main_loop_run(resp.loop);
    g_source_remove(timeout_id);

    if (!resp.got) {
        result = resp.timed_out ? -1 : -3;
        goto cleanup;
    }
    if (resp.response == 1u) {
        result = -1;
        goto cleanup;
    }
    if (resp.response != 0u || resp.uri == NULL) {
        result = -3;
        goto cleanup;
    }
    {
        /* resp.uri já é o caminho (ou os caminhos unidos por '\n'). */
        result = mc_copy_path(resp.uri, out, out_cap);
    }

cleanup:
    if (call != NULL) g_variant_unref(call);
    if (sub != 0u) g_dbus_connection_signal_unsubscribe(conn, sub);
    if (handle != NULL) g_free(handle);
    if (resp.uri != NULL) g_free(resp.uri);
    g_main_loop_unref(resp.loop);
    g_free(token);
    g_object_unref(conn);
    return result;
}

static char *mc_utf8_dup(const uint8_t *src, uint64_t len) {
    if (len == 0u) return g_strdup("");
    if (src == NULL) return NULL;
    return g_strndup((const gchar *)src, (gsize)len);
}

int32_t mudae_crop_os_dialog_open_file_portal(
    const uint8_t *title, uint64_t title_len,
    const uint8_t *filter_label, uint64_t filter_label_len,
    const uint8_t *exts, uint64_t exts_len,
    uint8_t *out, uint64_t out_cap
) {
    (void)filter_label;
    (void)filter_label_len;
    (void)exts;
    (void)exts_len;
    gchar *title_s = mc_utf8_dup(title, title_len);
    if (title_s == NULL) return -3;
    int32_t result = mc_run_chooser(title_s, FALSE, FALSE, out, out_cap);
    g_free(title_s);
    return result;
}

/* Seleção múltipla (issue #56): opção `multiple` do portal ligada. */
int32_t mudae_crop_os_dialog_open_files_portal(
    const uint8_t *title, uint64_t title_len,
    const uint8_t *filter_label, uint64_t filter_label_len,
    const uint8_t *exts, uint64_t exts_len,
    uint8_t *out, uint64_t out_cap
) {
    (void)filter_label;
    (void)filter_label_len;
    (void)exts;
    (void)exts_len;
    gchar *title_s = mc_utf8_dup(title, title_len);
    if (title_s == NULL) return -3;
    int32_t result = mc_run_chooser(title_s, FALSE, TRUE, out, out_cap);
    g_free(title_s);
    return result;
}

int32_t mudae_crop_os_dialog_choose_folder_portal(
    const uint8_t *title, uint64_t title_len,
    uint8_t *out, uint64_t out_cap
) {
    gchar *title_s = mc_utf8_dup(title, title_len);
    if (title_s == NULL) return -3;
    int32_t result = mc_run_chooser(title_s, TRUE, FALSE, out, out_cap);
    g_free(title_s);
    return result;
}

int32_t mudae_crop_os_portal_open_uri(
    const uint8_t *uri, uint64_t uri_len,
    uint8_t *out, uint64_t out_cap
) {
    (void)out;
    (void)out_cap;
    const gchar *no_portal = getenv("MUDAE_CROP_NO_PORTAL");
    if (no_portal != NULL && no_portal[0] != '\0' && strcmp(no_portal, "0") != 0) return -2;
    gchar *uri_s = mc_utf8_dup(uri, uri_len);
    if (uri_s == NULL || uri_s[0] == '\0') {
        g_free(uri_s);
        return -3;
    }

    GError *error = NULL;
    GDBusConnection *conn = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, &error);
    if (conn == NULL) {
        g_clear_error(&error);
        g_free(uri_s);
        return -2;
    }

    static unsigned int counter = 0u;
    counter += 1u;
    gchar *token = g_strdup_printf("mudae_crop_uri_%d_%u", (int)getpid(), counter);
    GVariantBuilder options;
    g_variant_builder_init(&options, G_VARIANT_TYPE("a{sv}"));
    g_variant_builder_add(&options, "{sv}", "handle_token", g_variant_new_string(token));
    GVariant *options_v = g_variant_builder_end(&options);

    GVariant *call = g_dbus_connection_call_sync(
        conn,
        MC_PORTAL_DEST,
        MC_PORTAL_PATH,
        MC_OPENURI_IFACE,
        "OpenURI",
        g_variant_new("(ss@a{sv})", "", uri_s, options_v),
        G_VARIANT_TYPE("(o)"),
        G_DBUS_CALL_FLAGS_NONE,
        30000,
        NULL,
        &error
    );
    /* options_v foi absorvido pelo "@" do formato da chamada. */

    int32_t result = -3;
    if (call != NULL) {
        /* O handle volta na hora; a resposta do portal não é esperada:
           abrir o link é disparar-e-esquecer, como o xdg-open. */
        g_variant_unref(call);
        result = 0;
    } else {
        g_clear_error(&error);
        result = -2;
    }
    g_free(token);
    g_free(uri_s);
    g_object_unref(conn);
    return result;
}

#else /* sem GIO em tempo de compilação: stub não suportado */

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

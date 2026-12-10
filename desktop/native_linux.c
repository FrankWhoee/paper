#include <gtk/gtk.h>
#include <webkit2/webkit2.h>

extern void paperCloseRequested(void);

static gboolean on_delete(GtkWidget *widget, GdkEvent *event, gpointer data) {
    paperCloseRequested();
    return TRUE;   // the page saves, then the shell quits
}

void paper_setup(void *window, const char *lang) {
    g_signal_connect(G_OBJECT(window), "delete-event", G_CALLBACK(on_delete), NULL);
    WebKitWebContext *ctx = webkit_web_context_get_default();
    const gchar *langs[] = { lang, NULL };
    webkit_web_context_set_spell_checking_languages(ctx, langs);
    webkit_web_context_set_spell_checking_enabled(ctx, TRUE);
}

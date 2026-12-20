#include <gtk/gtk.h>
#include <webkit2/webkit2.h>

extern void paperCloseRequested(void);

static gboolean on_delete(GtkWidget *widget, GdkEvent *event, gpointer data) {
    paperCloseRequested();
    return TRUE;   // the page saves, then the shell quits
}

void paper_setup(void *window, const char *lang, const void *icon, int iconLen) {
    // the window and taskbar icon; an installed paper.desktop gives the menu its own
    GdkPixbufLoader *loader = gdk_pixbuf_loader_new();
    if (gdk_pixbuf_loader_write(loader, icon, iconLen, NULL) && gdk_pixbuf_loader_close(loader, NULL)) {
        GdkPixbuf *pb = gdk_pixbuf_loader_get_pixbuf(loader);
        if (pb) gtk_window_set_icon(GTK_WINDOW(window), pb);
    }
    g_object_unref(loader);
    g_set_prgname("paper");   // matches StartupWMClass in paper.desktop
    g_signal_connect(G_OBJECT(window), "delete-event", G_CALLBACK(on_delete), NULL);
    WebKitWebContext *ctx = webkit_web_context_get_default();
    const gchar *langs[] = { lang, NULL };
    webkit_web_context_set_spell_checking_languages(ctx, langs);
    webkit_web_context_set_spell_checking_enabled(ctx, TRUE);
}

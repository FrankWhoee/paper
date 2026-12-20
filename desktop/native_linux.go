package main

/*
#cgo linux pkg-config: gtk+-3.0 webkit2gtk-4.0
#include <stdlib.h>
void paper_setup(void *window, const char *lang, const void *icon, int iconLen);
*/
import "C"

import (
	_ "embed"
	"fmt"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
	"unsafe"

	webview "github.com/webview/webview_go"
)

//go:embed icons/paper.png
var iconPNG []byte

//export paperCloseRequested
func paperCloseRequested() { closeRequested() }

// setupWindow sets the window's icon, catches the close button (to save first) and turns on WebKit's
// spell checker: Canadian English unless the spelling pref says US.
func setupWindow(w webview.WebView, spelling string) {
	lang := "en_CA"
	if spelling == "en_US" {
		lang = "en_US"
	}
	cl := C.CString(lang)
	defer C.free(unsafe.Pointer(cl))
	icon := C.CBytes(iconPNG)
	defer C.free(icon)
	C.paper_setup(w.Window(), cl, icon, C.int(len(iconPNG)))
}

// moveToTrash follows the freedesktop.org Trash spec, so the file shows up in
// the file manager's Trash and can be restored from there.
func moveToTrash(p string) error {
	data := os.Getenv("XDG_DATA_HOME")
	if data == "" {
		home, _ := os.UserHomeDir()
		data = filepath.Join(home, ".local", "share")
	}
	files, info := filepath.Join(data, "Trash", "files"), filepath.Join(data, "Trash", "info")
	if err := os.MkdirAll(files, 0o700); err != nil {
		return err
	}
	if err := os.MkdirAll(info, 0o700); err != nil {
		return err
	}
	base := filepath.Base(p)
	name := base
	for i := 2; ; i++ {
		if _, err := os.Lstat(filepath.Join(files, name)); os.IsNotExist(err) {
			if _, err := os.Lstat(filepath.Join(info, name+".trashinfo")); os.IsNotExist(err) {
				break
			}
		}
		ext := filepath.Ext(base)
		name = fmt.Sprintf("%s.%d%s", strings.TrimSuffix(base, ext), i, ext)
	}
	abs, _ := filepath.Abs(p)
	ti := fmt.Sprintf("[Trash Info]\nPath=%s\nDeletionDate=%s\n",
		(&url.URL{Path: abs}).EscapedPath(), time.Now().Format("2006-01-02T15:04:05"))
	if err := os.WriteFile(filepath.Join(info, name+".trashinfo"), []byte(ti), 0o600); err != nil {
		return err
	}
	if err := os.Rename(p, filepath.Join(files, name)); err != nil {
		os.Remove(filepath.Join(info, name+".trashinfo"))
		// another filesystem: let the desktop's own tool do it
		if exec.Command("gio", "trash", p).Run() == nil {
			return nil
		}
		return err
	}
	return nil
}

func fatal(msg string) {
	fmt.Fprintln(os.Stderr, "paper:", msg)
	exec.Command("zenity", "--error", "--title=Paper", "--text="+msg).Run()
	os.Exit(1)
}

package main

/*
#cgo windows LDFLAGS: -lcomctl32 -lshell32 -luser32
#include <stdlib.h>
void paper_setup(void *hwnd);
int paper_trash(const unsigned short *path);
void paper_alert(const unsigned short *msg);
*/
import "C"

import (
	"errors"
	"syscall"
	"unsafe"

	webview "github.com/webview/webview_go"
)

//export paperCloseRequested
func paperCloseRequested() { closeRequested() }

// setupWindow catches the close button (to save first). Spell checking is
// WebView2's own, in the languages set in Windows.
func setupWindow(w webview.WebView, spelling string) {
	C.paper_setup(w.Window())
}

// moveToTrash sends the file to the Recycle Bin.
func moveToTrash(p string) error {
	u, err := syscall.UTF16FromString(p)
	if err != nil {
		return err
	}
	u = append(u, 0) // the list of paths ends with an empty one
	cs := C.CBytes(unsafe.Slice((*byte)(unsafe.Pointer(&u[0])), len(u)*2))
	defer C.free(cs)
	if C.paper_trash((*C.ushort)(cs)) != 0 {
		return errors.New("could not move to the Recycle Bin")
	}
	return nil
}

func fatal(msg string) {
	u, _ := syscall.UTF16FromString("Paper: " + msg)
	cs := C.CBytes(unsafe.Slice((*byte)(unsafe.Pointer(&u[0])), len(u)*2))
	defer C.free(cs)
	C.paper_alert((*C.ushort)(cs))
	panic(msg)
}

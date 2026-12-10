package main

// The Mac has its own app (app/main.swift). This file only lets the
// Windows/Linux shell build and run on a Mac for testing.

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"

	webview "github.com/webview/webview_go"
)

func setupWindow(w webview.WebView, spelling string) {}

func moveToTrash(p string) error {
	home, _ := os.UserHomeDir()
	base := filepath.Base(p)
	dest := filepath.Join(home, ".Trash", strings.TrimSuffix(base, ".md")+"-"+trashStamp()+".md")
	return os.Rename(p, dest)
}

func fatal(msg string) {
	fmt.Fprintln(os.Stderr, "paper:", msg)
	os.Exit(1)
}

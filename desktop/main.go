// Paper for Windows and Linux: web/index.html in the system web view
// (WebView2 on Windows, WebKitGTK on Linux), with the same bridge ops as the
// Mac app. No sync and no Publish: those are Mac only.
package main

import (
	"bufio"
	"crypto/rand"
	_ "embed"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"

	webview "github.com/webview/webview_go"
)

//go:embed index.html
var page []byte

var (
	store *Store
	prefs *Prefs
	view  webview.WebView
)

func main() {
	docs, prefsPath := paths()
	if err := os.MkdirAll(docs, 0o755); err != nil {
		fatal("can't create " + docs + ": " + err.Error())
	}
	store = &Store{dir: docs}
	prefs = loadPrefs(prefsPath)

	// The page and its images come from a server on 127.0.0.1 under a random
	// path, so no other program can guess its URLs.
	tok := make([]byte, 16)
	rand.Read(tok)
	base := "/" + hex.EncodeToString(tok) + "/"
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		fatal("can't start: " + err.Error())
	}
	go http.Serve(ln, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		p := r.URL.EscapedPath()
		switch {
		case p == base:
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			w.Header().Set("Cache-Control", "no-store")
			w.Write(page)
		case strings.HasPrefix(p, base+"img/"):
			name, err := url.PathUnescape(strings.TrimPrefix(p, base+"img/"))
			if err != nil {
				http.NotFound(w, r)
				return
			}
			data, mime, ok := store.ImageFile(name)
			if !ok {
				http.NotFound(w, r)
				return
			}
			w.Header().Set("Content-Type", mime)
			w.Write(data)
		default:
			http.NotFound(w, r)
		}
	}))

	view = webview.New(os.Getenv("PAPER_DEBUG") != "")
	defer view.Destroy()
	view.SetTitle("Paper")
	view.SetSize(960, 760, webview.HintNone)
	view.Init(shim)
	view.Bind("paperNative", bridge)
	view.Bind("paperOpenURL", openURL)
	view.Bind("paperQuit", func() { view.Terminate() })
	if js := os.Getenv("PAPER_TEST_JS"); js != "" {
		// for tests: run a script once the page has loaded; paperLog prints to stderr
		view.Bind("paperLog", func(s string) { fmt.Fprintln(os.Stderr, s) })
		view.Init("window.addEventListener('load', () => setTimeout(async () => { try { " + js + " } catch (e) { paperLog('error: ' + e) } }, 800));")
	}
	spelling, _ := prefs.Get("spelling")
	setupWindow(view, spelling)
	view.Navigate(fmt.Sprintf("http://%s%s", ln.Addr(), base))
	view.Run()
}

// shim runs before the page: it gives the page its bridge, opens web links in
// the default browser (and keeps the page from navigating away), and lets the
// shell save before the window closes.
const shim = `
window.paperBridge = { postMessage: m => window.paperNative(m) };
window.paperImgBase = 'img/';
document.addEventListener('click', e => {
  const a = e.target.closest && e.target.closest('a[href]');
  if (!a) return;
  const h = a.getAttribute('href') || '';
  if (h.startsWith('#')) return;
  e.preventDefault();
  if (/^(https?|mailto):/i.test(a.href)) window.paperOpenURL(a.href);
}, true);
window.paperClosing = () => Promise.resolve(window.paperFlush && window.paperFlush()).catch(() => {}).finally(() => window.paperQuit());
`

// closeRequested is called (on the UI thread) when the window's close button
// is pressed: save first, then quit. If the page doesn't answer, quit anyway.
var closeOnce sync.Once

func closeRequested() {
	closeOnce.Do(func() {
		view.Eval("window.paperClosing ? window.paperClosing() : window.paperQuit()")
		time.AfterFunc(3*time.Second, func() { view.Dispatch(view.Terminate) })
	})
}

func bridge(m map[string]any) (any, error) {
	str := func(k string) string { s, _ := m[k].(string); return s }
	switch op := str("op"); op {
	case "list":
		return store.List(), nil
	case "read":
		if text, ok := store.Read(str("id")); ok {
			return text, nil
		}
		return nil, nil
	case "write":
		text, ok := m["text"].(string)
		if !ok {
			return nil, errors.New("bad message")
		}
		if err := store.Write(str("id"), text); err != nil {
			return nil, err
		}
		return true, nil
	case "trash":
		return store.Trash(str("id")), nil
	case "addImage":
		data, err := base64.StdEncoding.DecodeString(str("data"))
		if err != nil {
			return nil, errors.New("bad message")
		}
		return store.AddImage(data, str("name"), str("ext"))
	case "getPref":
		if v, ok := prefs.Get(str("key")); ok {
			return v, nil
		}
		return nil, nil
	case "setPref":
		prefs.Set(str("key"), str("value"))
		return true, nil
	case "syncStatus":
		return nil, nil
	default:
		return nil, errors.New("unknown op " + op)
	}
}

func openURL(u string) {
	if !strings.HasPrefix(u, "http://") && !strings.HasPrefix(u, "https://") && !strings.HasPrefix(u, "mailto:") {
		return
	}
	switch runtime.GOOS {
	case "windows":
		exec.Command("rundll32", "url.dll,FileProtocolHandler", u).Start()
	case "darwin":
		exec.Command("open", u).Start()
	default:
		exec.Command("xdg-open", u).Start()
	}
}

// paths: documents in <Documents>/Paper, prefs in the user config folder.
// PAPER_HOME=/dir (for testing) puts both under /dir instead.
func paths() (docs, prefsPath string) {
	if h := os.Getenv("PAPER_HOME"); h != "" {
		return filepath.Join(h, "docs"), filepath.Join(h, "prefs.json")
	}
	cfg, err := os.UserConfigDir()
	if err != nil {
		cfg = "."
	}
	return filepath.Join(documentsDir(), "Paper"), filepath.Join(cfg, "Paper", "prefs.json")
}

func documentsDir() string {
	home, _ := os.UserHomeDir()
	if runtime.GOOS == "linux" || runtime.GOOS == "freebsd" {
		// The XDG user dirs file names the (possibly translated) Documents folder.
		cfg := os.Getenv("XDG_CONFIG_HOME")
		if cfg == "" {
			cfg = filepath.Join(home, ".config")
		}
		if f, err := os.Open(filepath.Join(cfg, "user-dirs.dirs")); err == nil {
			defer f.Close()
			sc := bufio.NewScanner(f)
			for sc.Scan() {
				line := strings.TrimSpace(sc.Text())
				if v, ok := strings.CutPrefix(line, "XDG_DOCUMENTS_DIR="); ok {
					var s string
					if json.Unmarshal([]byte(v), &s) != nil {
						s = strings.Trim(v, `"`)
					}
					s = strings.ReplaceAll(s, "$HOME", home)
					if filepath.IsAbs(s) && s != home {
						return s
					}
				}
			}
		}
	}
	return filepath.Join(home, "Documents")
}

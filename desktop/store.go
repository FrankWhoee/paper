package main

// Documents, images and prefs on disk: the same layout as the Mac app
// (shared/Sync.swift's DocStore), so a Paper folder moves between machines.

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
	"unicode"
)

type Store struct{ dir string }

var errBadName = errors.New("bad name")

func (s *Store) path(id string) (string, error) {
	if id == "" || len(id) > 240 || strings.ContainsAny(id, `/\:*?"<>|`) || strings.HasPrefix(id, ".") {
		return "", errBadName
	}
	return filepath.Join(s.dir, id+".md"), nil
}

type DocInfo struct {
	ID       string  `json:"id"`
	Title    string  `json:"title"`
	Modified float64 `json:"modified"`
}

func (s *Store) List() []DocInfo {
	entries, _ := os.ReadDir(s.dir)
	out := []DocInfo{}
	for _, e := range entries {
		name := e.Name()
		if e.IsDir() || strings.HasPrefix(name, ".") || !strings.EqualFold(filepath.Ext(name), ".md") {
			continue
		}
		id := strings.TrimSuffix(name, filepath.Ext(name))
		info, err := e.Info()
		if err != nil {
			continue
		}
		text, _ := s.Read(id)
		out = append(out, DocInfo{id, docTitle(text), float64(info.ModTime().UnixMilli())})
	}
	return out
}

func (s *Store) Read(id string) (string, bool) {
	p, err := s.path(id)
	if err != nil {
		return "", false
	}
	b, err := os.ReadFile(p)
	if err != nil {
		return "", false
	}
	return string(b), true
}

func (s *Store) Write(id, text string) error {
	p, err := s.path(id)
	if err != nil {
		return err
	}
	return writeAtomic(p, []byte(text))
}

func (s *Store) Trash(id string) bool {
	p, err := s.path(id)
	if err != nil {
		return false
	}
	if _, err := os.Stat(p); err != nil {
		return false
	}
	return moveToTrash(p) == nil
}

// docTitle matches the Mac's: the first non-empty line that isn't only an
// HTML comment, without a leading #, >, -, * or +, and without * _ `.
func docTitle(text string) string {
	lines := strings.SplitN(text, "\n", 201)
	for _, raw := range lines {
		s := strings.TrimSpace(raw)
		if strings.HasPrefix(s, "<!--") && strings.HasSuffix(s, "-->") {
			continue
		}
		s = strings.TrimLeft(s, "#>-*+")
		s = strings.NewReplacer("*", "", "_", "", "`", "").Replace(s)
		s = strings.TrimSpace(s)
		if s != "" {
			if r := []rune(s); len(r) > 80 {
				s = string(r[:80])
			}
			return s
		}
	}
	return "untitled"
}

func writeAtomic(p string, data []byte) error {
	tmp := filepath.Join(filepath.Dir(p), "."+filepath.Base(p)+".tmp")
	if err := os.WriteFile(tmp, data, 0o644); err != nil {
		return err
	}
	if err := os.Rename(tmp, p); err != nil {
		os.Remove(tmp)
		return err
	}
	return nil
}

// ---------- images ----------

var imageTypes = map[string]string{
	"png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif",
	"webp": "image/webp", "heic": "image/heic", "tif": "image/tiff", "tiff": "image/tiff", "bmp": "image/bmp",
}

const maxImage = 32 << 20

func (s *Store) imagesDir() string { return filepath.Join(s.dir, "images") }

func validImageName(name string) bool {
	ext := strings.ToLower(strings.TrimPrefix(filepath.Ext(name), "."))
	if imageTypes[ext] == "" || len(name) >= 200 || strings.HasPrefix(name, ".") {
		return false
	}
	for _, c := range name {
		if c > unicode.MaxASCII || !(unicode.IsLetter(c) || unicode.IsDigit(c) || strings.ContainsRune("-_.", c)) {
			return false
		}
	}
	return true
}

// AddImage saves a new image as images/<cleaned-up name>-<6 hex>.<ext> and
// returns that path for the Markdown.
func (s *Store) AddImage(data []byte, original, ext string) (string, error) {
	ext = strings.ToLower(ext)
	if ext == "jpeg" {
		ext = "jpg"
	}
	if imageTypes[ext] == "" {
		return "", errBadName
	}
	if len(data) > maxImage {
		return "", errors.New("too big")
	}
	stem := strings.TrimSuffix(original, filepath.Ext(original))
	var b strings.Builder
	for _, c := range stem {
		switch {
		case c <= unicode.MaxASCII && (unicode.IsLetter(c) || unicode.IsDigit(c)):
			b.WriteRune(unicode.ToLower(c))
		default:
			b.WriteByte('-')
		}
	}
	parts := strings.FieldsFunc(b.String(), func(c rune) bool { return c == '-' })
	stem = strings.Join(parts, "-")
	if stem == "" || len(stem) > 60 {
		stem = "image"
	}
	if err := os.MkdirAll(s.imagesDir(), 0o755); err != nil {
		return "", err
	}
	for {
		tag := make([]byte, 3)
		rand.Read(tag)
		name := stem + "-" + hex.EncodeToString(tag) + "." + ext
		p := filepath.Join(s.imagesDir(), name)
		if _, err := os.Stat(p); err == nil {
			continue
		}
		if err := writeAtomic(p, data); err != nil {
			return "", err
		}
		return "images/" + name, nil
	}
}

// ImageFile returns the bytes and MIME type of an image the page shows: a path
// relative to the documents folder (kept inside it), or an absolute one.
func (s *Store) ImageFile(p string) ([]byte, string, bool) {
	var full string
	if strings.HasPrefix(p, "~") {
		home, _ := os.UserHomeDir()
		full = filepath.Join(home, p[1:])
	} else if filepath.IsAbs(p) || strings.HasPrefix(p, "/") {
		full = filepath.Clean(p)
	} else {
		full = filepath.Join(s.dir, filepath.FromSlash(p))
		rel, err := filepath.Rel(s.dir, full)
		if err != nil || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
			return nil, "", false
		}
	}
	ext := strings.ToLower(strings.TrimPrefix(filepath.Ext(full), "."))
	mime := imageTypes[ext]
	if ext == "svg" {
		mime = "image/svg+xml"
	}
	if mime == "" {
		return nil, "", false
	}
	data, err := os.ReadFile(full)
	if err != nil {
		return nil, "", false
	}
	return data, mime, true
}

// ---------- prefs ----------

type Prefs struct {
	mu   sync.Mutex
	path string
	m    map[string]string
}

func loadPrefs(path string) *Prefs {
	p := &Prefs{path: path, m: map[string]string{}}
	if b, err := os.ReadFile(path); err == nil {
		json.Unmarshal(b, &p.m)
	}
	return p
}

func (p *Prefs) Get(k string) (string, bool) {
	p.mu.Lock()
	defer p.mu.Unlock()
	v, ok := p.m[k]
	return v, ok
}

func (p *Prefs) Set(k, v string) {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.m[k] = v
	b, _ := json.MarshalIndent(p.m, "", "  ")
	os.MkdirAll(filepath.Dir(p.path), 0o755)
	writeAtomic(p.path, b)
}

// trashStamp names a trashed copy uniquely.
func trashStamp() string { return time.Now().Format("20060102-150405") }

package main

import (
	"embed"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/netip"
	"os"
	"strings"
	"sync"
	"time"
)

//go:embed live.js style.css
var assets embed.FS

func (d *DHCP) classify(now int64) {
	byIP := make(map[string]*Reservation, len(d.Reservations))
	for i := range d.Reservations {
		r := &d.Reservations[i]
		byIP[r.IP] = r
	}
	for i := range d.Leases {
		l := &d.Leases[i]
		r := byIP[l.IP]
		if r != nil && strings.EqualFold(r.MAC, l.MAC) {
			r.Leased = l.Expires > now
			l.Static = true
			if l.Hostname == "" {
				l.Hostname = r.Hostname
			}
		}
	}
}

// All readers share one immutable snapshot and, only while someone is
// watching, one rendered event per selected range. A slow client skips frames.
type frame struct {
	info   os.FileInfo
	data   Snapshot
	events map[string]func() ([]byte, error)
}

type dashboardServer struct {
	path    string
	mu      sync.Mutex
	current *frame
}

func (d *dashboardServer) latest() (*frame, error) {
	d.mu.Lock()
	defer d.mu.Unlock()
	info, err := os.Stat(d.path)
	if err != nil {
		return nil, err
	}
	if f := d.current; f != nil && os.SameFile(info, f.info) && info.ModTime().Equal(f.info.ModTime()) {
		return f, nil
	}
	b, err := os.ReadFile(d.path)
	if err != nil {
		return nil, err
	}
	f := &frame{info: info, events: make(map[string]func() ([]byte, error), len(windows))}
	if err := json.Unmarshal(b, &f.data); err != nil {
		return nil, err
	}
	f.data.DHCP.classify(int64(f.data.Timestamp))
	for _, window := range windows {
		f.events[window.ID] = sync.OnceValues(func() ([]byte, error) {
			html, err := executeView("dashboard", f.data, window)
			if err != nil {
				return nil, err
			}
			return json.Marshal(struct {
				Timestamp float64 `json:"timestamp"`
				Window    string  `json:"window"`
				HTML      string  `json:"html"`
			}{f.data.Timestamp, window.ID, string(html)})
		})
	}
	d.current = f
	return f, nil
}

func (d *dashboardServer) page(w http.ResponseWriter, r *http.Request) {
	var s Snapshot
	if f, err := d.latest(); err == nil {
		s = f.data
	} else if !errors.Is(err, os.ErrNotExist) {
		http.Error(w, "Status unavailable", http.StatusServiceUnavailable)
		return
	}
	html, err := executeView("page", s, windowFor(r.URL.Query().Get("window")))
	if err != nil {
		http.Error(w, "Dashboard unavailable", http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Write(html)
}

func (d *dashboardServer) events(w http.ResponseWriter, r *http.Request) {
	window := windowFor(r.URL.Query().Get("window"))
	w.Header().Set("Content-Type", "text/event-stream")
	controller := http.NewResponseController(w)
	if controller.Flush() != nil || r.Method == http.MethodHead {
		return
	}
	tick := time.NewTicker(250 * time.Millisecond)
	defer tick.Stop()
	var last *frame
	for {
		if f, err := d.latest(); err == nil && f != last {
			data, err := f.events[window.ID]()
			if err != nil {
				return
			}
			controller.SetWriteDeadline(time.Now().Add(5 * time.Second))
			if _, err := fmt.Fprintf(w, "data: %s\n\n", data); err != nil || controller.Flush() != nil {
				return
			}
			last = f
		}
		select {
		case <-r.Context().Done():
			return
		case <-tick.C:
		}
	}
}

func (d *dashboardServer) handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /{$}", d.page)
	mux.HandleFunc("GET /events", d.events)
	mux.HandleFunc("GET /status.json", func(w http.ResponseWriter, r *http.Request) {
		http.ServeFile(w, r, d.path)
	})
	mux.Handle("GET /", http.FileServerFS(assets))
	return mux
}

func serve(addr string) error {
	listen, err := netip.ParseAddrPort(addr)
	if err != nil || !listen.Addr().IsLoopback() {
		return errors.New("dashboard requires a loopback address")
	}
	d := dashboardServer{path: snapshot}
	server := http.Server{
		Addr: addr, Handler: d.handler(),
		ReadHeaderTimeout: 5 * time.Second, IdleTimeout: 30 * time.Second,
	}
	return server.ListenAndServe()
}

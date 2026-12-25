package main

import (
	"bytes"
	"encoding/json"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
)

func TestDashboard(t *testing.T) {
	d := dashboardServer{path: filepath.Join(t.TempDir(), "status.json")}
	handler := d.handler()
	get := func(url string, code int) string {
		t.Helper()
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, httptest.NewRequest("GET", url, nil))
		if w.Code != code {
			t.Fatalf("%s: got %d, want %d", url, w.Code, code)
		}
		return w.Body.String()
	}
	get("/", 200)
	get("/status.json", 404)
	get("/collector.go", 404)
	get("/live.js", 200)
	s := Snapshot{Node: "test-router", Timestamp: 100, DHCP: DHCP{
		Enabled:      true,
		Reservations: []Reservation{{IP: "192.0.2.1", MAC: "aa:bb:cc:dd:ee:ff", Hostname: "printer"}},
		Leases:       []Lease{{IP: "192.0.2.1", MAC: "AA:BB:CC:DD:EE:FF", Expires: 120}},
	}}
	if err := publish(d.path, &s); err != nil {
		t.Fatal(err)
	}
	page := get("/", 200)
	if !strings.Contains(page, ">Static</td>") || !strings.Contains(page, ">Leased</td>") || strings.Count(page, ">printer</td>") != 2 {
		t.Fatal("case-insensitive reservation match or hostname fallback missing from page")
	}
	s.Timestamp++
	s.DHCP.Leases[0].MAC = "AA:BB:CC:DD:EE:00"
	if err := publish(d.path, &s); err != nil {
		t.Fatal(err)
	}
	f, err := d.latest()
	if err != nil {
		t.Fatal(err)
	}
	data, err := f.events["1m"]()
	if err != nil {
		t.Fatal(err)
	}
	var event struct {
		Timestamp float64
		Window    string
		HTML      string
	}
	if err := json.Unmarshal(data, &event); err != nil || bytes.ContainsRune(data, '\n') || event.Timestamp != 101 || event.Window != "1m" || !strings.Contains(event.HTML, ">Dynamic</td>") || !strings.Contains(event.HTML, ">No lease</td>") {
		t.Fatalf("bad event after lease replacement: %v", err)
	}
	for _, window := range windows {
		b, err := f.events[window.ID]()
		if err != nil {
			t.Fatal(err)
		}
		if err := json.Unmarshal(b, &event); err != nil || event.Window != window.ID || !strings.Contains(get("/?window="+window.ID, 200), event.HTML) {
			t.Fatalf("stream and page disagree on range %s", window.ID)
		}
	}
	if get("/?window=unknown", 200) != get("/", 200) {
		t.Fatal("unknown window did not use default")
	}
	if err := json.Unmarshal([]byte(get("/status.json", 200)), &s); err != nil || s.Timestamp != 101 || s.DHCP.Leases[0].Hostname != "" {
		t.Fatal("dashboard must not mutate collector data")
	}
}

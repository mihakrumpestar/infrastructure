package main

import (
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

func eveEvent(signature string) string {
	return fmt.Sprintf(`{"event_type":"alert","timestamp":"2026-01-02T03:04:05.000000+0000",`+
		`"src_ip":"192.0.2.4","dest_ip":"2001:db8::5","payload":"private",`+
		`"alert":{"severity":2,"signature":%q,"action":"allowed"}}`+"\n", signature)
}

func TestAlertReplay(t *testing.T) {
	path := filepath.Join(t.TempDir(), "eve.json")
	var r alertReader
	check := func(want ...Alert) {
		t.Helper()
		got, err := r.read(path)
		if err != nil || got == nil || !slices.Equal(got, want) {
			t.Fatalf("alerts = %+v, %v; want %+v", got, err, want)
		}
	}
	if got, err := r.read(path); err == nil || got != nil {
		t.Fatalf("missing log = %+v, %v", got, err)
	}
	writeLog(t, path, "")
	check()
	appendLog(t, path, "broken\n"+eveEvent("first")+strings.TrimSuffix(eveEvent("second"), "\n"))
	first := Alert{Timestamp: "2026-01-02T03:04:05.000000000Z", Source: "192.0.2.4", Destination: "2001:db8::5", Signature: "first", Severity: 2, Action: "allowed"}
	second := first
	second.Signature = "second"
	check(first)
	appendLog(t, path, "\n")
	check(second, first)
	check(second, first)
	writeLog(t, path, eveEvent("first"))
	check(first)
	if err := os.Rename(path, path+".1"); err != nil {
		t.Fatal(err)
	}
	writeLog(t, path, eveEvent("second"))
	check(second)
	writeLog(t, path, eveEvent("first")+eveEvent("second"))
	check(second, first)
}

func TestAlertChronology(t *testing.T) {
	path := filepath.Join(t.TempDir(), "eve.json")
	var r alertReader
	event := func(timestamp string) string {
		return strings.Replace(eveEvent("test"), "2026-01-02T03:04:05.000000+0000", timestamp, 1)
	}
	writeLog(t, path, event("2026-01-02T00:01:00.1-0300")+event("2026-01-02T03:01:00.000000009Z"))
	if _, err := r.read(path); err != nil {
		t.Fatal(err)
	}
	appendLog(t, path, event("2026-01-02T05:01:00+02:00")+event("2026-02-31T12:00:00Z"))
	got, err := r.read(path)
	if err != nil || len(got) != 3 ||
		got[0].Timestamp != "2026-01-02T03:01:00.100000000Z" ||
		got[1].Timestamp != "2026-01-02T03:01:00.000000009Z" ||
		got[2].Timestamp != "2026-01-02T03:01:00.000000000Z" {
		t.Fatalf("UTC chronology = %+v, %v", got, err)
	}
}

func TestAlertSanitization(t *testing.T) {
	path := filepath.Join(t.TempDir(), "eve.json")
	var r alertReader
	writeLog(t, path, eveEvent("<a>\n\t"+strings.Repeat("ž", 200)))
	for _, change := range [][2]string{
		{`"alert"`, `"flow"`},
		{"2026-01-02", "<script>"},
		{"192.0.2.4", "private"},
		{"2001:db8::5", "fe80::5%private"},
		{"allowed", "unknown"},
		{`"severity":2`, `"severity":256`},
		{`"severity":2`, `"severity":null`},
		{`"signature":"unsafe"`, `"signature":{}`},
	} {
		appendLog(t, path, strings.Replace(eveEvent("unsafe"), change[0], change[1], 1))
	}
	got, err := r.read(path)
	if err != nil || len(got) != 1 || got[0].Signature != " a   "+strings.Repeat("ž", 195) {
		t.Fatalf("sanitized alerts = %+v, %v", got, err)
	}
}

func TestAlertWindow(t *testing.T) {
	path := filepath.Join(t.TempDir(), "eve.json")
	var r alertReader
	var events strings.Builder
	for i := 0; i < 21; i++ {
		events.WriteString(eveEvent(fmt.Sprint(i)))
	}
	writeLog(t, path, events.String())
	if got, err := r.read(path); err != nil || len(got) != 20 || got[0].Signature != "20" || got[19].Signature != "1" {
		t.Fatalf("newest 20 = %+v, %v", got, err)
	}
	event := eveEvent("edge")
	padding := strings.Repeat("x", (512<<10)-len(event)-1) + "\n"
	appendLog(t, path, event+padding)
	if got, err := r.read(path); err != nil || len(got) != 1 || got[0].Signature != "edge" {
		t.Fatalf("at window boundary = %+v, %v", got, err)
	}
	appendLog(t, path, "x")
	if got, err := r.read(path); err != nil || got == nil || len(got) != 0 {
		t.Fatalf("past window boundary = %+v, %v", got, err)
	}
	writeLog(t, path, "x"+event+padding)
	if got, err := r.read(path); err != nil || got == nil || len(got) != 0 {
		t.Fatalf("split first line = %+v, %v", got, err)
	}
}

package main

import (
	"bytes"
	"encoding/json"
	"strings"
	"testing"
)

func checkView(t *testing.T, s Snapshot, want ...string) {
	t.Helper()
	page, err := executeView("page", s, windows[0])
	if err != nil {
		t.Fatal(err)
	}
	body, err := executeView("dashboard", s, windows[0])
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Contains(page, body) || !bytes.Contains(page, []byte(`src="/live.js"`)) || bytes.Contains(body, []byte("<script")) {
		t.Error("initial page and live fragment disagree, or fragment contains script")
	}
	for _, text := range want {
		if !bytes.Contains(body, []byte(text)) {
			t.Errorf("missing %q", text)
		}
	}
}

func TestViewSnapshot(t *testing.T) {
	zero := uint64(0)
	s := Snapshot{
		Node: "edge-1", Mode: "ha", Uptime: 86521, Timestamp: 60.25,
		DNS:      DNS{Active: true, Encrypted: true, Forwarders: []string{"a", "b"}},
		Firewall: Firewall{DeniedInput: &zero, Forwards: []Forward{{Protocol: "tcp", Port: 80}}},
		DHCP: DHCP{
			Enabled:      true,
			Reservations: []Reservation{{Hostname: "lab", Leased: true}},
			Leases:       []Lease{{Hostname: "<b>lab</b>", Static: true, Expires: 120}},
		},
		Inspection: Inspection{Mode: "block", Active: true, Alerts: []Alert{{
			Timestamp: "2026-01-02T03:01:00.100000000Z",
			Signature: "</td><script>alert(1)</script>",
		}}},
	}
	checkView(t, s,
		`<main>`, `id="node">edge-1`, "HA · Up 1d 2m", `datetime="1970-01-01T00:01:00Z"`,
		"DNS over TLS", "a, b", `id="input"><data value="0">0</data>`, `id="forward">Unavailable`, "TCP 80",
		`data-label="Lease state">Leased`, `class="fixed">Static`, `datetime="1970-01-01T00:02:00Z"`,
		"&lt;b&gt;lab&lt;/b&gt;", "Block · Active", `datetime="2026-01-02T03:01:00.100000000Z"`,
		"&lt;/td&gt;&lt;script&gt;alert(1)&lt;/script&gt;",
	)
}

func TestViewAddresses(t *testing.T) {
	var s Snapshot
	if err := json.Unmarshal([]byte(`{
		"node":"edge-1","subnets":["192.0.2.0/25","198.51.100.128/27","10.77.0.0/16"],
		"paths":[{"gateway":"198.51.100.129"}],
		"dhcp":{"enabled":true,"reservations":[{"ip":"10.77.60.2"}],"leases":[{"ip":"192.0.2.45"}]},
		"dns":{"forwarders":["10.77.30.5 (local.example)","203.0.113.1 (remote.example)"]},
		"firewall":{"forwards":[{"destination":"10.77.20.8","destinationPort":443}]},
		"inspection":{"alerts":[{"source":"192.0.2.127","destination":"192.0.2.128"}]}
	}`), &s); err != nil {
		t.Fatal(err)
	}
	checkView(t, s,
		`data-label="Gateway">198.51.100.129/27<`,
		`data-label="IP address">10.77.60.2/16<`, `data-label="IP address">192.0.2.45/25<`,
		`10.77.30.5/16 (local.example), 203.0.113.1 (remote.example)`,
		`data-label="Destination">10.77.20.8/16 · port 443<`,
		`data-label="Source">192.0.2.127/25<`, `data-label="Destination">192.0.2.128<`,
	)
	if s.DHCP.Leases[0].IP != "192.0.2.45" || s.DNS.Forwarders[0] != "10.77.30.5 (local.example)" {
		t.Fatal("presentation must not change raw addresses")
	}
}

func TestViewMissingAndEmpty(t *testing.T) {
	checkView(t, Snapshot{}, `<main hidden>`, `id="node">Router status`, "No samples yet")
	s := Snapshot{
		Node:       "edge-1",
		DHCP:       DHCP{Enabled: true, Reservations: []Reservation{{Hostname: "lab"}}},
		Inspection: Inspection{Mode: "alert"},
	}
	checkView(t, s, "Leases unavailable", "Alerts unavailable", `data-label="Lease state">Unknown`)
	s.DHCP.Leases, s.Inspection.Alerts = []Lease{}, []Alert{}
	checkView(t, s, "No leases", "No recent alerts", `data-label="Lease state">No lease`)
	s.DHCP.Enabled, s.Inspection.Mode = false, "off"
	checkView(t, s, "DHCP is off", "Inspection is off")
}

func TestViewRoute(t *testing.T) {
	up, stable, failed := true, 3, 0
	s := Snapshot{
		Node: "edge-1", FailureRounds: 4, RecoverySeconds: 30,
		Paths: []Path{
			{Name: "fiber", Healthy: &up, StableSeconds: &stable, FailedRounds: &failed, SQM: &SQM{DownloadKbit: 15000}},
			{Name: "cell"},
		},
	}
	checkView(t, s, "WAN probes are stale", "No fresh probes", `data-label="CAKE" class="">Unknown`, "↓ 15 Mbit/s")
	s.WANFresh = true
	checkView(t, s, "No WAN selected", "Stable 3s")
	s.Preferred = &s.Paths[1].Name
	checkView(t, s, `id="selected" class="warn">cell`, "fiber recovering: 3s of 30s stable.")
	s.Preferred = &s.Paths[0].Name
	checkView(t, s, `id="selected" class="good">fiber`, "Highest priority")
	failed = 2
	checkView(t, s, "Degraded", "2 of 4 probe rounds failed.")
	up = false
	checkView(t, s, `class="bad">Down`, "Selected path has no confirmed healthy probe.")
}

func TestViewGraph(t *testing.T) {
	zero, peak, older := 0.0, 2.0, 100.0
	s := Snapshot{Node: "edge-1", Timestamp: 100, History: []Sample{
		{Start: 39, End: 40, Download: &older},
		{Start: 39, End: 41, Download: &peak},
		{Start: 41, End: 42, Download: &zero},
		{Start: 42, End: 43},
		{Start: 43, End: 44, Download: &peak},
	}}
	down := windows[0].graphs(s)[0]
	if strings.Count(down.Line, "M") != 2 || strings.Count(down.Area, "Z") != 2 || down.Average != "1.33 bit/s" || down.Peak != "2 bit/s" || len(down.Points) != 3 || down.Points[0].X != 10 || down.Points[1].Y != 160 {
		t.Fatalf("gap, clipping or observed average lost: %+v", down)
	}
	checkView(t, s, `id="download-line" d="`+down.Line+`"`, "No samples yet")
	s.History = []Sample{{Start: 99, End: 100, Upload: &zero}}
	up := windows[0].graphs(s)[1]
	if !up.HasData || up.Peak != "0 bit/s" || up.Points[0].Y != 160 || up.Points[0].X != 600 {
		t.Errorf("zero upload should be visible at baseline, got %+v", up)
	}
}

func TestChartRanges(t *testing.T) {
	s := Snapshot{Timestamp: 900}
	for i := range 900 {
		rate := 1e6
		if i == 604 {
			rate = 5e6
		}
		if i == 10 {
			rate = 8e6
		}
		s.History = append(s.History, Sample{Start: float64(i), End: float64(i + 1), Download: &rate})
	}
	for _, tt := range []struct{ id, peak, avg string }{
		{"1m", "1 Mbit/s", "1 Mbit/s"},
		{"5m", "5 Mbit/s", "1.01 Mbit/s"},
		{"15m", "8 Mbit/s", "1.01 Mbit/s"},
	} {
		g := windowFor(tt.id).graphs(s)
		if g[0].Peak != tt.peak || g[0].Average != tt.avg || len(g[0].Points) != 60 || g[1].HasData || g[1].Area != "" {
			t.Errorf("%s: peak %s avg %s points %d", tt.id, g[0].Peak, g[0].Average, len(g[0].Points))
		}
	}
	s.History[897].Download = nil
	long := windowFor("15m").graphs(s)[0]
	if strings.Count(long.Line, "M") != 2 || strings.Count(long.Area, "Z") != 2 || long.Points[0].Time.Unix() != 11 || long.Points[0].Value != "8 Mbit/s" {
		t.Fatal("long range hid a gap or moved the peak timestamp")
	}
}

func TestChartUnevenSampling(t *testing.T) {
	low, high := 1e6, 4e6
	s := Snapshot{Timestamp: 100, History: []Sample{
		{Start: 39, End: 41, Download: &high},
		{Start: 41, End: 43, Download: &low},
		{Start: 43, End: 44}, // No counter reading, not idle.
		{Start: 97, End: 98, Download: &high},
	}}
	g := windowFor("1m").graphs(s)[0]
	// Only the last second of the first observation is in the window.
	// (4*1 + 1*2 + 4*1) / 4 = 2.5 Mbit/s, not a mean of the three rates.
	if g.Average != "2.5 Mbit/s" || g.Peak != "4 Mbit/s" || strings.Count(g.Line, "M") != 2 {
		t.Errorf("incorrect partial-window statistics: %+v", g)
	}
}

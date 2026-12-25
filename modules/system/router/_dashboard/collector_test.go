package main

import (
	"encoding/json"
	"testing"
)

func TestWANExpiry(t *testing.T) {
	s := Snapshot{SelectorSeconds: 10, Paths: []Path{{Name: "cable"}}}
	var p probes
	if err := json.Unmarshal([]byte(`{"sampleTime":100,"preferred":"cable","paths":{"cable":{"healthy":true,"failedRounds":0,"stableSeconds":60}}}`), &p); err != nil {
		t.Fatal(err)
	}
	s.updateWAN(p, true, 799)
	if !s.WANFresh || s.Preferred == nil || *s.Preferred != "cable" || !*s.Paths[0].Healthy {
		t.Fatal("valid selection not published")
	}
	s.updateWAN(p, true, 800)
	if s.WANFresh || s.Preferred != nil || s.Paths[0].Healthy != nil || s.Paths[0].StableSeconds != nil {
		t.Fatal("stale selection leaked")
	}
	s.updateWAN(p, false, 101)
	if s.WANFresh {
		t.Fatal("controller offline")
	}
}

func TestMissingObservations(t *testing.T) {
	s := Snapshot{Paths: []Path{{Name: "plain"}, {Name: "shaped", Interface: "wan0", SQM: &SQM{UploadKbit: 800, DownloadKbit: 1600}}}}
	s.updateCounters(map[string]counter{"plain_rx": {}, "denied_input": {Packets: 7, Bytes: 420}})
	if s.Paths[0].RXBytes == nil || *s.Paths[0].RXBytes != 0 || s.Paths[0].TXBytes != nil || *s.Firewall.DeniedInput != 7 {
		t.Fatal("missing counters are not zero")
	}
	lan := []string{"lan0", "lan1"}
	q := []queue{{"wan0", 0x10001, 100000, false}, {"lan0", 0x10001, 200000, true}, {"lan1", 0x10001, 200000, true}}
	sqm := s.Paths[1].SQM
	s.updateQueues(q, lan)
	if !*sqm.Active {
		t.Fatal("CAKE should be active")
	}
	s.updateQueues(q[:2], lan)
	if *sqm.Active {
		t.Fatal("missing LAN queue")
	}
	s.updateQueues(nil, lan)
	if sqm.Active != nil {
		t.Fatal("unknown CAKE state marked inactive")
	}
}

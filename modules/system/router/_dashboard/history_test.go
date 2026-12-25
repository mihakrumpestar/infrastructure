package main

import "testing"

func TestTrafficWindow(t *testing.T) {
	var h history
	s := Snapshot{Paths: []Path{{Name: "fiber"}, {Name: "backup"}}}
	for i := range 910 {
		s.Timestamp = float64(i + 1)
		a, b := uint64(i*125000), uint64(i*62500)
		s.Paths[0].RXBytes = &a
		s.Paths[1].RXBytes = &b
		h.update(&s)
		if i == 0 && (len(s.History) != 0 || s.Download != "Sampling…") {
			t.Fatalf("unexpected first sample: %+v", s)
		}
	}
	if s.Download != "1.5 Mbit/s" || s.Paths[0].Download != "1 Mbit/s" || s.Upload != "Unavailable" || len(s.History) != 900 || s.History[0].Start != 10 {
		t.Fatalf("bad window: %d samples, %s down, %s up", len(s.History), s.Download, s.Upload)
	}
	s.Timestamp++
	s.Paths[0].RXBytes = new(uint64)
	h.update(&s)
	if s.Download != "Counter reset" || s.History[899].Download != nil {
		t.Fatal("counter reset drawn as traffic")
	}
	s.Timestamp += 6
	h.update(&s)
	if s.Download != "Sampling…" || s.History[len(s.History)-1].End > 911 {
		t.Fatal("averaged over a collection gap")
	}
}

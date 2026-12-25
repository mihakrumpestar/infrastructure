package main

import (
	"bytes"
	_ "embed"
	"fmt"
	"html/template"
	"math"
	"net/netip"
	"strings"
	"time"
)

//go:embed index.html
var page string

var dashboard = template.Must(template.New("page").Funcs(template.FuncMap{
	"duration":  duration,
	"splitRate": strings.Fields,
	"join":      func(items []string) string { return strings.Join(items, ", ") },
	"upper":     strings.ToUpper,
	"unix":      func(seconds int64) time.Time { return time.Unix(seconds, 0).UTC() },
	"health":    health,
	"service":   service,
}).Parse(page))

type chartWindow struct {
	ID, Label, Interval string
	seconds, step       int
}

var windows = [...]chartWindow{
	{"1m", "1 min", "1s samples", 60, 1},
	{"5m", "5 min", "5s peaks", 300, 5},
	{"15m", "15 min", "15s peaks", historySeconds, 15},
}

func windowFor(id string) chartWindow {
	for _, w := range windows {
		if w.ID == id {
			return w
		}
	}
	return windows[0]
}

func executeView(name string, s Snapshot, w chartWindow) ([]byte, error) {
	view := struct {
		Snapshot
		Window, Interval string
		Windows          []chartWindow
		Graphs           []graph
	}{s, w.ID, w.Interval, windows[:], w.graphs(s)}
	var out bytes.Buffer
	err := dashboard.ExecuteTemplate(&out, name, view)
	return out.Bytes(), err
}

func (s Snapshot) Updated() time.Time {
	return time.Unix(int64(s.Timestamp), 0).UTC()
}

// Configured subnets are disjoint. Keep the host bits and never invent a
// prefix for a remote address. Raw IPs still identify leases and reservations.
func (s Snapshot) Address(ip string) string {
	addr, err := netip.ParseAddr(ip)
	if err != nil {
		return ip
	}
	for _, subnet := range s.Subnets {
		if subnet.Contains(addr) {
			return netip.PrefixFrom(addr, subnet.Bits()).String()
		}
	}
	return ip
}

func (s Snapshot) DNSForwarders() []string {
	var labels []string
	for _, forwarder := range s.DNS.Forwarders {
		ip, _, _ := strings.Cut(forwarder, " ")
		labels = append(labels, s.Address(ip)+forwarder[len(ip):])
	}
	return labels
}

func duration(seconds int64) string {
	var parts []string
	for _, unit := range []struct {
		size int64
		name string
	}{{86400, "d"}, {3600, "h"}, {60, "m"}, {1, "s"}} {
		if seconds >= unit.size {
			parts = append(parts, fmt.Sprintf("%d%s", seconds/unit.size, unit.name))
			if len(parts) == 2 {
				break
			}
			seconds %= unit.size
		}
	}
	if len(parts) == 0 {
		return "0s"
	}
	return strings.Join(parts, " ")
}

type status struct {
	Label, Detail, Tone string
}

func service(active, enabled bool) status {
	if !enabled {
		return status{Label: "Off"}
	}
	if active {
		return status{Label: "Active", Tone: "good"}
	}
	return status{Label: "Inactive", Tone: "bad"}
}

func (p Path) Cake() status {
	if p.SQM == nil {
		return status{Label: "Off"}
	}
	state := status{Label: "Unknown"}
	if p.SQM.Active != nil {
		state = service(*p.SQM.Active, true)
	}
	state.Detail = fmt.Sprintf("↓ %s · ↑ %s", rate(float64(p.SQM.DownloadKbit)*1000), rate(float64(p.SQM.UploadKbit)*1000))
	return state
}

func health(p Path, fresh bool) status {
	if !fresh || p.Healthy == nil {
		return status{"Unknown", "No fresh probes", ""}
	}
	if !*p.Healthy || (p.FailedRounds != nil && *p.FailedRounds > 0) {
		state := status{Label: "Down", Tone: "bad"}
		if *p.Healthy {
			state = status{Label: "Degraded", Tone: "warn"}
		}
		if p.FailedRounds != nil {
			state.Detail = fmt.Sprintf("Failed rounds: %d", *p.FailedRounds)
		}
		return state
	}
	state := status{Label: "Healthy", Tone: "good"}
	if p.StableSeconds != nil {
		state.Detail = "Stable " + duration(int64(*p.StableSeconds))
	}
	return state
}

func (s Snapshot) Route() status {
	if !s.WANFresh {
		return status{"Unknown", "WAN probes are stale. The selected path is unknown.", "warn"}
	}
	for i, path := range s.Paths {
		if s.Preferred == nil || path.Name != *s.Preferred {
			continue
		}
		if i != 0 {
			first := s.Paths[0]
			label := health(first, true).Label
			reason := fmt.Sprintf("%s health: %s.", first.Name, strings.ToLower(label))
			if label == "Healthy" && first.StableSeconds != nil && *first.StableSeconds < s.RecoverySeconds {
				reason = fmt.Sprintf("%s recovering: %ds of %ds stable.", first.Name, *first.StableSeconds, s.RecoverySeconds)
			}
			return status{path.Name, "Failover for new connections. " + reason, "warn"}
		}
		if path.Healthy == nil || !*path.Healthy {
			return status{path.Name, "Selected path has no confirmed healthy probe.", "warn"}
		}
		if path.FailedRounds != nil && *path.FailedRounds > 0 {
			return status{path.Name, fmt.Sprintf("%d of %d probe rounds failed.", *path.FailedRounds, s.FailureRounds), "warn"}
		}
		return status{path.Name, "Highest priority for new connections.", "good"}
	}
	return status{"None", "No WAN selected for new connections.", "bad"}
}

type graph struct {
	ID, Label, Tone, Value           string
	Line, Area, Scale, Peak, Average string
	MaxLabel, MidLabel               string
	Ticks                            [5]string
	Points                           []point
	HasData                          bool
}

type point struct {
	X, Y  float64
	Time  time.Time
	Value string
}

func (w chartWindow) graphs(s Snapshot) []graph {
	down := graph{ID: "download", Label: "Download", Tone: "down", Value: s.Download}
	up := graph{ID: "upload", Label: "Upload", Tone: "up", Value: s.Upload}
	down.plot(s, w, func(p Sample) *float64 { return p.Download })
	up.plot(s, w, func(p Sample) *float64 { return p.Upload })
	return []graph{down, up}
}

// Use a few readable axis steps so minor changes in the peak don't resize
// every point. Keep a real zero at the baseline, including on an idle link.
func axisLimit(peak float64) float64 {
	if peak <= 1 {
		return 1
	}
	base := math.Pow10(int(math.Floor(math.Log10(peak))))
	for _, step := range []float64{1, 1.5, 2, 2.5, 3, 4, 5, 6, 8} {
		if base*step >= peak {
			return base * step
		}
	}
	return base * 10
}

func (g *graph) plot(s Snapshot, w chartWindow, value func(Sample) *float64) {
	for i := range g.Ticks {
		g.Ticks[i] = duration(int64((4 - i) * w.seconds / 4))
	}
	g.Ticks[4] = "Now"
	g.Scale, g.Peak, g.Average = "No samples yet", "—", "—"
	// Use clock-aligned buckets so old peaks keep their position as new
	// samples arrive. Never combine observations across a gap or reset.
	type bucket struct {
		start, end, at, bits float64
	}
	var buckets []bucket
	var peak, integral, observed float64
	left := s.Timestamp - float64(w.seconds)
	var lastBin int64
	for _, p := range s.History {
		v := value(p)
		start, end := max(p.Start, left), min(p.End, s.Timestamp)
		if v == nil || end <= start {
			continue
		}
		peak = max(peak, *v)
		integral += *v * (end - start)
		observed += end - start
		bin := int64((p.Start+p.End)/2) / int64(w.step)
		if n := len(buckets); w.step > 1 && n > 0 && bin == lastBin && buckets[n-1].end == start {
			b := &buckets[n-1]
			b.end = end
			if *v >= b.bits {
				b.at, b.bits = end, *v
			}
			continue
		}
		buckets = append(buckets, bucket{start, end, end, *v})
		lastBin = bin
	}
	if observed == 0 {
		return
	}
	g.HasData = true
	scale := axisLimit(peak)
	g.MaxLabel, g.MidLabel = rate(scale), rate(scale/2)
	g.Scale, g.Peak, g.Average = "0 – "+g.MaxLabel, rate(peak), rate(integral/observed)
	x := func(t float64) float64 { return (t - left) * 600 / float64(w.seconds) }
	var line, area, segment strings.Builder
	var first float64
	for i, b := range buckets {
		y := 160 * (1 - b.bits/scale)
		if segment.Len() == 0 {
			first = x(b.start)
			fmt.Fprintf(&segment, "M%.2f %.2f", first, y)
		}
		px := x(b.at)
		fmt.Fprintf(&segment, "L%.2f %.2f", px, y)
		g.Points = append(g.Points, point{
			X:     math.Round(px*100) / 100,
			Y:     math.Round(y*100) / 100,
			Time:  time.UnixMilli(int64(math.Round(b.at * 1000))).UTC(),
			Value: rate(b.bits),
		})
		if i+1 == len(buckets) || buckets[i+1].start != b.end {
			if b.at != b.end {
				fmt.Fprintf(&segment, "H%.2f", x(b.end))
			}
			line.WriteString(segment.String())
			fmt.Fprintf(&area, "%sV160H%.2fZ", segment.String(), first)
			segment.Reset()
		}
	}
	g.Line, g.Area = line.String(), area.String()
}

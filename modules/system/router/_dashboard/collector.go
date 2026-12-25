package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/netip"
	"os"
	"slices"
	"time"

	"github.com/godbus/dbus/v5"
	"golang.org/x/sys/unix"
)

// Snapshot is the only data shared by the collector and the HTTP service.
// Missing observations are null, not zero traffic or empty data.
type Snapshot struct {
	Node            string         `json:"node"`
	Mode            string         `json:"mode"`
	Timestamp       float64        `json:"timestamp"`
	Uptime          int64          `json:"uptime"`
	FailureRounds   int            `json:"failureRounds"`
	RecoverySeconds int            `json:"recoverySeconds"`
	SelectorSeconds int            `json:"selectorSeconds"`
	WANFresh        bool           `json:"wanFresh"`
	Preferred       *string        `json:"preferred"`
	Subnets         []netip.Prefix `json:"subnets,omitempty"`
	Paths           []Path         `json:"paths"`
	Download        string         `json:"download"`
	Upload          string         `json:"upload"`
	History         []Sample       `json:"history"`
	DHCP            DHCP           `json:"dhcp"`
	DNS             DNS            `json:"dns"`
	Firewall        Firewall       `json:"firewall"`
	Inspection      Inspection     `json:"inspection"`
}

type DNS struct {
	Active      bool     `json:"active"`
	Encrypted   bool     `json:"encrypted"`
	LocalDomain string   `json:"localDomain"`
	LocalZones  []string `json:"localZones"`
	Forwarders  []string `json:"forwarders"`
	Policies    []string `json:"policies"`
	Overrides   int      `json:"overrides"`
	Blocked     int      `json:"blocked"`
}

// One bounded D-Bus round trip replaces a systemctl invocation per service.
func activeUnits(bus *dbus.Conn) (map[string]bool, error) {
	names := []string{"router-wan.service", "kea-dhcp4-server.service", "unbound.service", "nftables.service", "suricata.service"}
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	var units []struct {
		Name, Description, LoadState, ActiveState, SubState, Following string
		Path                                                           dbus.ObjectPath
		Job                                                            uint32
		JobType                                                        string
		JobPath                                                        dbus.ObjectPath
	}
	obj := bus.Object("org.freedesktop.systemd1", "/org/freedesktop/systemd1")
	if err := obj.CallWithContext(ctx, "org.freedesktop.systemd1.Manager.ListUnitsByNames", 0, names).Store(&units); err != nil {
		return nil, err
	}
	active := make(map[string]bool, len(units))
	for _, u := range units {
		active[u.Name] = u.ActiveState == "active" || u.ActiveState == "reloading"
	}
	return active, nil
}

type probes struct {
	SampleTime int64
	Preferred  *string
	Paths      map[string]struct {
		Healthy                     *bool
		FailedRounds, StableSeconds *int
	}
}

func readProbes() probes {
	f, err := os.Open("/run/router-wan/status.json")
	if err != nil {
		return probes{}
	}
	defer f.Close()
	var p probes
	if err := json.NewDecoder(io.LimitReader(f, 65536)).Decode(&p); err != nil {
		return probes{}
	}
	return p
}

func (s *Snapshot) updateWAN(p probes, active bool, ticks int64) {
	// Match wan.sh's CLOCK_BOOTTIME centiseconds and selector expiry margin.
	s.WANFresh = active && p.Paths != nil && p.SampleTime > 0 && ticks >= p.SampleTime && ticks-p.SampleTime < int64(s.SelectorSeconds-3)*100
	s.Preferred = nil
	if !s.WANFresh {
		p = probes{}
	}
	for i := range s.Paths {
		path := &s.Paths[i]
		if p.Preferred != nil && path.Name == *p.Preferred {
			s.Preferred = p.Preferred
		}
		status := p.Paths[path.Name]
		path.Healthy, path.FailedRounds, path.StableSeconds = status.Healthy, status.FailedRounds, status.StableSeconds
	}
}

func (s *Snapshot) updateCounters(counters map[string]counter) {
	value := func(name string, bytes bool) *uint64 {
		c, ok := counters[name]
		if !ok {
			return nil
		}
		if bytes {
			return &c.Bytes
		}
		return &c.Packets
	}
	s.Firewall.DeniedInput = value("denied_input", false)
	s.Firewall.DeniedForward = value("denied_forward", false)
	for i := range s.Paths {
		p := &s.Paths[i]
		p.RXBytes, p.TXBytes = value(p.Name+"_rx", true), value(p.Name+"_tx", true)
	}
}

func (s *Snapshot) updateQueues(queues []queue, lan []string) {
	// _sqm.nix assigns 1:1 through 1:f to shaped paths in priority order.
	parent := uint32(1 << 16)
	for _, p := range s.Paths {
		if p.SQM == nil {
			continue
		}
		parent++
		p.SQM.Active = nil
		if queues == nil {
			continue
		}
		match := func(dev string, kbit int, ingress bool) bool {
			return slices.Contains(queues, queue{Interface: dev, Parent: parent, Bandwidth: uint64(kbit) * 125, Ingress: ingress})
		}
		active := match(p.Interface, p.SQM.UploadKbit, false)
		for _, dev := range lan {
			active = active && match(dev, p.SQM.DownloadKbit, true)
		}
		p.SQM.Active = &active
	}
}

type collector struct {
	Snapshot
	LANInterfaces []string `json:"lanInterfaces"`
	leases        leaseReader
	alerts        alertReader
	history       history
}

func (c *collector) sample(bus *dbus.Conn) error {
	active, err := activeUnits(bus)
	if err != nil {
		return fmt.Errorf("query systemd: %w", err)
	}
	c.DHCP.Active = c.DHCP.Enabled && active["kea-dhcp4-server.service"]
	c.DNS.Active = active["unbound.service"]
	c.Firewall.Active = active["nftables.service"]
	c.Inspection.Active = c.Inspection.Mode != "off" && active["suricata.service"]
	probe := readProbes()
	var uptime unix.Timespec
	if err := unix.ClockGettime(unix.CLOCK_BOOTTIME, &uptime); err != nil {
		return err
	}
	c.Uptime = uptime.Sec
	c.updateWAN(probe, active["router-wan.service"], uptime.Nano()/1e7)
	counters, err := readCounters()
	if err != nil {
		counters = nil
	}
	c.Timestamp = float64(time.Now().UnixMilli()) / 1000
	c.updateCounters(counters)
	c.history.update(&c.Snapshot)
	queues, err := readQueues()
	if err != nil {
		queues = nil
	}
	c.updateQueues(queues, c.LANInterfaces)
	// A missing observation is distinct from a successful empty read.
	if c.DHCP.Enabled {
		c.DHCP.Leases, _ = c.leases.read("/var/lib/kea/dhcp4.leases", int64(c.Timestamp))
	}
	if c.Inspection.Mode != "off" {
		c.Inspection.Alerts, _ = c.alerts.read("/var/log/suricata/eve.json")
	}
	return publish(snapshot, &c.Snapshot)
}

func publish(path string, s *Snapshot) error {
	data, err := json.Marshal(s)
	if err != nil {
		return err
	}
	if err := os.WriteFile(path+".new", data, 0640); err != nil {
		return err
	}
	return os.Rename(path+".new", path)
}

func collect(config string) error {
	data, err := os.ReadFile(config)
	if err != nil {
		return err
	}
	var c collector
	if err := json.Unmarshal(data, &c); err != nil {
		return err
	}
	// Restart a stuck collector rather than leave a frozen, healthy-looking
	// service. The browser independently flags stale snapshots.
	watchdog := time.AfterFunc(5*time.Second, func() { log.Fatal("collector timed out") })
	defer watchdog.Stop()
	bus, err := dbus.ConnectSystemBus()
	if err != nil {
		return err
	}
	defer bus.Close()
	ticker := time.NewTicker(time.Second)
	defer ticker.Stop()
	for {
		if err := c.sample(bus); err != nil {
			return err
		}
		watchdog.Reset(5 * time.Second)
		<-ticker.C
	}
}

package main

import (
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

const keaHeader = "address,hwaddr,client_id,valid_lifetime,expire,subnet_id,fqdn_fwd,fqdn_rev,hostname,state,user_context\n"

func TestLeaseReplay(t *testing.T) {
	base := filepath.Join(t.TempDir(), "dhcp4.leases")
	var r leaseReader
	check := func(now int64, want ...Lease) {
		t.Helper()
		got, err := r.read(base, now)
		if err != nil || got == nil || !slices.Equal(got, want) {
			t.Fatalf("leases = %+v, %v; want %+v", got, err, want)
		}
	}
	const mac = "01:23:45:67:89:ab"
	const old = "10.0.0.2," + mac + ",client,60,150,1,0,0,old,0,private\n"
	const renewed = "10.0.0.2," + mac + ",client,120,200,1,0,0,new,0,private\n"
	const other = "10.0.0.10," + mac + ",client,90,170,1,0,0,<unsafe>,0,private\n"
	writeLog(t, base+".2", keaHeader+old)
	writeLog(t, base+".1", keaHeader+renewed)
	writeLog(t, base, keaHeader+"broken\n"+other)
	second := Lease{IP: "10.0.0.2", MAC: mac, Hostname: "new", Expires: 200}
	first := Lease{IP: "10.0.0.10", MAC: mac, Expires: 170}
	check(100, first, second)
	check(170, second)
	appendLog(t, base, "10.0.0.2,"+mac+",client,0,200,1,0,0,new,0,private")
	check(171, second)
	appendLog(t, base, "\n")
	check(172)
	appendLog(t, base, renewed)
	check(173, second)
	check(200)
}

func TestLeaseRotation(t *testing.T) {
	base := filepath.Join(t.TempDir(), "dhcp4.leases")
	var r leaseReader
	const row = "10.0.0.2,01:23:45:67:89:ab,client,60,150,1,0,0,host,0,private\n"
	check := func(count int) {
		t.Helper()
		if got, err := r.read(base, 100); err != nil || got == nil || len(got) != count {
			t.Fatalf("leases = %+v, %v; want %d", got, err, count)
		}
	}
	writeLog(t, base, keaHeader+row)
	check(1)
	if err := os.Rename(base, base+".1"); err != nil {
		t.Fatal(err)
	}
	writeLog(t, base, keaHeader+strings.Replace(row, ",host,0,", ",host,1,", 1))
	check(0)
	writeLog(t, base, keaHeader)
	check(1)
	writeLog(t, base+".1", keaHeader)
	check(0)
	for _, invalid := range []string{
		strings.Replace(row, ":ab", ":zz", 1),
		strings.Replace(row, "60,150", "60,90", 1),
		strings.Replace(row, "60,150", "bad,150", 1),
	} {
		appendLog(t, base, row+invalid)
		check(0)
	}
}

func TestLeaseUnavailable(t *testing.T) {
	base := filepath.Join(t.TempDir(), "dhcp4.leases")
	var r leaseReader
	unavailable := func() {
		t.Helper()
		if got, err := r.read(base, 100); err == nil || got != nil {
			t.Fatalf("expected unavailable leases; got %+v, %v", got, err)
		}
	}
	unavailable()
	writeLog(t, base, "")
	unavailable()
	writeLog(t, base, "invalid,header\n")
	unavailable()
	var rows strings.Builder
	rows.WriteString(keaHeader)
	for i := 0; i < 1025; i++ {
		fmt.Fprintf(&rows, "10.0.%d.%d,01:23:45:67:89:ab,,60,150,1,0,0,host,0,\n", i/256, i%256)
	}
	writeLog(t, base, rows.String())
	unavailable()
	writeLog(t, base, keaHeader)
	if got, err := r.read(base, 100); err != nil || got == nil || len(got) != 0 {
		t.Fatalf("header-only file = %+v, %v", got, err)
	}
	writeLog(t, base+".2", keaHeader)
	if err := os.Truncate(base+".2", 16<<20); err != nil {
		t.Fatal(err)
	}
	unavailable()
}

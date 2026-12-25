package main

import (
	"encoding/binary"
	"errors"
	"time"

	"github.com/mdlayher/netlink"
	"golang.org/x/sys/unix"
)

type Path struct {
	Name          string  `json:"name"`
	Interface     string  `json:"interface"`
	Gateway       string  `json:"gateway"`
	Priority      int     `json:"priority"`
	SQM           *SQM    `json:"sqm"`
	Healthy       *bool   `json:"healthy"`
	FailedRounds  *int    `json:"failedRounds"`
	StableSeconds *int    `json:"stableSeconds"`
	RXBytes       *uint64 `json:"rxBytes"`
	TXBytes       *uint64 `json:"txBytes"`
	Download      string  `json:"download"`
	Upload        string  `json:"upload"`
}

type SQM struct {
	DownloadKbit int   `json:"downloadKbit"`
	UploadKbit   int   `json:"uploadKbit"`
	Active       *bool `json:"active"`
}

type Firewall struct {
	Active        bool      `json:"active"`
	DeniedInput   *uint64   `json:"deniedInput"`
	DeniedForward *uint64   `json:"deniedForward"`
	Forwards      []Forward `json:"forwards"`
}

type Forward struct {
	Uplink          string `json:"uplink"`
	Zone            string `json:"zone"`
	Protocol        string `json:"protocol"`
	Port            int    `json:"port"`
	Destination     string `json:"destination"`
	DestinationPort int    `json:"destinationPort"`
}

func netlinkDump(protocol int, typ netlink.HeaderType, data []byte) ([]netlink.Message, error) {
	conn, err := netlink.Dial(protocol, nil)
	if err != nil {
		return nil, err
	}
	defer conn.Close()
	if err := conn.SetDeadline(time.Now().Add(500 * time.Millisecond)); err != nil {
		return nil, err
	}
	msgs, err := conn.Execute(netlink.Message{
		Header: netlink.Header{Type: typ, Flags: netlink.Request | netlink.Dump},
		Data:   data,
	})
	if err != nil {
		return nil, err
	}
	for _, m := range msgs {
		if m.Header.Flags&netlink.DumpInterrupted != 0 || m.Header.Type == netlink.Overrun {
			return nil, errors.New("incomplete netlink dump")
		}
	}
	return msgs, nil
}

func decodeAttrs(data []byte, order binary.ByteOrder, visit func(*netlink.AttributeDecoder)) error {
	a, err := netlink.NewAttributeDecoder(data)
	if err != nil {
		return err
	}
	a.ByteOrder = order
	for a.Next() {
		visit(a)
	}
	return a.Err()
}

type counter struct {
	Bytes, Packets uint64
}

func readCounters() (map[string]counter, error) {
	const getObj = unix.NFNL_SUBSYS_NFTABLES<<8 | unix.NFT_MSG_GETOBJ
	msgs, err := netlinkDump(unix.NETLINK_NETFILTER, getObj, []byte{unix.NFPROTO_INET, 0, 0, 0})
	if err != nil {
		return nil, err
	}
	return parseCounters(msgs)
}

func parseCounters(msgs []netlink.Message) (map[string]counter, error) {
	counters := make(map[string]counter)
	for _, m := range msgs {
		if len(m.Data) < 4 { // struct nfgenmsg
			return nil, errors.New("short nftables object header")
		}
		if m.Data[0] != unix.NFPROTO_INET {
			continue
		}
		var table, name string
		var typ uint32
		var data []byte
		err := decodeAttrs(m.Data[4:], binary.BigEndian, func(a *netlink.AttributeDecoder) {
			switch a.Type() {
			case unix.NFTA_OBJ_TABLE:
				table = a.String()
			case unix.NFTA_OBJ_NAME:
				name = a.String()
			case unix.NFTA_OBJ_TYPE:
				typ = a.Uint32()
			case unix.NFTA_OBJ_DATA:
				data = a.Bytes()
			}
		})
		if err != nil {
			return nil, err
		}
		if name == "" || table == "" || typ == 0 {
			return nil, errors.New("incomplete nftables object")
		}
		if table != "router" || typ != unix.NFT_OBJECT_COUNTER {
			continue
		}
		var c counter
		var haveBytes, havePackets bool
		err = decodeAttrs(data, binary.BigEndian, func(a *netlink.AttributeDecoder) {
			switch a.Type() {
			case unix.NFTA_COUNTER_BYTES:
				c.Bytes, haveBytes = a.Uint64(), true
			case unix.NFTA_COUNTER_PACKETS:
				c.Packets, havePackets = a.Uint64(), true
			}
		})
		if err != nil {
			return nil, err
		}
		if !haveBytes || !havePackets {
			return nil, errors.New("incomplete nftables counter")
		}
		counters[name] = c
	}
	return counters, nil
}

type queue struct {
	Interface string
	Parent    uint32
	Bandwidth uint64 // bytes per second
	Ingress   bool
}

// Linux UAPI: struct tcmsg (rtnetlink.h) and TCA_CAKE_* (pkt_sched.h).
const (
	tcmsgSize      = 20
	cakeBaseRate64 = 2
	cakeIngress    = 15
)

func readQueues() ([]queue, error) {
	links, err := netlinkDump(unix.NETLINK_ROUTE, unix.RTM_GETLINK, make([]byte, unix.SizeofIfInfomsg))
	if err != nil {
		return nil, err
	}
	qdiscs, err := netlinkDump(unix.NETLINK_ROUTE, unix.RTM_GETQDISC, make([]byte, tcmsgSize))
	if err != nil {
		return nil, err
	}
	return parseQueues(links, qdiscs)
}

func parseQueues(links, qdiscs []netlink.Message) ([]queue, error) {
	names := make(map[uint32]string)
	for _, m := range links {
		if len(m.Data) < unix.SizeofIfInfomsg {
			return nil, errors.New("short link header")
		}
		index := binary.NativeEndian.Uint32(m.Data[4:])
		err := decodeAttrs(m.Data[unix.SizeofIfInfomsg:], binary.NativeEndian, func(a *netlink.AttributeDecoder) {
			if a.Type() == unix.IFLA_IFNAME {
				names[index] = a.String()
			}
		})
		if err != nil {
			return nil, err
		}
	}

	queues := make([]queue, 0)
	for _, m := range qdiscs {
		if len(m.Data) < tcmsgSize {
			return nil, errors.New("short qdisc header")
		}
		var kind string
		var options []byte
		err := decodeAttrs(m.Data[tcmsgSize:], binary.NativeEndian, func(a *netlink.AttributeDecoder) {
			switch a.Type() {
			case unix.TCA_KIND:
				kind = a.String()
			case unix.TCA_OPTIONS:
				options = a.Bytes()
			}
		})
		if err != nil {
			return nil, err
		}
		if kind == "" {
			return nil, errors.New("missing qdisc kind")
		}
		if kind != "cake" {
			continue
		}
		q := queue{
			Interface: names[binary.NativeEndian.Uint32(m.Data[4:])],
			Parent:    binary.NativeEndian.Uint32(m.Data[12:]),
		}
		var haveRate bool
		err = decodeAttrs(options, binary.NativeEndian, func(a *netlink.AttributeDecoder) {
			switch a.Type() {
			case cakeBaseRate64:
				q.Bandwidth, haveRate = a.Uint64(), true
			case cakeIngress:
				q.Ingress = a.Uint32() != 0
			}
		})
		if err != nil {
			return nil, err
		}
		if q.Interface == "" || !haveRate {
			return nil, errors.New("incomplete CAKE queue")
		}
		queues = append(queues, q)
	}
	return queues, nil
}

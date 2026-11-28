//  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.

// wgpeer: a WireGuard peer for `tools/test_wireguard.c` (`docs/vpn.md` V2,
// decision 5) - wireguard-go, the protocol's own user-space implementation,
// on its user-space network stack, so it needs no interface and no root.
//
//	wgpeer -port 51820 -private HEX -peer HEX [-psk HEX] [-keepalive N] [-endpoint A:P]
//	       [-address 10.9.0.1] [-allowed 10.9.0.2/32] [-serve]
//	wgpeer -genkey
//
// It listens for WireGuard on the port given, takes `-address` inside the
// tunnel and allows the peer `-allowed`, and echoes every UDP datagram sent
// to its address's port 7 back to its sender. Given an endpoint and a
// keepalive, it begins the handshake itself, so the other side is the
// responder. It prints "wgpeer: ready" once it is listening; what the test
// checks is what comes back.
//
// `-serve` is a VPN's far side for `tools/run_vpn.py` (`docs/vpn.md` V4):
// a web server on its address's port 80 - `/` a line of text, `/bytes/N`
// N bytes for a download's rate - and a DNS server on port 53 that answers
// every A question with 10.7.0.53, so a name asked through the tunnel is
// told apart from one asked anywhere else. `-genkey` prints a private key
// and its public key, in hex, and stops.
package main

import (
	"crypto/rand"
	"encoding/binary"
	"encoding/hex"
	"flag"
	"fmt"
	"net"
	"net/http"
	"net/netip"
	"os"
	"strconv"
	"strings"

	"golang.org/x/crypto/curve25519"

	"golang.zx2c4.com/wireguard/conn"
	"golang.zx2c4.com/wireguard/device"
	"golang.zx2c4.com/wireguard/tun"
	"golang.zx2c4.com/wireguard/tun/netstack"
)

func main() {
	port := flag.Int("port", 51820, "WireGuard's UDP port")
	priv := flag.String("private", "", "this peer's private key, hex")
	peer := flag.String("peer", "", "the other peer's public key, hex")
	psk := flag.String("psk", "", "the pre-shared key, hex")
	keepalive := flag.Int("keepalive", 0, "PersistentKeepalive, seconds")
	endpoint := flag.String("endpoint", "", "the other peer's address, for this one to begin")
	verbose := flag.Bool("v", false, "wireguard-go's own log")
	address := flag.String("address", "10.9.0.1", "this peer's address inside the tunnel")
	allowed := flag.String("allowed", "10.9.0.2/32", "the other peer's AllowedIPs")
	serve := flag.Bool("serve", false, "a web page and a DNS answer inside the tunnel")
	genkey := flag.Bool("genkey", false, "print a private key and its public key, hex")
	flag.Parse()

	if *genkey {
		var k [32]byte
		if _, err := rand.Read(k[:]); err != nil {
			fmt.Fprintln(os.Stderr, "wgpeer:", err)
			os.Exit(1)
		}
		k[0] &= 248
		k[31] = (k[31] & 127) | 64
		pub, err := curve25519.X25519(k[:], curve25519.Basepoint)
		if err != nil {
			fmt.Fprintln(os.Stderr, "wgpeer:", err)
			os.Exit(1)
		}
		fmt.Println(hex.EncodeToString(k[:]), hex.EncodeToString(pub))
		return
	}

	self := netip.MustParseAddr(*address)
	tunDev, tnet, err := netstack.CreateNetTUN([]netip.Addr{self}, nil, 1420)
	if err != nil {
		fmt.Fprintln(os.Stderr, "wgpeer:", err)
		os.Exit(1)
	}

	level := device.LogLevelError
	if *verbose {
		level = device.LogLevelVerbose
	}
	var inner tun.Device = tunDev
	if os.Getenv("WGPEER_TRACE") != "" {
		inner = &traced{Device: tunDev}
	}
	dev := device.NewDevice(inner, conn.NewDefaultBind(), device.NewLogger(level, "wgpeer: "))

	cfg := fmt.Sprintf("private_key=%s\nlisten_port=%d\npublic_key=%s\nallowed_ip=%s\n",
		*priv, *port, *peer, *allowed)
	if *psk != "" {
		cfg += "preshared_key=" + *psk + "\n"
	}
	if *endpoint != "" {
		cfg += "endpoint=" + *endpoint + "\n"
	}
	if *keepalive > 0 {
		cfg += fmt.Sprintf("persistent_keepalive_interval=%d\n", *keepalive)
	}
	if err := dev.IpcSet(cfg); err != nil {
		fmt.Fprintln(os.Stderr, "wgpeer:", err)
		os.Exit(1)
	}
	if err := dev.Up(); err != nil {
		fmt.Fprintln(os.Stderr, "wgpeer:", err)
		os.Exit(1)
	}

	if *serve {
		if err := serveInside(tnet, self); err != nil {
			fmt.Fprintln(os.Stderr, "wgpeer:", err)
			os.Exit(1)
		}
	}

	echo, err := tnet.ListenUDP(&net.UDPAddr{IP: net.IP(self.AsSlice()), Port: 7})
	if err != nil {
		fmt.Fprintln(os.Stderr, "wgpeer:", err)
		os.Exit(1)
	}

	fmt.Println("wgpeer: ready")
	buf := make([]byte, 2048)
	for {
		n, from, err := echo.ReadFrom(buf)
		if err != nil {
			fmt.Fprintln(os.Stderr, "wgpeer:", err)
			os.Exit(1)
		}
		echo.WriteTo(buf[:n], from)
	}
}

// The far side of a VPN, inside the tunnel: a page, bytes to count, and a
// name's answer.
func serveInside(tnet *netstack.Net, self netip.Addr) error {
	ip := net.IP(self.AsSlice())

	web, err := tnet.ListenTCP(&net.TCPAddr{IP: ip, Port: 80})
	if err != nil {
		return err
	}
	mux := http.NewServeMux()
	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprintln(w, "kosmos through wireguard")
	})
	mux.HandleFunc("/bytes/", func(w http.ResponseWriter, r *http.Request) {
		n, err := strconv.Atoi(strings.TrimPrefix(r.URL.Path, "/bytes/"))
		if err != nil || n < 0 || n > 64<<20 {
			http.Error(w, "no", http.StatusBadRequest)
			return
		}
		w.Header().Set("Content-Length", strconv.Itoa(n))
		chunk := make([]byte, 32768)
		for i := range chunk {
			chunk[i] = 'w'
		}
		for n > 0 {
			k := len(chunk)
			if k > n {
				k = n
			}
			if _, err := w.Write(chunk[:k]); err != nil {
				return
			}
			n -= k
		}
	})
	go http.Serve(web, mux)

	dns, err := tnet.ListenUDP(&net.UDPAddr{IP: ip, Port: 53})
	if err != nil {
		return err
	}
	go func() {
		buf := make([]byte, 1500)
		for {
			n, from, err := dns.ReadFrom(buf)
			if err != nil {
				return
			}
			if answer := answerA(buf[:n]); answer != nil {
				dns.WriteTo(answer, from)
			}
		}
	}()
	return nil
}

// An answer to one A question: 10.7.0.53, whatever the name.
func answerA(q []byte) []byte {
	if len(q) < 12 || binary.BigEndian.Uint16(q[4:6]) != 1 {
		return nil
	}
	end := 12
	for end < len(q) && q[end] != 0 {
		end += int(q[end]) + 1
	}
	end += 5 // the zero, the type and the class
	if end > len(q) {
		return nil
	}
	out := make([]byte, 0, end+16)
	out = append(out, q[0], q[1], 0x81, 0x80, 0, 1, 0, 1, 0, 0, 0, 0)
	out = append(out, q[12:end]...)
	out = append(out, 0xc0, 0x0c, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4, 10, 7, 0, 53)
	return out
}

// Every TCP segment through the tunnel, said on stderr: a diagnostic, for
// `WGPEER_TRACE=1`. "in" is from the other peer into this one's stack.
type traced struct {
	tun.Device
}

func tcpLine(way string, p []byte) {
	if len(p) < 40 || p[0]>>4 != 4 || p[9] != 6 {
		return
	}
	ihl := int(p[0]&15) * 4
	t := p[ihl:]
	off := int(t[12]>>4) * 4
	fmt.Fprintf(os.Stderr, "trace %s seq %d ack %d flags %02x win %d len %d\n", way,
		binary.BigEndian.Uint32(t[4:8]), binary.BigEndian.Uint32(t[8:12]), t[13],
		binary.BigEndian.Uint16(t[14:16]), len(p)-ihl-off)
}

func (d *traced) Write(bufs [][]byte, offset int) (int, error) {
	for _, b := range bufs {
		tcpLine("in", b[offset:])
	}
	return d.Device.Write(bufs, offset)
}

func (d *traced) Read(bufs [][]byte, sizes []int, offset int) (int, error) {
	n, err := d.Device.Read(bufs, sizes, offset)
	for i := 0; i < n; i++ {
		tcpLine("out", bufs[i][offset:offset+sizes[i]])
	}
	return n, err
}

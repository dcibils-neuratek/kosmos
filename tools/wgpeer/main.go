//  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.

// wgpeer: a WireGuard peer for `tools/test_wireguard.c` (`docs/vpn.md` V2,
// decision 5) - wireguard-go, the protocol's own user-space implementation,
// on its user-space network stack, so it needs no interface and no root.
//
//	wgpeer -port 51820 -private HEX -peer HEX [-psk HEX] [-keepalive N] [-endpoint A:P]
//
// It listens for WireGuard on the port given, takes 10.9.0.1 inside the
// tunnel and allows the peer 10.9.0.2, and echoes every UDP datagram sent to
// 10.9.0.1:7 back to its sender. Given an endpoint and a keepalive, it
// begins the handshake itself, so the other side is the responder. It
// prints "wgpeer: ready" once it is listening; what the test checks is what
// comes back.
package main

import (
	"flag"
	"fmt"
	"net"
	"net/netip"
	"os"

	"golang.zx2c4.com/wireguard/conn"
	"golang.zx2c4.com/wireguard/device"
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
	flag.Parse()

	tunDev, tnet, err := netstack.CreateNetTUN(
		[]netip.Addr{netip.MustParseAddr("10.9.0.1")}, nil, 1420)
	if err != nil {
		fmt.Fprintln(os.Stderr, "wgpeer:", err)
		os.Exit(1)
	}

	level := device.LogLevelError
	if *verbose {
		level = device.LogLevelVerbose
	}
	dev := device.NewDevice(tunDev, conn.NewDefaultBind(), device.NewLogger(level, "wgpeer: "))

	cfg := fmt.Sprintf("private_key=%s\nlisten_port=%d\npublic_key=%s\nallowed_ip=10.9.0.2/32\n",
		*priv, *port, *peer)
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

	echo, err := tnet.ListenUDP(&net.UDPAddr{IP: net.ParseIP("10.9.0.1"), Port: 7})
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

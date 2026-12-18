// RelayAWG creates an in-memory network stack; it never opens a system TUN.
package main

import (
	"context"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"os"
	"strings"
	"time"

	"github.com/amnezia-vpn/amneziawg-go/v3/conn"
	"github.com/amnezia-vpn/amneziawg-go/v3/device"
	"github.com/amnezia-vpn/amneziawg-go/v3/tun/netstack"
	socks "github.com/things-go/go-socks5"
)

var invalid = errors.New("invalid Relay AWG profile")

func connect(profile string, listenPort int) (*netstack.Net, *device.Device, error) {
	vals := map[string]string{}
	for _, line := range strings.Split(profile, "\n") {
		line = strings.TrimSpace(line)
		if line == "" || line == "[Interface]" || line == "[Peer]" {
			continue
		}
		key, value, ok := strings.Cut(line, "=")
		key = strings.ToLower(strings.TrimSpace(key))
		if !ok || vals[key] != "" || strings.ContainsAny(value, "\r\x00") {
			return nil, nil, invalid
		}
		vals[key] = strings.TrimSpace(value)
	}
	addr, err := netip.ParsePrefix(vals["address"])
	if err != nil || addr.Bits() != 32 || vals["mtu"] != "1280" || vals["dns"] != "1.1.1.1" {
		return nil, nil, invalid
	}
	endpoint, err := net.ResolveUDPAddr("udp", vals["endpoint"])
	if err != nil || endpoint.IP == nil || endpoint.Port < 1 {
		return nil, nil, invalid
	}
	var config strings.Builder
	for _, name := range []string{"privatekey", "headerprotectionkey", "publickey", "presharedkey"} {
		raw, err := base64.StdEncoding.DecodeString(vals[name])
		if err != nil || len(raw) != 32 {
			return nil, nil, invalid
		}
		vals[name] = hex.EncodeToString(raw)
	}
	fmt.Fprintf(&config, "private_key=%s\nlisten_port=%d\n", vals["privatekey"], listenPort)
	for _, name := range []string{"jc", "jmin", "jmax", "s1", "s2", "s3", "s4", "h1", "h2", "h3", "h4", "header_protection_key", "content_padding_addition", "random_trailers"} {
		value := vals[strings.ReplaceAll(name, "_", "")]
		if value == "" {
			return nil, nil, invalid
		}
		fmt.Fprintf(&config, "%s=%s\n", name, value)
	}
	fmt.Fprintf(&config, "public_key=%s\npreshared_key=%s\nallowed_ip=0.0.0.0/0\nendpoint=%s\npersistent_keepalive_interval=25\n", vals["publickey"], vals["presharedkey"], endpoint.String())
	tun, stack, err := netstack.CreateNetTUN([]netip.Addr{addr.Addr()}, []netip.Addr{netip.MustParseAddr(vals["dns"])}, 1280)
	if err != nil {
		return nil, nil, invalid
	}
	dev := device.NewDevice(tun, conn.NewDefaultBind(), device.NewLogger(device.LogLevelSilent, ""))
	if dev.IpcSet(config.String()) != nil || dev.Up() != nil {
		dev.Close()
		return nil, nil, invalid
	}
	return stack, dev, nil
}

type resolver struct{ stack *netstack.Net }

func (r resolver) Resolve(ctx context.Context, name string) (context.Context, net.IP, error) {
	c, cancel := context.WithTimeout(ctx, 8*time.Second)
	defer cancel()
	ips, err := r.stack.LookupContextHost(c, name)
	if err == nil {
		for _, address := range ips {
			if ip := net.ParseIP(address).To4(); ip != nil {
				return ctx, ip, nil
			}
		}
	}
	return ctx, nil, invalid
}

func serve(l net.Listener, stack *netstack.Net, password string) error {
	dial := func(ctx context.Context, network, addr string) (net.Conn, error) {
		host, _, err := net.SplitHostPort(addr)
		if err != nil || (network != "tcp" && network != "udp") {
			return nil, invalid
		}
		if net.ParseIP(host) == nil {
			_, ip, err := (resolver{stack}).Resolve(ctx, host)
			if err != nil {
				return nil, invalid
			}
			_, port, _ := net.SplitHostPort(addr)
			host = ip.String()
			addr = net.JoinHostPort(host, port)
		}
		ip := net.ParseIP(host).To4()
		if ip == nil || ip.IsPrivate() || !ip.IsGlobalUnicast() {
			return nil, invalid
		}
		c, cancel := context.WithTimeout(ctx, 12*time.Second)
		defer cancel()
		return stack.DialContext(c, network, addr)
	}
	return socks.NewServer(socks.WithCredential(socks.StaticCredentials{"relay": password}),
		socks.WithRule(socks.NewPermitConnAndAss()), socks.WithBindIP(net.IPv4(127, 0, 0, 1)), socks.WithResolver(resolver{stack}), socks.WithDial(dial)).Serve(l)
}

func main() {
	var request struct{ Profile, Password string }
	decoder := json.NewDecoder(os.Stdin)
	if decoder.Decode(&request) != nil || len(request.Password) < 24 {
		os.Exit(1)
	}
	stack, dev, err := connect(request.Profile, 0)
	if err != nil {
		os.Exit(2)
	}
	defer dev.Close()
	l, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		os.Exit(3)
	}
	defer l.Close()
	// stdin is also a lifetime lease held only by the supervising parent.
	go func() { var b [1]byte; os.Stdin.Read(b[:]); l.Close() }()
	fmt.Println(l.Addr().(*net.TCPAddr).Port)
	serve(l, stack, request.Password)
}

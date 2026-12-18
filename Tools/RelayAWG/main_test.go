package main

import (
	"context"
	"crypto/ecdh"
	"crypto/rand"
	"encoding/base64"
	"fmt"
	"golang.org/x/net/proxy"
	"io"
	"net"
	"net/http"
	"net/netip"
	"testing"
	"time"
)

func TestTunnel(t *testing.T) {
	key := func() *ecdh.PrivateKey {
		k, err := ecdh.X25519().GenerateKey(rand.Reader)
		if err != nil {
			t.Fatal(err)
		}
		return k
	}
	local, remote := key(), key()
	enc := base64.StdEncoding.EncodeToString
	hp, psk := enc(key().Bytes()), enc(key().Bytes())
	makeProfile := func(k, peer *ecdh.PrivateKey, addr, endpoint string) string {
		return fmt.Sprintf(`[Interface]
Address = %s/32
DNS = 1.1.1.1
MTU = 1280
PrivateKey = %s
Jc = 5
Jmin = 50
Jmax = 1000
S1 = 16
S2 = 16
S3 = 16
S4 = 16
H1 = 18000-18999
H2 = 43000-43999
H3 = 77000-77999
H4 = 97000-97999
HeaderProtectionKey = %s
ContentPaddingAddition = 1-48
RandomTrailers = 1
[Peer]
PublicKey = %s
PresharedKey = %s
AllowedIPs = 0.0.0.0/0, ::/0
Endpoint = %s
PersistentKeepalive = 25`, addr, enc(k.Bytes()), hp, enc(peer.PublicKey().Bytes()), psk, endpoint)
	}
	a, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	port := a.LocalAddr().(*net.UDPAddr).Port
	a.Close()
	server, sd, err := connect(makeProfile(remote, local, "198.18.0.1", "127.0.0.1:1"), port)
	if err != nil {
		t.Fatal(err)
	}
	defer sd.Close()
	ln, err := server.ListenTCPAddrPort(netip.MustParseAddrPort("198.18.0.1:8092"))
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	go http.Serve(ln, http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { io.WriteString(w, "relay-awg") }))
	client, cd, err := connect(makeProfile(local, remote, "10.252.42.2", fmt.Sprintf("127.0.0.1:%d", port)), 0)
	if err != nil {
		t.Fatal(err)
	}
	defer cd.Close()
	socks, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer socks.Close()
	go serve(socks, client, "test-pass")
	for _, pw := range []string{"wrong", "test-pass"} {
		d, err := proxy.SOCKS5("tcp", socks.Addr().String(), &proxy.Auth{User: "relay", Password: pw}, proxy.Direct)
		if err != nil {
			t.Fatal(err)
		}
		h := http.Client{Transport: &http.Transport{DialContext: func(ctx context.Context, s, a string) (net.Conn, error) { return d.Dial(s, a) }, DisableKeepAlives: true}, Timeout: 7 * time.Second}
		resp, err := h.Get("http://198.18.0.1:8092/")
		if pw == "wrong" {
			if err == nil {
				t.Fatal("bad password accepted")
			}
			continue
		}
		if err != nil {
			t.Fatal(err)
		}
		data, _ := io.ReadAll(resp.Body)
		resp.Body.Close()
		if string(data) != "relay-awg" {
			t.Fatal("response")
		}
	}
}

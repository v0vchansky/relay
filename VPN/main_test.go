package main

import (
	"context"
	"net"
	"os"
	"strings"
	"syscall"
	"testing"
	"time"
)

func TestResolve(t *testing.T) {
	raw := []byte(`{"outbounds":[{"protocol":"vless","settings":{"vnext":[{"address":"localhost","port":443,"users":[]}]},"streamSettings":{"tlsSettings":{}}}],"inbounds":[]}`)
	data, err := resolve(context.Background(), raw)
	if err != nil || !strings.Contains(string(data), `"serverName":"localhost"`) || strings.Contains(string(data), `"address":"localhost"`) {
		t.Fatal("bootstrap lookup or TLS name missing", err)
	}
	if _, err := resolve(context.Background(), []byte("{}")); err == nil {
		t.Fatal("accepted broken profile")
	}
}

// Exercise the real macOS descriptor handoff without asking for root or modifying routes.
func TestHandoff(t *testing.T) {
	sockets, err := syscall.Socketpair(syscall.AF_UNIX, syscall.SOCK_STREAM, 0)
	if err != nil {
		t.Fatal(err)
	}
	client := os.NewFile(uintptr(sockets[0]), "client")
	peer := os.NewFile(uintptr(sockets[1]), "peer")
	defer client.Close()
	defer peer.Close()
	c, err := net.FileConn(client)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	c.SetDeadline(time.Now().Add(3 * time.Second))
	input, output, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer input.Close()
	defer output.Close()
	if err := syscall.Sendmsg(sockets[1], []byte("T"), syscall.UnixRights(int(input.Fd())), nil, 0); err != nil {
		t.Fatal(err)
	}
	fd, err := receiveFD(c.(*net.UnixConn))
	if err != nil {
		t.Fatal(err)
	}
	defer fd.Close()
	if _, err = output.Write([]byte("x")); err != nil {
		t.Fatal(err)
	}
	var b [1]byte
	if _, err = fd.Read(b[:]); err != nil || b[0] != 'x' {
		t.Fatal("wrong descriptor", err)
	}
	go func() {
		var request [1]byte
		if _, err := peer.Read(request[:]); err == nil && request[0] == 'R' {
			peer.Write([]byte("A"))
		}
	}()
	if !activate(c.(*net.UnixConn)) {
		t.Fatal("readiness handshake")
	}
}

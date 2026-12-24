// The unprivileged owner of a VPN session. Relay closes stdin to disconnect.
// Xray receives only the tunnel FD and a generated JSON configuration.
package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"
)

var helperSHA string // digest of the signed helper, pinned by Scripts/build.sh

const authorize = `on run argv
    set helper to quoted form of item 1 of argv
    set channel to quoted form of item 2 of argv
    set pin to quoted form of item 3 of argv
    set setup to "set -eu; umask 077; dir=$(/usr/bin/mktemp -d /private/var/run/relay.XXXXXXXX); trap '/bin/rm -f \"$dir/tun\"; /bin/rmdir \"$dir\"' EXIT; /bin/cp -X " & helper & " \"$dir/tun\"; got=$(/usr/bin/openssl dgst -sha256 -r \"$dir/tun\" | /usr/bin/cut -d ' ' -f 1); test \"$got\" = " & pin & "; /bin/chmod 700 \"$dir/tun\"; \"$dir/tun\" " & channel
    do shell script setup with prompt "Relay: создать временный VPN для этого Mac и настроить маршруты и DNS." with administrator privileges
end run`

func receiveFD(conn *net.UnixConn) (*os.File, error) {
	marker := make([]byte, 1)
	control := make([]byte, syscall.CmsgSpace(4))
	n, oob, flags, _, err := conn.ReadMsgUnix(marker, control)
	if err != nil || n != 1 || marker[0] != 'T' || flags&syscall.MSG_CTRUNC != 0 {
		return nil, errors.New("utun unavailable")
	}
	messages, err := syscall.ParseSocketControlMessage(control[:oob])
	if err != nil || len(messages) != 1 {
		return nil, errors.New("no descriptor")
	}
	fds, err := syscall.ParseUnixRights(&messages[0])
	if err != nil || len(fds) != 1 {
		return nil, errors.New("invalid descriptor")
	}
	syscall.CloseOnExec(fds[0])
	return os.NewFile(uintptr(fds[0]), "utun"), nil
}

func connect(ctx context.Context, dir string) (*net.UnixConn, *os.File, string) {
	if len(helperSHA) != 64 {
		return nil, nil, "helper"
	}
	temp, err := os.MkdirTemp("/private/tmp", "relay-")
	if err != nil {
		return nil, nil, "helper"
	}
	defer os.RemoveAll(temp)
	// Give the approved system command a private, short-lived copy, independent
	// of whether macOS allows that process to read the source checkout.
	helper := filepath.Join(temp, "relay-tun")
	contents, err := os.ReadFile(filepath.Join(dir, "relay-tun"))
	if err != nil || os.WriteFile(helper, contents, 0600) != nil {
		return nil, nil, "helper"
	}
	path := filepath.Join(temp, "control")
	listener, err := net.ListenUnix("unix", &net.UnixAddr{Name: path, Net: "unix"})
	if err != nil {
		return nil, nil, "helper"
	}
	defer listener.Close()
	cmd := exec.CommandContext(ctx, "/usr/bin/osascript", "-e", authorize, helper, path, helperSHA)
	cmd.Dir = "/"
	cmd.Env = []string{"PATH=/bin:/usr/bin:/sbin:/usr/sbin"}
	if cmd.Start() != nil {
		return nil, nil, "helper"
	}
	go func() { _ = cmd.Wait(); listener.Close() }()
	listener.SetDeadline(time.Now().Add(2 * time.Minute))
	conn, err := listener.AcceptUnix()
	if err != nil {
		return nil, nil, "authorization"
	}
	conn.SetDeadline(time.Now().Add(15 * time.Second))
	tunnel, err := receiveFD(conn)
	if err != nil {
		conn.Close()
		return nil, nil, "interface"
	}
	return conn, tunnel, ""
}

// A VLESS endpoint must not depend on its own tunnel for initial DNS.
// Preserve the original TLS server name if it was implicit.
func resolve(ctx context.Context, raw []byte) ([]byte, error) {
	var cfg struct {
		Inbounds  json.RawMessage `json:"inbounds"`
		Outbounds []struct {
			Protocol string `json:"protocol"`
			Settings struct {
				Vnext []struct {
					Address string          `json:"address"`
					Port    int             `json:"port"`
					Users   json.RawMessage `json:"users"`
				} `json:"vnext"`
			} `json:"settings"`
			Stream map[string]any `json:"streamSettings"`
		} `json:"outbounds"`
		Log json.RawMessage `json:"log"`
	}
	if json.Unmarshal(raw, &cfg) != nil || len(cfg.Outbounds) != 1 || cfg.Outbounds[0].Protocol != "vless" ||
		len(cfg.Outbounds[0].Settings.Vnext) != 1 {
		return nil, errors.New("bad profile")
	}
	out := &cfg.Outbounds[0]
	host := out.Settings.Vnext[0].Address
	if net.ParseIP(host) != nil {
		return raw, nil
	}
	timeout, cancel := context.WithTimeout(ctx, 6*time.Second)
	defer cancel()
	ips, err := net.DefaultResolver.LookupIPAddr(timeout, host)
	if err != nil || len(ips) == 0 {
		return nil, errors.New("resolution failed")
	}
	ip := ips[0].IP
	for _, v := range ips {
		if v.IP.To4() != nil {
			ip = v.IP
			break
		}
	}
	out.Settings.Vnext[0].Address = ip.String()
	for _, key := range []string{"tlsSettings", "realitySettings"} {
		if fields, ok := out.Stream[key].(map[string]any); ok && (fields["serverName"] == nil || fields["serverName"] == "") {
			fields["serverName"] = host
		}
	}
	return json.Marshal(cfg)
}

type engine struct {
	command *exec.Cmd
	done    chan struct{}
}

func (e *engine) stop() {
	if e.command == nil {
		return
	}
	_ = e.command.Process.Signal(syscall.SIGTERM)
	select {
	case <-e.done:
	case <-time.After(time.Second):
		_ = e.command.Process.Kill()
		<-e.done
	}
	*e = engine{}
}

func (e *engine) start(ctx context.Context, binary string, data []byte, tunnel *os.File) bool {
	e.stop()
	cmd := exec.CommandContext(ctx, binary, "run", "-format", "json", "-c", "stdin:")
	cmd.Env = []string{"PATH=/usr/bin:/bin", "XRAY_TUN_FD=3"}
	cmd.ExtraFiles = []*os.File{tunnel}
	cmd.Stdin = bytes.NewReader(data)
	if cmd.Start() != nil {
		return false
	}
	done := make(chan struct{})
	*e = engine{cmd, done}
	go func() { _ = cmd.Wait(); close(done) }()
	select {
	case <-done:
		return false
	case <-ctx.Done():
		return false
	case <-time.After(400 * time.Millisecond):
		return true
	}
}

func activate(conn *net.UnixConn) bool {
	if _, err := conn.Write([]byte("R")); err != nil {
		return false
	}
	var ack [1]byte
	if _, err := io.ReadFull(conn, ack[:]); err != nil || ack[0] != 'A' {
		return false
	}
	return conn.SetDeadline(time.Time{}) == nil
}

func session(ctx context.Context, dir string, input <-chan []byte) string {
	var first []byte
	select {
	case <-ctx.Done():
		return ""
	case first = <-input:
	}
	cfg, err := resolve(ctx, first)
	if err != nil {
		return "resolution"
	}
	conn, tun, status := connect(ctx, dir)
	if status != "" {
		return status
	}
	defer conn.Close()
	defer tun.Close()
	binary := filepath.Join(dir, "xray")
	var xray engine
	defer xray.stop()
	if !xray.start(ctx, binary, cfg, tun) {
		return "engine"
	}
	if !activate(conn) {
		return "routes"
	}
	lost := make(chan struct{})
	go func() { var b [1]byte; _, _ = conn.Read(b[:]); close(lost) }()
	for {
		fmt.Println("ready")
		select {
		case <-ctx.Done():
			return ""
		case <-lost:
			return "routes"
		case <-xray.done:
			return "engine"
		case raw := <-input:
			data, err := resolve(ctx, raw)
			if err != nil {
				return "resolution"
			}
			if !xray.start(ctx, binary, data, tun) {
				return "engine"
			}
		}
	}
}

func main() {
	exe, err := os.Executable()
	if err != nil || os.Geteuid() == 0 {
		os.Exit(1)
	}
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	input := make(chan []byte, 1)
	go func() {
		defer cancel()
		lines := bufio.NewScanner(os.Stdin)
		for lines.Scan() {
			if strings.TrimSpace(lines.Text()) == "" {
				return
			}
			select {
			case input <- bytes.Clone(lines.Bytes()):
			case <-ctx.Done():
				return
			}
		}
	}()
	if status := session(ctx, filepath.Dir(exe), input); status != "" && ctx.Err() == nil {
		fmt.Println(status)
	}
}

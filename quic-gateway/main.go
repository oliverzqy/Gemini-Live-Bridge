// Local voice gateway and WAV client. Framing and audio flow adapted from
// MeowRay/tesla-voice-assistant a2505b4. See LICENSE in this directory.
package main

import (
	"bytes"
	"context"
	"crypto/ed25519"
	"crypto/hmac"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"math/big"
	"net"
	"net/http"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"time"

	"github.com/gorilla/websocket"
	"github.com/quic-go/quic-go"
	"tesla-voice-quic/internal/protocol"
)

const alpn = "assistant-v1"
const voiceRate = 24000
const maxBytes = 4 << 20

type pairing struct {
	Port int
	Auth string
	Leaf []byte
}

func address(port int) string { return fmt.Sprintf("127.0.0.1:%d", port) }

func identity() (tls.Certificate, error) {
	pub, key, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		return tls.Certificate{}, err
	}
	cert := x509.Certificate{SerialNumber: big.NewInt(time.Now().UnixNano()), NotBefore: time.Now().Add(-time.Minute), NotAfter: time.Now().Add(24 * time.Hour), IPAddresses: []net.IP{net.ParseIP("127.0.0.1")}, KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}}
	der, err := x509.CreateCertificate(rand.Reader, &cert, &cert, pub, key)
	return tls.Certificate{Certificate: [][]byte{der}, PrivateKey: key}, err
}

func serve(ctx context.Context, path string, port int, token string) error {
	if len(token) < 24 || port < 1 || port > 65535 {
		return errors.New("invalid loopback service configuration")
	}
	pair, err := identity()
	if err != nil {
		return err
	}
	conf := &tls.Config{MinVersion: tls.VersionTLS13, Certificates: []tls.Certificate{pair}, NextProtos: []string{alpn}}
	ln, err := quic.ListenAddr(address(0), conf, &quic.Config{MaxIncomingStreams: 1, MaxIncomingUniStreams: 1, MaxIdleTimeout: 60 * time.Second})
	if err != nil {
		return err
	}
	defer ln.Close()
	secret := make([]byte, 32)
	if _, err = rand.Read(secret); err != nil {
		return err
	}
	info := pairing{ln.Addr().(*net.UDPAddr).Port, base64.StdEncoding.EncodeToString(secret), pair.Certificate[0]}
	temp, err := os.CreateTemp(filepath.Dir(path), ".local-voice-*")
	if err != nil {
		return err
	}
	defer os.Remove(temp.Name())
	if err = json.NewEncoder(temp).Encode(info); err != nil {
		temp.Close()
		return err
	}
	if err = temp.Close(); err != nil {
		return err
	}
	if err = os.Link(temp.Name(), path); err != nil {
		return fmt.Errorf("cannot create session file: %w", err)
	}
	defer os.Remove(path)
	fmt.Println("本机 QUIC 网关已就绪")
	slots := make(chan struct{}, 3)
	for {
		c, err := ln.Accept(ctx)
		if err != nil {
			return ctx.Err()
		}
		select {
		case slots <- struct{}{}:
			go func() {
				defer func() { <-slots }()
				defer c.CloseWithError(0, "done")
				one, stop := context.WithTimeout(c.Context(), 70*time.Second)
				defer stop()
				if err := handle(one, c, info.Auth, port, token); err != nil && c.Context().Err() == nil {
					log.Printf("本次音频会话未完成 (%T)", err)
				}
			}()
		default:
			c.CloseWithError(1, "busy")
		}
	}
}

// A session accepts exactly one authenticated voice question, with its own
// incoming and outgoing Ogg Opus streams. The model never receives peer identity.
func handle(ctx context.Context, c *quic.Conn, auth string, port int, token string) error {
	ctrl, err := c.AcceptStream(ctx)
	if err != nil {
		return err
	}
	ctrl.SetDeadline(time.Now().Add(5 * time.Second))
	init, _, err := protocol.ReadJSON(ctrl)
	if err != nil {
		return err
	}
	proof, _ := init["authorization"].(string)
	if init["command"] != "connected" || !hmac.Equal([]byte(proof), []byte(auth)) {
		return errors.New("pairing failed")
	}
	start, _, err := protocol.ReadJSON(ctrl)
	if err != nil || start["command"] != "interaction_start" {
		return errors.New("missing interaction")
	}
	if err = protocol.WriteJSON(ctrl, map[string]any{"interaction_ack": true, "interaction_idx": 1}); err != nil {
		return err
	}
	deadline, _ := ctx.Deadline()
	ctrl.SetDeadline(deadline)
	src, err := c.AcceptUniStream(ctx)
	if err != nil {
		return err
	}
	src.SetReadDeadline(time.Now().Add(15 * time.Second))
	payload, err := limited(src)
	if err != nil {
		return err
	}
	pcm, err := ffmpeg(ctx, payload, "-f", "ogg", "-i", "pipe:0", "-t", "12", "-ac", "1", "-ar", "24000", "-f", "s16le", "pipe:1")
	if err != nil {
		return err
	}
	reply, err := ask(ctx, pcm, port, token)
	if err != nil {
		return err
	}
	ogg, err := ffmpeg(ctx, reply, "-f", "s16le", "-ar", "24000", "-ac", "1", "-i", "pipe:0", "-c:a", "libopus", "-frame_duration", "20", "-page_duration", "20000", "-f", "ogg", "pipe:1")
	if err != nil {
		return err
	}
	if err = sendAudio(ctx, c, ogg); err != nil {
		return err
	}
	if err = protocol.WriteJSON(ctrl, map[string]any{"interaction_idx": 1, "final": true, "commands": []any{}}); err != nil {
		return err
	}
	_, _, err = protocol.ReadJSON(ctrl)
	return err
}

func limited(r io.Reader) ([]byte, error) {
	b, err := io.ReadAll(io.LimitReader(r, maxBytes+1))
	if err != nil {
		return nil, err
	}
	if len(b) == 0 || len(b) > maxBytes {
		return nil, errors.New("invalid audio length")
	}
	return b, nil
}

func sendAudio(ctx context.Context, c *quic.Conn, audio []byte) error {
	st, err := c.OpenUniStreamSync(ctx)
	if err != nil {
		return err
	}
	deadline, _ := ctx.Deadline()
	st.SetWriteDeadline(deadline)
	if _, err = st.Write(audio); err != nil {
		return err
	}
	return st.Close()
}

func ffmpeg(ctx context.Context, input []byte, args ...string) ([]byte, error) {
	cmd := exec.CommandContext(ctx, "ffmpeg", append([]string{"-nostdin", "-hide_banner", "-loglevel", "error", "-protocol_whitelist", "pipe"}, args...)...)
	cmd.Stdin = bytes.NewReader(input)
	out, err := cmd.Output()
	if err != nil {
		return nil, fmt.Errorf("ffmpeg audio conversion: %w", err)
	}
	if len(out) == 0 || len(out) > maxBytes {
		return nil, errors.New("invalid converted size")
	}
	return out, nil
}

func ask(ctx context.Context, pcm []byte, port int, token string) ([]byte, error) {
	headers := http.Header{"Authorization": {"Bearer " + token}}
	d := websocket.Dialer{HandshakeTimeout: 5 * time.Second}
	ws, _, err := d.DialContext(ctx, "ws://"+address(port)+"/v1/realtime", headers)
	if err != nil {
		return nil, err
	}
	defer ws.Close()
	stop := context.AfterFunc(ctx, func() { ws.Close() })
	defer stop()
	deadline, _ := ctx.Deadline()
	ws.SetReadDeadline(deadline)
	ws.SetWriteDeadline(deadline)
	ws.SetReadLimit(maxBytes)
	expect := func(event string) error {
		var ev map[string]any
		if err := ws.ReadJSON(&ev); err != nil {
			return err
		}
		if ev["type"] != event {
			return errors.New("session handshake failed")
		}
		return nil
	}
	if err = expect("session.created"); err != nil {
		return nil, err
	}
	format := map[string]any{"format": map[string]any{"type": "audio/pcm", "rate": voiceRate}}
	if err = ws.WriteJSON(map[string]any{"type": "session.update", "session": map[string]any{
		"type": "realtime", "audio": map[string]any{"input": format, "output": format},
	}}); err != nil {
		return nil, err
	}
	if err = expect("session.updated"); err != nil {
		return nil, err
	}
	for len(pcm) > 0 {
		size := min(len(pcm), 2400)
		if err = ws.WriteJSON(map[string]string{"type": "input_audio_buffer.append", "audio": base64.StdEncoding.EncodeToString(pcm[:size])}); err != nil {
			return nil, err
		}
		pcm = pcm[size:]
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-time.After(50 * time.Millisecond):
		}
	}
	if err = ws.WriteJSON(map[string]string{"type": "input_audio_buffer.commit"}); err != nil {
		return nil, err
	}
	var reply bytes.Buffer
	for {
		var ev struct {
			Type, Delta string
			Response    struct{ Status string }
		}
		if err = ws.ReadJSON(&ev); err != nil {
			return nil, err
		}
		switch ev.Type {
		case "response.output_audio.delta":
			data, err := base64.StdEncoding.DecodeString(ev.Delta)
			if err != nil || reply.Len()+len(data) > maxBytes {
				return nil, errors.New("invalid reply")
			}
			reply.Write(data)
		case "response.done":
			if ev.Response.Status != "completed" || reply.Len() == 0 {
				return nil, errors.New("no complete response")
			}
			return reply.Bytes(), nil
		}
	}
}

func runClient(ctx context.Context, path, in, out string) error {
	if _, err := os.Lstat(out); !os.IsNotExist(err) {
		return errors.New("choose a new output file")
	}
	fh, err := os.Open(in)
	if err != nil {
		return err
	}
	defer fh.Close()
	wav, err := limited(fh)
	if err != nil {
		return err
	}
	ogg, err := ffmpeg(ctx, wav, "-f", "wav", "-i", "pipe:0", "-t", "12", "-ac", "1", "-ar", "24000", "-c:a", "libopus", "-f", "ogg", "pipe:1")
	if err != nil {
		return err
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	var cfg pairing
	if err = json.Unmarshal(raw, &cfg); err != nil {
		return err
	}
	leaf, err := x509.ParseCertificate(cfg.Leaf)
	if err != nil {
		return err
	}
	roots := x509.NewCertPool()
	roots.AddCert(leaf)
	conf := &tls.Config{RootCAs: roots, MinVersion: tls.VersionTLS13, ServerName: "127.0.0.1", NextProtos: []string{alpn}}
	c, err := quic.DialAddr(ctx, address(cfg.Port), conf, &quic.Config{MaxIdleTimeout: 60 * time.Second})
	if err != nil {
		return err
	}
	defer c.CloseWithError(0, "done")
	ctrl, err := c.OpenStreamSync(ctx)
	if err != nil {
		return err
	}
	deadline, _ := ctx.Deadline()
	ctrl.SetDeadline(deadline)
	for _, msg := range []map[string]any{
		{"command": "connected", "authorization": cfg.Auth},
		{"command": "interaction_start", "interaction_idx": 1, "raw_audio": false, "sample_rate": 24000},
	} {
		if err = protocol.WriteJSON(ctrl, msg); err != nil {
			return err
		}
	}
	ack, _, err := protocol.ReadJSON(ctrl)
	if err != nil || ack["interaction_ack"] != true {
		return errors.New("missing ack")
	}
	if err = sendAudio(ctx, c, ogg); err != nil {
		return err
	}
	audio, err := c.AcceptUniStream(ctx)
	if err != nil {
		return fmt.Errorf("no audio received: %w", err)
	}
	audio.SetReadDeadline(deadline)
	b, err := limited(audio)
	if err != nil {
		return err
	}
	done, _, err := protocol.ReadJSON(ctrl)
	if err != nil || done["final"] != true {
		return errors.New("truncated reply")
	}
	if err = protocol.WriteJSON(ctrl, map[string]string{"command": "reply_end"}); err != nil {
		return err
	}
	result, err := ffmpeg(ctx, b, "-f", "ogg", "-i", "pipe:0", "-t", "42", "-ac", "1", "-ar", "24000", "-f", "wav", "pipe:1")
	if err != nil {
		return err
	}
	f, err := os.OpenFile(out, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err != nil {
		return err
	}
	defer f.Close()
	_, err = f.Write(result)
	return err
}

func main() {
	config := flag.String("session", "", "local pairing file")
	port := flag.Int("bridge", 0, "loopback adapter port for server mode")
	in := flag.String("in", "", "question WAV")
	out := flag.String("out", "", "answer WAV")
	flag.Parse()
	if *config == "" {
		log.Fatal("missing local session")
	}
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt)
	defer cancel()
	if *port != 0 {
		if err := serve(ctx, *config, *port, os.Getenv("BRIDGE_TOKEN")); err != nil && ctx.Err() == nil {
			log.Fatal(err)
		}
	} else {
		client, stop := context.WithTimeout(ctx, 75*time.Second)
		defer stop()
		if err := runClient(client, *config, *in, *out); err != nil {
			log.Fatal(err)
		}
	}
}

package tlsfile

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"math/big"
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// writePair 写一张自签名证书，serial 用来区分是哪一张。
func writePair(t *testing.T, dir string, serial int64, modTime time.Time) (string, string) {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	tmpl := &x509.Certificate{
		SerialNumber: big.NewInt(serial),
		Subject:      pkix.Name{CommonName: "test"},
		NotBefore:    time.Now().Add(-time.Hour),
		NotAfter:     time.Now().Add(time.Hour),
		IPAddresses:  []net.IP{net.ParseIP("127.0.0.1")},
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	keyDER, err := x509.MarshalECPrivateKey(key)
	if err != nil {
		t.Fatal(err)
	}
	certFile, keyFile := filepath.Join(dir, "cert.pem"), filepath.Join(dir, "key.pem")
	if err := os.WriteFile(certFile, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der}), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(keyFile, pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: keyDER}), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(certFile, modTime, modTime); err != nil {
		t.Fatal(err)
	}
	return certFile, keyFile
}

func serial(t *testing.T, l *Loader) int64 {
	t.Helper()
	cert, err := l.GetCertificate(nil)
	if err != nil {
		t.Fatal(err)
	}
	leaf, err := x509.ParseCertificate(cert.Certificate[0])
	if err != nil {
		t.Fatal(err)
	}
	return leaf.SerialNumber.Int64()
}

func TestReloadsWhenFileChanges(t *testing.T) {
	dir := t.TempDir()
	base := time.Now().Add(-time.Hour)
	certFile, keyFile := writePair(t, dir, 1, base)
	l, err := New(certFile, keyFile)
	if err != nil {
		t.Fatal(err)
	}
	l.interval = 0 // 每次都检查
	if got := serial(t, l); got != 1 {
		t.Fatalf("serial = %d, want 1", got)
	}

	writePair(t, dir, 2, base.Add(time.Minute))
	if got := serial(t, l); got != 2 {
		t.Fatalf("after replacing the files serial = %d, want 2", got)
	}

	// 新文件坏了：继续用手上这张
	if err := os.WriteFile(certFile, []byte("not a certificate"), 0o600); err != nil {
		t.Fatal(err)
	}
	if got := serial(t, l); got != 2 {
		t.Fatalf("with a broken file serial = %d, want 2", got)
	}
}

func TestDoesNotRereadWithinInterval(t *testing.T) {
	dir := t.TempDir()
	base := time.Now().Add(-time.Hour)
	certFile, keyFile := writePair(t, dir, 1, base)
	l, err := New(certFile, keyFile)
	if err != nil {
		t.Fatal(err)
	}
	l.interval = time.Hour
	serial(t, l) // 第一次检查，开始计时
	writePair(t, dir, 2, base.Add(time.Minute))
	if got := serial(t, l); got != 1 {
		t.Fatalf("serial = %d, want 1 until the interval passes", got)
	}
}

func TestMissingFilesFailAtStart(t *testing.T) {
	if _, err := New(filepath.Join(t.TempDir(), "nope.pem"), "also-nope.pem"); err == nil {
		t.Fatal("want an error for missing files")
	}
}

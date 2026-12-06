// Package tlsfile 从磁盘上的证书文件提供 TLS 证书，文件被换掉后自动用新的。
//
// 证书由服务端之外的工具签发和续期（比如 lego）。短期证书几天就要换一次，
// 所以不能只在启动时读一遍。
package tlsfile

import (
	"crypto/tls"
	"fmt"
	"os"
	"sync"
	"time"
)

// Loader 按需重新读取证书文件。
type Loader struct {
	certFile, keyFile string
	interval          time.Duration

	mu      sync.Mutex
	cert    *tls.Certificate
	modTime time.Time
	checked time.Time
}

// New 读一次证书，读不出来就报错，免得服务带着坏配置启动。
func New(certFile, keyFile string) (*Loader, error) {
	l := &Loader{certFile: certFile, keyFile: keyFile, interval: time.Minute}
	if err := l.reload(); err != nil {
		return nil, err
	}
	return l, nil
}

func (l *Loader) reload() error {
	info, err := os.Stat(l.certFile)
	if err != nil {
		return fmt.Errorf("tls certificate: %w", err)
	}
	cert, err := tls.LoadX509KeyPair(l.certFile, l.keyFile)
	if err != nil {
		return fmt.Errorf("tls certificate: %w", err)
	}
	l.cert, l.modTime = &cert, info.ModTime()
	return nil
}

// GetCertificate 给 tls.Config 用。每隔一小段时间看一眼文件有没有变；
// 新文件读不出来（比如正写到一半）时继续用手上这张。
func (l *Loader) GetCertificate(*tls.ClientHelloInfo) (*tls.Certificate, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if now := time.Now(); now.Sub(l.checked) >= l.interval {
		l.checked = now
		if info, err := os.Stat(l.certFile); err == nil && !info.ModTime().Equal(l.modTime) {
			_ = l.reload()
		}
	}
	return l.cert, nil
}

// Config 返回一份只允许 TLS 1.2 以上的配置。
func (l *Loader) Config() *tls.Config {
	return &tls.Config{MinVersion: tls.VersionTLS12, GetCertificate: l.GetCertificate}
}

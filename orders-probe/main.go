// orders-probe : sonde synthétique de FlashTicket (support de TD3).
// Appelle create-order toutes les INTERVAL et expose des métriques au format Prometheus sur /metrics :
//
//	orders_probe_requests_total{result="ok|error"}
//	orders_probe_request_duration_seconds (histogramme)
//
// "ok" = réponse 202. Tout le reste (autre code, délai dépassé, erreur réseau) = "error".
package main

import (
	"bytes"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"log"
	"net/http"
	"os"
	"sort"
	"strings"
	"sync"
	"time"
)

var buckets = []float64{0.05, 0.1, 0.25, 0.5, 1, 2.5, 5}

type metrics struct {
	mu     sync.Mutex
	total  map[string]uint64
	counts []uint64 // par bucket, cumulés au rendu
	sum    float64
	count  uint64
}

func newMetrics() *metrics {
	return &metrics{total: map[string]uint64{"ok": 0, "error": 0}, counts: make([]uint64, len(buckets))}
}

func (m *metrics) observe(result string, d time.Duration) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.total[result]++
	s := d.Seconds()
	m.sum += s
	m.count++
	for i, b := range buckets {
		if s <= b {
			m.counts[i]++
		}
	}
}

func (m *metrics) render() string {
	m.mu.Lock()
	defer m.mu.Unlock()
	var b strings.Builder
	b.WriteString("# HELP orders_probe_requests_total Requêtes de la sonde vers create-order.\n")
	b.WriteString("# TYPE orders_probe_requests_total counter\n")
	keys := make([]string, 0, len(m.total))
	for k := range m.total {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	for _, k := range keys {
		fmt.Fprintf(&b, "orders_probe_requests_total{result=%q} %d\n", k, m.total[k])
	}
	b.WriteString("# HELP orders_probe_request_duration_seconds Durée des requêtes de la sonde.\n")
	b.WriteString("# TYPE orders_probe_request_duration_seconds histogram\n")
	for i, le := range buckets {
		fmt.Fprintf(&b, "orders_probe_request_duration_seconds_bucket{le=\"%g\"} %d\n", le, m.counts[i])
	}
	fmt.Fprintf(&b, "orders_probe_request_duration_seconds_bucket{le=\"+Inf\"} %d\n", m.count)
	fmt.Fprintf(&b, "orders_probe_request_duration_seconds_sum %g\n", m.sum)
	fmt.Fprintf(&b, "orders_probe_request_duration_seconds_count %d\n", m.count)
	return b.String()
}

func env(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}

func randHex(n int) string {
	b := make([]byte, n)
	rand.Read(b)
	return hex.EncodeToString(b)
}

func probe(client *http.Client, url string, m *metrics) {
	start := time.Now()
	corr := "probe-" + randHex(6)
	body, _ := json.Marshal(map[string]any{"eventId": "probe", "seats": 1, "email": "probe@flashticket.local"})
	req, _ := http.NewRequest(http.MethodPost, url, bytes.NewReader(body))
	req.Header.Set("content-type", "application/json")
	req.Header.Set("Idempotency-Key", "probe-"+randHex(12))
	req.Header.Set("x-correlation-id", corr)

	result, status, errMsg := "error", 0, ""
	resp, err := client.Do(req)
	if err != nil {
		errMsg = err.Error()
	} else {
		status = resp.StatusCode
		resp.Body.Close()
		if status == http.StatusAccepted {
			result = "ok"
		}
	}
	d := time.Since(start)
	m.observe(result, d)
	line, _ := json.Marshal(map[string]any{
		"level": map[bool]string{true: "info", false: "error"}[result == "ok"],
		"msg":   "probe", "result": result, "status": status, "duration_ms": d.Milliseconds(),
		"correlationId": corr, "error": errMsg,
	})
	fmt.Println(string(line))
}

func main() {
	target := os.Getenv("TARGET_URL")
	if target == "" {
		log.Fatal("TARGET_URL est obligatoire (URL de la Function URL create-order)")
	}
	interval, err := time.ParseDuration(env("INTERVAL", "5s"))
	if err != nil {
		log.Fatal(err)
	}
	timeout, err := time.ParseDuration(env("TIMEOUT", "3s"))
	if err != nil {
		log.Fatal(err)
	}
	m := newMetrics()
	client := &http.Client{Timeout: timeout}

	go func() {
		t := time.NewTicker(interval)
		for ; true; <-t.C {
			probe(client, target, m)
		}
	}()

	mux := http.NewServeMux()
	mux.HandleFunc("/metrics", func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/plain; version=0.0.4")
		fmt.Fprint(w, m.render())
	})
	mux.HandleFunc("/healthz", func(w http.ResponseWriter, _ *http.Request) { fmt.Fprintln(w, "ok") })
	addr := env("LISTEN", ":9100")
	log.Printf("orders-probe : cible %s, intervalle %s, métriques sur %s/metrics", target, interval, addr)
	log.Fatal((&http.Server{Addr: addr, Handler: mux, ReadHeaderTimeout: 5 * time.Second}).ListenAndServe())
}

package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net/http"
	"os"
	"sort"
	"strings"
	"time"
)

// Push notification FCM dari agent. Device terdaftar di RTDB
// (users/{ownerUid}/devices, ditulis mobile); agent membacanya saat
// ada transisi alert atau perintah notifikasi uji, lalu mengirim
// lewat FCM HTTP v1 dengan service account yang tinggal di VPS ini.
//
// Tanpa FCM_SERVICE_ACCOUNT_FILE push nonaktif dan agent tetap jalan
// penuh (menulis RTDB + webhook). File rusak juga tidak menghentikan
// agent, tetapi dicatat sebagai ERROR keras agar tidak luput.

const (
	// Batas waktu pengiriman push per kejadian (semua device).
	pushSendTimeout = 30 * time.Second
	webhookTimeout  = 5 * time.Second
)

// initFCM menyiapkan klien FCM dari konfigurasi dan mencatat
// statusnya di log startup. Mengembalikan nil bila push nonaktif.
func initFCM(cfg Config) *fcmClient {
	path := strings.TrimSpace(cfg.FCMServiceAccountFile)
	if path == "" {
		log.Printf("push FCM nonaktif: FCM_SERVICE_ACCOUNT_FILE kosong (isi path file service account Firebase di VPS ini untuk mengaktifkan push; penulisan RTDB dan webhook tetap jalan)")
		return nil
	}
	client, err := loadFCMClient(path)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			log.Printf("push FCM nonaktif: file service account %q tidak ditemukan (periksa path/mount-nya; agent tetap jalan)", path)
		} else if errors.Is(err, os.ErrPermission) {
			log.Printf("ERROR: push FCM nonaktif: file service account %q tidak bisa dibaca (periksa izin file; di Docker file harus terbaca user di container); agent tetap jalan", path)
		} else {
			log.Printf("ERROR: push FCM nonaktif: file service account %q rusak/tidak valid: %v (perbaiki file itu lalu restart agent; agent tetap jalan)", path, err)
		}
		return nil
	}
	log.Printf("push FCM aktif: project=%s push_on_resolve=%v", client.projectID, cfg.PushOnResolve)
	return client
}

// alertPushNotification menyusun notifikasi untuk satu transisi
// alert. Judul/pesan sudah Bahasa Indonesia dari alert engine.
func alertPushNotification(cfg Config, tr alertTransition) pushNotification {
	return pushNotification{
		Title: tr.Record.Title,
		Body:  tr.Record.Message,
		Data: map[string]string{
			"type":      "alert",
			"node_id":   cfg.NodeID,
			"kind":      tr.Record.Kind,
			"alert_key": tr.Key,
		},
	}
}

func testPushNotification(cfg Config) pushNotification {
	return pushNotification{
		Title: "Notifikasi uji VPS Monitor",
		Body: fmt.Sprintf("Push FCM berfungsi dari node %s. Alert VPS dan container akan masuk ke HP ini.",
			cfg.NodeName),
		Data: map[string]string{"type": "test", "node_id": cfg.NodeID},
	}
}

// sendToDevices mengirim notifikasi ke semua device dan menghapus
// device dari RTDB yang dinyatakan FCM tidak terdaftar lagi
// (UNREGISTERED). Kegagalan dicatat di log tanpa token mentah.
func sendToDevices(ctx context.Context, fb *firebaseClient, fcm *fcmClient,
	devices map[string]deviceRecord, notif pushNotification) (sent, failed int) {
	// Urutan stabil agar log dan perilaku mudah ditebak.
	keys := make([]string, 0, len(devices))
	for key := range devices {
		keys = append(keys, key)
	}
	sort.Strings(keys)
	for _, key := range keys {
		device := devices[key]
		if strings.TrimSpace(device.Token) == "" {
			continue
		}
		err := fcm.send(ctx, device.Token, notif)
		if err == nil {
			sent++
			continue
		}
		failed++
		if errors.Is(err, errDeviceUnregistered) {
			if derr := fb.delete(ctx, fb.devicesPath()+"/"+key); derr != nil {
				log.Printf("push FCM: device %s tokennya mati tetapi gagal dihapus dari RTDB: %v", device.Platform, derr)
			} else {
				log.Printf("push FCM: device %s dihapus dari RTDB karena token tidak terdaftar lagi", device.Platform)
			}
			continue
		}
		log.Printf("push FCM gagal (platform=%s): %v", device.Platform, err)
	}
	return sent, failed
}

// webhookPayload adalah body POST ALERT_WEBHOOK_URL saat alert
// mulai/pulih, bentuknya meneruskan pola server lama {event, alert}.
type webhookPayload struct {
	Event    string `json:"event"` // "alert_started" atau "alert_resolved"
	NodeID   string `json:"node_id"`
	NodeName string `json:"node_name"`
	Alert    struct {
		Key string `json:"key"`
		alertRecord
	} `json:"alert"`
}

// sendWebhook mengirim satu webhook transisi alert. Kegagalan hanya
// dicatat di log; tidak menggagalkan siklus agent.
func sendWebhook(ctx context.Context, client *http.Client, cfg Config, tr alertTransition) {
	event := "alert_started"
	if tr.Resolved {
		event = "alert_resolved"
	}
	var payload webhookPayload
	payload.Event = event
	payload.NodeID = cfg.NodeID
	payload.NodeName = cfg.NodeName
	payload.Alert.Key = tr.Key
	payload.Alert.alertRecord = tr.Record
	body, err := json.Marshal(payload)
	if err != nil {
		return
	}
	ctx, cancel := context.WithTimeout(ctx, webhookTimeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, cfg.AlertWebhookURL, bytes.NewReader(body))
	if err != nil {
		log.Printf("webhook alert gagal dibuat: %v", err)
		return
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := client.Do(req)
	if err != nil {
		log.Printf("webhook alert %s gagal: %v", event, err)
		return
	}
	defer resp.Body.Close()
	if resp.StatusCode >= 300 {
		log.Printf("webhook alert %s dibalas status %d", event, resp.StatusCode)
	}
}

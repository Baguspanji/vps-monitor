package main

import (
	"bytes"
	"context"
	"crypto"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"strings"
	"sync"
	"time"
)

// Klien Firebase Cloud Messaging HTTP v1, hanya standard library.
//
// Dipindahkan dari server lama: sekarang service account tinggal di
// VPS dan agent sendiri yang mengirim push saat alert berubah.
//
// Alur: baca file service account JSON (di luar repo, dipasang manual
// di VPS) -> buat JWT RS256 -> tukar ke OAuth2 access
// token (scope firebase.messaging, di-cache sampai dekat expiry) ->
// POST /v1/projects/{project}/messages:send per device token.
//
// Tanpa file service account klien ini tidak dibuat sama sekali dan
// push menjadi no-op (lihat push.go); agent tetap menulis ke RTDB.

const (
	fcmScope         = "https://www.googleapis.com/auth/firebase.messaging"
	defaultTokenURL  = "https://oauth2.googleapis.com/token"
	defaultFCMBase   = "https://fcm.googleapis.com"
	fcmHTTPTimeout   = 10 * time.Second
	tokenExpirySlack = 60 * time.Second
)

// errDeviceUnregistered menandakan device token sudah tidak valid lagi
// (aplikasi di-uninstall / token berganti) sehingga device harus
// dihapus dari registry agar tidak dicoba terus.
var errDeviceUnregistered = errors.New("device token tidak terdaftar lagi di FCM")

// serviceAccount adalah subset file JSON service account Firebase yang
// dibutuhkan. Field lain di file (private_key_id, client_id, dsb)
// diabaikan.
type serviceAccount struct {
	Type        string `json:"type"`
	ProjectID   string `json:"project_id"`
	PrivateKey  string `json:"private_key"`
	ClientEmail string `json:"client_email"`
}

type fcmClient struct {
	projectID   string
	clientEmail string
	privateKey  *rsa.PrivateKey
	httpClient  *http.Client

	// tokenURL dan fcmBaseURL bisa di-override test (httptest mock);
	// di production selalu nilai default Google.
	tokenURL   string
	fcmBaseURL string

	// now bisa diganti test untuk menguji cache token.
	now func() time.Time

	mu          sync.Mutex
	accessToken string
	tokenExpiry time.Time
}

// loadFCMClient membaca dan memvalidasi file service account.
// Error dikembalikan apa adanya (termasuk os.IsNotExist) agar pemanggil
// bisa membedakan file tidak ada vs file rusak; isi file/private key
// tidak pernah masuk pesan error/log.
func loadFCMClient(path string) (*fcmClient, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var sa serviceAccount
	if err := json.Unmarshal(data, &sa); err != nil {
		return nil, fmt.Errorf("file service account bukan JSON yang valid: %w", err)
	}
	sa.ProjectID = strings.TrimSpace(sa.ProjectID)
	sa.ClientEmail = strings.TrimSpace(sa.ClientEmail)
	if sa.ProjectID == "" {
		return nil, errors.New("file service account tidak punya project_id")
	}
	if sa.ClientEmail == "" || !strings.Contains(sa.ClientEmail, "@") {
		return nil, errors.New("file service account tidak punya client_email yang valid")
	}
	key, err := parseRSAPrivateKeyPEM(sa.PrivateKey)
	if err != nil {
		return nil, fmt.Errorf("private_key di file service account tidak valid: %w", err)
	}
	return &fcmClient{
		projectID:   sa.ProjectID,
		clientEmail: sa.ClientEmail,
		privateKey:  key,
		httpClient:  &http.Client{Timeout: fcmHTTPTimeout},
		tokenURL:    defaultTokenURL,
		fcmBaseURL:  defaultFCMBase,
		now:         time.Now,
	}, nil
}

// parseRSAPrivateKeyPEM mem-parsing private key PEM. Format service
// account Google adalah PKCS#8 ("BEGIN PRIVATE KEY"); PKCS#1
// ("BEGIN RSA PRIVATE KEY") diterima juga sebagai cadangan.
func parseRSAPrivateKeyPEM(pemText string) (*rsa.PrivateKey, error) {
	block, _ := pem.Decode([]byte(pemText))
	if block == nil {
		return nil, errors.New("bukan blok PEM")
	}
	if parsed, err := x509.ParsePKCS8PrivateKey(block.Bytes); err == nil {
		key, ok := parsed.(*rsa.PrivateKey)
		if !ok {
			return nil, errors.New("private key bukan RSA")
		}
		return key, nil
	}
	key, err := x509.ParsePKCS1PrivateKey(block.Bytes)
	if err != nil {
		return nil, errors.New("gagal parse PKCS#8 maupun PKCS#1")
	}
	return key, nil
}

// pushNotification adalah satu notifikasi yang dikirim ke satu device.
type pushNotification struct {
	Title string
	Body  string
	Data  map[string]string
}

// buildJWT membuat JWT RS256 untuk ditukar menjadi OAuth2 access token.
func (c *fcmClient) buildJWT(now time.Time) (string, error) {
	header := map[string]string{"alg": "RS256", "typ": "JWT"}
	claims := map[string]any{
		"iss":   c.clientEmail,
		"scope": fcmScope,
		"aud":   c.tokenURL,
		"iat":   now.Unix(),
		"exp":   now.Add(time.Hour).Unix(),
	}
	headerJSON, err := json.Marshal(header)
	if err != nil {
		return "", err
	}
	claimsJSON, err := json.Marshal(claims)
	if err != nil {
		return "", err
	}
	signingInput := base64.RawURLEncoding.EncodeToString(headerJSON) + "." +
		base64.RawURLEncoding.EncodeToString(claimsJSON)
	digest := sha256.Sum256([]byte(signingInput))
	signature, err := rsa.SignPKCS1v15(rand.Reader, c.privateKey, crypto.SHA256, digest[:])
	if err != nil {
		return "", fmt.Errorf("menandatangani JWT FCM: %w", err)
	}
	return signingInput + "." + base64.RawURLEncoding.EncodeToString(signature), nil
}

// accessTokenCached mengembalikan OAuth2 access token yang masih
// berlaku, atau menukar JWT baru bila cache kosong/dekat kedaluwarsa.
// Mutex dipegang selama penukaran agar goroutine push yang bersamaan
// tidak menukar token berkali-kali.
func (c *fcmClient) accessTokenCached(ctx context.Context) (string, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	now := c.now()
	if c.accessToken != "" && now.Before(c.tokenExpiry.Add(-tokenExpirySlack)) {
		return c.accessToken, nil
	}
	assertion, err := c.buildJWT(now)
	if err != nil {
		return "", err
	}
	form := url.Values{
		"grant_type": {"urn:ietf:params:oauth:grant-type:jwt-bearer"},
		"assertion":  {assertion},
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, c.tokenURL,
		strings.NewReader(form.Encode()))
	if err != nil {
		return "", err
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	resp, err := c.httpClient.Do(req)
	if err != nil {
		return "", fmt.Errorf("menukar token OAuth2 FCM: %w", err)
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 64<<10))
	if resp.StatusCode != http.StatusOK {
		// Body error Google tidak memuat private key/JWT utuh, tetapi
		// tetap tidak dicatat mentah-mentah; cukup statusnya.
		return "", fmt.Errorf("menukar token OAuth2 FCM dibalas status %d", resp.StatusCode)
	}
	var tokenResp struct {
		AccessToken string `json:"access_token"`
		ExpiresIn   int64  `json:"expires_in"`
	}
	if err := json.Unmarshal(body, &tokenResp); err != nil || tokenResp.AccessToken == "" {
		return "", errors.New("respons token OAuth2 FCM tidak valid")
	}
	expiresIn := tokenResp.ExpiresIn
	if expiresIn <= 0 {
		expiresIn = 3600
	}
	c.accessToken = tokenResp.AccessToken
	c.tokenExpiry = now.Add(time.Duration(expiresIn) * time.Second)
	return c.accessToken, nil
}

// invalidateToken membuang cache access token (dipanggil bila FCM
// membalas 401, mis. token dicabut sebelum expiry-nya).
func (c *fcmClient) invalidateToken() {
	c.mu.Lock()
	c.accessToken = ""
	c.tokenExpiry = time.Time{}
	c.mu.Unlock()
}

// fcmMessage adalah payload FCM HTTP v1 untuk satu device.
type fcmMessage struct {
	Message struct {
		Token        string            `json:"token"`
		Notification fcmNotification   `json:"notification"`
		Data         map[string]string `json:"data,omitempty"`
		Android      fcmAndroid        `json:"android"`
		APNs         fcmAPNs           `json:"apns"`
	} `json:"message"`
}

type fcmNotification struct {
	Title string `json:"title"`
	Body  string `json:"body"`
}

type fcmAndroid struct {
	Priority     string `json:"priority"`
	Notification struct {
		ChannelID string `json:"channel_id"`
	} `json:"notification"`
}

type fcmAPNs struct {
	Headers map[string]string `json:"headers"`
	Payload struct {
		APS struct {
			Alert fcmNotification `json:"alert"`
			Sound string          `json:"sound"`
		} `json:"aps"`
	} `json:"payload"`
}

func buildFCMMessage(deviceToken string, notif pushNotification) fcmMessage {
	var msg fcmMessage
	msg.Message.Token = deviceToken
	msg.Message.Notification = fcmNotification{Title: notif.Title, Body: notif.Body}
	msg.Message.Data = notif.Data
	msg.Message.Android.Priority = "HIGH"
	msg.Message.Android.Notification.ChannelID = "alerts"
	msg.Message.APNs.Headers = map[string]string{"apns-priority": "10"}
	msg.Message.APNs.Payload.APS.Alert = fcmNotification{Title: notif.Title, Body: notif.Body}
	msg.Message.APNs.Payload.APS.Sound = "default"
	return msg
}

// fcmSendError adalah error pengiriman FCM yang sudah dipetakan.
// Pesannya tidak pernah memuat device token mentah.
type fcmSendError struct {
	status       int
	code         string // status/errorCode dari Google, mis. UNREGISTERED
	message      string
	unregistered bool
}

func (e *fcmSendError) Error() string {
	if e.unregistered {
		return fmt.Sprintf("%s (HTTP %d, kode %s)", errDeviceUnregistered, e.status, e.code)
	}
	if e.code != "" {
		return fmt.Sprintf("FCM membalas HTTP %d (%s): %s", e.status, e.code, e.message)
	}
	return fmt.Sprintf("FCM membalas HTTP %d: %s", e.status, e.message)
}

func (e *fcmSendError) Is(target error) bool {
	return target == errDeviceUnregistered && e.unregistered
}

// parseFCMError memetakan body error FCM HTTP v1. Device dianggap
// tidak terdaftar lagi bila HTTP 404, kode UNREGISTERED, atau pesan
// menyatakan registration token tidak valid.
func parseFCMError(status int, body []byte, deviceToken string) *fcmSendError {
	var parsed struct {
		Error struct {
			Code    int    `json:"code"`
			Message string `json:"message"`
			Status  string `json:"status"`
			Details []struct {
				ErrorCode string `json:"errorCode"`
			} `json:"details"`
		} `json:"error"`
	}
	_ = json.Unmarshal(body, &parsed)
	code := parsed.Error.Status
	for _, d := range parsed.Error.Details {
		if d.ErrorCode != "" {
			code = d.ErrorCode
			break
		}
	}
	message := parsed.Error.Message
	if message == "" {
		message = http.StatusText(status)
	}
	// Jaga-jaga: jangan sampai device token ikut tercatat di log
	// lewat pesan error dari FCM.
	if deviceToken != "" {
		message = strings.ReplaceAll(message, deviceToken, "[device-token]")
	}
	lower := strings.ToLower(message)
	unregistered := status == http.StatusNotFound ||
		code == "UNREGISTERED" ||
		strings.Contains(lower, "not a valid fcm registration token") ||
		strings.Contains(lower, "invalid registration token") ||
		strings.Contains(lower, "registration token is not registered")
	return &fcmSendError{
		status:       status,
		code:         code,
		message:      message,
		unregistered: unregistered,
	}
}

// send mengirim satu notifikasi ke satu device token. Error
// errDeviceUnregistered (errors.Is) berarti device harus dihapus.
func (c *fcmClient) send(ctx context.Context, deviceToken string, notif pushNotification) error {
	payload, err := json.Marshal(buildFCMMessage(deviceToken, notif))
	if err != nil {
		return err
	}
	endpoint := strings.TrimRight(c.fcmBaseURL, "/") +
		"/v1/projects/" + url.PathEscape(c.projectID) + "/messages:send"

	// Satu kali retry khusus 401: buang cache token, tukar token baru.
	for attempt := 0; attempt < 2; attempt++ {
		accessToken, err := c.accessTokenCached(ctx)
		if err != nil {
			return err
		}
		req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint,
			bytes.NewReader(payload))
		if err != nil {
			return err
		}
		req.Header.Set("Authorization", "Bearer "+accessToken)
		req.Header.Set("Content-Type", "application/json")
		resp, err := c.httpClient.Do(req)
		if err != nil {
			return fmt.Errorf("mengirim push FCM: %w", err)
		}
		body, _ := io.ReadAll(io.LimitReader(resp.Body, 64<<10))
		resp.Body.Close()
		if resp.StatusCode >= 200 && resp.StatusCode < 300 {
			return nil
		}
		if resp.StatusCode == http.StatusUnauthorized && attempt == 0 {
			c.invalidateToken()
			continue
		}
		return parseFCMError(resp.StatusCode, body, deviceToken)
	}
	return errors.New("mengirim push FCM gagal setelah retry token")
}

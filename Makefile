# Makefile VPS Monitor. GO/FLUTTER bisa ditimpa: make test GO=/path/go
GO ?= go
FLUTTER ?= flutter
BIN := bin

.PHONY: build-agent test run-agent-demo icons zip clean

## build-agent: binary agent Linux amd64 + arm64 ke bin/
build-agent:
	mkdir -p $(BIN)
	cd agent && CGO_ENABLED=0 GOOS=linux GOARCH=amd64 $(GO) build -trimpath -ldflags="-s -w" -o ../$(BIN)/vps-monitor-agent-linux-amd64 .
	cd agent && CGO_ENABLED=0 GOOS=linux GOARCH=arm64 $(GO) build -trimpath -ldflags="-s -w" -o ../$(BIN)/vps-monitor-agent-linux-arm64 .
	@echo "Selesai: $(BIN)/vps-monitor-agent-linux-amd64 dan -arm64"

## test: go vet + go test agent, flutter analyze + test, rules JSON valid
test:
	cd agent && $(GO) vet ./... && $(GO) test ./...
	python3 -m json.tool firebase/database.rules.json > /dev/null && echo "database.rules.json valid"
	cd mobile && $(FLUTTER) analyze && $(FLUTTER) test

## run-agent-demo: tulis data demo ke RTDB memakai agent/.env
## (butuh proyek Firebase + node yang sudah ditambah dari aplikasi;
##  lihat docs/FIREBASE_SETUP.md)
run-agent-demo:
	@test -f agent/.env || { echo "agent/.env belum ada. Salin dari agent/.env.example lalu isi (lihat docs/FIREBASE_SETUP.md)."; exit 1; }
	cd agent && INTERVAL_SECONDS=10 $(GO) run . --demo

## icons: generate ulang ikon/logo aplikasi dari mobile/tools/generate_icons.py
icons:
	python3 mobile/tools/generate_icons.py

## zip: paketkan proyek tanpa .env, secret Firebase, dan build artifacts
zip:
	cd .. && rm -f vps-monitor.zip && zip -r vps-monitor.zip vps-monitor \
	  -x 'vps-monitor/.env' 'vps-monitor/agent/.env' \
	     '*service-account*.json' '*firebase-adminsdk*.json' \
	     '*/google-services.json' '*/GoogleService-Info.plist' \
	     'vps-monitor/bin/*' \
	     'vps-monitor/mobile/build/*' 'vps-monitor/mobile/.dart_tool/*' \
	     '*/.git/*' '*.keystore' '*/key.properties' \
	     'vps-monitor/mobile/android/local.properties' 'vps-monitor/mobile/.idea/*' \
	     'vps-monitor/mobile/ios/Flutter/ephemeral/*' 'vps-monitor/mobile/.flutter-plugins-dependencies' \
	     'vps-monitor/*.log' 'vps-monitor/agent/*.log'
	@echo "Selesai: ../vps-monitor.zip"

clean:
	rm -rf $(BIN)

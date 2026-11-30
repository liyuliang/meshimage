.PHONY: all build build-server build-desktop build-web build-mobile test test-server test-desktop test-web test-mobile clean

APP_VER := 1.0.0
GIT_SHA := $(shell git rev-parse --short HEAD 2>nul || git rev-parse --short HEAD 2>/dev/null || echo dev)
VERSION := $(APP_VER)+$(GIT_SHA)

ifeq ($(OS),Windows_NT)
EXE := .exe
MKDIR_BIN := if not exist bin mkdir bin
MKDIR_DL := if not exist bin\downloads mkdir bin\downloads
RM_BIN := if exist bin rmdir /s /q bin
BUILD_TIME := $(shell powershell -NoProfile -Command "Get-Date -Format 'yyyy-MM-dd HH:mm:ss'")
BUILD_NUM := $(shell powershell -NoProfile -Command "Get-Date -Format 'yyMMddHH'")
COPY_WEB := powershell -NoProfile -Command "New-Item -ItemType Directory -Force -Path bin\web | Out-Null; Copy-Item -Recurse -Force clients\web\index.html, clients\web\src bin\web"
WRITE_DESKTOP_META := node -e "require('fs').writeFileSync('bin/meshimage-desktop.exe.meta.json', JSON.stringify({version:'$(VERSION)',build_time:'$(BUILD_TIME)'}))"
MOBILE_BUILD := powershell -NoProfile -Command "if (Get-Command flutter -ErrorAction SilentlyContinue) { Set-Location clients/mobile; flutter pub get; flutter build apk --release --build-name=$(APP_VER) --build-number=$(BUILD_NUM) --dart-define=MESHIMAGE_APP_VERSION=$(VERSION); New-Item -ItemType Directory -Force -Path ..\..\bin\downloads | Out-Null; Copy-Item -Force build\app\outputs\flutter-apk\app-release.apk ..\..\bin\downloads\meshimage-android.apk; node -e \"require('fs').writeFileSync('../../bin/downloads/meshimage-android.apk.meta.json', JSON.stringify({version:'$(VERSION)',build_time:'$(BUILD_TIME)'}))\" } else { Write-Host '[SKIP] Flutter SDK not installed on this machine; skipping mobile binary build.' }"
MOBILE_TEST := powershell -NoProfile -Command "if (Get-Command flutter -ErrorAction SilentlyContinue) { Set-Location clients/mobile; flutter test } else { Write-Host '[SKIP] Flutter SDK not installed on this machine; skipping flutter test.' }"
else
EXE :=
MKDIR_BIN := mkdir -p bin
MKDIR_DL := mkdir -p bin/downloads
RM_BIN := rm -rf bin
BUILD_TIME := $(shell date '+%Y-%m-%d %H:%M:%S')
BUILD_NUM := $(shell date '+%y%m%d%H')
COPY_WEB := mkdir -p bin/web && cp -r clients/web/index.html clients/web/src bin/web/
WRITE_DESKTOP_META := printf '{"version":"%s","build_time":"%s"}\n' "$(VERSION)" "$(BUILD_TIME)" > bin/meshimage-desktop.meta.json
MOBILE_BUILD := sh -c 'if command -v flutter >/dev/null 2>&1; then cd clients/mobile && flutter pub get && flutter build apk --release --build-name=$(APP_VER) --build-number=$(BUILD_NUM) && mkdir -p ../../bin/downloads && cp build/app/outputs/flutter-apk/app-release.apk ../../bin/downloads/meshimage-android.apk && printf '\''{"version":"%s","build_time":"%s"}\n'\'' "$(VERSION)" "$(BUILD_TIME)" > ../../bin/downloads/meshimage-android.apk.meta.json; else echo "[SKIP] Flutter SDK not installed on this machine; skipping mobile binary build."; fi'
MOBILE_TEST := sh -c 'if command -v flutter >/dev/null 2>&1; then cd clients/mobile && flutter test; else echo "[SKIP] Flutter SDK not installed on this machine; skipping flutter test."; fi'
endif

all: test build

build: build-server build-desktop build-web

build-server:
	$(MKDIR_BIN)
	cd server && go build -o ../bin/control-plane$(EXE) ./cmd/control-plane
	cd server && go build -o ../bin/storage-agent$(EXE) ./cmd/storage-agent

build-desktop:
	$(MKDIR_BIN)
	cd clients/desktop && go build -ldflags "-X main.Version=$(VERSION) -X 'main.BuildTime=$(BUILD_TIME)'" -o ../../bin/meshimage-desktop$(EXE) ./cmd/meshimage-desktop
	$(WRITE_DESKTOP_META)

build-web:
	$(MKDIR_BIN)
	$(COPY_WEB)

build-mobile:
	@$(MOBILE_BUILD)

test: test-server test-desktop test-web test-mobile

test-server:
	cd server && go test -v -count=1 ./...

test-desktop:
	cd clients/desktop && go test -v -count=1 ./...

test-web:
	cd clients/web && npm test

test-mobile:
	@$(MOBILE_TEST)

clean:
	$(RM_BIN)

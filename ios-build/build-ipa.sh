#!/usr/bin/env bash
# Build Unity-iPhone.xcodeproj -> ios-build/out/app.ipa (chay tren macOS co Xcode, vd GitHub Actions).
#
#   bash ios-build/build-ipa.sh            # unsigned (mac dinh) - cai bang Sideloadly / TrollStore / AltStore
#   bash ios-build/build-ipa.sh signed     # ky bang chung chi Apple (can bien moi truong ben duoi)
#
# Che do signed can (workflow tu nap tu GitHub Secrets):
#   SIGN_IDENTITY       ten/SHA1 chung chi trong keychain (vd "Apple Distribution: Ten (TEAMID)").
#                       Bo trong = tu lay chung chi ky dau tien tim thay.
#   PROFILE_PATH        duong dan file .mobileprovision
#   SIGN_KEYCHAIN       (tuy chon) keychain chua chung chi
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT="$ROOT/Unity-iPhone.xcodeproj"
SCHEME="Unity-iPhone"
CONFIG="${CONFIG:-Release}"
MODE="${1:-unsigned}"
BUNDLE_ID="${BUNDLE_ID:-com.huongvps.nro}" # ghi de CFBundleIdentifier (mac dinh com.huongvps.nro)
APP_DISPLAY_NAME="${APP_DISPLAY_NAME:-}" # tuy chon: ten hien tren man hinh iPhone
APP_VERSION="${APP_VERSION:-}"     # tuy chon: CFBundleShortVersionString (vd 1.2.0)
BUILD_NUMBER="${BUILD_NUMBER:-1}"
OUT="$ROOT/ios-build/out"
DERIVED="$OUT/DerivedData"
IPA="$OUT/app.ipa"
LOG="$OUT/xcodebuild.log"

die() { echo "::error::$*" >&2; echo "LOI: $*" >&2; exit 1; }

# Ten cu van chap nhan duoc (tuong thich voi workflow cu).
case "$MODE" in
  unsigned|"") MODE=unsigned ;;
  signed|development|ad-hoc|app-store|app-store-connect|enterprise) MODE=signed ;;
  *) die "che do khong hop le: $MODE (unsigned | signed)" ;;
esac

[[ "$(uname -s)" == "Darwin" ]] || die "script nay phai chay tren macOS co Xcode. Tren Windows hay dung build-ipa.bat (chay qua GitHub Actions)."
command -v xcodebuild >/dev/null 2>&1 || die "khong tim thay xcodebuild. Cai Xcode roi: sudo xcode-select -s /Applications/Xcode.app"

# --- 1. Kiem tra thu vien Unity luu bang Git LFS (pointer = loi kho hieu luc link) ---
for lib in Libraries/libiPhone-lib.a Libraries/libil2cpp.a; do
  path="$ROOT/$lib"
  [[ -f "$path" ]] || die "thieu $lib. Chay: git lfs install && git lfs pull (va dung ignore Libraries/*.a)."
  [[ "$(head -c 8 "$path")" == '!<arch>' ]] || die "$lib chi la LFS pointer ($(wc -c < "$path") byte), chua tai file that. Chay: git lfs pull"
done

# --- 2. Build Release khong ky (dung cho ca 2 che do) ---
mkdir -p "$OUT"
rm -rf "$DERIVED" "$IPA" "$OUT/Payload"

SETTINGS=(
  -project "$PROJECT"
  -scheme "$SCHEME"
  -configuration "$CONFIG"
  -destination "generic/platform=iOS"
  -derivedDataPath "$DERIVED"
  BUILD_NUMBER="$BUILD_NUMBER"
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER"
  CODE_SIGNING_ALLOWED=NO
  CODE_SIGNING_REQUIRED=NO
  CODE_SIGN_IDENTITY=""
  ENTITLEMENTS_REQUIRED=NO
)

echo "==> xcodebuild $CONFIG (Xcode: $(xcodebuild -version | head -1))"
set +e
xcodebuild "${SETTINGS[@]}" build 2>&1 | tee "$LOG" | grep -E --line-buffered \
  "^(\*\* |=== |CompileC .*\.(m|mm) |Ld |error:|warning: .*deprecated)|error:|BUILD (SUCCEEDED|FAILED)|il2cpp|Lib arch" | grep -v "^ *$"
STATUS=${PIPESTATUS[0]}
set -e
if [[ $STATUS -ne 0 ]]; then
  echo "----- 60 dong loi cuoi cua xcodebuild -----" >&2
  grep -nE "error:|\*\* BUILD FAILED|The following build commands failed" "$LOG" | tail -60 >&2 || true
  echo "----- het -----" >&2
  die "xcodebuild that bai (exit $STATUS). Log day du: ios-build/out/xcodebuild.log (artifact 'build-log')."
fi

# Ten .app theo PRODUCT_NAME cua target (vd "nrobavuong"), khong co dinh -> tu tim.
PRODUCTS="$DERIVED/Build/Products/$CONFIG-iphoneos"
APP=""
for cand in "$PRODUCTS"/*.app; do
  [[ -d "$cand" ]] || continue
  [[ "$(basename "$cand")" == *Tests* ]] && continue
  APP="$cand"; break
done
[[ -n "$APP" ]] || { ls -la "$PRODUCTS" >&2 || true; die "khong thay file .app trong $PRODUCTS"; }
APP_NAME="$(basename "$APP" .app)"
echo "==> App: $APP_NAME.app ($(du -sh "$APP" | cut -f1))"
[[ -f "$APP/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Info.plist")" ]] || die "app thieu file thuc thi"

mkdir -p "$OUT/Payload"
cp -R "$APP" "$OUT/Payload/"
PAPP="$OUT/Payload/$APP_NAME.app"

# Ghi de thong tin app (chi app chinh, khong dung UnityFramework -> tranh trung bundle id)
PLIST="$PAPP/Info.plist"
set_plist() { /usr/libexec/PlistBuddy -c "Set :$1 \"$2\"" "$PLIST" 2>/dev/null || /usr/libexec/PlistBuddy -c "Add :$1 string \"$2\"" "$PLIST"; }
if [[ -n "$BUNDLE_ID" ]]; then
  [[ "$BUNDLE_ID" =~ ^[A-Za-z0-9.-]+$ ]] || die "Bundle ID khong hop le: $BUNDLE_ID"
  set_plist CFBundleIdentifier "$BUNDLE_ID"
fi
if [[ -n "$APP_DISPLAY_NAME" ]]; then
  case "$APP_DISPLAY_NAME" in *'"'*|*'\'*) die "Ten app khong duoc chua dau nhay kep hoac dau \\" ;; esac
  set_plist CFBundleDisplayName "$APP_DISPLAY_NAME"
  set_plist CFBundleName "$APP_DISPLAY_NAME"
fi
VERSION_RE='^[0-9]+(\.[0-9]+){0,2}$'
if [[ -n "$APP_VERSION" ]]; then
  [[ "$APP_VERSION" =~ $VERSION_RE ]] || die "Version khong hop le: $APP_VERSION (vd 1.2.0)"
  set_plist CFBundleShortVersionString "$APP_VERSION"
fi
echo "==> Info.plist: id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST") ten=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleDisplayName' "$PLIST" 2>/dev/null || echo -) version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST" 2>/dev/null || echo -)"

# --- 3. Ky (chi che do signed) ---
if [[ "$MODE" == "signed" ]]; then
  [[ -n "${PROFILE_PATH:-}" && -f "$PROFILE_PATH" ]] || die "che do signed can PROFILE_PATH (.mobileprovision). Them secret IOS_PROFILE_BASE64."
  KC_ARGS=()
  [[ -n "${SIGN_KEYCHAIN:-}" ]] && KC_ARGS=(--keychain "$SIGN_KEYCHAIN")
  IDENTITY="${SIGN_IDENTITY:-}"
  if [[ -z "$IDENTITY" ]]; then
    IDENTITY="$(security find-identity -v -p codesigning ${SIGN_KEYCHAIN:+"$SIGN_KEYCHAIN"} | awk 'NR==1 && $2 ~ /^[0-9A-F]{40}$/ {print $2}')"
    [[ -n "$IDENTITY" ]] || die "khong tim thay chung chi ky trong keychain (secret IOS_P12_BASE64 / IOS_P12_PASSWORD dung chua?)"
  fi

  PROFILE_PLIST="$OUT/profile.plist"
  security cms -D -i "$PROFILE_PATH" > "$PROFILE_PLIST"
  ENT="$OUT/entitlements.plist"
  /usr/libexec/PlistBuddy -x -c 'Print :Entitlements' "$PROFILE_PLIST" > "$ENT"
  APP_ID="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:application-identifier' "$PROFILE_PLIST")"
  PROFILE_BUNDLE="${APP_ID#*.}"   # bo TEAMID.
  if [[ "$PROFILE_BUNDLE" != "*" && "$PROFILE_BUNDLE" != *"*" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $PROFILE_BUNDLE" "$PAPP/Info.plist"
    echo "==> Bundle id theo profile: $PROFILE_BUNDLE"
  fi
  cp "$PROFILE_PATH" "$PAPP/embedded.mobileprovision"

  echo "==> Ky bang: $IDENTITY"
  # Ky tu trong ra ngoai: dylib/framework truoc, app sau cung.
  find "$PAPP" -depth \( -name "*.framework" -o -name "*.dylib" -o -name "*.appex" \) -print0 |
    while IFS= read -r -d '' item; do
      codesign --force --sign "$IDENTITY" "${KC_ARGS[@]}" --timestamp=none "$item"
    done
  codesign --force --sign "$IDENTITY" "${KC_ARGS[@]}" --timestamp=none --entitlements "$ENT" "$PAPP"
  codesign --verify --deep --strict "$PAPP" || die "codesign --verify that bai"
  rm -f "$PROFILE_PLIST" "$ENT"
fi

# --- 4. Dong goi .ipa ---
(cd "$OUT" && zip -qry "$IPA" Payload)
rm -rf "$OUT/Payload"
[[ -s "$IPA" ]] || die "khong tao duoc $IPA"
echo "$APP_NAME" > "$OUT/app-name.txt"
echo "==> Xong ($MODE): ios-build/out/app.ipa ($(du -h "$IPA" | cut -f1)), app: $APP_NAME"

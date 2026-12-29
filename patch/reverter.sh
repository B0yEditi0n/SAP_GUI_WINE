#!/usr/bin/env bash
# Desfaz aplicar.sh. Uso: reverter.sh [PREFIX]   (feche o SAP antes)
set -euo pipefail
AQUI="$(cd "$(dirname "$0")" && pwd)"
export WINEPREFIX="${1:-$AQUI/../prefix/SAP_GUI_WIME}" WINEDEBUG=-all
export PATH="$AQUI/../.wine/wine-11.0-amd64-wow64/bin:$PATH"
DLL="$WINEPREFIX/drive_c/windows/syswow64/combase.dll"
cp -p "$DLL.orig" "$DLL"
for exe in saplogon.exe sapgui.exe; do
  wine reg delete "HKCU\\Software\\Wine\\AppDefaults\\$exe\\DllOverrides" /v combase /f || true
done
wine reg delete 'HKCU\Software\SAP\General' /v BrowserControl /f || true
wineserver -k || true; wineserver -w

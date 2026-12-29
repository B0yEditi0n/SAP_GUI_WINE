#!/usr/bin/env bash
# Habilita o Edge/WebView2 no SAP GUI sob Wine 11.0. Uso: aplicar.sh [PREFIX]   (feche o SAP antes)
set -euo pipefail
AQUI="$(cd "$(dirname "$0")" && pwd)"
export WINEPREFIX="${1:-$AQUI/../prefix/SAP_GUI_WIME}" WINEDEBUG=-all
export PATH="$AQUI/../.wine/wine-11.0-amd64-wow64/bin:$PATH"
DLL="$WINEPREFIX/drive_c/windows/syswow64/combase.dll"
[ -e "$DLL.orig" ] || cp -p "$DLL" "$DLL.orig"
python3 -I "$AQUI/patch_combase.py" "$DLL.orig" "$DLL.novo"
mv "$DLL.novo" "$DLL"
for exe in saplogon.exe sapgui.exe; do
  wine reg add "HKCU\\Software\\Wine\\AppDefaults\\$exe\\DllOverrides" /v combase /d native,builtin /f
done
wine reg add 'HKCU\Software\SAP\General' /v BrowserControl /t REG_DWORD /d 1 /f   # 1 = Edge, 0 = IE
wineserver -k || true; wineserver -w

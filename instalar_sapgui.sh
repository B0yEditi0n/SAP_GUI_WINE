#!/usr/bin/env bash
# Instala o SAP GUI for Windows no Linux usando Wine 11.0.
#
#   ./instalar_sapgui.sh                                   abre janelas para escolher as pastas
#   ./instalar_sapgui.sh --pasta DESTINO --sap ORIGEM      sem perguntas
#
# ORIGEM e a pasta com o instalador da SAP (ou o proprio .exe). O SAP GUI e software
# licenciado: este script nao o baixa. Se algo falhar, rode de novo com a mesma pasta
# de destino e a instalacao continua de onde parou.
#
# Opcoes: --sem-dxvk   nao instala o DXVK (placas sem Vulkan)
#         --navegador ie|edge   motor das telas HTML (padrao: edge)
set -euo pipefail

WINE_NOME=wine-11.0-amd64-wow64
WINE_URL=https://github.com/Kron4ek/Wine-Builds/releases/download/11.0/$WINE_NOME.tar.xz
WINE_SHA=39574efa1132c3ca0d5c77dd2eddbe4a49cca0d6cc2c290ff4924493a1c40314
WT_URL=https://raw.githubusercontent.com/Winetricks/winetricks/cee3f9a8dccb085f0a432dfa27fc5a20064f2700/src/winetricks
WT_SHA=508fa60f5b6be2e93d7567920d10a2ac9cc3660d3f9950370f5ff15713c030a1
WV2_URL='https://go.microsoft.com/fwlink/p/?LinkId=2124703'
PRODUTOS='SAPWUS+KW+GUIISHMED+SAPGUI+RFC64+SCE+CALSYNC+PdfPrintGui'
MINIMO_GB=8

DESTINO='' ORIGEM='' PATCH_SAP='' DXVK=1 NAVEGADOR=edge LOG=/dev/null
while (( $# )); do
  case $1 in
    --pasta) DESTINO=${2:?falta a pasta}; shift 2;;
    --sap) ORIGEM=${2:?falta a pasta do SAP}; shift 2;;
    --sem-dxvk) DXVK=0; shift;;
    --navegador) NAVEGADOR=${2:-}; [[ $NAVEGADOR == ie || $NAVEGADOR == edge ]] || { echo "Use --navegador ie|edge" >&2; exit 2; }; shift 2;;
    -h|--help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0;;
    *) echo "Opcao desconhecida: $1 (veja --help)" >&2; exit 2;;
  esac
done

JANELA=0; [[ -n ${DISPLAY:-} ]] && command -v zenity >/dev/null && JANELA=1
PERGUNTOU=0
info() { printf '\n\033[1;34m==>\033[0m %s\n' "$*"; }
erro() {
  printf '\n\033[1;31mErro:\033[0m %s\n' "$*" >&2
  [[ $LOG != /dev/null ]] && printf 'Detalhes em: %s\n' "$LOG" >&2
  (( JANELA && PERGUNTOU )) && zenity --error --no-markup --width=420 --text="$*" 2>/dev/null
  exit 1
}

(( EUID != 0 )) || erro "Nao rode como root; o script pede a senha so se faltar algum pacote."
[[ $(uname -m) == x86_64 ]] || erro "So funciona em processadores x86_64."
[[ -n ${DISPLAY:-} ]] || erro "E preciso uma sessao grafica (X11 ou XWayland)."

# ---------------------------------------------------------------- pacotes do sistema
faltam=()
for c in curl tar xz cabextract unzip python3 sha256sum flock xprop xwininfo gdbus; do
  command -v "$c" >/dev/null || faltam+=("$c")
done
if (( ${#faltam[@]} )); then
  info "Faltam programas: ${faltam[*]}"
  if command -v apt-get >/dev/null; then
    sudo apt-get install -y curl tar xz-utils cabextract unzip python3 coreutils util-linux x11-utils libglib2.0-bin
  elif command -v dnf >/dev/null; then
    sudo dnf install -y curl tar xz cabextract unzip python3 coreutils util-linux xprop xwininfo glib2
  elif command -v pacman >/dev/null; then
    sudo pacman -S --needed --noconfirm curl tar xz cabextract unzip python coreutils util-linux xorg-xprop xorg-xwininfo glib2
  else
    erro "Instale manualmente: ${faltam[*]}"
  fi
  for c in "${faltam[@]}"; do command -v "$c" >/dev/null || erro "Ainda falta: $c"; done
fi

# ---------------------------------------------------------------- escolha das pastas
escolher() { # $1=titulo  $2=pasta inicial
  PERGUNTOU=1
  if (( JANELA )); then
    zenity --file-selection --directory --title="$1" --filename="$2/" 2>/dev/null || return 1
  else
    local r; read -erp "$1: " r </dev/tty; printf '%s\n' "${r/#\~/$HOME}"
  fi
}
if [[ -z $DESTINO ]]; then
  DESTINO=$(escolher "1/2 - Pasta onde o SAP sera instalado" "$HOME") || erro "Instalacao cancelada."
  PERGUNTOU=1
  # Pasta com outras coisas dentro: cria uma subpasta propria
  if [[ -n $(ls -A "$DESTINO" 2>/dev/null) && ! -d $DESTINO/.etapas ]]; then DESTINO=${DESTINO%/}/sap_wine; fi
fi
if [[ -z $ORIGEM ]]; then
  ORIGEM=$(escolher "2/2 - Pasta com o instalador do SAP GUI" "$HOME") || erro "Instalacao cancelada."
  PERGUNTOU=1
fi
[[ -n $DESTINO && -n $ORIGEM ]] || erro "Pasta nao informada."
[[ -e $ORIGEM ]] || erro "Nao encontrei: $ORIGEM"
[[ $DESTINO != *[\'\"\$\`\\%]* && $DESTINO != *$'\n'* ]] || erro "A pasta de destino tem caracteres especiais no nome; escolha outra."
if [[ -d $DESTINO && -n $(ls -A "$DESTINO") && ! -d $DESTINO/.etapas ]]; then
  erro "A pasta $DESTINO ja tem outros arquivos. Escolha uma pasta vazia ou nova."
fi
mkdir -p "$DESTINO/.etapas" "$DESTINO/downloads" "$DESTINO/patch" || erro "Sem permissao para gravar em $DESTINO"
DESTINO=$(realpath "$DESTINO"); ORIGEM=$(realpath "$ORIGEM")
[[ -O $DESTINO ]] || erro "O Wine exige que a pasta $DESTINO pertenca ao seu usuario."
LOG=$DESTINO/instalacao.log
touch "$LOG"
exec 8>"$DESTINO/.etapas/trava"; flock -n 8 || erro "Ja ha uma instalacao em andamento nesta pasta."

# Midia da SAP: pasta com Setup/NwSapSetup.exe ou pacote de arquivo unico (gui*.exe).
# Com os dois na mesma pasta, o gui*.exe e aplicado depois, como patch.
# O pacote de 64 bits (SAPGUI64) nao serve: as correcoes deste script sao para o de 32 bits.
pacote_64() { local l; l=$(cabextract -l "$1" 2>/dev/null) || true; [[ $l == *SapGui64Setup.xml* ]]; }
SO_64=''
if [[ -f $ORIGEM ]]; then
  if pacote_64 "$ORIGEM"; then SO_64=$ORIGEM; achados=(); else mapfile -t achados <<<"$ORIGEM"; fi
else
  mapfile -t achados < <(find "$ORIGEM" -maxdepth 9 -type f -ipath '*/Setup/NwSapSetup.exe' \
    ! -ipath '*/Win64/*' ! -ipath '*SAPCONSOLE*' ! -ipath '*SAPSprint*' ! -ipath '*PreCalServer*' 2>/dev/null | sort)
  # So vale a midia que contem o SAP GUI
  validos=(); for a in "${achados[@]}"; do [[ -n $(find "$(dirname "$a")" -maxdepth 1 -iname 'SapGuiSetup.xml' 2>/dev/null) ]] && validos+=("$a"); done
  achados=("${validos[@]}")
  mapfile -t pacotes < <(find "$ORIGEM" -maxdepth 4 -type f -iname 'gui[0-9]*.exe' 2>/dev/null | sort -V)
  validos=(); for a in "${pacotes[@]}"; do if pacote_64 "$a"; then SO_64=$a; else validos+=("$a"); fi; done
  pacotes=("${validos[@]}")
  if (( ${#achados[@]} == 0 )); then achados=("${pacotes[@]}")
  elif (( ${#pacotes[@]} )); then PATCH_SAP=${pacotes[-1]}; fi
fi
if (( ${#achados[@]} == 0 )) && [[ -n $SO_64 ]]; then
  erro "$(basename "$SO_64") e o SAP GUI de 64 bits, que este script nao suporta. Baixe o pacote de 32 bits (Win32)."
elif (( ${#achados[@]} == 0 )); then
  erro "Nao achei o instalador do SAP GUI (32 bits) em $ORIGEM. Se for um .zip, extraia antes; a pasta certa contem GUI/Windows/Win32."
elif (( ${#achados[@]} == 1 )); then
  SETUP=${achados[0]}
elif (( JANELA )); then
  SETUP=$(zenity --list --title="Mais de um instalador encontrado" --column="Instalador" --width=900 --height=300 "${achados[@]}" 2>/dev/null) || erro "Instalacao cancelada."
else
  PS3='Qual instalador? '; select SETUP in "${achados[@]}"; do [[ -n $SETUP ]] && break; done </dev/tty
fi
[[ -n $SETUP ]] || erro "Nenhum instalador escolhido."

livre=$(df -Pk "$DESTINO" | awk 'NR==2{print int($4/1048576)}')
[[ -e $DESTINO/.etapas/sap ]] || (( livre >= MINIMO_GB )) || erro "Sao necessarios $MINIMO_GB GB livres; ha $livre GB em $DESTINO."

export WINEPREFIX=$DESTINO/prefix WINEARCH=win64 WINEDEBUG=fixme-all
export PATH=$DESTINO/wine/$WINE_NOME/bin:$PATH WINE=$DESTINO/wine/$WINE_NOME/bin/wine WINESERVER=$DESTINO/wine/$WINE_NOME/bin/wineserver
export W_CACHE=$DESTINO/downloads/winetricks WINETRICKS_LATEST_VERSION_CHECK=disabled
export WINETRICKS_DOWNLOADER=curl
unset WINEDLLOVERRIDES WINELOADER LD_LIBRARY_PATH || true
C=$WINEPREFIX/drive_c
# A 7.70 instala em "SAPgui" e a 8.00 em "SAPGUI"
tem_sapgui() { # $@=arquivos que precisam existir na pasta do SAP GUI
  local f; for f in "$@"; do
    [[ -n $(find "$C/Program Files (x86)/SAP/FrontEnd" -mindepth 2 -maxdepth 2 -ipath "*/SAPgui/$f" 2>/dev/null) ]] || return 1
  done
}
trap 'erro "A instalacao parou inesperadamente (linha $LINENO). Rode de novo com a mesma pasta para continuar."' ERR

{ echo; echo "##### $(date) destino=$DESTINO setup=$SETUP"; } >>"$LOG"
info "Destino: $DESTINO"
info "Instalador SAP: $SETUP"
[[ -z $PATCH_SAP ]] || info "Patch SAP: $PATCH_SAP"
echo "    Costuma levar de 10 a 30 minutos, conforme a internet. Registro: $LOG"

etapa() { # $1=nome $2=descricao $3...=comando; pula se ja concluida
  local n=$1 d=$2; shift 2
  if [[ -e $DESTINO/.etapas/$n ]]; then echo "    [ja feito] $d"; return; fi
  info "$d"; echo "### $n" >>"$LOG"
  "$@" >>"$LOG" 2>&1 || erro "Falhou: $d"
  touch "$DESTINO/.etapas/$n"
}
baixar() { # url destino sha
  [[ -f $2 ]] && [[ -z $3 || $(sha256sum <"$2") == "$3  -" ]] && return 0
  curl -fL --retry 3 --connect-timeout 20 -o "$2.parcial" "$1" || return 1
  if [[ -n $3 && $(sha256sum <"$2.parcial") != "$3  -" ]]; then echo "hash diferente do esperado: $1"; return 1; fi
  mv "$2.parcial" "$2"
}
fechar_wine() { wineserver -k || true; wineserver -w || true; }

# ---------------------------------------------------------------- etapas
baixar_wine() {
  baixar "$WINE_URL" "$DESTINO/downloads/$WINE_NOME.tar.xz" "$WINE_SHA" || return 1
  mkdir -p "$DESTINO/wine" && tar -xJf "$DESTINO/downloads/$WINE_NOME.tar.xz" -C "$DESTINO/wine" || return 1
  baixar "$WT_URL" "$DESTINO/downloads/winetricks.sh" "$WT_SHA" || return 1
  "$WINE" --version
}
criar_prefix() {
  WINEDLLOVERRIDES='mscoree,mshtml=' wineboot -i || return 1
  wineserver -w; [[ -f $WINEPREFIX/system.reg ]]
}
componente() { bash "$DESTINO/downloads/winetricks.sh" -q "$1"; }
instalar_webview2() {
  # Com o Windows em modo 7, a Microsoft entrega o WebView2 109, a versao validada com o SAP no Wine
  baixar "$WV2_URL" "$DESTINO/downloads/MicrosoftEdgeWebview2Setup.exe" '' || return 1
  wine winecfg -v win7 || return 1
  timeout 600 wine "$DESTINO/downloads/MicrosoftEdgeWebview2Setup.exe" /silent /install || true
  wine reg add 'HKLM\System\CurrentControlSet\Services\edgeupdate' /v Start /t REG_DWORD /d 3 /f || return 1
  wine reg add 'HKCU\Software\Wine\AppDefaults\msedgewebview2.exe' /v Version /d win7 /f || return 1
  fechar_wine
  compgen -G "$C/Program Files (x86)/Microsoft/EdgeWebView/Application/*/msedgewebview2.exe"
}
# O auto-extrator novo (8.00) confere as permissoes da pasta temporaria, que o Wine nao
# reproduz, e desiste com "Cannot create directory, tried 1000 times".
extrator_novo() { head -c 1048576 "$1" | python3 -I -c 'import sys; sys.exit("tried 1000 times".encode("utf-16le") not in sys.stdin.buffer.read())'; }
rodar_setup() { # $1=pasta que contem Setup/  $2...=opcoes extras
  local d=$1; shift
  ( cd "$d" && timeout 2400 wine Setup/NwSapSetup.exe /Silent \
    /Product:"$PRODUTOS" /TitleComponent:SAPGUI /IgnoreMissingProducts "$@" ) || echo "codigo de saida: $?"
}
rodar_pacote() { # $1=pacote  $2...=opcoes extras para o setup interno
  local pacote=$1 tmp=$DESTINO/downloads/sap_extraido; shift
  if extrator_novo "$pacote"; then
    rm -rf "$tmp"; mkdir -p "$tmp" && cabextract -q -d "$tmp" "$pacote" || return 1
    rodar_setup "$tmp" "$@"; fechar_wine
    rm -rf "$tmp"
  else
    rodar_exe "$pacote"
  fi
}
rodar_exe() { # a SAP devolve 144 no Wine mesmo quando instala; quem decide e a verificacao dos arquivos
  ( cd "$(dirname "$1")" && timeout 2400 wine "$(basename "$1")" /Silent ) || echo "codigo de saida: $?"
}
aplicar_patch_sap() { rodar_pacote "$PATCH_SAP" /Update || return 1; fechar_wine; tem_sapgui saplogon.exe SAPHTMLWrapper.ocx; }
instalar_sap() {
  wine winecfg -v win10 || return 1
  if [[ ${SETUP,,} == */setup/nwsapsetup.exe ]]; then
    ( cd "$(dirname "$(dirname "$SETUP")")" && timeout 2400 wine "Setup/$(basename "$SETUP")" /Silent \
      /Product:"$PRODUTOS" /TitleComponent:SAPGUI /IgnoreMissingProducts ) || echo "codigo de saida: $?"
  else
    rodar_pacote "$SETUP" || return 1
  fi
  fechar_wine
  tem_sapgui saplogon.exe
}
corrigir_combase() {
  local dll=$C/windows/syswow64/combase.dll
  [[ -f $dll.orig ]] || cp -p "$dll" "$dll.orig" || return 1
  python3 -I "$DESTINO/patch/patch_combase.py" "$dll.orig" "$dll.novo" || return 1
  mv "$dll.novo" "$dll"
  local exe
  for exe in saplogon.exe sapgui.exe; do
    wine reg add "HKCU\\Software\\Wine\\AppDefaults\\$exe\\DllOverrides" /v combase /d native,builtin /f || return 1
  done
}
configurar() {
  local n=1; [[ $NAVEGADOR == ie ]] && n=0
  wine reg add 'HKCU\Software\SAP\General' /v BrowserControl /t REG_DWORD /d $n /f || return 1
  wine reg add 'HKCU\Software\SAP\General\Appearance' /v SelectedTheme /t REG_DWORD /d 1 /f || return 1
  wine reg add 'HKCU\Software\SAP\General\Appearance' /v ShowShadowBorder /t REG_DWORD /d 0 /f || return 1
  wine reg add 'HKCU\Software\Wine\X11 Driver' /v Decorated /d N /f || return 1
  fechar_wine
}

# ---------------------------------------------------------------- arquivos de apoio
cat >"$DESTINO/patch/patch_combase.py" <<'FIM_PY'
#!/usr/bin/env python3
"""Gera combase.dll (32-bit, Wine 11.0) com suporte a COWAIT_DISPATCH_WINDOW_MESSAGES.
Uso: patch_combase.py ORIGINAL SAIDA"""
import sys,struct,hashlib
SHA='8ab971fd23ebf65120f0ff91910480875cf1e7fc9e90e374b8ee6332695cab18'
d=bytearray(open(sys.argv[1],'rb').read())
if hashlib.sha256(d).hexdigest()!=SHA:sys.exit('combase.dll diferente do Wine 11.0 esperado; nada foi gerado')
SITE,CAVE=0xdb10,0x2a050            # RVA == offset de arquivo na secao .text
assert d[SITE:SITE+8]==bytes.fromhex('c744241003006000')
cave=bytes.fromhex('c744241403006000' # flags padrao do PeekMessage (PAINT|SENDMESSAGE)
 '8b45f0' 'f60010' '7408'             # se !(dwFlags & 0x10) -> ret
 'c74424140300f800' 'c3')             # acrescenta PM_QS_POSTMESSAGE
assert not any(d[CAVE:CAVE+len(cave)])
d[SITE:SITE+8]=b'\xe8'+struct.pack('<i',CAVE-SITE-5)+b'\x0f\x1f\x00'
d[CAVE:CAVE+len(cave)]=cave
o=struct.unpack_from('<I',d,60)[0];sec=o+24+struct.unpack_from('<H',d,o+20)[0]
struct.pack_into('<I',d,sec+8,CAVE+len(cave)-0x1000)
d[0x40:0x60]=bytes(32)              # remove a marca "builtin" para o Wine aceitar como override nativo
open(sys.argv[2],'wb').write(d);print('ok',hashlib.sha256(d).hexdigest())
FIM_PY
cat >"$DESTINO/patch/ocultar_fantasmas.sh" <<'FIM_SH'
#!/usr/bin/env bash
# O SAP GUI cria janelas auxiliares de 1x1 sem titulo; o Cinnamon as lista no Alt+Tab.
# Marca essas janelas como UTILITY e pede a barra de tarefas (grouped-window-list),
# que nao reavalia janelas ja anotadas, para solta-las. Encerra junto com o SAP.
limpar_barra() {
  gdbus call --session --dest org.Cinnamon --object-path /org/Cinnamon --method org.Cinnamon.Eval '
    const M=imports.ui.main, AM=imports.ui.appletManager; let n=0;
    AM.getRunningInstancesForUuid("grouped-window-list@cinnamon.org").forEach(a=>a.workspaces.forEach(ws=>{
      let l=[]; ws.appGroups.forEach(g=>(g.groupState.metaWindows||[]).forEach(w=>l.push(w)));
      l.filter(w=>{let r=w.get_frame_rect(); return /^sap(logon|gui)\.exe$/i.test(w.get_wm_class()||"")
        && !w.get_title() && r.width<=1 && r.height<=1 && !M.isInteresting(w);})
       .forEach(w=>{ws.windowRemoved(ws.metaWorkspace,w); n++;});
    })); n' >/dev/null 2>&1
}
exec 9>"${XDG_RUNTIME_DIR:-/tmp}/sap_fantasmas.lock"; flock -n 9 || exit 0
limpar_barra
declare -A outras; visto=0; inicio=$SECONDS
while read -r _; do
  sleep 0.15; mudou=0
  if pgrep -f 'saplogon\.exe' >/dev/null; then visto=1
  elif (( visto || SECONDS - inicio > 120 )); then break; fi
  for w in $(xprop -root _NET_CLIENT_LIST | sed 's/.*# //; s/,//g'); do
    [[ ${outras[$w]} ]] && continue
    p=$(xprop -id "$w" WM_CLASS _NET_WM_NAME _NET_WM_WINDOW_TYPE 2>/dev/null) || continue
    [[ $p == *'"saplogon.exe"'* || $p == *'"sapgui.exe"'* ]] || { outras[$w]=1; continue; }
    [[ $p == *_TYPE_DIALOG* ]] || continue
    grep -qE '^_NET_WM_NAME\(UTF8_STRING\) = ("")? *$|^_NET_WM_NAME: +not found' <<<"$p" || continue
    g=$(xwininfo -id "$w" 2>/dev/null)
    [[ $g =~ Width:\ 1$'\n' && $g =~ Height:\ 1$'\n' ]] || continue
    xprop -id "$w" -f _NET_WM_WINDOW_TYPE 32a -set _NET_WM_WINDOW_TYPE _NET_WM_WINDOW_TYPE_UTILITY && mudou=1
  done
  (( mudou )) && { sleep 0.15; limpar_barra; }
done < <(exec 9>&-; exec xprop -root -spy _NET_CLIENT_LIST)
FIM_SH
cat >"$DESTINO/launcher.sh" <<'FIM_SH'
#!/usr/bin/env bash
# Abre o SAP Logon
AQUI=$(dirname "$(realpath "$0")")
export WINEPREFIX=$AQUI/prefix WINEARCH=win64 WINEDEBUG=${WINEDEBUG:--all}
export PATH=$AQUI/wine/wine-11.0-amd64-wow64/bin:$PATH
# WebView2: sem isto o texto das paginas nao aparece no Wine
export WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS="--disable-gpu"
# Esconde as janelas auxiliares 1x1 do SAP (Cinnamon)
[[ ${XDG_CURRENT_DESKTOP:-} == *Cinnamon* ]] && setsid "$AQUI/patch/ocultar_fantasmas.sh" >/dev/null 2>&1 &
# A 7.70 usa a pasta "SAPgui" e a 8.00 "SAPGUI"
cd "$WINEPREFIX/drive_c/Program Files (x86)/SAP/FrontEnd"/[Ss][Aa][Pp][Gg][Uu][Ii] || exit 1
exec wine saplogon.exe "$@"
FIM_SH
chmod +x "$DESTINO/launcher.sh" "$DESTINO/patch/ocultar_fantasmas.sh"

etapa wine      "Baixando o Wine 11.0 e o winetricks" baixar_wine
etapa prefix    "Criando o ambiente Windows" criar_prefix
etapa fontes    "Instalando fontes" componente corefonts
etapa gdiplus   "Instalando GDI+" componente gdiplus
etapa msxml6    "Instalando MSXML 6" componente msxml6
etapa ie8       "Instalando Internet Explorer 8" componente ie8
etapa vcrun     "Instalando Visual C++" componente vcrun2022
etapa mfc42     "Instalando MFC 4.2" componente mfc42
etapa dotnet    "Instalando .NET Framework 4.8 (demora alguns minutos)" componente dotnet48
if (( DXVK )); then etapa dxvk "Instalando DXVK" componente dxvk; fi
etapa webview2  "Instalando Edge WebView2" instalar_webview2
etapa sap       "Instalando o SAP GUI (a etapa mais longa)" instalar_sap
if [[ -n $PATCH_SAP ]]; then etapa "patch_$(basename "$PATCH_SAP")" "Aplicando o patch da SAP: $(basename "$PATCH_SAP")" aplicar_patch_sap; fi
etapa combase   "Corrigindo o Wine para as telas HTML" corrigir_combase
etapa config    "Ajustando configuracoes" configurar

ATALHOS=${XDG_DATA_HOME:-$HOME/.local/share}/applications; mkdir -p "$ATALHOS"
cat >"$ATALHOS/sap-gui-wine.desktop" <<FIM
[Desktop Entry]
Type=Application
Name=SAP GUI (Wine)
Comment=SAP Logon no Linux
Exec="$DESTINO/launcher.sh"
Icon=wine
Terminal=false
Categories=Office;
StartupWMClass=saplogon.exe
FIM

trap - ERR
info "Pronto! Abra \"SAP GUI (Wine)\" no menu ou rode: $DESTINO/launcher.sh"
echo "    Para liberar espaco, pode apagar: $DESTINO/downloads"
if (( JANELA && PERGUNTOU )); then
  if zenity --question --no-markup --width=420 --title="SAP GUI instalado" --text="Instalacao concluida. Abrir o SAP Logon agora?" 2>/dev/null; then
    setsid "$DESTINO/launcher.sh" >/dev/null 2>&1 8>&- &
  fi
fi

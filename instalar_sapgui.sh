#!/usr/bin/env bash
# Instala o SAP GUI for Windows no Linux usando o WebView2-Linux (Wine 12.0-rc1 + Chromium nativo).
# Adaptado de https://github.com/B0yEditi0n/SAP_GUI_WINE
#
#   ./instalar_sapgui.sh                                   abre janelas para escolher as pastas
#   ./instalar_sapgui.sh --pasta DESTINO --sap ORIGEM      sem perguntas
#   ./instalar_sapgui.sh --pasta DESTINO --preparar        faz tudo menos o SAP (teste)
#
# ORIGEM e a pasta com o instalador da SAP (ou o proprio .exe). O SAP GUI e software
# licenciado: este script nao o baixa. Se algo falhar, rode de novo com a mesma pasta
# de destino e a instalacao continua de onde parou.
#
# Opcoes: --sem-dxvk   nao instala o DXVK (placas sem Vulkan)
#         --bits 32|64   qual SAP GUI instalar se houver os dois (padrao: 64)
#         --navegador ie|edge   motor das telas HTML (padrao: edge)
#         --com-runtime-ms   instala tambem o WebView2 da Microsoft, so para o SAP
#                            encontra-lo se verificar o registro; quem desenha e o WebView2-Linux
set -euo pipefail

WINE_NOME=wine-12.0-rc1-webview2-linux-v0.6-x86_64
WINE_URL=https://github.com/Jabern/WebView2-Linux/releases/download/v0.6/$WINE_NOME.tar.xz
WINE_SHA=4340d02c7a138233810019864785c3b1c024ea7cacf027a437e721e412e0fc14
WT_URL=https://raw.githubusercontent.com/Winetricks/winetricks/cee3f9a8dccb085f0a432dfa27fc5a20064f2700/src/winetricks
WT_SHA=508fa60f5b6be2e93d7567920d10a2ac9cc3660d3f9950370f5ff15713c030a1
WV2_URL='https://go.microsoft.com/fwlink/p/?LinkId=2124703'
PRODUTOS_32='SAPWUS+KW+GUIISHMED+SAPGUI+RFC64+SCE+CALSYNC+PdfPrintGui'
PRODUTOS_64='SAPWUS+KW64+GUIISHMED64+SAPGUI64+SCE+CALSYNC+PdfPrintGui64'
MINIMO_GB=12

DESTINO='' ORIGEM='' PATCH_SAP='' DXVK=1 NAVEGADOR=edge RUNTIME_MS=0 PREPARAR=0 BITS='' LOG=/dev/null
while (( $# )); do
  case $1 in
    --pasta) DESTINO=${2:?falta a pasta}; shift 2;;
    --sap) ORIGEM=${2:?falta a pasta do SAP}; shift 2;;
    --sem-dxvk) DXVK=0; shift;;
    --com-runtime-ms) RUNTIME_MS=1; shift;;
    --preparar) PREPARAR=1; shift;;
    --bits) BITS=${2:-}; [[ $BITS == 32 || $BITS == 64 ]] || { echo "Use --bits 32|64" >&2; exit 2; }; shift 2;;
    --navegador) NAVEGADOR=${2:-}; [[ $NAVEGADOR == ie || $NAVEGADOR == edge ]] || { echo "Use --navegador ie|edge" >&2; exit 2; }; shift 2;;
    -h|--help) sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 0;;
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
if [[ -z $ORIGEM ]] && (( ! PREPARAR )); then
  ORIGEM=$(escolher "2/2 - Pasta com o instalador do SAP GUI" "$HOME") || erro "Instalacao cancelada."
  PERGUNTOU=1
fi
[[ -n $DESTINO ]] && { (( PREPARAR )) || [[ -n $ORIGEM ]]; } || erro "Pasta nao informada."
(( PREPARAR )) || [[ -e $ORIGEM ]] || erro "Nao encontrei: $ORIGEM"
[[ $DESTINO != *[\'\"\$\`\\%]* && $DESTINO != *$'\n'* ]] || erro "A pasta de destino tem caracteres especiais no nome; escolha outra."
if [[ -d $DESTINO && -n $(ls -A "$DESTINO") && ! -d $DESTINO/.etapas ]]; then
  erro "A pasta $DESTINO ja tem outros arquivos. Escolha uma pasta vazia ou nova."
fi
mkdir -p "$DESTINO/.etapas" "$DESTINO/downloads" "$DESTINO/patch" || erro "Sem permissao para gravar em $DESTINO"
DESTINO=$(realpath "$DESTINO"); (( PREPARAR )) || ORIGEM=$(realpath "$ORIGEM")
[[ -O $DESTINO ]] || erro "O Wine exige que a pasta $DESTINO pertenca ao seu usuario."
LOG=$DESTINO/instalacao.log
touch "$LOG"
exec 8>"$DESTINO/.etapas/trava"; flock -n 8 || erro "Ja ha uma instalacao em andamento nesta pasta."

# Midia da SAP: pasta com Setup/NwSapSetup.exe ou pacote de arquivo unico (gui*.exe), de 32 ou
# 64 bits. Com os dois na mesma pasta, o gui*.exe da mesma arquitetura e aplicado depois, como patch.
# A SAP nao permite as duas arquiteturas instaladas juntas.
bits_de() { # $1=NwSapSetup.exe ou pacote; escreve 32, 64 ou nada se nao for o SAP GUI
  local l
  if [[ ${1,,} == */setup/nwsapsetup.exe ]]; then
    l=$(find "$(dirname "$1")" -maxdepth 1 -type f -iname 'SapGui*Setup.*' 2>/dev/null)
  else
    l=$(cabextract -l "$1" 2>/dev/null) || true
  fi
  if grep -qi 'SapGui64Setup\.' <<<"$l"; then echo 64
  elif grep -qi 'SapGuiSetup\.' <<<"$l"; then echo 32
  elif [[ ${1,,} == */win64/setup/nwsapsetup.exe && -n $l ]]; then echo 64; fi
}
SETUP=''
if (( ! PREPARAR )); then
midias=() pacotes=()
if [[ -f $ORIGEM ]]; then
  if [[ ${ORIGEM,,} == */setup/nwsapsetup.exe ]]; then midias=("$ORIGEM"); else pacotes=("$ORIGEM"); fi
else
  mapfile -t midias < <(find "$ORIGEM" -maxdepth 9 -type f -ipath '*/Setup/NwSapSetup.exe' \
    ! -ipath '*SAPCONSOLE*' ! -ipath '*SAPSprint*' ! -ipath '*PreCalServer*' 2>/dev/null | sort)
  mapfile -t pacotes < <(find "$ORIGEM" -maxdepth 4 -type f -iname 'gui*[0-9]*.exe' 2>/dev/null | sort -V)
fi
m32=() m64=() p32=() p64=()
for a in "${midias[@]}"; do case $(bits_de "$a") in 32) m32+=("$a");; 64) m64+=("$a");; esac; done
for a in "${pacotes[@]}"; do
  case $(bits_de "$a") in
    64) p64+=("$a");;
    32) p32+=("$a");;
    # auto-extrator antigo, que o cabextract nao le: so existe em 32 bits
    *) if [[ $(basename "${a,,}") != *64* ]]; then p32+=("$a"); fi;;
  esac
done
n32=$(( ${#m32[@]} + ${#p32[@]} )) n64=$(( ${#m64[@]} + ${#p64[@]} ))
(( n32 + n64 )) || erro "Nao achei o instalador do SAP GUI em $ORIGEM. Se for um .zip, extraia antes; a pasta certa contem GUI/Windows/Win64 ou Win32."
if [[ -z $BITS ]]; then if (( n64 )); then BITS=64; else BITS=32; fi; fi
if [[ $BITS == 64 ]]; then achados=("${m64[@]}") pacotes=("${p64[@]}"); else achados=("${m32[@]}") pacotes=("${p32[@]}"); fi
if (( ${#achados[@]} == 0 )); then achados=("${pacotes[@]}")
elif (( ${#pacotes[@]} )); then PATCH_SAP=${pacotes[-1]}; fi
if (( ${#achados[@]} == 0 )); then
  erro "Nao achei o SAP GUI de $BITS bits em $ORIGEM; so ha o da outra arquitetura."
elif (( ${#achados[@]} == 1 )); then
  SETUP=${achados[0]}
elif (( JANELA )); then
  SETUP=$(zenity --list --title="Mais de um instalador encontrado" --column="Instalador" --width=900 --height=300 "${achados[@]}" 2>/dev/null) || erro "Instalacao cancelada."
else
  PS3='Qual instalador? '; select SETUP in "${achados[@]}"; do [[ -n $SETUP ]] && break; done </dev/tty
fi
[[ -n $SETUP ]] || erro "Nenhum instalador escolhido."
if [[ -e $DESTINO/.etapas/sap ]]; then
  antes=$(cat "$DESTINO/.etapas/bits" 2>/dev/null || echo 32)
  [[ $antes == "$BITS" ]] || erro "Esta pasta ja tem o SAP GUI de $antes bits, e a SAP nao permite os dois juntos. Use outra pasta para o de $BITS bits."
fi
fi
if [[ $BITS == 64 ]]; then PRODUTOS=$PRODUTOS_64 TITULO=SAPGUI64 PROGRAMAS='Program Files'
else PRODUTOS=$PRODUTOS_32 TITULO=SAPGUI PROGRAMAS='Program Files (x86)'; fi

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
    [[ -n $(find "$C/$PROGRAMAS/SAP/FrontEnd" -mindepth 2 -maxdepth 2 -ipath "*/SAPgui/$f" 2>/dev/null) ]] || return 1
  done
}
trap 'erro "A instalacao parou inesperadamente (linha $LINENO). Rode de novo com a mesma pasta para continuar."' ERR

{ echo; echo "##### $(date) destino=$DESTINO setup=$SETUP"; } >>"$LOG"
info "Destino: $DESTINO"
(( PREPARAR )) || info "Instalador SAP ($BITS bits): $SETUP"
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
preparar_webview2() {
  # A DLL webview2loader embutida neste Wine atende o SAP e abre o wv2host (Chromium nativo)
  local raiz=$DESTINO/wine/$WINE_NOME a faltando
  for a in lib/wine/i386-windows/webview2loader.dll lib/wine/x86_64-windows/webview2loader.dll \
           lib/wine/x86_64-unix/webview2loader.so lib/wine-webview2/wv2host lib/wine-webview2/libcef.so; do
    [[ -f $raiz/$a ]] || { echo "falta no pacote: $a"; return 1; }
  done
  faltando=$(ldd "$raiz/lib/wine-webview2/libcef.so" "$raiz/lib/wine-webview2/wv2host" | grep 'not found') || true
  [[ -z $faltando ]] || { echo "bibliotecas do sistema que faltam ao Chromium:"; echo "$faltando"; return 1; }
  wine reg add 'HKCU\Software\Wine\DllOverrides' /v webview2loader /d builtin /f || return 1
  fechar_wine
}
instalar_runtime_ms() {
  # Com o Windows em modo 7, a Microsoft entrega o WebView2 109
  baixar "$WV2_URL" "$DESTINO/downloads/MicrosoftEdgeWebview2Setup.exe" '' || return 1
  wine winecfg -v win7 || return 1
  timeout 600 wine "$DESTINO/downloads/MicrosoftEdgeWebview2Setup.exe" /silent /install || true
  wine reg add 'HKLM\System\CurrentControlSet\Services\edgeupdate' /v Start /t REG_DWORD /d 3 /f || return 1
  wine reg add 'HKCU\Software\Wine\AppDefaults\msedgewebview2.exe' /v Version /d win7 /f || return 1
  wine winecfg -v win10 || return 1
  fechar_wine
  compgen -G "$C/Program Files (x86)/Microsoft/EdgeWebView/Application/*/msedgewebview2.exe"
}
conferir_loader() { # diz se a troca do WebView2 alcanca o SAP instalado
  local sap="$C/$PROGRAMAS/SAP" dlls embutidos
  dlls=$(find "$sap" -iname 'WebView2Loader.dll' 2>/dev/null) || true
  # O nome abaixo so aparece em quem traz o loader da Microsoft dentro de si
  embutidos=$(python3 -I - "$sap" <<'FIM_PY'
import os,sys
alvo='EmbeddedBrowserWebView.dll'.lower().encode('utf-16le')
for r,_,fs in os.walk(sys.argv[1]):
    for f in fs:
        if f.lower().endswith(('.exe','.dll','.ocx')) and f.lower()!='webview2loader.dll':
            p=os.path.join(r,f)
            try:
                if alvo in open(p,'rb').read().lower(): print(p)
            except OSError: pass
FIM_PY
) || true
  { echo "### loader"; echo "DLL separada: ${dlls:-nenhuma}"; echo "embutido em: ${embutidos:-nenhum}"; } >>"$LOG"
  info "Conferindo como o SAP carrega o WebView2"
  if [[ -n $embutidos ]]; then
    echo "    ATENCAO: estes arquivos trazem o loader da Microsoft embutido e podem ignorar o WebView2-Linux:"
    sed 's/^/      /' <<<"$embutidos"
  fi
  if [[ -n $dlls ]]; then echo "    O SAP usa WebView2Loader.dll separada: a troca deve funcionar."
  elif [[ -z $embutidos ]]; then echo "    Nao encontrei o loader do WebView2; confirme abrindo uma tela HTML."; fi
}
# O auto-extrator novo (8.00) confere as permissoes da pasta temporaria, que o Wine nao
# reproduz, e desiste com "Cannot create directory, tried 1000 times".
extrator_novo() { head -c 1048576 "$1" | python3 -I -c 'import sys; sys.exit("tried 1000 times".encode("utf-16le") not in sys.stdin.buffer.read())'; }
rodar_setup() { # $1=pasta que contem Setup/  $2...=opcoes extras
  local d=$1; shift
  ( cd "$d" && timeout 2400 wine Setup/NwSapSetup.exe /Silent \
    /Product:"$PRODUTOS" /TitleComponent:"$TITULO" /IgnoreMissingProducts "$@" ) || echo "codigo de saida: $?"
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
aplicar_patch_sap() { rodar_pacote "$PATCH_SAP" /Update || return 1; fechar_wine; tem_sapgui saplogon.exe; }
instalar_sap() {
  wine winecfg -v win10 || return 1
  if [[ ${SETUP,,} == */setup/nwsapsetup.exe ]]; then
    ( cd "$(dirname "$(dirname "$SETUP")")" && timeout 2400 wine "Setup/$(basename "$SETUP")" /Silent \
      /Product:"$PRODUTOS" /TitleComponent:"$TITULO" /IgnoreMissingProducts ) || echo "codigo de saida: $?"
  else
    rodar_pacote "$SETUP" || return 1
  fi
  fechar_wine
  tem_sapgui saplogon.exe && echo "$BITS" >"$DESTINO/.etapas/bits"
}
corrigir_combase() {
  local dll
  for dll in "$C/windows/syswow64/combase.dll" "$C/windows/system32/combase.dll"; do  # 32 e 64 bits
    [[ -f $dll.orig ]] || cp -p "$dll" "$dll.orig" || return 1
    python3 -I "$DESTINO/patch/patch_combase.py" "$dll.orig" "$dll.novo" || return 1
    mv "$dll.novo" "$dll" || return 1
  done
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
"""Gera combase.dll (Wine 12.0-rc1 do WebView2-Linux v0.6) com suporte a
COWAIT_DISPATCH_WINDOW_MESSAGES. Reconhece a de 32 e a de 64 bits pelo hash.
Uso: patch_combase.py ORIGINAL SAIDA"""
import sys,struct,hashlib
H=bytes.fromhex
# Enderecos: RVA == offset de arquivo na secao .text. Cada troca vira um call para a
# area livre (CAVE) no fim da .text: (endereco, bytes originais, codigo novo)
VERSOES={
'de3a62e5faeea4a0c0e1fe36c283779e422b8de44a5875f7b68741cd7b790e25':(32,0x2ade0,[
 (0xdc28,H('c744241003006000'),
  H('c744241403006000'          # flags padrao do PeekMessage (PAINT|SENDMESSAGE)
    '8b45f0' 'f60010' '7408'    # se !(dwFlags & 0x10) -> ret
    'c74424140300f800' 'c3'))]),# acrescenta PM_QS_POSTMESSAGE
'5dbe91c1e66b8aada16c82f40831cde1db7b2ee041dc7cbbfaef1c94c57183fd':(64,0x28ae0,[
 (0xd44a,H('488b9c2430010000'), # mov rbx,[rsp+130h]
  H('898c2418010000'            # guarda dwFlags (ecx) no espaco reservado ao 1o argumento
    '488b9c2438010000' 'c3')),
 (0xd910,H('c744242003006000'),
  H('c744242803006000'          # mesmas flags padrao
    'f684241801000010' '7408'   # se !(dwFlags & 0x10) -> ret
    'c74424280300f800' 'c3'))]),
}
d=bytearray(open(sys.argv[1],'rb').read())
v=VERSOES.get(hashlib.sha256(d).hexdigest())
if not v:sys.exit('combase.dll diferente do Wine esperado; nada foi gerado')
bits,cave,trocas=v
for site,velho,novo in trocas:
    assert len(velho)==8 and d[site:site+8]==velho
    assert not any(d[cave:cave+len(novo)])
    d[site:site+8]=b'\xe8'+struct.pack('<i',cave-site-5)+b'\x0f\x1f\x00'
    d[cave:cave+len(novo)]=novo; cave+=len(novo)
o=struct.unpack_from('<I',d,60)[0];sec=o+24+struct.unpack_from('<H',d,o+20)[0]
struct.pack_into('<I',d,sec+8,cave-0x1000)
d[0x40:0x60]=bytes(32)              # remove a marca "builtin" para o Wine aceitar como override nativo
open(sys.argv[2],'wb').write(d);print('ok',bits,hashlib.sha256(d).hexdigest())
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
export PATH=$AQUI/wine/wine-12.0-rc1-webview2-linux-v0.6-x86_64/bin:$PATH
# Usa o WebView2-Linux mesmo que o SAP traga o loader da Microsoft
export WINEDLLOVERRIDES="webview2loader=b"
# Diagnostico: SAP_DEBUG=1 ./launcher.sh grava wv2host.log e wine.log nesta pasta
if [[ ${SAP_DEBUG:-0} == 1 ]]; then
  export WV2HOST_LOG=$AQUI/wv2host.log WV2HOST_LOG_TIMES=1 WINEDEBUG=+loaddll
  exec 2>"$AQUI/wine.log"
fi
# Esconde as janelas auxiliares 1x1 do SAP (Cinnamon)
[[ ${XDG_CURRENT_DESKTOP:-} == *Cinnamon* ]] && setsid "$AQUI/patch/ocultar_fantasmas.sh" >/dev/null 2>&1 &
# A 7.70 usa a pasta "SAPgui" e a 8.00 "SAPGUI"
for d in "$WINEPREFIX/drive_c/Program Files"{,\ \(x86\)}/SAP/FrontEnd/[Ss][Aa][Pp][Gg][Uu][Ii]; do
  [[ -f $d/saplogon.exe ]] && break
done
cd "$d" || exit 1
exec wine saplogon.exe "$@"
FIM_SH
chmod +x "$DESTINO/launcher.sh" "$DESTINO/patch/ocultar_fantasmas.sh"

etapa wine      "Baixando o Wine com WebView2-Linux (440 MB) e o winetricks" baixar_wine
etapa prefix    "Criando o ambiente Windows" criar_prefix
etapa fontes    "Instalando fontes" componente corefonts
etapa gdiplus   "Instalando GDI+" componente gdiplus
etapa msxml6    "Instalando MSXML 6" componente msxml6
etapa ie8       "Instalando Internet Explorer 8" componente ie8
etapa vcrun     "Instalando Visual C++" componente vcrun2022
etapa mfc42     "Instalando MFC 4.2" componente mfc42
etapa dotnet    "Instalando .NET Framework 4.8 (demora alguns minutos)" componente dotnet48
if (( DXVK )); then etapa dxvk "Instalando DXVK" componente dxvk; fi
etapa webview2  "Ativando o WebView2-Linux" preparar_webview2
if (( RUNTIME_MS )); then etapa runtime_ms "Instalando o WebView2 da Microsoft (so para verificacoes)" instalar_runtime_ms; fi
if (( PREPARAR )); then
  trap - ERR
  info "Ambiente pronto, sem o SAP. Para continuar:"
  echo "    $0 --pasta \"$DESTINO\" --sap PASTA_DO_INSTALADOR"
  exit 0
fi
etapa sap       "Instalando o SAP GUI (a etapa mais longa)" instalar_sap
if [[ -n $PATCH_SAP ]]; then etapa "patch_$(basename "$PATCH_SAP")" "Aplicando o patch da SAP: $(basename "$PATCH_SAP")" aplicar_patch_sap; fi
etapa combase   "Corrigindo o Wine para as telas HTML" corrigir_combase
etapa config    "Ajustando configuracoes" configurar
conferir_loader

ATALHOS=${XDG_DATA_HOME:-$HOME/.local/share}/applications; mkdir -p "$ATALHOS"
cat >"$ATALHOS/sap-gui-wine-webview2.desktop" <<FIM
[Desktop Entry]
Type=Application
Name=SAP GUI (WebView2-Linux)
Comment=SAP Logon no Linux
Exec="$DESTINO/launcher.sh"
Icon=wine
Terminal=false
Categories=Office;
StartupWMClass=saplogon.exe
FIM

trap - ERR
info "Pronto! Abra \"SAP GUI (WebView2-Linux)\" no menu ou rode: $DESTINO/launcher.sh"
echo "    Para liberar espaco, pode apagar: $DESTINO/downloads"
if (( JANELA && PERGUNTOU )); then
  if zenity --question --no-markup --width=420 --title="SAP GUI instalado" --text="Instalacao concluida. Abrir o SAP Logon agora?" 2>/dev/null; then
    setsid "$DESTINO/launcher.sh" >/dev/null 2>&1 8>&- &
  fi
fi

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

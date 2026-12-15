#!/usr/bin/env bash
# talk-on-canvas 보조 스크립트.
#   bash canvas.sh where                      기본 저장 폴더(<현재 경로>/canvas)와 존재 여부
#   bash canvas.sh open "<제목>" [저장경로] [ko|en]   캔버스 생성 + 로컬 서버 + 브라우저 열기 (저장경로는 파일 또는 폴더, 언어는 UI 라벨)
#   bash canvas.sh list [폴더]                기존 캔버스 목록 (최근 수정순, 이어 쓰기 후보 판단용)
#   bash canvas.sh resume <저장경로>          기존 캔버스를 그대로 두고 서버 + 브라우저만 다시 열기
#   bash canvas.sh stop <저장경로>            해당 캔버스 폴더의 로컬 서버 종료 (같은 폴더 캔버스 공용)
#   로컬 서버 포트는 캔버스 폴더마다 고정이다(7420~7519, 폴더 경로 해시). 재부팅 뒤 resume 하면 같은 주소로 다시 뜬다.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

die() { echo "ERROR: $*" >&2; exit 1; }

# 기본 저장 폴더는 세션이 시작된 경로의 canvas/ — study-on-canvas 와 같은 폴더를 쓴다
DEFAULT_DIR="$(pwd)/canvas"

find_template() {
  local c
  for c in \
    "$SELF_DIR/../template/canvas.html" \
    "${CLAUDE_PLUGIN_ROOT:-/nonexistent}/skills/talk-on-canvas/template/canvas.html" \
    "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/skills/talk-on-canvas/template/canvas.html" \
    "$HOME/.claude/skills/talk-on-canvas/template/canvas.html" \
    ".claude/skills/talk-on-canvas/template/canvas.html"
  do
    [ -f "$c" ] && { cd "$(dirname "$c")" && echo "$(pwd)/$(basename "$c")"; return 0; }
  done
  return 1
}

slugify() {
  python3 - "$1" <<'PY'
import re, sys
s = sys.argv[1].strip()
s = re.sub(r'[/\\:*?"<>|]', '', s)
s = re.sub(r'\s+', '-', s)
s = re.sub(r'-{2,}', '-', s).strip('-')
print((s or 'canvas')[:60])
PY
}

cmd_open() {
  local lang="${3:-ko}"
  case "$lang" in ko|en) ;; *) die "언어는 ko 또는 en 입니다: $lang" ;; esac
  local title="${1:-}" dest="${2:-}"
  [ -n "$title" ] || { [ "$lang" = en ] && title="Working canvas" || title="작업 캔버스"; }
  local today; today="$(date +%Y-%m-%d)"
  local name="${today}-$(slugify "$title").html"
  [ -n "$dest" ] || dest="$DEFAULT_DIR"
  case "$dest" in /*) ;; *) dest="$(pwd)/$dest" ;; esac
  # 폴더를 주면 그 안에 <날짜>-<제목>.html 로 만든다
  case "$dest" in *.html) ;; *) dest="${dest%/}/$name" ;; esac

  local tpl; tpl="$(find_template)" || die "템플릿(canvas.html)을 찾지 못했습니다."
  mkdir -p "$(dirname "$dest")" || die "폴더를 만들 수 없습니다: $(dirname "$dest")"
  cp "$tpl" "$dest" || die "템플릿 복사 실패"

  python3 - "$dest" "$title" "$(date '+%H:%M')" "$lang" <<'PY'
import sys, io
path, title, started, lang = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
html = io.open(path, encoding='utf-8').read()
esc = title.replace('&', '&amp;').replace('<', '&lt;').replace('>', '&gt;')
html = html.replace('{{TITLE}}', esc).replace('{{STARTED}}', started).replace('{{LANG}}', lang)
io.open(path, 'w', encoding='utf-8').write(html)
PY

  serve_and_open "$dest"
}

cmd_where() {
  echo "DIR=$DEFAULT_DIR"
  [ -d "$DEFAULT_DIR" ] && echo "EXISTS=1" || echo "EXISTS=0"
}

cmd_list() {
  local dir="${1:-$DEFAULT_DIR}"
  [ -d "$dir" ] || { echo "NO_CANVASES"; return 0; }
  python3 - "$dir" <<'PY'
import glob, html, io, os, re, sys, time
d = sys.argv[1]
files = [f for f in glob.glob(os.path.join(d, '*.html')) if not f.endswith('.artifact.html')]
files.sort(key=os.path.getmtime, reverse=True)
if not files:
    print('NO_CANVASES'); sys.exit()
def text(frag):
    return re.sub(r'\s+', ' ', html.unescape(re.sub(r'<[^>]+>', ' ', frag))).strip()
for f in files[:15]:
    src = io.open(f, encoding='utf-8', errors='replace').read()
    title = re.search(r'<title>(.*?)</title>', src, re.S)
    rev = re.search(r'<html[^>]*data-rev="(\d+)"', src)
    content = src.split('<!-- SECTIONS_INSERT -->', 1)[-1]
    heads = [text(h) for h in re.findall(r'<section class="card(?! hist")[^"]*"[^>]*>\s*<h2>(.*?)</h2>', content, re.S)]
    print('CANVAS=%s' % f)
    print('  title: %s' % (text(title.group(1)) if title else '?'))
    print('  updated: %s · rev %s' % (time.strftime('%Y-%m-%d %H:%M', time.localtime(os.path.getmtime(f))), rev.group(1) if rev else '?'))
    if heads: print('  sections: %s' % ' · '.join(heads))
PY
}

cmd_resume() {
  local dest="${1:-}"; [ -n "$dest" ] || die "경로를 주세요."
  case "$dest" in /*) ;; *) dest="$(pwd)/$dest" ;; esac
  [ -f "$dest" ] || die "캔버스 파일이 없습니다: $dest"
  serve_and_open "$dest"
}

# 캔버스 폴더마다 고정 포트를 고른다. 재부팅 뒤 resume 해도 같은 주소가 되어,
# 브라우저가 복원한 옛 탭을 새로고침만 하면 다시 열린다.
# 출력: "reuse <port>" (그 포트가 이미 이 캔버스를 서빙 중) | "start <port>" (빈 포트) | 빈 줄 (못 찾음)
pick_port() {
  python3 - "$1" <<'PY'
import os, socket, sys, urllib.request, urllib.parse, zlib
dest = sys.argv[1]
folder = os.path.realpath(os.path.dirname(dest))
LO, N = 7420, 100
home = LO + zlib.crc32(folder.encode('utf-8')) % N
url_path = '/' + urllib.parse.quote(os.path.basename(dest))
with open(dest, 'rb') as f:
    mine = f.read()

def free(p):
    s = socket.socket()
    # http.server 와 같이 SO_REUSEADDR — 막 내린 서버의 TIME_WAIT 때문에 고정 포트를 놓치지 않게
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try:
        s.bind(('127.0.0.1', p)); return True
    except OSError:
        return False
    finally:
        s.close()

def serves_this(p):
    # 포트를 쥔 서버가 이 캔버스 파일을 그대로 내주면 같은 폴더를 서빙 중인 것으로 본다
    try:
        with urllib.request.urlopen('http://127.0.0.1:%d%s' % (p, url_path), timeout=1) as r:
            return r.status == 200 and r.read() == mine
    except Exception:
        return False

for i in range(N):
    p = LO + (home - LO + i) % N
    if free(p):
        print('start', p); break
    if serves_this(p):
        print('reuse', p); break
PY
}

serve_and_open() {
  local dest="$1"
  local pidf="${dest}.server"
  local url_base; url_base="$(basename "$dest")"

  local pick port; pick="$(pick_port "$dest")"; port="${pick#* }"

  if [ "${pick%% *}" = "reuse" ]; then
    # 같은 폴더를 서빙하는 서버가 이미 있으면 그대로 쓴다 (다른 캔버스가 띄운 서버일 수도 있다)
    local spid; spid="$(lsof -t -nP -iTCP:"$port" -sTCP:LISTEN 2>/dev/null | head -1)"
    if [ -n "$spid" ]; then echo "$spid $port" > "$pidf"; else rm -f "$pidf"; fi
    local url="http://127.0.0.1:${port}/${url_base}"
    echo "CANVAS=$dest"; echo "URL=$url"; echo "MODE=http(reused)"
    open_url "$url"
    return 0
  fi

  if [ "${pick%% *}" = "start" ]; then
    # `cd && nohup ... &` 로 쓰면 목록 전체가 백그라운드 서브셸이 되어, 그 셸이 이 스크립트의 stdout 을 쥔 채 남는다.
    # cd 를 앞에 따로 두어 서버만 백그라운드로 보낸다.
    ( cd "$(dirname "$dest")" || exit 1; nohup python3 -m http.server "$port" -b 127.0.0.1 >/dev/null 2>&1 </dev/null & echo $! > "$pidf.tmp" )
    sleep 0.4
    local spid; spid="$(cat "$pidf.tmp" 2>/dev/null)"; rm -f "$pidf.tmp"
    if [ -n "$spid" ] && kill -0 "$spid" 2>/dev/null; then
      # macOS 의 /usr/bin/python3 는 진짜 파이썬을 자식으로 띄우는 껍데기라 $! 가 서버가 아니다.
      # 포트를 쥔 프로세스를 기록해야 stop 이 서버를 실제로 내린다.
      local lpid; lpid="$(lsof -t -nP -iTCP:"$port" -sTCP:LISTEN 2>/dev/null | head -1)"
      [ -n "$lpid" ] && spid="$lpid"
      echo "$spid $port" > "$pidf"
      local url="http://127.0.0.1:${port}/$(basename "$dest")"
      echo "CANVAS=$dest"; echo "URL=$url"; echo "MODE=http"
      open_url "$url"
      return 0
    fi
  fi

  # 폴백: file:// — 템플릿이 4초 주기 새로고침 모드로 동작한다
  echo "CANVAS=$dest"; echo "URL=file://$dest"; echo "MODE=file"
  open_url "file://$dest"
}

open_url() {
  [ -n "${LC_NO_OPEN:-}" ] && { echo "OPEN_SKIPPED=1"; return 0; }
  case "$(uname -s)" in
    Darwin) open "$1" >/dev/null 2>&1 ;;
    Linux) xdg-open "$1" >/dev/null 2>&1 & ;;
    MINGW*|MSYS*|CYGWIN*) start "" "$1" ;;
    *) false ;;
  esac || echo "OPEN_FAILED=1"
}

cmd_stop() {
  local dest="${1:-}"; [ -n "$dest" ] || die "경로를 주세요."
  local pidf="${dest}.server"
  [ -f "$pidf" ] || { echo "서버 기록이 없습니다."; return 0; }
  local pid; pid="$(cut -d' ' -f1 "$pidf")"
  [ "$pid" -gt 1 ] 2>/dev/null || { rm -f "$pidf"; echo "서버 기록이 잘못돼 지웠습니다."; return 0; }
  # 서버는 폴더 단위라 같은 폴더의 다른 캔버스도 함께 내려간다 — 그 기록도 지운다
  kill "$pid" 2>/dev/null && echo "서버 종료 (pid $pid, 같은 폴더의 캔버스 모두)" || echo "이미 종료됨"
  local f
  for f in "$(dirname "$dest")"/*.server; do
    [ -f "$f" ] && [ "$(cut -d' ' -f1 "$f")" = "$pid" ] && rm -f "$f"
  done
  rm -f "$pidf"
}

case "${1:-}" in
  where) shift; cmd_where "$@" ;;
  open) shift; cmd_open "$@" ;;
  list) shift; cmd_list "$@" ;;
  resume) shift; cmd_resume "$@" ;;
  stop) shift; cmd_stop "$@" ;;
  *) die "사용법: canvas.sh where | open \"<제목>\" [경로] [ko|en] | list [폴더] | resume <경로> | stop <경로>" ;;
esac
